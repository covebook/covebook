package iapkit

import (
	"context"
	"log"
	"time"

	"github.com/yuntyu01/chaekjang-hankyeon/server/iapkit/iap"
)

// 알림 연결 시험(이슈 #39). 스토어에 "연결 확인용 알림을 보내 달라"고 하고, 스토어가 우리 서버에 전달했는지 되묻는다.
//
// 왜 필요한가: 알림이 끊기면 아무 일도 일어나지 않는다. 받은 알림 기록만 보면 "끊겼다"와 "일이 없었다"가 똑같다.
// silentRoutes 경보는 구독이 끝난 뒤 알림이 없었는지를 보는데, 6시간마다 스토어 목록으로 메운 줄도 받은 것으로 세어 거의 울리지 않는다.
// 이 시험은 스토어가 적어 둔 전달 결과를 묻기 때문에 우리 쪽 기록과 상관없이 끊김을 안다.
//
// 지급에는 관여하지 않는다. 실패하면 경보(iap alert:)와 /admin/iap/stats의 notificationProbeProblems로 알릴 뿐이다.
// 상태는 서버 메모리에 둔다. 서버가 다시 뜨면 처음부터 다시 시험한다(배포마다 한 번 더 시험하는 셈이라 괜찮다)
const (
	iapProbeFirst = 10 * time.Minute // 서버를 켠 뒤 처음 시험할 때까지. 배포 직후에는 새·옛 서버가 겹치니 조금 기다린다
	iapProbeEvery = 24 * time.Hour   // 성공한 뒤 다음 시험까지
	iapProbeRetry = time.Hour        // 실패한 뒤 다음 시험까지. 고치면 한 시간 안에 경보가 사라진다
	iapProbeWait  = time.Minute      // 요청한 뒤 결과를 묻기까지. 애플이 보내 볼 시간을 준다. 아직이면 한 번 더 기다린다
)

// iapProbeLoop는 서버가 켜져 있는 동안 연결 시험을 되풀이한다.
func (s *Kit) iapProbeLoop(ctx context.Context, first, every, retry, wait time.Duration) {
	next := first
	for {
		select {
		case <-ctx.Done():
			return
		case <-time.After(next):
		}
		next = every
		if !s.iapProbeSafely(ctx, wait) {
			next = retry
		}
	}
}

// iapProbeSafely는 한 번 시험하되 패닉이 서버를 내리지 않게 한다. 모든 스토어가 통과했으면 true다
func (s *Kit) iapProbeSafely(ctx context.Context, wait time.Duration) (ok bool) {
	defer func() {
		if r := recover(); r != nil {
			log.Printf("iap probe panic: %v", r)
			ok = false
		}
	}()
	return s.iapProbeOnce(ctx, wait)
}

// iapProbeOnce는 시험할 수 있는 스토어마다 한 번 시험하고 결과를 적는다. 모두 통과했으면 true다.
func (s *Kit) iapProbeOnce(ctx context.Context, wait time.Duration) bool {
	all := true
	for route, store := range s.IAP {
		prober, can := store.(iap.Prober)
		if !can {
			continue
		}
		problem := iapProbe(ctx, prober, wait)
		if ctx.Err() != nil {
			return false // 서버가 내려가는 중이다. 결과를 적지 않는다
		}
		s.iapMu.Lock()
		if s.iapProbeProblems == nil {
			s.iapProbeProblems = map[string]string{}
		}
		if problem == "" {
			delete(s.iapProbeProblems, string(route))
		} else {
			s.iapProbeProblems[string(route)] = problem
			all = false
		}
		s.iapMu.Unlock()
		if problem == "" {
			log.Printf("iap probe ok: route=%s", route)
		} else {
			log.Printf("iap probe failed: route=%s problem=%s", route, problem)
		}
	}
	return all
}

// iapProbe는 스토어 하나를 시험한다. 통과하면 빈 문자열, 아니면 이유다.
// 이유에는 스토어가 준 결과 값이나 "어느 단계에서 실패했는지"만 넣는다. 스토어 오류 원문은 로그에만 남긴다(운영자 통계로 나가는 값이라)
func iapProbe(ctx context.Context, p iap.Prober, wait time.Duration) string {
	c, cancel := context.WithTimeout(ctx, iapStoreTimeout)
	token, err := p.Probe(c)
	cancel()
	if err != nil {
		log.Printf("iap probe request failed: %v", err)
		return "request failed (notification URL not set, or the store API key is wrong)"
	}
	// 애플이 아직 보내 보지 않았으면 한 번 더 기다린다
	for try := 0; try < 2; try++ {
		select {
		case <-ctx.Done():
			return "interrupted"
		case <-time.After(wait):
		}
		c, cancel = context.WithTimeout(ctx, iapStoreTimeout)
		result, ok, sent, err := p.ProbeResult(c, token)
		cancel()
		if err != nil {
			log.Printf("iap probe status failed: %v", err)
			return "status check failed"
		}
		if sent {
			if ok {
				return ""
			}
			return "delivery " + result
		}
	}
	return "no delivery attempt recorded"
}
