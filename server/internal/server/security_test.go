package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 2026-12-18 보안 점검에서 막은 것들. 공격하는 쪽이 하는 그대로 보낸다

type secTest struct {
	t  *testing.T
	s  *Server
	db *pgxpool.Pool
	h  http.Handler
}

func newSecTest(t *testing.T) *secTest {
	t.Helper()
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set TEST_DATABASE_URL to a disposable PostgreSQL database")
	}
	ctx := context.Background()
	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(db.Close)
	if err = Migrate(ctx, db); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FILE_DIR", t.TempDir())
	t.Setenv("S3_BUCKET", "")
	s := New(db)
	return &secTest{t, s, db, s.Handler()}
}

func (x *secTest) do(method, path, token string, body any, head ...string) (int, map[string]any, http.Header) {
	x.t.Helper()
	var data []byte
	switch b := body.(type) {
	case nil:
	case []byte:
		data = b
	default:
		data, _ = json.Marshal(body)
	}
	r := httptest.NewRequest(method, path, bytes.NewReader(data))
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	for i := 0; i+1 < len(head); i += 2 {
		r.Header.Set(head[i], head[i+1])
	}
	w := httptest.NewRecorder()
	x.h.ServeHTTP(w, r)
	var out map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &out)
	return w.Code, out, w.Result().Header
}

func (x *secTest) account() (string, int64) {
	x.t.Helper()
	c, out, _ := x.do("POST", "/auth/device", "", nil)
	if c != 201 {
		x.t.Fatalf("device %d %v", c, out)
	}
	id := int64(out["userId"].(float64))
	x.t.Cleanup(func() { _, _ = x.db.Exec(context.Background(), "DELETE FROM users WHERE id=$1", id) })
	return out["token"].(string), id
}

func (x *secTest) link(user int64) {
	x.t.Helper()
	if _, err := x.db.Exec(context.Background(), "INSERT INTO auth_identities(provider,subject,user_id) VALUES('kakao',$1,$2)", fmt.Sprintf("sec-%d-%d", user, time.Now().UnixNano()), user); err != nil {
		x.t.Fatal(err)
	}
}

// 남이 시작한 로그인 주소를 받아 로그인해도 내 카카오가 그 사람 계정에 붙지 않는다
func TestLoginStartedBySomeoneElseLinksNothing(t *testing.T) {
	x := newSecTest(t)
	t.Setenv("KAKAO_REST_KEY", "test")
	t.Setenv("KAKAO_ADMIN_KEY", "admin-test")
	t.Setenv("KAKAO_APP_ID", "1234")
	t.Setenv("PUBLIC_BASE_URL", "https://api.example.test")
	victim := fmt.Sprintf("%d", time.Now().UnixNano())
	x.s.HTTP = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		body := `{"access_token":"test","app_id":1234,"id":` + victim + `,"kakao_account":{"profile":{"nickname":"victim"}}}`
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}
	start := map[string]string{"returnUrl": "chaekjang://auth/kakao", "accountLifecycle": "1"}
	attacker, attackerID := x.account()
	_, out, _ := x.do("POST", "/auth/kakao/start", attacker, start)
	u, _ := url.Parse(out["url"].(string))
	// 피해자의 브라우저가 공격자의 state로 돌아온다
	c, _, h := x.do("GET", "/auth/kakao/callback?code=test&state="+url.QueryEscape(u.Query().Get("state")), "", nil)
	back, _ := url.Parse(h.Get("Location"))
	if c != 302 || back.Query().Get("ticket") == "" {
		t.Fatalf("callback %d %s", c, h.Get("Location"))
	}
	count := func() (n int) {
		if err := x.db.QueryRow(context.Background(), "SELECT count(*) FROM auth_identities WHERE provider='kakao' AND subject=$1", victim).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	if count() != 0 {
		t.Fatal("피해자의 카카오가 로그인을 끝내기 전에 공격자 계정에 붙었다")
	}
	if _, me, _ := x.do("GET", "/me", attacker, nil); me["kakao"] != false || me["nickname"] != "" {
		t.Fatalf("attacker account changed: %v", me)
	}
	// 피해자의 앱이 그 표를 내도 자기 것이 아니면 안 된다
	mine, mineID := x.account()
	if c, _, _ = x.do("POST", "/auth/kakao/claim", mine, map[string]string{"ticket": back.Query().Get("ticket")}); c != 400 || count() != 0 {
		t.Fatalf("foreign ticket %d", c)
	}
	// 찾아가지 않은 표는 이메일 · 이름과 함께 지운다
	if _, err := x.db.Exec(context.Background(), "UPDATE kakao_logins SET created_at=now()-interval '1 hour' WHERE user_id=$1", attackerID); err != nil {
		t.Fatal(err)
	}
	loginCleaned.at = time.Time{}
	x.s.loginCleanup(context.Background())
	var left int
	if err := x.db.QueryRow(context.Background(), "SELECT count(*) FROM kakao_logins WHERE user_id=$1", attackerID).Scan(&left); err != nil || left != 0 {
		t.Fatalf("%d tickets left %v", left, err)
	}
	// 피해자가 자기 앱에서 로그인하면 자기 계정에 붙는다
	c, out, _ = x.do("POST", "/auth/kakao/native", mine, map[string]string{"accountLifecycle": "1", "accessToken": "t"})
	if c != 200 || int64(out["userId"].(float64)) != mineID || mineID == attackerID {
		t.Fatalf("native %d %v", c, out)
	}
}

