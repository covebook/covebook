package server

import (
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
)

// 운영자 로그인: 앱에서 쓰는 구글 · 카카오 계정과 인증 앱 코드로 들어가고(아래 adminOAuthFinish), 서버가 준 세션 값으로 요청한다.
// 이름과 비밀번호는 ADMIN_USERS를 넣어 둔 서버에서만 되는 비상용이다. 토큰 로그인은 없다(2026-12-16에 없앰).
//   - ADMIN_USERS: "이름:pbkdf2.반복수.소금(hex).해시(hex),이름:..." 비밀번호는 저장하지 않고 PBKDF2-HMAC-SHA256 해시만 둔다
//     만드는 법은 server/README.md. 값에 쉼표 · 콜론 · 달러 기호가 없어 환경 변수에 그대로 넣을 수 있다
//   - 세션은 서버 메모리에만 둔다(12시간). 서버가 다시 뜨면 다시 로그인한다. 쿠키를 쓰지 않고 헤더(X-Admin-Session)로 보내
//     다른 사이트가 운영자 브라우저로 요청을 보내게 하는 공격(CSRF)이 닿지 않는다
//   - 비밀번호 맞히기를 막는다. 남이 일부러 틀려서 운영자를 잠그지 못하게 접속한 곳마다 따로 센다:
//     같은 곳에서 같은 이름으로 15분 안에 5번 틀리면 그곳만 15분 동안 받지 않는다.
//     접속 주소를 속여 가며 맞히는 것은 이름마다의 상한(15분에 20번)이 막는다. 이때 그 이름의 비밀번호 로그인은 잠시 멈춘다
//   - 해시 계산이 무거워 서버 전체로 1분에 60번까지만 계산한다(요청 폭주 방지)
//   - 이 제한은 이름 · 비밀번호에만 걸린다. 잠겨도 구글 · 카카오 로그인으로 들어갈 수 있다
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
	// 등급으로 들어온 세션의 사용자 번호(비밀번호로 들어온 세션은 0)와 등급을 마지막으로 확인한 때
	user    int64
	checked time.Time
}

// 등급으로 들어온 세션은 1분마다 등급을 다시 본다: 등급을 빼거나 계정을 지우면 세션도 끝난다
const adminRoleRecheck = time.Minute

// adminRoleOK는 그 사용자가 지금도 운영자 등급인지 본다(New가 DB와 이어 준다. DB가 없으면 다시 보지 않는다)
var adminRoleOK func(user int64) (admin bool, err error)

// 구글·카카오 로그인을 시작해 돌아오기를 기다리는 요청(10분). provider는 어느 로그인으로 시작했는지다(다른 쪽 콜백에서는 못 쓴다)
type adminOAuth struct {
	provider            string
	verifier, nonceHash string
	client              string
	exp                 time.Time
}

type adminFails struct {
	n     int
	first time.Time
}

var adminLogin = struct {
	sync.Mutex
	sessions map[[32]byte]adminSession
	fails    map[string]adminFails
	oauth    map[string]adminOAuth
	pending  map[string]adminPending
	minute   time.Time
	inMinute int
}{sessions: map[[32]byte]adminSession{}, fails: map[string]adminFails{}, oauth: map[string]adminOAuth{}, pending: map[string]adminPending{}}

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
	now := time.Now()
	if now.After(s.exp) {
		delete(adminLogin.sessions, key)
		return "", false
	}
	if s.user > 0 && adminRoleOK != nil && now.Sub(s.checked) >= adminRoleRecheck {
		// DB를 보는 동안 잠금을 쥐지 않는다
		adminLogin.Unlock()
		admin, err := adminRoleOK(s.user)
		adminLogin.Lock()
		if err != nil {
			return "", false // 확인하지 못하면 이번 요청은 받지 않는다(세션은 둔다)
		}
		if !admin {
			delete(adminLogin.sessions, key)
			return "", false
		}
		if cur, still := adminLogin.sessions[key]; still {
			cur.checked = now
			adminLogin.sessions[key] = cur
		} else {
			return "", false // 그사이 지워졌다(등급을 뺐거나 나갔다)
		}
	}
	return s.name, true
}

