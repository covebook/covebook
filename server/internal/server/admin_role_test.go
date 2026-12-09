package server

import (
	"bytes"
	"context"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 사용자 등급: 운영자만 바꾸고, 구글 로그인이 연결된 계정만 운영자로 올린다
func TestAdminRoles(t *testing.T) {
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set TEST_DATABASE_URL to a disposable PostgreSQL database")
	}
	ctx := context.Background()
	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = Migrate(ctx, db); err != nil {
		t.Fatal(err)
	}
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	t.Setenv("ADMIN_TOKEN", "admin-secret")
	h := New(db).Handler()
	call := func(method, path string, admin bool, body any) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, path, &buf)
		if admin {
			req.Header.Set("X-Admin-Token", "admin-secret")
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	var plain, linked int64
	if err = db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&plain); err != nil {
		t.Fatal(err)
	}
	if err = db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&linked); err != nil {
		t.Fatal(err)
	}
	subject := "g-" + strconv.FormatInt(time.Now().UnixNano(), 10)
	if _, err = db.Exec(ctx, "INSERT INTO auth_identities(provider,subject,user_id) VALUES('google',$1,$2)", subject, linked); err != nil {
		t.Fatal(err)
	}
	role := func(id int64) string {
		var r string
		if err := db.QueryRow(ctx, "SELECT role FROM users WHERE id=$1", id).Scan(&r); err != nil {
			t.Fatal(err)
		}
		return r
	}
	path := func(id int64) string { return "/admin/users/" + strconv.FormatInt(id, 10) + "/role" }
	if role(plain) != "user" {
		t.Fatalf("new account is %q", role(plain))
	}
	// 운영자가 아니면 없는 경로다. 등급은 그대로다
	if code, _ := call("POST", path(linked), false, map[string]string{"role": "admin"}); code != 404 || role(linked) != "user" {
		t.Fatalf("without admin %d %s", code, role(linked))
	}
	if code, _ := call("GET", "/admin/roles", false, nil); code != 404 {
		t.Fatalf("roles without admin %d", code)
	}
	for name, c := range map[string]struct {
		path string
		body any
		code int
	}{
		"unknown role":    {path(linked), map[string]string{"role": "owner"}, 400},
		"no body":         {path(linked), nil, 400},
		"bad id":          {"/admin/users/x/role", map[string]string{"role": "admin"}, 400},
		"missing user":    {"/admin/users/999999999/role", map[string]string{"role": "user"}, 404},
		"no google login": {path(plain), map[string]string{"role": "admin"}, 409},
	} {
		if code, out := call("POST", c.path, true, c.body); code != c.code {
			t.Fatalf("%s: %d %v", name, code, out)
		}
	}
	if role(plain) != "user" || role(linked) != "user" {
		t.Fatal("role changed by a refused request")
	}
	if code, _ := call("POST", path(linked), true, map[string]string{"role": "admin"}); code != 200 || role(linked) != "admin" {
		t.Fatalf("grant %d %s", code, role(linked))
	}
	code, out := call("GET", "/admin/roles", true, nil)
	found := false
	for _, it := range out["items"].([]any) {
		m := it.(map[string]any)
		if int64(m["userId"].(float64)) == linked {
			found = m["logins"] == "google"
		}
		if int64(m["userId"].(float64)) == plain {
			t.Fatal("plain user listed as admin")
		}
	}
	if code != 200 || !found {
		t.Fatalf("roles %d %v", code, out)
	}
	if code, _ := call("POST", path(linked), true, map[string]string{"role": "user"}); code != 200 || role(linked) != "user" {
		t.Fatalf("revoke %d %s", code, role(linked))
	}

	// 사용자가 보내는 요청으로는 등급이 바뀌지 않는다(동기화에 role을 실어 보내도)
	codeDev, dev := call("POST", "/auth/device", false, nil)
	if codeDev != 201 {
		t.Fatalf("device %d", codeDev)
	}
	me := int64(dev["userId"].(float64))
	var buf bytes.Buffer
	_ = json.NewEncoder(&buf).Encode(map[string]any{"role": "admin", "user": map[string]any{"role": "admin"}, "changes": []any{}})
	req := httptest.NewRequest("POST", "/sync", &buf)
	req.Header.Set("Authorization", "Bearer "+dev["token"].(string))
	h.ServeHTTP(httptest.NewRecorder(), req)
	if role(me) != "user" {
		t.Fatalf("user request changed role to %q", role(me))
	}
}