func TestLogoutRevokesToken(t *testing.T) {
	x := newSecTest(t)
	ctx := context.Background()
	token, user := x.account()
	if _, err := x.db.Exec(ctx, "INSERT INTO api_tokens(token_hash,user_id) VALUES($1,$2)", hash("ck_other"+token), user); err != nil {
		t.Fatal(err)
	}
	if c, _, _ := x.do("POST", "/auth/logout", "", nil); c != 401 {
		t.Fatalf("no token %d", c)
	}
	for i := 0; i < 2; i++ { // 두 번 불러도 같다
		if c, _, _ := x.do("POST", "/auth/logout", token, nil); c != 204 {
			t.Fatalf("logout %d", c)
		}
	}
	for _, p := range []string{"/me", "/sync/pull?since=0", "/files/a.jpg"} {
		if c, _, _ := x.do("GET", p, token, nil); c != 401 {
			t.Fatalf("%s after logout %d", p, c)
		}
	}
	if c, _, _ := x.do("GET", "/me", "ck_other"+token, nil); c != 200 {
		t.Fatalf("other device was signed out: %d", c)
	}
	// 한 해 넘게 쓰지 않은 토큰
	if _, err := x.db.Exec(ctx, "UPDATE api_tokens SET last_used_at=now()-interval '366 days' WHERE token_hash=$1", hash("ck_other"+token)); err != nil {
		t.Fatal(err)
	}
	if c, _, _ := x.do("GET", "/me", "ck_other"+token, nil); c != 401 {
		t.Fatalf("idle token %d", c)
	}
}

// 윗 폴더를 가리키는 이름으로 남의 자리를 건드리지 못한다
func TestFileNameStaysInside(t *testing.T) {
	x := newSecTest(t)
	token, _ := x.account()
	jpeg := []byte{0xff, 0xd8, 0xff, 0xe0}
	for _, id := range []string{"%2e%2e", "%2e", "..%2Fx.jpg", "%2e%2e%2Fx.jpg", ".hidden", strings.Repeat("a", 81)} {
		if c, _, _ := x.do("PUT", "/files/"+id, token, jpeg, "Content-Type", "image/jpeg"); c == 204 {
			t.Fatalf("%s accepted", id)
		}
	}
	for _, id := range []string{"a.jpg", "_x-1.png", strings.Repeat("a", 80)} {
		if c, out, _ := x.do("PUT", "/files/"+id, token, jpeg, "Content-Type", "image/jpeg"); c != 204 {
			t.Fatalf("%s %d %v", id, c, out)
		}
	}
}