// adminDropUserSessions는 그 사용자의 등급 세션을 모두 끝낸다(등급을 뺐을 때 바로)
func adminDropUserSessions(user int64) {
	adminLogin.Lock()
	defer adminLogin.Unlock()
	for k, v := range adminLogin.sessions {
		if v.user == user {
			delete(adminLogin.sessions, k)
		}
	}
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

// adminAuditName은 로그인에 실패한 이름을 조작 기록에 적어도 되는지 가른다. 설정에 있는 운영자 이름만 적는다
// (이름 칸에 비밀번호를 잘못 넣은 경우나 아무 글을 넣은 요청이 기록에 남지 않게)
func adminAuditName(name string) string {
	for _, pair := range strings.Split(os.Getenv("ADMIN_USERS"), ",") {
		if who, _, found := strings.Cut(strings.TrimSpace(pair), ":"); found && name != "" && strings.TrimSpace(who) == name {
			return name
		}
	}
	return "(unknown)"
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
				// Cloudflare가 대신 온 것이면 그 뒤의 사람을 센다. 안 그러면 같은 길목으로 온 사람들이 모두 한 사람으로 세어진다.
				// CF-Connecting-IP는 Cloudflare가 덮어쓰는 값이라 그 주소에서 온 요청일 때만 믿는다
				if real := net.ParseIP(strings.TrimSpace(r.Header.Get("CF-Connecting-IP"))); real != nil && !inner(real) && fromCloudflare(ip) {
					return real.String()
				}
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

// adminPasswordEnabled는 이름 · 비밀번호 로그인을 켠 서버인지 본다
func adminPasswordEnabled() bool { return strings.TrimSpace(os.Getenv("ADMIN_USERS")) != "" }

// adminLoginMethods는 이 서버에서 되는 로그인이 무엇인지 준다. GET /admin/login/methods
// 로그인 화면이 안 되는 로그인 칸을 보이지 않으려고 묻는다(로그인 전이라 누구나 볼 수 있다. 이름이나 개수는 주지 않는다)
func (s *Server) adminLoginMethods(w http.ResponseWriter, r *http.Request) error {
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, 200, map[string]any{"google": googleEnabled(), "kakao": kakaoEnabled(), "password": adminPasswordEnabled(), "dev": devServer()})
	return nil
}

// adminLoginHandler는 이름과 비밀번호를 받아 세션 값을 준다. POST /admin/login {"name":"...","password":"..."}
// ADMIN_USERS가 비어 있으면 없는 경로다(404)
func (s *Server) adminLoginHandler(w http.ResponseWriter, r *http.Request) error {
	if !adminPasswordEnabled() {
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
	// 제한을 먼저 보고 해시를 계산한다
	if !adminLoginAllowed(client, name, now) {
		log.Printf("admin login: who=%q ok=false (limited)", name)
		// 막힌 요청은 DB에 적지 않는다(남이 일부러 많이 보내 기록 표를 키우지 못하게). 로그에만 남는다
		return adminLoginBusy
	}
	if !adminPasswordOK(name, in.Password) {
		adminLoginFailed(client, name, now)
		log.Printf("admin login: who=%q ok=false", name)
		s.auditLogin(adminAuditName(name), 0, "/admin/login", adminBadLogin.status, "password")
		return adminBadLogin
	}
	session, err := adminNewSession(name, 0, now)
	if err != nil {
		return err
	}
	adminLogin.Lock()
	// 맞게 들어온 곳의 실패 수만 지운다(이름 상한은 그대로: 남이 맞히는 중일 수 있다)
	_, byClient := adminFailKeys(client, name)
	delete(adminLogin.fails, byClient)
	adminLogin.Unlock()
	log.Printf("admin login: who=%q ok=true", name)
	s.auditLogin(name, 0, "/admin/login", 200, "password")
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

// adminNewSession은 운영자 세션을 만든다(서버 메모리, 12시간)
func adminNewSession(name string, user int64, now time.Time) (string, error) {
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	session := hex.EncodeToString(raw)
	adminLogin.Lock()
	defer adminLogin.Unlock()
	for k, v := range adminLogin.sessions {
		if now.After(v.exp) {
			delete(adminLogin.sessions, k)
		}
	}
	if len(adminLogin.sessions) >= adminMaxSessions {
		adminLogin.sessions = map[[32]byte]adminSession{}
	}
	adminLogin.sessions[sha256.Sum256([]byte(session))] = adminSession{name: name, exp: now.Add(adminSessionTTL), user: user, checked: now}
	return session, nil
}

// 운영자 구글 로그인(사용자 등급 방식, V26): 앱에서 쓰는 구글 계정으로 들어오고, 그 계정의 등급(users.role)이 admin이어야 한다.
//   - 2단계 인증은 구글 계정의 것을 쓴다(운영자는 구글 계정에 2단계 인증을 켠다)
//   - 구글에 등록한 돌아올 주소는 앱 로그인과 같다(/auth/google/callback). 콜백이 state를 보고 운영자 로그인인지 가린다
//   - 앱 로그인 흐름(기기 계정 · 계정 연결)은 타지 않는다: 여기서는 계정을 만들거나 잇지 않고, 이미 있는 계정의 등급만 본다
//   - 결과는 /admin#session=... 으로 돌려준다. 주소의 # 뒤는 서버로 가지 않고, 페이지가 읽은 뒤 바로 지운다
const (
	adminOAuthTTL       = 10 * time.Minute
	adminOAuthMax       = 5000
	adminOAuthPerClient = 10
)

// adminGoogleStart는 구글 로그인 화면으로 보낸다. GET /admin/login/google
func (s *Server) adminGoogleStart(w http.ResponseWriter, r *http.Request) error {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	if !googleEnabled() {
		http.Redirect(w, r, "/admin#error=off", http.StatusFound)
		return nil
	}
	state, err := random(32)
	if err != nil {
		return err
	}
	nonce, err := random(32)
	if err != nil {
		return err
	}
	verifier, err := random(32)
	if err != nil {
		return err
	}
	adminOAuthPut(r, state, adminOAuth{provider: "google", verifier: verifier, nonceHash: hash(nonce)})
	sum := sha256.Sum256([]byte(verifier))
	values := url.Values{"response_type": {"code"}, "client_id": {os.Getenv("GOOGLE_CLIENT_ID")}, "redirect_uri": {googleCallbackURL()}, "scope": {"openid"}, "state": {state}, "nonce": {nonce},
		"code_challenge": {base64.RawURLEncoding.EncodeToString(sum[:])}, "code_challenge_method": {"S256"}, "prompt": {"select_account"}}
	http.Redirect(w, r, "https://accounts.google.com/o/oauth2/v2/auth?"+values.Encode(), http.StatusFound)
	return nil
}

// adminOAuthPut은 시작한 로그인을 표에 넣는다(돌아올 때 state로 찾는다)
func adminOAuthPut(r *http.Request, state string, o adminOAuth) {
	now := time.Now()
	adminLogin.Lock()
	defer adminLogin.Unlock()
	for k, v := range adminLogin.oauth {
		if now.After(v.exp) {
			delete(adminLogin.oauth, k)
		}
	}
	// 시작만 하고 돌아오지 않는 요청이 다른 사람의 로그인을 막지 못하게 한다: 꽉 차면 거절하지 않고 가장 오래된 것을 버린다.
	// 한곳에서 기다릴 수 있는 수도 따로 둔다(한곳이 표를 다 차지하지 못하게)
	client := adminClient(r)
	evict := func(match func(adminOAuth) bool) {
		oldest, found := "", false
		var at time.Time
		for k, v := range adminLogin.oauth {
			if match(v) && (!found || v.exp.Before(at)) {
				oldest, at, found = k, v.exp, true
			}
		}
		if found {
			delete(adminLogin.oauth, oldest)
		}
	}
	mine := 0
	for _, v := range adminLogin.oauth {
		if v.client == client {
			mine++
		}
	}
	if mine >= adminOAuthPerClient {
		evict(func(v adminOAuth) bool { return v.client == client })
	}
	if len(adminLogin.oauth) >= adminOAuthMax {
		evict(func(adminOAuth) bool { return true })
	}
	o.client, o.exp = client, now.Add(adminOAuthTTL)
	adminLogin.oauth[hash(state)] = o
}

// adminOAuthTake는 돌아온 state가 그 로그인(provider)으로 시작한 운영자 로그인이면 꺼내 준다. 한 번만 쓴다.
// 다른 로그인으로 시작한 state면 건드리지 않고 없다고 답한다(구글용 state를 카카오 콜백에 넣어도 통하지 않는다)
func adminOAuthTake(state, provider string) (adminOAuth, bool) {
	key := hash(state)
	adminLogin.Lock()
	defer adminLogin.Unlock()
	o, ok := adminLogin.oauth[key]
	if !ok || o.provider != provider {
		return adminOAuth{}, false
	}
	delete(adminLogin.oauth, key)
	return o, true
}

// adminGoogleCallback은 구글에서 돌아온 요청이 운영자 로그인이면 처리하고 true를 준다(googleCallback이 맨 먼저 부른다)
func (s *Server) adminGoogleCallback(w http.ResponseWriter, r *http.Request, state string) bool {
	o, ok := adminOAuthTake(state, "google")
	if !ok {
		return false
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	back := func(fragment string) bool {
		http.Redirect(w, r, "/admin#"+fragment, http.StatusFound)
		return true
	}
	code := r.URL.Query().Get("code")
	if time.Now().After(o.exp) || r.URL.Query().Get("error") != "" || code == "" || len(code) > 4096 {
		return back("error=denied")
	}
	identity, err := s.googleExchange(r.Context(), code, o.verifier, o.nonceHash)
	if err != nil {
		log.Printf("admin login: google exchange failed: %v", err)
		return back("error=failed")
	}
	return back(s.adminOAuthFinish(r, "google", identity.Subject))
}

// 운영자 카카오 로그인(2026-12-09): 구글과 같은 방식이다. 앱에서 쓰는 카카오 계정으로 들어오고 그 계정의 등급이 admin이어야 한다.
//   - 카카오에 등록한 돌아올 주소는 앱 로그인과 같다(/auth/kakao/callback). 콜백이 state를 보고 운영자 로그인인지 가린다
//   - 계정을 만들거나 잇지 않는다. 이미 있는 계정의 등급만 본다
//   - 인증 앱 코드(2단계)는 구글과 똑같이 거친다. 카카오 계정의 2단계 인증 여부는 서버가 알 수 없어 여기에 기대지 않는다
//   - 결과 주소에 via=kakao를 붙여 화면이 문구를 가린다

// adminKakaoStart는 카카오 로그인 화면으로 보낸다. GET /admin/login/kakao
func (s *Server) adminKakaoStart(w http.ResponseWriter, r *http.Request) error {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	if !kakaoEnabled() {
		http.Redirect(w, r, "/admin#error=off&via=kakao", http.StatusFound)
		return nil
	}
	state, err := random(32)
	if err != nil {
		return err
	}
	adminOAuthPut(r, state, adminOAuth{provider: "kakao"})
	// prompt=login: 브라우저에 남은 카카오 로그인을 그대로 쓰지 않고 다시 묻는다(공용 컴퓨터 대비)
	values := url.Values{"response_type": {"code"}, "client_id": {kakaoLoginKey()}, "redirect_uri": {callbackURL()}, "state": {state}, "prompt": {"login"}}
	http.Redirect(w, r, "https://kauth.kakao.com/oauth/authorize?"+values.Encode(), http.StatusFound)
	return nil
}

// adminKakaoCallback은 카카오에서 돌아온 요청이 운영자 로그인이면 처리하고 true를 준다(kakaoCallback이 맨 먼저 부른다)
func (s *Server) adminKakaoCallback(w http.ResponseWriter, r *http.Request, state string) bool {
	o, ok := adminOAuthTake(state, "kakao")
	if !ok {
		return false
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	back := func(fragment string) bool {
		http.Redirect(w, r, "/admin#"+fragment+"&via=kakao", http.StatusFound)
		return true
	}
	code := r.URL.Query().Get("code")
	if time.Now().After(o.exp) || r.URL.Query().Get("error") != "" || code == "" || len(code) > 4096 {
		return back("error=denied")
	}
	who, err := s.exchange(code)
	if err != nil || who.Subject == "" {
		log.Printf("admin login: kakao exchange failed: %v", err)
		return back("error=failed")
	}
	return back(s.adminOAuthFinish(r, "kakao", who.Subject))
}

// adminOAuthFinish는 구글·카카오가 확인해 준 계정으로 운영자 로그인의 나머지를 한다: 앱 계정 찾기, 등급 확인, 인증 앱 코드 단계 열기.
// 돌려주는 값은 /admin# 뒤에 붙일 결과다. 세션은 여기서 주지 않는다(인증 앱 코드를 받은 뒤 admin_totp.go가 준다)
func (s *Server) adminOAuthFinish(r *http.Request, provider, subject string) string {
	path := "/admin/login/" + provider
	var user int64
	var role string
	err := s.DB.QueryRow(r.Context(), "SELECT u.id, u.role FROM auth_identities a JOIN users u ON u.id=a.user_id WHERE a.provider=$1 AND a.subject=$2", provider, subject).Scan(&user, &role)
	if errors.Is(err, pgx.ErrNoRows) {
		// 앱에서 이 계정으로 로그인한 적이 없다
		log.Printf("admin login: %s account without app account ok=false", provider)
		s.auditLogin("(unknown)", 0, path, http.StatusNotFound, provider+": no app account")
		return "error=unknown"
	}
	if err != nil {
		log.Printf("admin login: lookup failed: %v", err)
		return "error=failed"
	}
	name := "user:" + strconv.FormatInt(user, 10)
	if role != "admin" {
		log.Printf("admin login: who=%q ok=false (not admin)", name)
		s.auditLogin(name, user, path, http.StatusForbidden, provider+": not admin")
		// 사용자 번호를 알려 준다: 운영자에게 등급을 달라고 할 때 필요하다
		return "error=forbidden&user=" + strconv.FormatInt(user, 10)
	}
	// 등급까지 맞다. 세션은 인증 앱 코드를 받은 뒤에 준다(admin_totp.go)
	var enrolled bool
	if err = s.DB.QueryRow(r.Context(), "SELECT EXISTS(SELECT 1 FROM admin_totp WHERE user_id=$1 AND confirmed_at IS NOT NULL)", user).Scan(&enrolled); err != nil {
		return "error=failed"
	}
	ticket, err := adminNewPending(user, time.Now())
	if err != nil {
		return "error=failed"
	}
	log.Printf("admin login: who=%q %s ok, waiting for code", name, provider)
	s.auditLogin(name, user, path, 200, provider+" ok, waiting for code")
	if enrolled {
		return "step=" + ticket
	}
	return "step=" + ticket + "&enroll=1"
}

// adminRoles는 운영자 등급인 계정을 준다. GET /admin/roles
func (s *Server) adminRoles(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	rows, err := s.DB.Query(r.Context(), `SELECT u.id, COALESCE(u.nickname,''), u.created_at,
			COALESCE((SELECT string_agg(DISTINCT a.provider, ',') FROM auth_identities a WHERE a.user_id=u.id), ''),
			EXISTS(SELECT 1 FROM admin_totp t WHERE t.user_id=u.id AND t.confirmed_at IS NOT NULL)
		FROM users u WHERE u.role='admin' ORDER BY u.id LIMIT 200`)
	if err != nil {
		return err
	}
	type item struct {
		ID        int64     `json:"userId"`
		Nickname  string    `json:"nickname"`
		CreatedAt time.Time `json:"createdAt"`
		Logins    string    `json:"logins"`
		TOTP      bool      `json:"totp"`
	}
	items, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (item, error) {
		var o item
		err := row.Scan(&o.ID, &o.Nickname, &o.CreatedAt, &o.Logins, &o.TOTP)
		return o, err
	})
	if err != nil {
		return err
	}
	if items == nil {
		items = []item{}
	}
	writeJSON(w, 200, map[string]any{"items": items})
	return nil
}

// adminSetRole은 한 계정의 등급을 바꾼다. POST /admin/users/{id}/role {"role":"admin"|"user"}
// 등급을 바꾸는 길은 여기 하나다(운영자만, 조작 기록에 남는다). 구글이나 카카오 로그인이 연결되지 않은 계정은 운영자로 올리지 않는다(들어올 길이 없다)
func (s *Server) adminSetRole(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		return bad
	}
	var in struct {
		Role string `json:"role"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&in); err != nil || (in.Role != "admin" && in.Role != "user") {
		return bad
	}
	if in.Role == "admin" {
		var linked bool
		if err := s.DB.QueryRow(r.Context(), "SELECT EXISTS(SELECT 1 FROM auth_identities WHERE user_id=$1 AND provider IN ('google','kakao'))", id).Scan(&linked); err != nil {
			return err
		}
		if !linked {
			return apiError{409, "admin_needs_google", "구글이나 카카오 로그인이 연결된 계정만 운영자로 올릴 수 있어요."}
		}
	}
	// 정지된 계정은 운영자로 올리지 않는다(정지를 먼저 푼다)
	tag, err := s.DB.Exec(r.Context(), "UPDATE users SET role=$2 WHERE id=$1 AND (suspended_at IS NULL OR $2='user')", id, in.Role)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		var found bool
		if err := s.DB.QueryRow(r.Context(), "SELECT EXISTS(SELECT 1 FROM users WHERE id=$1)", id).Scan(&found); err != nil {
			return err
		}
		if found {
			return apiError{409, "admin_suspended", "정지된 계정이에요. 정지를 풀고 나서 올려 주세요."}
		}
		return notFound
	}
	if in.Role != "admin" {
		adminDropUserSessions(id) // 등급을 뺀 계정의 세션은 바로 끝낸다
		if _, err := s.DB.Exec(r.Context(), "DELETE FROM admin_totp WHERE user_id=$1", id); err != nil {
			return err
		}
	}
	auditDetail(r, "role="+in.Role)
	writeJSON(w, 200, map[string]any{"userId": id, "role": in.Role})
	return nil
}
