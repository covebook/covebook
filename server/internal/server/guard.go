package server

import (
	"context"
	"io"
	"net"
	"net/http"
	"strconv"
	"sync"
	"time"
)

// 한 사람이 서버를 멈추거나 저장소를 채우지 못하게 하는 문턱들(2026-12-18 보안 점검).
//   - userRule: 계정 하나의 요청 수(1분). 새 폰에서 사진 수천 장을 받아도 닿지 않게 넉넉히 잡는다
//   - slots: 계정 하나가 동시에 돌릴 수 있는 무거운 요청. 같은 사람의 동기화는 어차피 사용자 행 잠금으로 줄을 서는데,
//     줄 선 요청마다 DB 연결을 하나씩 쥐고 있어 한 사람이 수십 개를 한꺼번에 보내면 연결 풀이 바닥나 모두가 멈췄다
//   - traffic: 계정 하나가 하루에 올릴 수 있는 양. 로그인을 마치지 않은 기기 계정은 아무나 만들 수 있어 훨씬 작게 잡는다
// 모두 메모리에만 둔다: 서버가 다시 켜지면 비지만, 막으려는 것은 끝없는 반복이라 충분하다(device_limit.go와 같은 생각)

var userRule = limitRule{3000, time.Minute, 1 << 30, time.Minute}

const (
	syncSlots = 2 // 올리기 · 받기(기기 두 대가 함께)
	fileSlots = 8 // 사진(앱은 네 장씩 받는다)
	slotWait  = 20 * time.Second
)

// 하루에 올릴 수 있는 양(바이트). 앞은 로그인한 계정, 뒤는 로그인을 마치지 않은 기기 계정
type dayLimit struct{ linked, unlinked int64 }

var (
	pushPerDay = dayLimit{200 << 20, 20 << 20} // 책 3만 권을 처음 올려도 30MB 남짓
	filePerDay = dayLimit{6 << 30, 200 << 20}
)

var tooMuchToday = apiError{429, "daily_limit", "오늘 올릴 수 있는 양을 넘었어요. 기록은 기기에 남아 있어요. 내일 다시 시도해 주세요."}

type slots struct {
	mu  sync.Mutex
	max int
	use map[int64]*slot
}

type slot struct {
	ch   chan struct{}
	refs int
}

// enter는 이 사람의 자리가 날 때까지 기다렸다가 들어간다. 끝나면 돌려준 함수를 부른다
func (l *slots) enter(ctx context.Context, user int64) (func(), error) {
	l.mu.Lock()
	if l.use == nil {
		l.use = map[int64]*slot{}
	}
	s := l.use[user]
	if s == nil {
		s = &slot{ch: make(chan struct{}, l.max)}
		l.use[user] = s
	}
	// 기다리는 요청까지 센다: 자리의 몇 배가 넘게 줄을 서면 바로 돌려보낸다
	if s.refs >= l.max*8 {
		l.mu.Unlock()
		return nil, errDeviceBusy
	}
	s.refs++
	l.mu.Unlock()
	leave := func() {
		l.mu.Lock()
		if s.refs--; s.refs == 0 {
			delete(l.use, user)
		}
		l.mu.Unlock()
	}
	wait := time.NewTimer(slotWait)
	defer wait.Stop()
	select {
	case s.ch <- struct{}{}:
		return func() { <-s.ch; leave() }, nil
	case <-wait.C:
		leave()
		return nil, errDeviceBusy
	case <-ctx.Done():
		leave()
		return nil, ctx.Err()
	}
}

type dayCount struct {
	start time.Time
	n     int64
}

type traffic struct {
	mu  sync.Mutex
	use map[int64]dayCount
}

func (t *traffic) used(user int64, now time.Time) int64 {
	t.mu.Lock()
	defer t.mu.Unlock()
	c := t.use[user]
	if now.Sub(c.start) >= 24*time.Hour {
		return 0
	}
	return c.n
}

func (t *traffic) add(user, n int64, now time.Time) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.use == nil {
		t.use = map[int64]dayCount{}
	}
	if len(t.use) >= deviceClientsKept {
		for k, v := range t.use {
			if now.Sub(v.start) >= 24*time.Hour {
				delete(t.use, k)
			}
		}
	}
	c := t.use[user]
	if now.Sub(c.start) >= 24*time.Hour {
		c = dayCount{start: now}
	}
	c.n += n
	t.use[user] = c
}

// allowUpload는 오늘 더 올려도 되는지 본다. 로그인했는지는 작은 한도를 넘긴 때만 DB에 묻는다
func (s *Server) allowUpload(ctx context.Context, t *traffic, user int64, limit dayLimit) error {
	used := t.used(user, time.Now())
	if used < limit.unlinked {
		return nil
	}
	if used < limit.linked {
		var linked bool
		if err := s.DB.QueryRow(ctx, "SELECT EXISTS(SELECT 1 FROM auth_identities WHERE user_id=$1)", user).Scan(&linked); err != nil {
			return err
		}
		if linked {
			return nil
		}
	}
	return tooMuchToday
}

// countBody는 실제로 읽은 본문 크기를 센다(앱은 길이를 미리 적지 않고 나눠 보낸다)
type countBody struct {
	io.ReadCloser
	n int64
}

func (b *countBody) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	b.n += int64(n)
	return n, err
}

// userAllowed는 계정 하나의 요청 수를 센다(auth에서)
func (s *Server) userAllowed(user int64) error {
	if ok, _ := s.userLimit.allow(strconv.FormatInt(user, 10), time.Now()); !ok {
		return errDeviceBusy
	}
	return nil
}

// secure는 모든 응답에 브라우저 쪽 방어 머리를 붙인다. 화면마다 더 엄한 값을 따로 정한 곳(관리자 · 문서)은 그 값이 이긴다
func secure(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		h.Set("Referrer-Policy", "strict-origin-when-cross-origin")
		h.Set("Content-Security-Policy", "frame-ancestors 'none'; base-uri 'none'; object-src 'none'")
		h.Set("Strict-Transport-Security", "max-age=31536000")
		if devServer() { // 개발 서버의 홍보 페이지가 운영 대신 검색에 나오지 않게
			h.Set("X-Robots-Tag", "noindex")
		}
		next.ServeHTTP(w, r)
	})
}

// Cloudflare가 우리에게 올 때 쓰는 주소(https://www.cloudflare.com/ips/, 2026-12-18에 받음)
var cloudflareNets = func() []*net.IPNet {
	var out []*net.IPNet
	for _, c := range []string{
		"173.245.48.0/20", "103.21.244.0/22", "103.22.200.0/22", "103.31.4.0/22", "141.101.64.0/18", "108.162.192.0/18",
		"190.93.240.0/20", "188.114.96.0/20", "197.234.240.0/22", "198.41.128.0/17", "162.158.0.0/15", "104.16.0.0/13",
		"104.24.0.0/14", "172.64.0.0/13", "131.0.72.0/22",
		"2400:cb00::/32", "2606:4700::/32", "2803:f800::/32", "2405:b500::/32", "2405:8100::/32", "2a06:98c0::/29", "2c0f:f248::/32",
	} {
		_, n, err := net.ParseCIDR(c)
		if err != nil {
			panic(err)
		}
		out = append(out, n)
	}
	return out
}()

func fromCloudflare(ip net.IP) bool {
	for _, n := range cloudflareNets {
		if n.Contains(ip) {
			return true
		}
	}
	return false
}