type endless struct{ read int64 }

func (e *endless) Read(p []byte) (int, error) { e.read += int64(len(p)); return len(p), nil }

// 카카오가 보낸 것이 아니면 본문을 읽지 않는다
func TestUnlinkIgnoresUnsignedBody(t *testing.T) {
	x := newSecTest(t)
	t.Setenv("KAKAO_ADMIN_KEY", "admin-test")
	t.Setenv("KAKAO_APP_ID", "1234")
	body := &endless{}
	r := httptest.NewRequest("POST", "/auth/kakao/unlink", body)
	r.Header.Set("Content-Type", "multipart/form-data; boundary=x")
	w := httptest.NewRecorder()
	x.h.ServeHTTP(w, r)
	if w.Code != 401 || body.read != 0 {
		t.Fatalf("code %d, read %d bytes", w.Code, body.read)
	}
	// 맞는 열쇠여도 본문은 조금만
	r = httptest.NewRequest("POST", "/auth/kakao/unlink", io.LimitReader(body, 1<<20))
	r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	r.Header.Set("Authorization", "KakaoAK admin-test")
	w = httptest.NewRecorder()
	x.h.ServeHTTP(w, r)
	if w.Code != 401 || body.read > 64<<10 {
		t.Fatalf("code %d, read %d bytes", w.Code, body.read)
	}
}

func TestResponseHeaders(t *testing.T) {
	x := newSecTest(t)
	for _, p := range []string{"/", "/story", "/privacy", "/terms", "/delete-account", "/docs", "/admin", "/healthz", "/me", "/nowhere"} {
		_, _, h := x.do("GET", p, "", nil)
		for _, k := range []string{"X-Content-Type-Options", "Strict-Transport-Security", "Referrer-Policy"} {
			if h.Get(k) == "" {
				t.Errorf("%s has no %s", p, k)
			}
		}
		if !strings.Contains(h.Get("Content-Security-Policy"), "frame-ancestors 'none'") && h.Get("X-Frame-Options") != "DENY" {
			t.Errorf("%s can be framed", p)
		}
	}
	if _, _, h := x.do("GET", "/healthz", "", nil); h.Get("Cache-Control") != "no-store" {
		t.Errorf("JSON cache: %q", h.Get("Cache-Control"))
	}
}

// 보통 요청은 1MB까지, 서재 올리기만 16MB까지
func TestBodySizes(t *testing.T) {
	x := newSecTest(t)
	token, _ := x.account()
	big := []byte(`{"x":"` + strings.Repeat("a", 2<<20) + `"}`)
	if c, _, _ := x.do("POST", "/auth/kakao/claim", token, big); c != 400 {
		t.Fatalf("claim %d", c)
	}
	if c, out, _ := x.do("POST", "/sync/push", token, big); c != 200 {
		t.Fatalf("push %d %v", c, out)
	}
}

func TestUserRequestLimit(t *testing.T) {
	x := newSecTest(t)
	x.s.userLimit.rule = limitRule{3, time.Minute, 1 << 30, time.Minute}
	token, _ := x.account()
	other, _ := x.account()
	for i := 0; i < 3; i++ {
		if c, _, _ := x.do("GET", "/me", token, nil); c != 200 {
			t.Fatalf("request %d: %d", i, c)
		}
	}
	if c, _, _ := x.do("GET", "/me", token, nil); c != 429 {
		t.Fatalf("over limit %d", c)
	}
	if c, _, _ := x.do("GET", "/me", other, nil); c != 200 {
		t.Fatalf("another user was limited: %d", c)
	}
}

