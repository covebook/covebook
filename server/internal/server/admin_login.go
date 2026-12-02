package server

import (
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"log"
	"net"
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
//   - 비밀번호 맞히기를 막는다. 남이 일부러 틀려서 운영자를 잠그지 못하게 접속한 곳마다 따로 센다:
//     같은 곳에서 같은 이름으로 15분 안에 5번 틀리면 그곳만 15분 동안 받지 않는다.
//     접속 주소를 속여 가며 맞히는 것은 이름마다의 상한(15분에 20번)이 막는다. 이때 그 이름의 비밀번호 로그인은 잠시 멈춘다
//   - 해시 계산이 무거워 서버 전체로 1분에 60번까지만 계산한다(요청 폭주 방지)
//   - 잠겨도 들어갈 길: ADMIN_TOKENS의 토큰은 위 제한을 받지 않는다(길고 무작위라 맞힐 수 없고 비교가 가볍다)
const (
	adminSessionTTL     = 12 * time.Hour
	adminMaxSessions    = 100
	adminFailLimit      = 5
	adminNameFailLimit  = 20
	adminFailWindow     = 15 * time.Minute
	adminHashesPerMin   = 60
	adminMinIters       = 100000
	adminFailTableLimit = 5000
)

// 모르는 이름일 때 대신 계산하는 해시의 반복 수(시험에서 줄인다)
var adminDummyIters = 600000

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
		_, _ = pbkdf2.Key(sha256.New, password, []byte("covebook-admin-dummy"), adminDummyIters, 32)
	}
	return ok && name != "" && password != ""
}

// adminTokenLoginOK는 비밀번호 칸에 든 값이 ADMIN_TOKENS에 있는 그 이름의 토큰인지 본다(옮기는 동안, 그리고 잠겼을 때 들어갈 길)
func adminTokenLoginOK(name, password string) bool {
	ok := false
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

// adminClient는 요청이 온 곳이다(로그인 제한을 세는 단위).
//   - 연결이 사설 · 로컬 주소에서 왔을 때만(앞단 프록시를 거쳤을 때만) X-Forwarded-For를 본다. 밖에서 바로 온 연결의 헤더는 믿지 않는다
//   - 헤더에서는 오른쪽부터 보아 사설 주소(안쪽 프록시)가 아닌 첫 주소를 쓴다. 왼쪽 값들은 보내는 쪽이 지어낼 수 있다
//   - 주소 모양이 아닌 값은 버린다
//
// 프록시 구성에 따라 이 값이 정확하지 않을 수 있다. 그래서 맞히기를 실제로 막는 것은 이름마다의 상한이고, 이 값은 남이 운영자를 잠그기 어렵게 하는 데 쓴다
func adminClient(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	remote := net.ParseIP(host)
	inner := func(ip net.IP) bool { return ip.IsPrivate() || ip.IsLoopback() || ip.IsLinkLocalUnicast() }
	if remote != nil && inner(remote) {
		parts := strings.Split(r.Header.Get("X-Forwarded-For"), ",")
		for i := len(parts) - 1; i >= 0; i-- {
			if ip := net.ParseIP(strings.TrimSpace(parts[i])); ip != nil && !inner(ip) {
				return ip.String()
			}
		}
	}
	if remote != nil {
		return remote.String()
	}
	return "unknown"
}

// 실패 표의 열쇠: 이름 하나(이름 상한)와 접속한 곳+이름(그곳만 잠금). 이름에는 줄바꿈이 없어 둘이 겹치지 않는다
func adminFailKeys(client, name string) (byName, byClient string) {
	return "n\n" + name, "c\n" + client + "\n" + name
}

// adminLoginAllowed는 지금 이곳에서 이 이름으로 비밀번호를 시도해도 되는지 본다(해시를 계산하기 전에 부른다)
func adminLoginAllowed(client, name string, now time.Time) bool {
	adminLogin.Lock()
	defer adminLogin.Unlock()
	count := func(key string) int {
		f := adminLogin.fails[key]
		if f.n > 0 && now.Sub(f.first) >= adminFailWindow {
			delete(adminLogin.fails, key)
			return 0
		}
		return f.n
	}
	byName, byClient := adminFailKeys(client, name)
	if count(byClient) >= adminFailLimit || count(byName) >= adminNameFailLimit {
		return false
	}
	if now.Sub(adminLogin.minute) >= time.Minute {
		adminLogin.minute, adminLogin.inMinute = now, 0
	}
	if adminLogin.inMinute >= adminHashesPerMin {
		return false
	}
	adminLogin.inMinute++
	return true
}

func adminLoginFailed(client, name string, now time.Time) {
	adminLogin.Lock()
	defer adminLogin.Unlock()
	// 아무 이름·주소나 넣어 표를 키우지 못하게 한다(표가 크면 기한이 지난 것부터 비운다)
	if len(adminLogin.fails) > adminFailTableLimit {
		for k, f := range adminLogin.fails {
			if now.Sub(f.first) >= adminFailWindow {
				delete(adminLogin.fails, k)
			}
		}
		if len(adminLogin.fails) > adminFailTableLimit {
			adminLogin.fails = map[string]adminFails{}
		}
	}
	byName, byClient := adminFailKeys(client, name)
	for _, key := range []string{byName, byClient} {
		f := adminLogin.fails[key]
		if f.n == 0 {
			f.first = now
		}
		f.n++
		adminLogin.fails[key] = f
	}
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
	client := adminClient(r)
	// 토큰은 제한을 받지 않는다(잠겼을 때 들어갈 길). 그 밖에는 제한을 먼저 보고 해시를 계산한다
	if !adminTokenLoginOK(name, in.Password) {
		if !adminLoginAllowed(client, name, now) {
			log.Printf("admin login: who=%q ok=false (limited)", name)
			return adminLoginBusy
		}
		if !adminPasswordOK(name, in.Password) {
			adminLoginFailed(client, name, now)
			log.Printf("admin login: who=%q ok=false", name)
			return adminBadLogin
		}
	}
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return err
	}
	session := hex.EncodeToString(raw)
	adminLogin.Lock()
	// 맞게 들어온 곳의 실패 수만 지운다(이름 상한은 그대로: 남이 맞히는 중일 수 있다)
	_, byClient := adminFailKeys(client, name)
	delete(adminLogin.fails, byClient)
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