// 운영자 구글 로그인: 등급이 admin인 계정만 세션을 받는다. 앱 계정을 만들거나 잇지 않는다
func TestAdminGoogleLogin(t *testing.T) {
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set TEST_DATABASE_URL to a disposable PostgreSQL database")
	}
	ctx := context.Background()
	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = Migrate(ctx, db); err != nil {
		t.Fatal(err)
	}
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	t.Setenv("GOOGLE_CLIENT_ID", "client-test")
	t.Setenv("GOOGLE_CLIENT_SECRET", "secret-test")
	t.Setenv("PUBLIC_BASE_URL", "https://api.example.test")
	subject := "admin-g-" + strconv.FormatInt(time.Now().UnixNano(), 10)
	s := New(db)
	nonce, wrongNonce := "", false
	s.HTTP = fakeGoogle(t, func() (string, string) {
		if wrongNonce {
			return subject, "someone-elses-nonce"
		}
		return subject, nonce
	})
	h := s.Handler()
	var users int
	count := func() int {
		if err := db.QueryRow(ctx, "SELECT count(*) FROM users").Scan(&users); err != nil {
			t.Fatal(err)
		}
		return users
	}
	// 구글로 보내고, 돌아와서 /admin#... 의 # 뒤를 준다
	login := func(query string) url.Values {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", "/admin/login/google", nil))
		if w.Code != 302 {
			t.Fatalf("start %d %s", w.Code, w.Body)
		}
		auth, _ := url.Parse(w.Header().Get("Location"))
		q := auth.Query()
		if auth.Host != "accounts.google.com" || q.Get("code_challenge_method") != "S256" || q.Get("redirect_uri") != "https://api.example.test/auth/google/callback" || q.Get("scope") != "openid" {
			t.Fatalf("auth url %s", auth)
		}
		nonce = q.Get("nonce")
		w = httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", "/auth/google/callback?state="+url.QueryEscape(q.Get("state"))+query, nil))
		loc := w.Header().Get("Location")
		if w.Code != 302 || !strings.HasPrefix(loc, "/admin#") {
			t.Fatalf("callback %d %q", w.Code, loc)
		}
		// 같은 state는 한 번만 쓴다
		w2 := httptest.NewRecorder()
		h.ServeHTTP(w2, httptest.NewRequest("GET", "/auth/google/callback?state="+url.QueryEscape(q.Get("state"))+query, nil))
		if strings.HasPrefix(w2.Header().Get("Location"), "/admin#") {
			t.Fatal("state reused")
		}
		f, _ := url.ParseQuery(strings.TrimPrefix(loc, "/admin#"))
		return f
	}
	post := func(path string, body any) (int, map[string]any) {
		b, _ := json.Marshal(body)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("POST", path, bytes.NewReader(b)))
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	var secret []byte
	// 같은 30초 구간의 코드는 한 번만 통한다. 시험은 여러 번 들어가야 하므로 새 코드를 낼 때마다 "쓴 구간" 기록을 지운다
	code := func() string {
		if _, err := db.Exec(ctx, "UPDATE admin_totp SET last_step=0"); err != nil {
			t.Fatal(err)
		}
		return totpAt(secret, time.Now().Unix()/totpPeriod)
	}
	// 구글 로그인 뒤 코드까지 넣어 세션을 받는다
	enter := func() string {
		f := login("&code=ok")
		if len(f.Get("step")) != 64 || f.Get("session") != "" {
			t.Fatalf("no code step: %v", f)
		}
		if c, out := post("/admin/login/totp", map[string]string{"pending": f.Get("step"), "code": code()}); c != 200 {
			t.Fatalf("code refused %d %v", c, out)
		} else {
			return out["session"].(string)
		}
		return ""
	}
	before := count()
	// 앱에서 이 구글 계정으로 로그인한 적이 없다: 계정을 만들지 않고 돌려보낸다
	if f := login("&code=ok"); f.Get("error") != "unknown" || f.Get("session") != "" {
		t.Fatalf("unknown account: %v", f)
	}
	if count() != before {
		t.Fatal("admin login created an account")
	}
	var user int64
	if err = db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&user); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(ctx, "INSERT INTO auth_identities(provider,subject,user_id) VALUES('google',$1,$2)", subject, user); err != nil {
		t.Fatal(err)
	}
	// 등급이 없다: 사용자 번호를 알려 주고 세션은 주지 않는다
	if f := login("&code=ok"); f.Get("error") != "forbidden" || f.Get("user") != strconv.FormatInt(user, 10) || f.Get("session") != "" {
		t.Fatalf("not admin: %v", f)
	}
	if f := login("&error=access_denied"); f.Get("error") != "denied" {
		t.Fatalf("denied: %v", f)
	}
	if _, err = db.Exec(ctx, "UPDATE users SET role='admin' WHERE id=$1", user); err != nil {
		t.Fatal(err)
	}
	// 등급이 맞아도 구글 로그인만으로는 세션을 주지 않는다. 처음에는 인증 앱 등록부터 한다
	f := login("&code=ok")
	pending := f.Get("step")
	if len(pending) != 64 || f.Get("enroll") != "1" || f.Get("session") != "" {
		t.Fatalf("first admin login: %v", f)
	}
	if c, _ := post("/admin/login/totp", map[string]string{"pending": pending, "code": "000000"}); c != 409 {
		t.Fatalf("code before setup %d", c)
	}
	if c, _ := post("/admin/login/totp/setup", map[string]string{"pending": strings.Repeat("0", 64)}); c != 401 {
		t.Fatalf("setup without a pending login %d", c)
	}
	c, out := post("/admin/login/totp/setup", map[string]string{"pending": pending})
	if c != 200 || !strings.HasPrefix(out["uri"].(string), "otpauth://totp/") {
		t.Fatalf("setup %d %v", c, out)
	}
	if secret, err = b32.DecodeString(out["secret"].(string)); err != nil || len(secret) != 20 {
		t.Fatalf("secret %v", err)
	}
	var stored string
	if err = db.QueryRow(ctx, "SELECT secret FROM admin_totp WHERE user_id=$1", user).Scan(&stored); err != nil || strings.Contains(stored, out["secret"].(string)) != (totpKey() == nil) {
		t.Fatalf("stored secret %q %v", stored[:2], err)
	}
	wrong := "000000"
	if wrong == code() {
		wrong = "000001"
	}
	if c, _ := post("/admin/login/totp", map[string]string{"pending": pending, "code": wrong}); c != 401 {
		t.Fatalf("wrong code %d", c)
	}
	good := code()
	c, out = post("/admin/login/totp", map[string]string{"pending": pending, "code": good})
	if c != 200 {
		t.Fatalf("right code %d %v", c, out)
	}
	session := out["session"].(string)
	// 쓴 표와 쓴 코드는 다시 통하지 않는다
	if c, _ := post("/admin/login/totp", map[string]string{"pending": pending, "code": good}); c != 401 {
		t.Fatalf("pending reused %d", c)
	}
	f = login("&code=ok")
	if f.Get("enroll") != "" {
		t.Fatalf("enrolled account asked to enroll: %v", f)
	}
	if c, _ := post("/admin/login/totp", map[string]string{"pending": f.Get("step"), "code": good}); c != 401 {
		t.Fatalf("code reused %d", c)
	}
	// 등록을 끝낸 계정은 키를 다시 받지 못한다(구글 계정만 빼앗은 사람이 인증 앱을 바꿔치지 못하게)
	if c, _ := post("/admin/login/totp/setup", map[string]string{"pending": f.Get("step")}); c != 409 {
		t.Fatalf("second setup %d", c)
	}
	// 다섯 번 틀리면 표가 버려진다: 맞는 코드도 늦다
	f = login("&code=ok")
	for i := 0; i < adminPendingTries; i++ {
		post("/admin/login/totp", map[string]string{"pending": f.Get("step"), "code": wrong})
	}
	if c, _ := post("/admin/login/totp", map[string]string{"pending": f.Get("step"), "code": code()}); c != 401 {
		t.Fatalf("after too many wrong codes %d", c)
	}
	req := httptest.NewRequest("GET", "/admin/roles", nil)
	req.Header.Set("X-Admin-Session", session)
	if who, ok := adminWho(req); !ok || who != "user:"+strconv.FormatInt(user, 10) {
		t.Fatalf("session is %q %v", who, ok)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != 200 {
		t.Fatalf("roles with google session %d", w.Code)
	}
	alive := func() bool {
		r := httptest.NewRequest("GET", "/admin/roles", nil)
		r.Header.Set("X-Admin-Session", session)
		_, ok := adminWho(r)
		return ok
	}
	// 등급을 빼면 그 계정의 세션은 바로 끝난다
	revoke := httptest.NewRequest("POST", "/admin/users/"+strconv.FormatInt(user, 10)+"/role", strings.NewReader(`{"role":"user"}`))
	revoke.Header.Set("X-Admin-Session", session)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, revoke)
	if w.Code != 200 || alive() {
		t.Fatalf("revoke %d, session alive=%v", w.Code, alive())
	}
	// DB에서 직접 등급을 빼거나 계정을 지워도, 다음 확인(1분) 때 세션이 끝난다
	if _, err = db.Exec(ctx, "UPDATE users SET role='admin' WHERE id=$1", user); err != nil {
		t.Fatal(err)
	}
	// 등급을 빼면 인증 앱 등록도 지워진다: 다시 올리면 처음부터 등록한다
	f = login("&code=ok")
	if f.Get("enroll") != "1" {
		t.Fatalf("after revoke: %v", f)
	}
	if c, out := post("/admin/login/totp/setup", map[string]string{"pending": f.Get("step")}); c != 200 {
		t.Fatalf("setup again %d", c)
	} else {
		secret, _ = b32.DecodeString(out["secret"].(string))
	}
	if c, out := post("/admin/login/totp", map[string]string{"pending": f.Get("step"), "code": code()}); c != 200 {
		t.Fatalf("enroll again %d %v", c, out)
	} else {
		session = out["session"].(string)
	}
	if !alive() {
		t.Fatal("fresh session refused")
	}
	if _, err = db.Exec(ctx, "UPDATE users SET role='user' WHERE id=$1", user); err != nil {
		t.Fatal(err)
	}
	if !alive() {
		t.Fatal("rechecked before the interval")
	}
	adminLogin.Lock()
	for k, v := range adminLogin.sessions {
		v.checked = time.Now().Add(-adminRoleRecheck - time.Second)
		adminLogin.sessions[k] = v
	}
	adminLogin.Unlock()
	if alive() {
		t.Fatal("session survived a revoked role")
	}
	if _, err = db.Exec(ctx, "UPDATE users SET role='admin' WHERE id=$1", user); err != nil {
		t.Fatal(err)
	}

	// 로그인 대기 표: 시작만 하고 돌아오지 않는 요청이 쌓여도 새 로그인을 막지 않는다(한곳의 대기 수는 상한까지만)
	for i := 0; i < adminOAuthPerClient*3; i++ {
		h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/admin/login/google", nil))
	}
	adminLogin.Lock()
	waiting := len(adminLogin.oauth)
	adminLogin.Unlock()
	if waiting > adminOAuthPerClient {
		t.Fatalf("one client holds %d pending logins", waiting)
	}
	if len(enter()) != 64 {
		t.Fatal("login after a flood")
	}
	// 초기화: 운영자만. 그 사람의 세션이 끝나고 다음에는 다시 등록한다
	session = enter()
	reset := httptest.NewRequest("POST", "/admin/users/"+strconv.FormatInt(user, 10)+"/totp/reset", nil)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, reset)
	if w.Code != 404 {
		t.Fatalf("reset without admin %d", w.Code)
	}
	reset = httptest.NewRequest("POST", "/admin/users/"+strconv.FormatInt(user, 10)+"/totp/reset", nil)
	reset.Header.Set("X-Admin-Session", session)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, reset)
	if w.Code != 200 || alive() {
		t.Fatalf("reset %d alive=%v", w.Code, alive())
	}
	if f := login("&code=ok"); f.Get("enroll") != "1" {
		t.Fatalf("after reset: %v", f)
	}

	// 구글이 준 토큰이 이 요청의 것이 아니면(nonce가 다르면) 받지 않는다
	wrongNonce = true
	if f := login("&code=ok"); f.Get("error") != "failed" || f.Get("session") != "" {
		t.Fatalf("wrong nonce: %v", f)
	}
}