// 한 사람이 무거운 요청을 한꺼번에 돌리지 못한다. 줄이 길면 바로 돌려보낸다
func TestSlots(t *testing.T) {
	l := slots{max: 2}
	ctx := context.Background()
	a, err := l.enter(ctx, 1)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := l.enter(ctx, 1)
	short, cancel := context.WithTimeout(ctx, 30*time.Millisecond)
	defer cancel()
	if _, err = l.enter(short, 1); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("third got in: %v", err)
	}
	if c, err := l.enter(short, 2); c == nil || err != nil {
		if !errors.Is(err, context.DeadlineExceeded) {
			t.Fatalf("another user waited: %v", err)
		}
	} else {
		c()
	}
	a()
	if c, err := l.enter(ctx, 1); err != nil {
		t.Fatal(err)
	} else {
		c()
	}
	b()
	if len(l.use) != 0 {
		t.Fatalf("slots leaked: %d", len(l.use))
	}
	for i := 0; i < 2; i++ {
		if _, err = l.enter(ctx, 3); err != nil {
			t.Fatal(err)
		}
	}
	l.use[3].refs = 16
	if _, err = l.enter(ctx, 3); !errors.Is(err, errDeviceBusy) {
		t.Fatalf("endless queue: %v", err)
	}
}

// 로그인을 마치지 않은 계정은 하루에 조금만, 로그인한 계정은 넉넉히
func TestDailyUpload(t *testing.T) {
	x := newSecTest(t)
	push, file := pushPerDay, filePerDay
	t.Cleanup(func() { pushPerDay, filePerDay = push, file })
	pushPerDay, filePerDay = dayLimit{3000, 1000}, dayLimit{3000, 1000}
	anon, _ := x.account()
	member, id := x.account()
	x.link(id)
	body := []byte(`{"x":"` + strings.Repeat("a", 1100) + `"}`)
	photo := bytes.Repeat([]byte{1}, 1100)
	for i, want := range []struct{ anon, member int }{{200, 200}, {429, 200}, {429, 200}, {429, 429}} {
		if c, _, _ := x.do("POST", "/sync/push", anon, body); c != want.anon {
			t.Fatalf("push %d anon %d", i, c)
		}
		if c, _, _ := x.do("POST", "/sync/push", member, body); c != want.member {
			t.Fatalf("push %d member %d", i, c)
		}
		put := func(v int) int {
			if v == 200 {
				return 204
			}
			return v
		}
		if c, _, _ := x.do("PUT", fmt.Sprintf("/files/%d.jpg", i), anon, photo, "Content-Type", "image/jpeg"); c != put(want.anon) {
			t.Fatalf("file %d anon %d", i, c)
		}
		if c, _, _ := x.do("PUT", fmt.Sprintf("/files/%d.jpg", i), member, photo, "Content-Type", "image/jpeg"); c != put(want.member) {
			t.Fatalf("file %d member %d", i, c)
		}
	}
	now := time.Now()
	var tr traffic
	tr.add(1, 10, now)
	if tr.used(1, now) != 10 || tr.used(1, now.Add(24*time.Hour)) != 0 {
		t.Fatal("day did not roll over")
	}
}

