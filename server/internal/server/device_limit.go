package server

import (
	"net"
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
//     주소를 아주 많이 가진 쪽이 이 상한을 채우면 그 1분은 새 기기가 계정을 만들지 못한다(이미 쓰는 사람은 영향이 없고 앱이 다시 시도한다).
//     DB가 끝없이 차는 것보다 낫다고 보고 받아들였다. 더 막으려면 기기 증명(App Attest, Play Integrity)이 필요하다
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
	rule    limitRule // 비어 있으면 기기 계정 만들기의 상한
}

type limitRule struct {
	clientMax    int
	clientWindow time.Duration
	globalMax    int
	globalWindow time.Duration
}

var deviceRule = limitRule{deviceClientMax, deviceClientWindow, deviceGlobalMax, deviceGlobalWindow}

// 책 검색(GET /books/search): 캐시에 없는 검색어마다 YES24를 부른다. 로그인 없이 부를 수 있어, 스크립트가 YES24 호출 한도를 채우면
// 모든 사람의 검색이 막힌다. 치는 동안 몇 번씩 부르고 통신사 주소를 여럿이 함께 쓰므로 넉넉히 잡는다
// 책 목록 가져오기는 한 번에 세 줄씩 쉬지 않고 찾아 1분에 수백 번이 된다: 그보다 위로 둔다
var searchRule = limitRule{900, time.Minute, 3000, time.Minute}

// 모르는 토큰으로 온 계정 삭제 요청(DELETE /me): 다른 서버가 받은 삭제인지 저장소를 뒤져 보므로 아무나 되풀이하지 못하게 센다
var eraseRule = limitRule{30, time.Hour, 120, time.Minute}

var errDeviceBusy = apiError{429, "too_many_requests", "요청이 많아요. 잠시 뒤 다시 시도해 주세요."}

// allow는 지금 이 접속처가 계정을 하나 더 만들어도 되는지 본다. 안 되면 몇 초 뒤에 다시 올 수 있는지 돌려준다
func (l *deviceLimiter) allow(client string, now time.Time) (bool, time.Duration) {
	l.mu.Lock()
	defer l.mu.Unlock()
	rule := l.rule
	if rule == (limitRule{}) {
		rule = deviceRule
	}
	if now.Sub(l.global.start) >= rule.globalWindow {
		l.global = windowCount{start: now}
	}
	c := l.clients[client]
	if now.Sub(c.start) >= rule.clientWindow {
		c = windowCount{start: now}
	}
	if c.n >= rule.clientMax {
		return false, c.start.Add(rule.clientWindow).Sub(now)
	}
	if l.global.n >= rule.globalMax {
		return false, l.global.start.Add(rule.globalWindow).Sub(now)
	}
	if l.clients == nil {
		l.clients = map[string]windowCount{}
	}
	if _, known := l.clients[client]; !known && len(l.clients) >= deviceClientsKept {
		// 기억이 가득 찼다: 지난 것부터 버리고, 그래도 가득이면 모두 비운다(전체 상한이 받친다)
		for k, v := range l.clients {
			if now.Sub(v.start) >= rule.clientWindow {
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

// deviceClientKey는 접속처를 세는 단위로 바꾼다. IPv6는 앞 64비트로 묶는다
// (한 사람이 /64 안의 주소를 수없이 쓸 수 있어, 주소마다 세면 상한을 피하고 전체 상한까지 채울 수 있다). IPv4와 그 밖의 값은 그대로다
func deviceClientKey(client string) string {
	ip := net.ParseIP(client)
	if ip == nil || ip.To4() != nil {
		return client
	}
	return ip.Mask(net.CIDRMask(64, 128)).String() + "/64"
}

// deviceAllowed는 속도 제한을 본다. 넘으면 Retry-After를 붙이고 429 오류를 돌려준다
func (s *Server) deviceAllowed(w http.ResponseWriter, r *http.Request) error {
	return s.deviceLimit.allowed(w, r)
}

func (l *deviceLimiter) allowed(w http.ResponseWriter, r *http.Request) error {
	ok, wait := l.allow(deviceClientKey(adminClient(r)), time.Now())
	if ok {
		return nil
	}
	w.Header().Set("Retry-After", strconv.Itoa(int(wait/time.Second)+1))
	return errDeviceBusy
}