// fakeGoogle은 구글의 토큰 교환과 서명 키 주소를 흉내 낸다. claims가 그때그때의 (sub, nonce)를 준다
func fakeGoogle(t *testing.T, claims func() (subject, nonce string)) *http.Client {
	t.Helper()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	enc := base64.RawURLEncoding.EncodeToString
	jwks, _ := json.Marshal(map[string]any{"keys": []any{map[string]any{"kty": "RSA", "kid": "key1", "use": "sig", "alg": "RS256", "n": enc(key.N.Bytes()), "e": enc(big.NewInt(int64(key.E)).Bytes())}}})
	sign := func() string {
		sub, nonce := claims()
		header, _ := json.Marshal(map[string]any{"alg": "RS256", "kid": "key1", "typ": "JWT"})
		body, _ := json.Marshal(map[string]any{"iss": "https://accounts.google.com", "sub": sub, "aud": "client-test", "iat": time.Now().Unix(), "exp": time.Now().Add(time.Hour).Unix(), "nonce": nonce})
		payload := enc(header) + "." + enc(body)
		sum := sha256.Sum256([]byte(payload))
		sig, e := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, sum[:])
		if e != nil {
			t.Fatal(e)
		}
		return payload + "." + enc(sig)
	}
	return &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		body := string(jwks)
		if r.URL.Host == "oauth2.googleapis.com" {
			b, _ := json.Marshal(map[string]any{"access_token": "test", "token_type": "Bearer", "id_token": sign()})
			body = string(b)
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{"Content-Type": []string{"application/json"}}}, nil
	})}
}