// 큰 서재도 한 번에 조금씩 내려 주고, 이어 받으면 빠짐없이 다 온다
func TestPullPages(t *testing.T) {
	x := newSecTest(t)
	ctx := context.Background()
	token, user := x.account()
	at := "2026-12-18T00:00:00Z"
	// 값 3000개(합쳐 4.5MB), 연도 책장 12개, 긴 감상 150편(편마다 120KB)
	if _, err := x.db.Exec(ctx, `INSERT INTO account_prefs(user_id,key,value,updated_at,rev) SELECT $1,'spine:'||i,repeat('가',500),$2,nextval('sync_rev_seq') FROM generate_series(1,3000) i`, user, at); err != nil {
		t.Fatal(err)
	}
	if _, err := x.db.Exec(ctx, `INSERT INTO bookcases(user_id,id,year,created_at,updated_at,rev) SELECT $1,'y'||i,2000+i,$2,$2,nextval('sync_rev_seq') FROM generate_series(1,12) i`, user, at); err != nil {
		t.Fatal(err)
	}
	if c, out, _ := x.do("POST", "/sync/push", token, map[string]any{
		"editions": []any{map[string]any{"id": "ed1", "title": "책", "source": "manual", "updatedAt": at}},
		"books":    []any{map[string]any{"id": "b1", "editionId": "ed1", "status": "read", "updatedAt": at}},
	}); c != 200 {
		t.Fatalf("push %d %v", c, out)
	}
	if _, err := x.db.Exec(ctx, `INSERT INTO essays(user_id,id,my_book_id,body,created_at,updated_at,rev) SELECT $1,'e'||i,'b1',repeat('가',40000),$2,$2,nextval('sync_rev_seq') FROM generate_series(1,150) i`, user, at); err != nil {
		t.Fatal(err)
	}
	got := map[string]map[string]bool{"prefs": {}, "bookcases": {}, "essays": {}}
	since, pages := int64(0), 0
	for {
		r := httptest.NewRequest("GET", fmt.Sprintf("/sync/pull?since=%d&limit=500", since), nil)
		r.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		x.h.ServeHTTP(w, r)
		if w.Code != 200 {
			t.Fatalf("pull %d %s", w.Code, w.Body)
		}
		if w.Body.Len() > 12<<20 {
			t.Fatalf("page %d is %d MB", pages, w.Body.Len()>>20)
		}
		var out map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		for k, seen := range got {
			for _, v := range out[k].([]any) {
				m := v.(map[string]any)
				id, _ := m["id"].(string)
				if k == "prefs" {
					id = m["key"].(string)
				}
				if seen[id] {
					t.Fatalf("%s %s came twice", k, id)
				}
				seen[id] = true
			}
		}
		pages++
		next := int64(out["rev"].(float64))
		if out["more"] != true {
			break
		}
		if next <= since || pages > 100 {
			t.Fatalf("no progress: since %d next %d", since, next)
		}
		since = next
	}
	if len(got["prefs"]) != 3000 || len(got["bookcases"]) != 12 || len(got["essays"]) != 150 || pages < 4 {
		t.Fatalf("pages %d prefs %d bookcases %d essays %d", pages, len(got["prefs"]), len(got["bookcases"]), len(got["essays"]))
	}
}

// 끝없이 쌓을 수 있던 칸들
func TestHugeValuesRefused(t *testing.T) {
	x := newSecTest(t)
	token, _ := x.account()
	at := time.Now().UTC().Format(time.RFC3339Nano)
	push := func(body map[string]any) []any {
		t.Helper()
		body["partial"] = true
		c, out, _ := x.do("POST", "/sync/push", token, body)
		if c != 200 {
			t.Fatalf("push %d %v", c, out)
		}
		return out["rejected"].([]any)
	}
	pref := func(key string, n int) map[string]any {
		return map[string]any{"prefs": []any{map[string]any{"key": key, "value": strings.Repeat("a", n), "updatedAt": at}}}
	}
	if r := push(pref("spine:b1", 501)); len(r) != 1 {
		t.Fatalf("long spine accepted %v", r)
	}
	if r := push(pref("spine:b1", 500)); len(r) != 0 {
		t.Fatalf("short spine refused %v", r)
	}
	if r := push(pref("read-list", 20000)); len(r) != 0 {
		t.Fatalf("read list refused %v", r)
	}
	shelf := func(year int, note string) map[string]any {
		return map[string]any{"bookcases": []any{map[string]any{"id": fmt.Sprintf("b%d", year), "year": year, "createdAt": at, "updatedAt": at, "shelves": []any{}, "placements": []any{}, "drawer": []any{},
			"books": []any{map[string]any{"bookId": "none", "status": "read", "note": note}}}}}
	}
	if r := push(shelf(time.Now().Year()+2, "")); len(r) != 1 {
		t.Fatalf("future bookcase accepted %v", r)
	}
	if r := push(shelf(2025, strings.Repeat("가", 1001))); len(r) != 1 || r[0].(map[string]any)["code"] != "too_long" {
		t.Fatalf("long note accepted %v", r)
	}
}

