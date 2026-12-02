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

func resetAdminLogin() {
	adminLogin.Lock()
	adminLogin.sessions = map[[32]byte]adminSession{}
	adminLogin.fails = map[string]adminFails{}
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

func itoa(n int) string { b, _ := json.Marshal(n); return string(b) }

// 운영자 로그인: 이름과 비밀번호 → 세션. 세션으로 운영 경로에 들어가고, 나가면 못 들어간다
func TestAdminLogin(t *testing.T) {
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	t.Setenv("ADMIN_USERS", "beomsu:"+adminHash(t, "correct horse", adminMinIters)+", weak:"+adminHash(t, "pw", 1000)+",broken:pbkdf2.x.y.z")
	t.Setenv("ADMIN_TOKENS", "jeonghwan:token-j")
	t.Setenv("ADMIN_TOKEN", "")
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
		"token under wrong name": {"beomsu", "token-j"},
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
	// 옮기는 동안: 전에 쓰던 토큰이 그 이름의 비밀번호다
	if code, s := login("jeonghwan", "token-j"); code != 200 {
		t.Fatalf("token as password %d", code)
	} else if name, _ := who(s); name != "jeonghwan" {
		t.Fatalf("token login is %q", name)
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

// 비밀번호 맞히기 막기: 5번 틀리면 맞는 비밀번호도 15분 동안 받지 않는다. 다른 이름은 영향이 없다
func TestAdminLoginLimit(t *testing.T) {
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	t.Setenv("ADMIN_USERS", "beomsu:"+adminHash(t, "correct horse", adminMinIters)+",other:"+adminHash(t, "pw2", adminMinIters))
	t.Setenv("ADMIN_TOKENS", "")
	h := New(nil).Handler()
	login := func(name, password string) int {
		var buf bytes.Buffer
		_ = json.NewEncoder(&buf).Encode(map[string]string{"name": name, "password": password})
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("POST", "/admin/login", &buf))
		return w.Code
	}
	for i := 0; i < adminFailLimit; i++ {
		if code := login("beomsu", "guess"); code != 401 {
			t.Fatalf("try %d: %d", i, code)
		}
	}
	if code := login("beomsu", "correct horse"); code != 429 {
		t.Fatalf("locked name answered %d", code)
	}
	if code := login("other", "pw2"); code != 200 {
		t.Fatalf("other name %d", code)
	}
	// 15분이 지나면 풀린다
	adminLogin.Lock()
	f := adminLogin.fails["beomsu"]
	f.first = time.Now().Add(-adminFailWindow - time.Second)
	adminLogin.fails["beomsu"] = f
	adminLogin.Unlock()
	if code := login("beomsu", "correct horse"); code != 200 {
		t.Fatalf("after window %d", code)
	}
	// 서버 전체: 1분에 정해진 횟수까지만
	resetAdminLogin()
	for i := 0; i < adminLoginsPerMin; i++ {
		login("n"+itoa(i), "x")
	}
	if code := login("beomsu", "correct horse"); code != 429 {
		t.Fatalf("global limit answered %d", code)
	}
}

// 운영자 설정이 없으면 로그인 경로도 없다
func TestAdminLoginOff(t *testing.T) {
	resetAdminLogin()
	t.Setenv("ADMIN_USERS", "")
	t.Setenv("ADMIN_TOKENS", "")
	w := httptest.NewRecorder()
	New(nil).Handler().ServeHTTP(w, httptest.NewRequest("POST", "/admin/login", bytes.NewBufferString(`{"name":"a","password":"b"}`)))
	if w.Code != 404 {
		t.Fatalf("off %d", w.Code)
	}
}