// RFC 6238 부록 B의 값(SHA-1, 비밀 키 "12345678901234567890")의 뒤 6자리
func TestTOTP(t *testing.T) {
	secret := []byte("12345678901234567890")
	for at, want := range map[int64]string{59: "287082", 1111111109: "081804", 1234567890: "005924", 2000000000: "279037"} {
		if got := totpAt(secret, at/totpPeriod); got != want {
			t.Fatalf("t=%d: %s, want %s", at, got, want)
		}
	}
	now := time.Unix(1111111109, 0)
	step := now.Unix() / totpPeriod
	if got, ok := totpMatch(secret, "081804", now, 0); !ok || got != step {
		t.Fatalf("match %d %v", got, ok)
	}
	// 앞뒤 한 구간까지 봐주고, 그 밖과 이미 쓴 구간은 받지 않는다
	if _, ok := totpMatch(secret, totpAt(secret, step-1), now, 0); !ok {
		t.Fatal("previous step refused")
	}
	if _, ok := totpMatch(secret, totpAt(secret, step-2), now, 0); ok {
		t.Fatal("old code accepted")
	}
	if _, ok := totpMatch(secret, "081804", now, step); ok {
		t.Fatal("used code accepted")
	}
	for _, bad := range []string{"", "81804", "0818040", "abcdef"} {
		if _, ok := totpMatch(secret, bad, now, 0); ok {
			t.Fatalf("%q accepted", bad)
		}
	}
	for _, key := range []string{"", "k"} {
		t.Setenv("ADMIN_TOTP_KEY", key)
		sealed, err := totpSeal(secret)
		if err != nil {
			t.Fatal(err)
		}
		if opened, err := totpOpen(sealed); err != nil || string(opened) != string(secret) {
			t.Fatalf("key %q: %v", key, err)
		}
		if (key != "") == strings.Contains(sealed, b32.EncodeToString(secret)) {
			t.Fatalf("key %q: stored as %q", key, sealed[:2])
		}
	}
}

