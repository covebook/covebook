package server

import (
	"net/http"
	"strconv"
	"sync"
	"time"
)

// 기기 계정 만들기(POST /auth/device)의 속도 제한.
// 이 경로는 로그인 없이 부를 때마다 users 줄을 하나 만든다. 제한이 없으면 스크립트로 계정을 끝없이 만들 수 있다.
//   - 접속한 곳(adminClient)마다 한 시간에 deviceClientMax번. 통신사 공유 주소처럼 여러 사람이 한 주소로 올 수 있어 넉넉히 잡는다
//     (앱은 기기에 토큰이 없을 때 한 번만 부른다)
//   - 서버 전체로 1분에 deviceGlobalMax번. 주소를 바꿔 가며 오는 경우를 받친다
//   - 넘으면 429와 Retry-After. 앱은 동기화를 다음에 다시 시도한다(기록은 기기에 남아 있다)
//   - 메모리에만 둔다. 서버가 다시 켜지면 세던 수가 비지만, 막으려는 것은 끝없는 반복이라 충분하다
const (
	deviceClientMax    = 30
	deviceClientWindow = time.Hour
	deviceGlobalMax    = 300
	deviceGlobalWindow = time.Minute
	deviceClientsKept  = 50000 // 기억하는 접속처 수의 상한(메모리)
)

type windowCount struct {
	start time.Time
	n     int
}

type deviceLimiter struct {
	mu      sync.Mutex
	clients map[string]windowCount
	global  windowCount
}

var errDeviceBusy = apiError{429, "too_many_requests", "요청이 많아요. 잠시 뒤 다시 시도해 주세요."}

// allow는 지금 이 접속처가 계정을 하나 더 만들어도 되는지 본다. 안 되면 몇 초 뒤에 다시 올 수 있는지 돌려준다
func (l *deviceLimiter) allow(client string, now time.Time) (bool, time.Duration) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if now.Sub(l.global.start) >= deviceGlobalWindow {
		l.global = windowCount{start: now}
	}
	c := l.clients[client]
	if now.Sub(c.start) >= deviceClientWindow {
		c = windowCount{start: now}
	}
	if c.n >= deviceClientMax {
		return false, c.start.Add(deviceClientWindow).Sub(now)
	}
	if l.global.n >= deviceGlobalMax {
		return false, l.global.start.Add(deviceGlobalWindow).Sub(now)
	}
	if l.clients == nil {
		l.clients = map[string]windowCount{}
	}
	if _, known := l.clients[client]; !known && len(l.clients) >= deviceClientsKept {
		// 기억이 가득 찼다: 지난 것부터 버리고, 그래도 가득이면 모두 비운다(전체 상한이 받친다)
		for k, v := range l.clients {
			if now.Sub(v.start) >= deviceClientWindow {
				delete(l.clients, k)
			}
		}
		if len(l.clients) >= deviceClientsKept {
			l.clients = map[string]windowCount{}
		}
	}
	c.n++
	l.global.n++
	l.clients[client] = c
	return true, 0
}

// deviceAllowed는 속도 제한을 본다. 넘으면 Retry-After를 붙이고 429 오류를 돌려준다
func (s *Server) deviceAllowed(w http.ResponseWriter, r *http.Request) error {
	ok, wait := s.deviceLimit.allow(adminClient(r), time.Now())
	if ok {
		return nil
	}
	w.Header().Set("Retry-After", strconv.Itoa(int(wait/time.Second)+1))
	return errDeviceBusy
}
