package server

import (
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"log"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

// 운영자 로그인: 이름과 비밀번호로 들어가고, 서버가 준 세션 값으로 요청한다(2026-12-02, 토큰을 직접 붙여 넣던 화면을 바꿈).
//   - ADMIN_USERS: "이름:pbkdf2.반복수.소금(hex).해시(hex),이름:..." 비밀번호는 저장하지 않고 PBKDF2-HMAC-SHA256 해시만 둔다
//     만드는 법은 server/README.md. 값에 쉼표 · 콜론 · 달러 기호가 없어 환경 변수에 그대로 넣을 수 있다
//   - ADMIN_TOKENS의 "이름:토큰"도 이름과 비밀번호로 받는다(옮기는 동안 잠기지 않게). 스크립트는 전처럼 X-Admin-Token을 쓸 수 있다
//   - 세션은 서버 메모리에만 둔다(12시간). 서버가 다시 뜨면 다시 로그인한다. 쿠키를 쓰지 않고 헤더(X-Admin-Session)로 보내
//     다른 사이트가 운영자 브라우저로 요청을 보내게 하는 공격(CSRF)이 닿지 않는다
//   - 비밀번호 맞히기를 막는다: 15분 안에 5번 틀린 이름은 15분 동안, 서버 전체로는 1분에 20번까지만 받는다(해시 계산이 무거워 요청 폭주도 막는다)
const (
	adminSessionTTL   = 12 * time.Hour
	adminMaxSessions  = 100
	adminFailLimit    = 5
	adminFailWindow   = 15 * time.Minute
	adminLoginsPerMin = 20
	adminMinIters     = 100000
)

type adminSession struct {
	name string
	exp  time.Time
}

type adminFails struct {
	n     int
	first time.Time
}

var adminLogin = struct {
	sync.Mutex
	sessions map[[32]byte]adminSession
	fails    map[string]adminFails
	minute   time.Time
	inMinute int
}{sessions: map[[32]byte]adminSession{}, fails: map[string]adminFails{}}

var (
	adminBadLogin  = apiError{401, "admin_bad_login", "이름이나 비밀번호가 맞지 않아요."}
	adminLoginBusy = apiError{429, "admin_login_limit", "로그인을 너무 많이 시도했어요. 15분 뒤에 다시 해 주세요."}
)

// adminSessionWho는 세션 값이 누구 것인지 준다
func adminSessionWho(session string) (string, bool) {
	if session == "" {
		return "", false
	}
	key := sha256.Sum256([]byte(session))
	adminLogin.Lock()
	defer adminLogin.Unlock()
	s, ok := adminLogin.sessions[key]
	if !ok {
		return "", false
	}
	if time.Now().After(s.exp) {
		delete(adminLogin.sessions, key)
		return "", false
	}
	return s.name, true
}

// adminPasswordOK는 이름과 비밀번호가 맞는지 본다. 모르는 이름이어도 해시를 한 번 계산한다(이름이 있는지가 응답 시간으로 드러나지 않게)
func adminPasswordOK(name, password string) bool {
	ok := false
	hashed := false
	for _, pair := range strings.Split(os.Getenv("ADMIN_USERS"), ",") {
		who, spec, found := strings.Cut(strings.TrimSpace(pair), ":")
		if !found || strings.TrimSpace(who) != name {
			continue
		}
		p := strings.Split(strings.TrimSpace(spec), ".")
		if len(p) != 4 || p[0] != "pbkdf2" {
			continue
		}
		iters, err := strconv.Atoi(p[1])
		salt, err2 := hex.DecodeString(p[2])
		want, err3 := hex.DecodeString(p[3])
		if err != nil || err2 != nil || err3 != nil || iters < adminMinIters || len(salt) < 8 || len(want) != 32 {
			continue
		}
		got, err := pbkdf2.Key(sha256.New, password, salt, iters, 32)
		hashed = true
		if err == nil && subtle.ConstantTimeCompare(got, want) == 1 {
			ok = true
		}
	}
	if !hashed {
		_, _ = pbkdf2.Key(sha256.New, password, []byte("covebook-admin-dummy"), 600000, 32)
	}
	// 옮기는 동안: ADMIN_TOKENS의 토큰을 그 이름의 비밀번호로 받는다
	sum := sha256.Sum256([]byte(password))
	for _, pair := range strings.Split(os.Getenv("ADMIN_TOKENS"), ",") {
		who, token, found := strings.Cut(strings.TrimSpace(pair), ":")
		if !found || strings.TrimSpace(token) == "" {
			continue
		}
		want := sha256.Sum256([]byte(strings.TrimSpace(token)))
		if subtle.ConstantTimeCompare(sum[:], want[:]) == 1 && strings.TrimSpace(who) == name {
			ok = true
		}
	}
	return ok && name != "" && password != ""
}

// adminLoginAllowed는 지금 이 이름으로 로그인을 시도해도 되는지 본다(해시를 계산하기 전에 부른다)
func adminLoginAllowed(name string, now time.Time) bool {
	adminLogin.Lock()
	defer adminLogin.Unlock()
	if now.Sub(adminLogin.minute) >= time.Minute {
		adminLogin.minute, adminLogin.inMinute = now, 0
	}
	if adminLogin.inMinute >= adminLoginsPerMin {
		return false
	}
	adminLogin.inMinute++
	f := adminLogin.fails[name]
	if f.n > 0 && now.Sub(f.first) >= adminFailWindow {
		delete(adminLogin.fails, name)
		f = adminFails{}
	}
	return f.n < adminFailLimit
}

func adminLoginFailed(name string, now time.Time) {
	adminLogin.Lock()
	defer adminLogin.Unlock()
	// 아무 이름이나 넣어 표를 키우지 못하게 한다(이름은 64자까지만 받고, 표가 크면 오래된 것부터 비운다)
	if len(adminLogin.fails) > 1000 {
		for k, f := range adminLogin.fails {
			if now.Sub(f.first) >= adminFailWindow {
				delete(adminLogin.fails, k)
			}
		}
		if len(adminLogin.fails) > 1000 {
			adminLogin.fails = map[string]adminFails{}
		}
	}
	f := adminLogin.fails[name]
	if f.n == 0 {
		f.first = now
	}
	f.n++
	adminLogin.fails[name] = f
}

// adminLoginHandler는 이름과 비밀번호를 받아 세션 값을 준다. POST /admin/login {"name":"...","password":"..."}
// 운영자 설정이 하나도 없으면 없는 경로다(404)
func (s *Server) adminLoginHandler(w http.ResponseWriter, r *http.Request) error {
	if os.Getenv("ADMIN_USERS") == "" && os.Getenv("ADMIN_TOKENS") == "" {
		return notFound
	}
	var in struct {
		Name     string `json:"name"`
		Password string `json:"password"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&in); err != nil {
		return bad
	}
	name := strings.TrimSpace(in.Name)
	if name == "" || len(name) > 64 || in.Password == "" || len(in.Password) > 256 {
		return adminBadLogin
	}
	now := time.Now()
	if !adminLoginAllowed(name, now) {
		log.Printf("admin login: who=%q ok=false (limited)", name)
		return adminLoginBusy
	}
	if !adminPasswordOK(name, in.Password) {
		adminLoginFailed(name, now)
		log.Printf("admin login: who=%q ok=false", name)
		return adminBadLogin
	}
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return err
	}
	session := hex.EncodeToString(raw)
	adminLogin.Lock()
	delete(adminLogin.fails, name)
	for k, v := range adminLogin.sessions {
		if now.After(v.exp) {
			delete(adminLogin.sessions, k)
		}
	}
	if len(adminLogin.sessions) >= adminMaxSessions {
		adminLogin.sessions = map[[32]byte]adminSession{}
	}
	adminLogin.sessions[sha256.Sum256([]byte(session))] = adminSession{name: name, exp: now.Add(adminSessionTTL)}
	adminLogin.Unlock()
	log.Printf("admin login: who=%q ok=true", name)
	writeJSON(w, 200, map[string]any{"session": session, "name": name, "expiresInSeconds": int(adminSessionTTL.Seconds())})
	return nil
}

// adminLogoutHandler는 세션을 지운다. POST /admin/logout
func (s *Server) adminLogoutHandler(w http.ResponseWriter, r *http.Request) error {
	if session := r.Header.Get("X-Admin-Session"); session != "" {
		adminLogin.Lock()
		delete(adminLogin.sessions, sha256.Sum256([]byte(session)))
		adminLogin.Unlock()
	}
	writeJSON(w, 200, map[string]any{"ok": true})
	return nil
}