// 운영자 카카오 로그인: 구글과 같은 길이다. 앱 계정을 만들지 않고, 등급이 admin이어야 하고, 인증 앱 코드까지 넣어야 세션을 받는다.
// 카카오로 시작한 state는 구글 콜백에서 쓰이지 않고, 운영자 로그인이 아닌 state는 앱 로그인 흐름으로 간다
func TestAdminKakaoLogin(t *testing.T) {
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set TEST_DATABASE_URL to a disposable PostgreSQL database")
	}
	ctx := context.Background()
	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = Migrate(ctx, db); err != nil {
		t.Fatal(err)
	}
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	h0 := New(db).Handler()
	// 카카오 로그인이 꺼진 서버
	w := httptest.NewRecorder()
	t.Setenv("KAKAO_REST_KEY", "")
	t.Setenv("KAKAO_LOGIN_REST_KEY", "")
	h0.ServeHTTP(w, httptest.NewRequest("GET", "/admin/login/kakao", nil))
	if w.Code != 302 || w.Header().Get("Location") != "/admin#error=off&via=kakao" {
		t.Fatalf("off: %d %q", w.Code, w.Header().Get("Location"))
	}
	t.Setenv("KAKAO_REST_KEY", "rest-test")
	t.Setenv("KAKAO_ADMIN_KEY", "admin-test")
	t.Setenv("KAKAO_APP_ID", "1234")
	t.Setenv("PUBLIC_BASE_URL", "https://api.example.test")
	t.Setenv("GOOGLE_CLIENT_ID", "client-test")
	t.Setenv("GOOGLE_CLIENT_SECRET", "secret-test")
	subject := strconv.FormatInt(time.Now().UnixNano(), 10)
	s := New(db)
	tokenStatus := 200
	s.HTTP = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		body, status := `{"access_token":"test"}`, tokenStatus
		if strings.Contains(r.URL.Host, "kapi.kakao.com") {
			body, status = `{"id":`+subject+`,"kakao_account":{"profile":{"nickname":"reader"}}}`, 200
		}
		return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}
	h := s.Handler()
	start := func() string {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", "/admin/login/kakao", nil))
		auth, _ := url.Parse(w.Header().Get("Location"))
		q := auth.Query()
		if w.Code != 302 || auth.Host != "kauth.kakao.com" || q.Get("client_id") != "rest-test" || q.Get("redirect_uri") != "https://api.example.test/auth/kakao/callback" || q.Get("prompt") != "login" || q.Get("state") == "" {
			t.Fatalf("start %d %s", w.Code, auth)
		}
		return q.Get("state")
	}
	callback := func(path, state, query string) (int, string) {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", path+"?state="+url.QueryEscape(state)+query, nil))
		return w.Code, w.Header().Get("Location")
	}
	login := func(query string) url.Values {
		state := start()
		c, loc := callback("/auth/kakao/callback", state, query)
		if c != 302 || !strings.HasPrefix(loc, "/admin#") || !strings.HasSuffix(loc, "&via=kakao") {
			t.Fatalf("callback %d %q", c, loc)
		}
		// 같은 state는 한 번만 쓴다(두 번째는 앱 로그인 흐름으로 가서 만료로 답한다)
		if c2, loc2 := callback("/auth/kakao/callback", state, query); strings.HasPrefix(loc2, "/admin#") || c2 != 400 {
			t.Fatalf("state reused: %d %q", c2, loc2)
		}
		f, _ := url.ParseQuery(strings.TrimPrefix(loc, "/admin#"))
		return f
	}
	var users int
	count := func() int {
		if err := db.QueryRow(ctx, "SELECT count(*) FROM users").Scan(&users); err != nil {
			t.Fatal(err)
		}
		return users
	}
	before := count()
	if f := login("&code=ok"); f.Get("error") != "unknown" {
		t.Fatalf("unknown account: %v", f)
	}
	if count() != before {
		t.Fatal("admin login created an account")
	}
	var user int64
	if err = db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&user); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(ctx, "INSERT INTO auth_identities(provider,subject,user_id) VALUES('kakao',$1,$2)", subject, user); err != nil {
		t.Fatal(err)
	}
	if f := login("&code=ok"); f.Get("error") != "forbidden" || f.Get("user") != strconv.FormatInt(user, 10) || f.Get("step") != "" {
		t.Fatalf("not admin: %v", f)
	}
	if f := login("&error=access_denied"); f.Get("error") != "denied" {
		t.Fatalf("denied: %v", f)
	}
	if _, err = db.Exec(ctx, "UPDATE users SET role='admin' WHERE id=$1", user); err != nil {
		t.Fatal(err)
	}
	// 카카오가 토큰을 주지 않으면 실패로 돌려보낸다
	tokenStatus = 400
	if f := login("&code=ok"); f.Get("error") != "failed" {
		t.Fatalf("exchange failed: %v", f)
	}
	tokenStatus = 200
	// 카카오로 시작한 state는 구글 콜백에서 통하지 않고, 그 뒤에도 카카오 콜백에서는 쓸 수 있다
	state := start()
	if _, loc := callback("/auth/google/callback", state, "&code=ok"); strings.HasPrefix(loc, "/admin#step=") {
		t.Fatalf("kakao state accepted by google callback: %q", loc)
	}
	if _, loc := callback("/auth/kakao/callback", state, "&code=ok"); !strings.HasPrefix(loc, "/admin#step=") {
		t.Fatalf("kakao state lost after wrong callback: %q", loc)
	}
	// 등급이 맞아도 세션은 주지 않는다. 인증 앱 등록 단계로 간다
	f := login("&code=ok")
	pending := f.Get("step")
	if len(pending) != 64 || f.Get("enroll") != "1" || f.Get("session") != "" {
		t.Fatalf("first admin login: %v", f)
	}
	post := func(path string, body any) (int, map[string]any) {
		b, _ := json.Marshal(body)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("POST", path, bytes.NewReader(b)))
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	c, out := post("/admin/login/totp/setup", map[string]string{"pending": pending})
	if c != 200 {
		t.Fatalf("setup %d %v", c, out)
	}
	secret, err := b32.DecodeString(out["secret"].(string))
	if err != nil {
		t.Fatal(err)
	}
	c, out = post("/admin/login/totp", map[string]string{"pending": pending, "code": totpAt(secret, time.Now().Unix()/totpPeriod)})
	if c != 200 {
		t.Fatalf("code %d %v", c, out)
	}
	req := httptest.NewRequest("GET", "/admin/roles", nil)
	req.Header.Set("X-Admin-Session", out["session"].(string))
	if who, ok := adminWho(req); !ok || who != "user:"+strconv.FormatInt(user, 10) {
		t.Fatalf("session is %q %v", who, ok)
	}
	// 운영자 로그인이 아닌 state는 앱 로그인 흐름이 본다(모르는 state는 만료)
	if c, loc := callback("/auth/kakao/callback", "not-an-admin-state", "&code=ok"); c != 400 || loc != "" {
		t.Fatalf("unknown state: %d %q", c, loc)
	}
	// 카카오만 연결된 계정도 운영자로 올릴 수 있다
	var other int64
	if err = db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&other); err != nil {
		t.Fatal(err)
	}
	role := func(id int64) int {
		b, _ := json.Marshal(map[string]string{"role": "admin"})
		r := httptest.NewRequest("POST", "/admin/users/"+strconv.FormatInt(id, 10)+"/role", bytes.NewReader(b))
		r.Header.Set("X-Admin-Session", out["session"].(string))
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w.Code
	}
	if c := role(other); c != 409 {
		t.Fatalf("role without login link %d", c)
	}
	if _, err = db.Exec(ctx, "INSERT INTO auth_identities(provider,subject,user_id) VALUES('kakao',$1,$2)", subject+"9", other); err != nil {
		t.Fatal(err)
	}
	if c := role(other); c != 200 {
		t.Fatalf("role with kakao link %d", c)
	}
}