// 만들고 지우기를 되풀이해 표를 키우지 못한다
func TestDeletedRowsCount(t *testing.T) {
	x := newSecTest(t)
	token, user := x.account()
	was := kindMax["sessions"]
	t.Cleanup(func() { kindMax["sessions"] = was })
	kindMax["sessions"] = countLimit{2, was.topic, was.unit}
	at := time.Now().UTC().Format(time.RFC3339Nano)
	last := 0
	for i := 0; i < 12; i++ {
		id := fmt.Sprintf("s%d", i)
		c, out, _ := x.do("POST", "/sync/push", token, map[string]any{"sessions": []any{map[string]any{"id": id, "startedAt": at, "endedAt": at, "durationMs": 60000, "updatedAt": at}}})
		if last = c; c != 200 {
			if out["error"].(map[string]any)["code"] != "limit" {
				t.Fatalf("push %d: %d %v", i, c, out)
			}
			break
		}
		if c, out, _ = x.do("POST", "/sync/push", token, map[string]any{"sessions": []any{map[string]any{"id": id, "deleted": true, "updatedAt": at}}}); c != 200 {
			t.Fatalf("delete %d: %d %v", i, c, out)
		}
	}
	var n int
	if err := x.db.QueryRow(context.Background(), "SELECT count(*) FROM sessions WHERE user_id=$1", user).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if last != 422 || n != 2*deadRowsFactor {
		t.Fatalf("last push %d, %d rows kept", last, n)
	}
	// 한도에 닿아도 있는 줄을 지우고 고치는 것은 된다
	if c, out, _ := x.do("POST", "/sync/push", token, map[string]any{"sessions": []any{map[string]any{"id": "s0", "deleted": true, "updatedAt": at}}}); c != 200 {
		t.Fatalf("delete at the limit: %d %v", c, out)
	}
}

// 관리자 코드: 구글 로그인을 되풀이해 새 표를 받아도 사람마다 센다
func TestAdminCodeGuessing(t *testing.T) {
	now := time.Now()
	const user = 987654321
	t.Cleanup(func() {
		adminLogin.Lock()
		delete(adminLogin.fails, totpFailKey(user))
		adminLogin.Unlock()
	})
	for i := 0; i < adminTOTPFailLimit; i++ {
		if !adminTOTPAllowed(user, now) {
			t.Fatalf("locked after %d", i)
		}
		adminTOTPFailed(user, now)
	}
	if adminTOTPAllowed(user, now) || !adminTOTPAllowed(user+1, now) || !adminTOTPAllowed(user, now.Add(adminFailWindow)) {
		t.Fatal("lock is wrong")
	}
}

// 앞단이 Cloudflare면 그 뒤의 사람을 세고, 아니면 보낸 쪽이 지어낸 값을 믿지 않는다
func TestClientBehindCloudflare(t *testing.T) {
	for _, c := range []struct{ remote, forwarded, cf, want string }{
		{"10.0.0.5:1", "172.70.1.2", "203.0.113.7", "203.0.113.7"},                // 앞단이 Cloudflare 주소를 적었다
		{"10.0.0.5:1", "203.0.113.7, 2400:cb00::1", "2001:db8::9", "2001:db8::9"}, // IPv6
		{"10.0.0.5:1", "203.0.113.7", "198.51.100.1", "203.0.113.7"},              // Cloudflare를 거치지 않은 요청의 머리는 지어낸 값이다
		{"10.0.0.5:1", "172.70.1.2", "10.1.1.1", "172.70.1.2"},                    // 안쪽 주소는 쓰지 않는다
		{"10.0.0.5:1", "172.70.1.2", "", "172.70.1.2"},
		{"198.51.100.9:1", "172.70.1.2", "203.0.113.7", "198.51.100.9"}, // 밖에서 바로 온 연결
	} {
		r := httptest.NewRequest("GET", "/", nil)
		r.RemoteAddr = c.remote
		r.Header.Set("X-Forwarded-For", c.forwarded)
		r.Header.Set("CF-Connecting-IP", c.cf)
		if got := adminClient(r); got != c.want {
			t.Errorf("%+v → %s", c, got)
		}
	}
}
