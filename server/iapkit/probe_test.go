package iapkit

import (
	"context"
	"errors"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/yuntyu01/chaekjang-hankyeon/server/iapkit/iap"
)

// probeStore는 연결 시험을 할 수 있는 가짜 스토어다. results는 ProbeResult를 부를 때마다 앞에서 하나씩 준다
type probeStore struct {
	*iap.Fake
	requestErr error
	statusErr  error
	results    []string     // "": 아직 보내 보지 않음
	requests   atomic.Int32 // 루프 시험에서 다른 고루틴이 읽는다
	statuses   int
}

func (p *probeStore) Probe(ctx context.Context) (string, error) {
	p.requests.Add(1)
	return "tok", p.requestErr
}

func (p *probeStore) ProbeResult(ctx context.Context, token string) (string, bool, bool, error) {
	p.statuses++
	if p.statusErr != nil {
		return "", false, false, p.statusErr
	}
	if token != "tok" || len(p.results) == 0 {
		return "", false, false, nil
	}
	r := p.results[0]
	p.results = p.results[1:]
	return r, r == "SUCCESS", r != "", nil
}

func TestIAPProbe(t *testing.T) {
	ctx := context.Background()
	for name, c := range map[string]struct {
		store    *probeStore
		want     string
		statuses int
	}{
		"delivered":             {&probeStore{results: []string{"SUCCESS"}}, "", 1},
		"delivered on 2nd look": {&probeStore{results: []string{"", "SUCCESS"}}, "", 2},
		"our server refused":    {&probeStore{results: []string{"UNSUCCESSFUL_HTTP_RESPONSE_CODE"}}, "delivery UNSUCCESSFUL_HTTP_RESPONSE_CODE", 1},
		"never attempted":       {&probeStore{}, "no delivery attempt recorded", 2},
		"request refused":       {&probeStore{requestErr: errors.New("secret detail 4040009")}, "request failed", 0},
		"status unavailable":    {&probeStore{statusErr: errors.New("secret detail")}, "status check failed", 1},
	} {
		got := iapProbe(ctx, c.store, time.Millisecond)
		if (c.want == "") != (got == "") || !strings.HasPrefix(got, c.want) {
			t.Fatalf("%s: got %q want %q", name, got, c.want)
		}
		if c.store.statuses != c.statuses {
			t.Fatalf("%s: asked status %d times, want %d", name, c.store.statuses, c.statuses)
		}
		// 스토어 오류 원문은 운영자 통계로 나가는 이유에 넣지 않는다
		if strings.Contains(got, "secret") {
			t.Fatalf("%s: store error text leaked: %q", name, got)
		}
	}
}

// 실패하면 통계와 경보에 나오고, 다음 시험이 성공하면 사라진다. 시험할 수 없는 스토어(구글)는 건너뛴다
func TestIAPProbeOnce(t *testing.T) {
	ctx := context.Background()
	apple := &probeStore{Fake: &iap.Fake{R: iap.RouteApple}, results: []string{"TIMED_OUT", "SUCCESS"}}
	google := &iap.Fake{R: iap.RouteGoogle}
	k := &Kit{IAP: map[iap.Route]iap.Store{iap.RouteApple: apple, iap.RouteGoogle: google}}

	if k.iapProbeOnce(ctx, time.Millisecond) {
		t.Fatalf("a failed probe must report false (retry sooner)")
	}
	var b iapBacklog
	k.iapFillBacklog(&b)
	if b.ProbeProblems["apple"] != "delivery TIMED_OUT" || len(b.ProbeProblems) != 1 {
		t.Fatalf("problems %v", b.ProbeProblems)
	}
	alerts := iapAlerts(b)
	if len(alerts) != 1 || alerts[0].Key != "probe:apple" || !strings.Contains(alerts[0].Msg, "TIMED_OUT") {
		t.Fatalf("alerts %+v", alerts)
	}
	// 통계로 준 값은 복사본이다. 밖에서 고쳐도 서버의 상태가 바뀌지 않는다
	b.ProbeProblems["apple"] = "changed"
	var again iapBacklog
	k.iapFillBacklog(&again)
	if again.ProbeProblems["apple"] != "delivery TIMED_OUT" {
		t.Fatalf("backlog shares the map with the kit")
	}

	if !k.iapProbeOnce(ctx, time.Millisecond) {
		t.Fatalf("second probe should pass")
	}
	var after iapBacklog
	k.iapFillBacklog(&after)
	if len(after.ProbeProblems) != 0 || len(iapAlerts(after)) != 0 {
		t.Fatalf("problem should clear: %v", after.ProbeProblems)
	}
	if apple.requests.Load() != 2 {
		t.Fatalf("requests %d", apple.requests.Load())
	}

	// 서버가 내려가는 중이면 결과를 적지 않는다
	apple.results = nil
	stopped, cancel := context.WithCancel(ctx)
	cancel()
	k.iapProbeOnce(stopped, time.Hour)
	var down iapBacklog
	k.iapFillBacklog(&down)
	if len(down.ProbeProblems) != 0 {
		t.Fatalf("shutdown recorded a problem: %v", down.ProbeProblems)
	}
}

// 실패한 뒤에는 짧은 간격으로, 성공한 뒤에는 긴 간격으로 다시 시험한다
func TestIAPProbeLoop(t *testing.T) {
	apple := &probeStore{Fake: &iap.Fake{R: iap.RouteApple}, results: []string{"NO_RESPONSE", "SUCCESS"}}
	k := &Kit{IAP: map[iap.Route]iap.Store{iap.RouteApple: apple}}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		k.iapProbeLoop(ctx, time.Millisecond, time.Hour, 5*time.Millisecond, time.Millisecond)
		close(done)
	}()
	deadline := time.After(5 * time.Second)
	for {
		k.iapMu.Lock()
		n, problems := apple.requests.Load(), len(k.iapProbeProblems)
		k.iapMu.Unlock()
		if n >= 2 && problems == 0 {
			break
		}
		select {
		case <-deadline:
			t.Fatalf("loop did not retry after a failure: requests=%d problems=%d", n, problems)
		case <-time.After(2 * time.Millisecond):
		}
	}
	cancel()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatalf("loop did not stop")
	}
	if apple.requests.Load() != 2 {
		t.Fatalf("after success the next probe is a day away, got %d requests", apple.requests.Load())
	}
}
