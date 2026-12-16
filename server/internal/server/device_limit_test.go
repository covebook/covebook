package server

import (
	"net/http"
	"net/http/httptest"
	"strconv"
	"testing"
	"time"
)

// 기기 계정 만들기 속도 제한: 접속처마다 한 시간 상한, 서버 전체 1분 상한, 창이 지나면 풀림
func TestDeviceLimiter(t *testing.T) {
	var l deviceLimiter
	now := time.Date(2026, 12, 5, 0, 0, 0, 0, time.UTC)
	for i := 0; i < deviceClientMax; i++ {
		if ok, _ := l.allow("203.0.113.1", now); !ok {
			t.Fatalf("request %d refused", i+1)
		}
	}
	ok, wait := l.allow("203.0.113.1", now.Add(10*time.Minute))
	if ok || wait != 50*time.Minute {
		t.Fatalf("over client limit: ok=%v wait=%v", ok, wait)
	}
	// 다른 접속처는 영향이 없다
	if ok, _ = l.allow("203.0.113.2", now); !ok {
		t.Fatal("another client was refused")
	}
	// 창이 지나면 다시 된다
	if ok, _ = l.allow("203.0.113.1", now.Add(deviceClientWindow)); !ok {
		t.Fatal("still refused after the window")
	}

	// 전체 상한: 주소를 바꿔 가며 와도 1분에 deviceGlobalMax번까지
	l = deviceLimiter{}
	for i := 0; i < deviceGlobalMax; i++ {
		if ok, _ := l.allow("c"+strconv.Itoa(i), now); !ok {
			t.Fatalf("global request %d refused", i+1)
		}
	}
	if ok, wait = l.allow("fresh", now.Add(20*time.Second)); ok || wait != 40*time.Second {
		t.Fatalf("over global limit: ok=%v wait=%v", ok, wait)
	}
	if ok, _ = l.allow("fresh", now.Add(deviceGlobalWindow)); !ok {
		t.Fatal("global limit did not reset")
	}
	// 거절한 요청은 세지 않는다(막힌 쪽이 계속 두드려도 창이 늘어나지 않는다)
	l = deviceLimiter{}
	for i := 0; i < deviceClientMax+50; i++ {
		l.allow("x", now)
	}
	if l.clients["x"].n != deviceClientMax || l.global.n != deviceClientMax {
		t.Fatalf("refused requests were counted: %+v %+v", l.clients["x"], l.global)
	}
	// 기억하는 접속처 수는 상한을 넘지 않는다
	l = deviceLimiter{clients: map[string]windowCount{}}
	for i := 0; i < deviceClientsKept; i++ {
		l.clients["old"+strconv.Itoa(i)] = windowCount{start: now.Add(-2 * time.Hour), n: 1}
	}
	if ok, _ = l.allow("new", now); !ok || len(l.clients) != 1 {
		t.Fatalf("stale clients not dropped: ok=%v kept=%d", ok, len(l.clients))
	}
}

// 책 검색은 기기 계정 만들기와 다른 상한을 따로 센다
func TestSearchLimiter(t *testing.T) {
	s := New(nil)
	now := time.Now()
	for i := 0; i < searchRule.clientMax; i++ {
		if ok, _ := s.searchLimit.allow("203.0.113.1", now); !ok {
			t.Fatalf("search %d refused", i+1)
		}
	}
	if ok, wait := s.searchLimit.allow("203.0.113.1", now.Add(20*time.Second)); ok || wait != 40*time.Second {
		t.Fatalf("over search limit: ok=%v wait=%v", ok, wait)
	}
	if ok, _ := s.deviceLimit.allow("203.0.113.1", now); !ok {
		t.Fatal("search used up the device limit")
	}
}

// IPv6는 /64로 묶어 센다. IPv4는 주소 그대로
func TestDeviceClientKey(t *testing.T) {
	a, b := deviceClientKey("2001:db8:1:2::1"), deviceClientKey("2001:db8:1:2:ffff:ffff:ffff:ffff")
	if a != b || a != "2001:db8:1:2::/64" {
		t.Fatalf("same /64 must share a key: %q %q", a, b)
	}
	if deviceClientKey("2001:db8:1:3::1") == a {
		t.Fatal("different /64 must not share a key")
	}
	for _, same := range []string{"203.0.113.9", "unknown", "::ffff:203.0.113.9"} {
		if got := deviceClientKey(same); got != same {
			t.Fatalf("%q changed to %q", same, got)
		}
	}
}

// 상한을 넘은 요청은 DB에 닿기 전에 429와 Retry-After를 받는다(DB 없이 돈다)
func TestDeviceRateLimitResponse(t *testing.T) {
	s := New(nil)
	now := time.Now()
	for i := 0; i < deviceClientMax; i++ {
		s.deviceLimit.allow("198.51.100.7", now)
	}
	req := httptest.NewRequest("POST", "/auth/device", nil)
	req.RemoteAddr = "198.51.100.7:4000"
	req.Header.Set("X-Forwarded-For", "203.0.113.99") // 밖에서 바로 온 연결의 헤더는 믿지 않는다
	w := httptest.NewRecorder()
	s.Handler().ServeHTTP(w, req)
	if w.Code != 429 {
		t.Fatalf("status %d %s", w.Code, w.Body.String())
	}
	if n, err := strconv.Atoi(w.Header().Get("Retry-After")); err != nil || n < 1 || n > 3600 {
		t.Fatalf("Retry-After %q", w.Header().Get("Retry-After"))
	}
}

// 요청에는 기한이 붙는다: 보통 60초, 본문이 크거나 길이를 모르면 5분
func TestRequestDeadline(t *testing.T) {
	var left time.Duration
	h := requestDeadline(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		d, ok := r.Context().Deadline()
		if !ok {
			t.Fatal("no deadline on the request context")
		}
		left = time.Until(d)
	}))
	for name, c := range map[string]struct {
		length int64
		want   time.Duration
	}{"no body": {0, requestTime}, "small": {1024, requestTime}, "large": {requestLargeBody + 1, requestTimeLarge}, "unknown length": {-1, requestTimeLarge}} {
		req := httptest.NewRequest("POST", "/x", nil)
		req.ContentLength = c.length
		h.ServeHTTP(httptest.NewRecorder(), req)
		if left > c.want || left < c.want-5*time.Second {
			t.Fatalf("%s: %v left, want about %v", name, left, c.want)
		}
	}
}
