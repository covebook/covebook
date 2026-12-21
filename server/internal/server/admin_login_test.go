package server

import (
	"bytes"
	"crypto/pbkdf2"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http/httptest"
	"testing"
	"time"
)

func init() { adminDummyIters = 1000 } // 시험이 실제 시간(1분 창)을 넘기지 않게

func resetAdminLogin() {
	adminLogin.Lock()
	adminLogin.sessions = map[[32]byte]adminSession{}
	adminLogin.fails = map[string]adminFails{}
	adminLogin.oauth = map[string]adminOAuth{}
	adminLogin.pending = map[string]adminPending{}
	adminLogin.minute, adminLogin.inMinute = time.Time{}, 0
	adminLogin.Unlock()
}

func adminHash(t *testing.T, password string, iters int) string {
	t.Helper()
	salt := []byte("0123456789abcdef")
	key, err := pbkdf2.Key(sha256.New, password, salt, iters, 32)
	if err != nil {
		t.Fatal(err)
	}
	return "pbkdf2." + itoa(iters) + "." + hex.EncodeToString(salt) + "." + hex.EncodeToString(key)
}

// adminTestSession은 시험에서 쓸 운영자 세션을 바로 만든다(로그인 화면을 거치지 않는다). resetAdminLogin을 부르면 사라진다
func adminTestSession(t *testing.T, name string) string {
	t.Helper()
	session, err := adminNewSession(name, 0, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	return session
}

func itoa(n int) string { b, _ := json.Marshal(n); return string(b) }

// 운영자 로그인: 이름과 비밀번호 → 세션. 세션으로 운영 경로에 들어가고, 나가면 못 들어간다
func TestAdminLogin(t *testing.T) {
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	t.Setenv("ADMIN_USERS", "beomsu:"+adminHash(t, "correct horse", adminMinIters)+", weak:"+adminHash(t, "pw", 1000)+",broken:pbkdf2.x.y.z")
	t.Setenv("ADMIN_TOKENS", "jeonghwan:token-j,beomsu:token-b") // 남아 있어도 읽지 않는다
	t.Setenv("ADMIN_TOKEN", "token-x")
	h := New(nil).Handler()
	post := func(path, session string, body any) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest("POST", path, &buf)
		if session != "" {
			req.Header.Set("X-Admin-Session", session)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	login := func(name, password string) (int, string) {
		code, out := post("/admin/login", "", map[string]string{"name": name, "password": password})
		s, _ := out["session"].(string)
		return code, s
	}
	who := func(session string) (string, bool) {
		req := httptest.NewRequest("GET", "/admin/overview", nil)
		req.Header.Set("X-Admin-Session", session)
		return adminWho(req)
	}
	for name, c := range map[string][2]string{
		"wrong password": {"beomsu", "nope"}, "unknown name": {"nobody", "correct horse"}, "empty": {"beomsu", ""},
		"other's password": {"jeonghwan", "correct horse"}, "weak iterations refused": {"weak", "pw"}, "broken spec": {"broken", "x"},
		"old token as password": {"jeonghwan", "token-j"}, "old token of a real name": {"beomsu", "token-b"}, "old single token": {"admin", "token-x"},
	} {
		if code, s := login(c[0], c[1]); code != 401 || s != "" {
			t.Fatalf("%s: %d %q", name, code, s)
		}
	}
	resetAdminLogin()
	code, session := login("beomsu", "correct horse")
	if code != 200 || len(session) != 64 {
		t.Fatalf("login %d %q", code, session)
	}
	if name, ok := who(session); !ok || name != "beomsu" {
		t.Fatalf("session is %q %v", name, ok)
	}
	if _, ok := who("not-a-session"); ok {
		t.Fatal("made-up session accepted")
	}
	// 나가면 그 세션은 끝난다
	if code, _ := post("/admin/logout", session, nil); code != 200 {
		t.Fatalf("logout %d", code)
	}
	if _, ok := who(session); ok {
		t.Fatal("session alive after logout")
	}
	// 기한이 지난 세션은 받지 않는다
	_, s2 := login("beomsu", "correct horse")
	adminLogin.Lock()
	for k, v := range adminLogin.sessions {
		v.exp = time.Now().Add(-time.Second)
		adminLogin.sessions[k] = v
	}
	adminLogin.Unlock()
	if _, ok := who(s2); ok {
		t.Fatal("expired session accepted")
	}
}

// 비밀번호 맞히기 막기. 남이 일부러 틀려서 운영자를 잠그지 못하게 접속한 곳마다 따로 센다
func TestAdminLoginLimit(t *testing.T) {
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	t.Setenv("ADMIN_USERS", "beomsu:"+adminHash(t, "correct horse", adminMinIters)+",other:"+adminHash(t, "pw2", adminMinIters))
	h := New(nil).Handler()
	login := func(from, name, password string) int {
		var buf bytes.Buffer
		_ = json.NewEncoder(&buf).Encode(map[string]string{"name": name, "password": password})
		req := httptest.NewRequest("POST", "/admin/login", &buf)
		// 앞의 값은 보내는 쪽이 지어낼 수 있다. 앞단이 붙인 마지막 값을 본다
		req.Header.Set("X-Forwarded-For", "9.9.9.9, "+from+", 10.0.0.3")
		req.RemoteAddr = "10.0.0.9:4000" // 앞단 프록시(사설 주소)를 거쳐 왔다
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		return w.Code
	}
	const attacker, office = "203.0.113.7", "198.51.100.2"
	for i := 0; i < adminFailLimit; i++ {
		if code := login(attacker, "beomsu", "guess"); code != 401 {
			t.Fatalf("try %d: %d", i, code)
		}
	}
	// 틀린 곳은 맞는 비밀번호도 받지 않는다
	if code := login(attacker, "beomsu", "correct horse"); code != 429 {
		t.Fatalf("locked client answered %d", code)
	}
	// 운영자는 다른 곳에서 그대로 들어간다(남이 틀려도 잠기지 않는다). 다른 이름도 영향이 없다
	if code := login(office, "beomsu", "correct horse"); code != 200 {
		t.Fatalf("owner from elsewhere %d", code)
	}
	if code := login(attacker, "other", "pw2"); code != 200 {
		t.Fatalf("other name %d", code)
	}
	// 15분이 지나면 풀린다
	adminLogin.Lock()
	for k, f := range adminLogin.fails {
		f.first = time.Now().Add(-adminFailWindow - time.Second)
		adminLogin.fails[k] = f
	}
	adminLogin.Unlock()
	if code := login(attacker, "beomsu", "correct horse"); code != 200 {
		t.Fatalf("after window %d", code)
	}

	// 주소를 바꿔 가며 맞히면 이름 상한에 닿는다: 그 이름의 비밀번호 로그인은 멈춘다(구글 · 카카오 로그인은 이 제한과 상관없다)
	resetAdminLogin()
	for i := 0; i < adminNameFailLimit; i++ {
		if code := login("203.0.114."+itoa(i), "beomsu", "guess"); code != 401 {
			t.Fatalf("spread try %d: %d", i, code)
		}
	}
	if code := login(office, "beomsu", "correct horse"); code != 429 {
		t.Fatalf("name cap answered %d", code)
	}
	if code := login(office, "other", "pw2"); code != 200 {
		t.Fatalf("other name while capped %d", code)
	}

	// 서버 전체: 해시 계산은 1분에 정해진 횟수까지만
	resetAdminLogin()
	for i := 0; i < adminHashesPerMin; i++ {
		login("203.0.115."+itoa(i), "n"+itoa(i), "x")
	}
	if code := login(office, "beomsu", "correct horse"); code != 429 {
		t.Fatalf("hash budget answered %d", code)
	}
}

// ADMIN_USERS가 없으면 이름 · 비밀번호 로그인은 없다. 전에 쓰던 토큰만 남아 있어도 마찬가지다
func TestAdminLoginOff(t *testing.T) {
	resetAdminLogin()
	t.Setenv("ADMIN_USERS", "")
	t.Setenv("ADMIN_TOKENS", "a:b")
	h := New(nil).Handler()
	w := httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("POST", "/admin/login", bytes.NewBufferString(`{"name":"a","password":"b"}`)))
	if w.Code != 404 {
		t.Fatalf("off %d", w.Code)
	}
	// 로그인 화면은 되는 로그인만 보이려고 먼저 묻는다
	password := func() any {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", "/admin/login/methods", nil))
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		if w.Code != 200 || len(out) != 4 || out["dev"] != false {
			t.Fatalf("methods %d %v", w.Code, out)
		}
		return out["password"]
	}
	if password() != false {
		t.Fatal("password login offered without ADMIN_USERS")
	}
	t.Setenv("ADMIN_USERS", "a:"+adminHash(t, "pw", adminMinIters))
	if password() != true {
		t.Fatal("password login hidden with ADMIN_USERS")
	}
}

// 접속한 곳: 프록시를 거친 연결만 헤더를 보고, 오른쪽부터 안쪽 프록시가 아닌 첫 주소를 쓴다. 밖에서 바로 온 연결의 헤더는 믿지 않는다
func TestAdminClient(t *testing.T) {
	for name, c := range map[string][3]string{
		"through proxy":           {"10.0.0.9:1", "1.1.1.1, 203.0.113.7, 10.0.0.3", "203.0.113.7"},
		"direct, header ignored":  {"198.51.100.2:1", "203.0.113.7", "198.51.100.2"},
		"proxy, no header":        {"10.0.0.9:1", "", "10.0.0.9"},
		"proxy, junk header":      {"127.0.0.1:1", "not-an-ip, <script>", "127.0.0.1"},
		"proxy, only inner hops":  {"10.0.0.9:1", "192.168.0.4, 10.0.0.3", "10.0.0.9"},
		"unparseable remote addr": {"", "203.0.113.7", "unknown"},
	} {
		r := httptest.NewRequest("POST", "/admin/login", nil)
		r.RemoteAddr = c[0]
		if c[1] != "" {
			r.Header.Set("X-Forwarded-For", c[1])
		}
		if got := adminClient(r); got != c[2] {
			t.Fatalf("%s: %q, want %q", name, got, c[2])
		}
	}
}
