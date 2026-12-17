package server

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 관리자 페이지는 DB와 토큰 없이 열리고(비밀이 없는 정적 페이지), 페이지에 든 스크립트·스타일만 실행되게 하는 헤더를 단다
func TestAdminPage(t *testing.T) {
	w := httptest.NewRecorder()
	New(nil).Handler().ServeHTTP(w, httptest.NewRequest("GET", "/admin", nil))
	if w.Code != 200 || !strings.Contains(w.Body.String(), "책장한켠 관리자") {
		t.Fatalf("page %d", w.Code)
	}
	for k, want := range map[string]string{
		"X-Frame-Options": "DENY", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
		"Cache-Control": "no-store", "X-Robots-Tag": "noindex, nofollow",
	} {
		if got := w.Header().Get(k); got != want {
			t.Fatalf("%s = %q", k, got)
		}
	}
	// 해시는 태그 사이의 글자 그대로(공백 포함)에 건다. 브라우저가 계산하는 값과 같아야 스크립트가 돈다
	body, csp := w.Body.String(), w.Header().Get("Content-Security-Policy")
	for _, tag := range []string{"script", "style"} {
		part := strings.SplitN(strings.SplitN(body, "<"+tag+">", 2)[1], "</"+tag+">", 2)[0]
		sum := sha256.Sum256([]byte(part))
		if want := tag + "-src 'sha256-" + base64.StdEncoding.EncodeToString(sum[:]) + "'"; !strings.Contains(csp, want) {
			t.Fatalf("csp %q lacks %q", csp, want)
		}
		if strings.Count(body, "<"+tag) != 1 {
			t.Fatalf("one <%s> only: the policy allows a single hash", tag)
		}
	}
	for _, want := range []string{"default-src 'none'", "font-src 'self'", "connect-src 'self'", "frame-ancestors 'none'", "base-uri 'none'", "form-action 'none'"} {
		if !strings.Contains(csp, want) {
			t.Fatalf("csp %q lacks %q", csp, want)
		}
	}
	// 해시 정책은 style 속성과 on... 속성을 허용하지 않는다. 페이지에 있으면 조용히 무시되니 여기서 막는다
	if strings.Contains(body, "style=\"") || strings.Contains(body, "onclick=") || strings.Contains(body, "innerHTML") {
		t.Fatalf("no inline style attributes, inline handlers or innerHTML")
	}
	if got := adminCSP([]byte("<p>none</p>")); !strings.Contains(got, "script-src 'none'") || !strings.Contains(got, "style-src 'none'") {
		t.Fatalf("no script, no allowance: %q", got)
	}
}

// 관리자 글꼴: woff2만, 오래 저장해 두게 준다. 다른 파일이나 경로는 없는 것처럼
func TestAdminFont(t *testing.T) {
	h := New(nil).Handler()
	for _, name := range []string{"pretendard-r-1.woff2", "pretendard-m-1.woff2", "pretendard-sb-1.woff2"} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", "/admin/font/"+name, nil))
		if w.Code != 200 || w.Header().Get("Content-Type") != "font/woff2" || !strings.Contains(w.Header().Get("Cache-Control"), "immutable") || w.Body.Len() < 10000 {
			t.Fatalf("%s: %d %q %q %d", name, w.Code, w.Header().Get("Content-Type"), w.Header().Get("Cache-Control"), w.Body.Len())
		}
	}
	for _, p := range []string{"/admin/font/OFL.txt", "/admin/font/none.woff2", "/admin/font/..%2Fadmin.html", "/admin/font/%2E%2E%2Fadmin.woff2"} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", p, nil))
		if w.Code != 404 {
			t.Fatalf("%s: %d", p, w.Code)
		}
	}
}

// 문의 보기와 답하기. TEST_DATABASE_URL(버려도 되는 DB)이 있을 때만
func TestAdminInquiries(t *testing.T) {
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
	adminSess := adminTestSession(t, "ops")
	h := New(db).Handler()
	call := func(method, path, token string, body any, admin bool) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, path, &buf)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if admin {
			req.Header.Set("X-Admin-Session", adminSess)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	code, dev := call("POST", "/auth/device", "", nil, false)
	if code != 201 {
		t.Fatalf("device %d", code)
	}
	token, user := dev["token"].(string), int64(dev["userId"].(float64))
	if code, out := call("POST", "/inquiries", token, map[string]any{"category": "bug", "body": "책이 안 보여요", "replyEmail": "me@example.com"}, false); code != 201 && code != 200 {
		t.Fatalf("inquiry %d %v", code, out)
	}
	var id int64
	if err = db.QueryRow(ctx, "SELECT id FROM inquiries WHERE user_id=$1", user).Scan(&id); err != nil {
		t.Fatal(err)
	}
	reply := fmt.Sprintf("/admin/inquiries/%d/reply", id)

	// 토큰이 없으면 없는 경로다. 사용자 토큰으로도 안 된다
	if code, _ := call("GET", "/admin/inquiries", "", nil, false); code != 404 {
		t.Fatalf("list without token %d", code)
	}
	if code, _ := call("POST", reply, token, map[string]any{"reply": "x"}, false); code != 404 {
		t.Fatalf("reply with user token %d", code)
	}
	var n int
	_ = db.QueryRow(ctx, "SELECT count(*) FROM inquiries WHERE id=$1 AND reply IS NOT NULL", id).Scan(&n)
	if n != 0 {
		t.Fatalf("reply written without admin token")
	}

	find := func(status string) map[string]any {
		code, out := call("GET", "/admin/inquiries?status="+status, "", nil, true)
		if code != 200 {
			t.Fatalf("list %s %d", status, code)
		}
		for _, it := range out["items"].([]any) {
			if m := it.(map[string]any); int64(m["id"].(float64)) == id {
				return m
			}
		}
		return nil
	}
	open := find("open")
	if open == nil || open["body"] != "책이 안 보여요" || open["userId"] != float64(user) {
		t.Fatalf("open list %v", open)
	}
	if _, has := open["replyEmail"]; has {
		t.Fatalf("reply email must not leave the server")
	}
	if code, _ := call("GET", "/admin/inquiries?status=nope", "", nil, true); code != 400 {
		t.Fatalf("unknown status %d", code)
	}
	for _, bad := range []string{"", "   ", strings.Repeat("가", inquiryBodyMax+1)} {
		if code, _ := call("POST", reply, "", map[string]any{"reply": bad}, true); code != 400 {
			t.Fatalf("bad reply %d", code)
		}
	}
	if code, _ := call("POST", "/admin/inquiries/999999999/reply", "", map[string]any{"reply": "x"}, true); code != 404 {
		t.Fatalf("unknown inquiry %d", code)
	}
	if code, out := call("POST", reply, "", map[string]any{"reply": "  다시 받아 보세요  "}, true); code != 200 || out["status"] != "answered" {
		t.Fatalf("reply %d %v", code, out)
	}
	if find("open") != nil {
		t.Fatalf("answered inquiry still open")
	}
	if a := find("answered"); a == nil || a["reply"] != "다시 받아 보세요" || a["repliedAt"] == nil || a["replyReadAt"] != nil {
		t.Fatalf("answered list %v", a)
	}
	// 사용자 앱에는 새 답변으로 보인다. 읽은 뒤 답을 고치면 다시 새 답변이 된다
	fresh := func() bool {
		_, out := call("GET", "/inquiries", token, nil, false)
		for _, v := range out {
			if items, ok := v.([]any); ok {
				for _, it := range items {
					if m := it.(map[string]any); m["reply"] != nil {
						for _, f := range m {
							if b, ok := f.(bool); ok && b {
								return true
							}
						}
					}
				}
			}
		}
		return false
	}
	if !fresh() {
		t.Fatalf("user should see a new reply")
	}
	call("POST", "/inquiries/read", token, nil, false)
	if fresh() {
		t.Fatalf("reply should be read")
	}
	call("POST", reply, "", map[string]any{"reply": "고친 답"}, true)
	if !fresh() {
		t.Fatalf("edited reply should be new again")
	}
}

// 이용 현황: 토큰 없이는 404, 숫자는 이미 있는 기록을 센 값이고 날짜 표는 14일(없는 날은 0)
func TestAdminOverview(t *testing.T) {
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
	adminSess := adminTestSession(t, "ops")
	h := New(db).Handler()
	get := func(admin bool) (int, map[string]any) {
		req := httptest.NewRequest("GET", "/admin/overview", nil)
		if admin {
			req.Header.Set("X-Admin-Session", adminSess)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	if code, _ := get(false); code != 404 {
		t.Fatalf("without token %d", code)
	}
	code, before := get(true)
	if code != 200 {
		t.Fatalf("overview %d %v", code, before)
	}
	num := func(o map[string]any, k string) int64 { return int64(o["totals"].(map[string]any)[k].(float64)) }
	ex := func(sql string, args ...any) {
		t.Helper()
		if _, err := db.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	// 오늘 가입해 방금 쓴 사람 하나, 40일 전에 가입해 10일 전에 마지막으로 쓴 사람 하나
	var fresh, old int64
	if err = db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&fresh); err != nil {
		t.Fatal(err)
	}
	if err = db.QueryRow(ctx, "INSERT INTO users(created_at,last_seen_at) VALUES(now()-interval '40 days',now()) RETURNING id").Scan(&old); err != nil {
		t.Fatal(err)
	}
	for _, id := range []int64{fresh, old} {
		ex("INSERT INTO auth_identities(provider, subject, user_id) VALUES('kakao', 'member-' || $1::bigint, $1)", id) // 로그인을 마친 사람만 회원으로 센다
	}
	ex("INSERT INTO api_tokens(token_hash,user_id) VALUES(md5(random()::text),$1)", fresh)
	// 한 사람이 기기 둘을 써도 한 사람으로 센다
	ex("INSERT INTO api_tokens(token_hash,user_id) VALUES(md5(random()::text),$1)", fresh)
	ex("INSERT INTO api_tokens(token_hash,user_id,last_used_at) VALUES(md5(random()::text),$1,now()-interval '10 days')", old)
	ex("INSERT INTO inquiries(user_id,category,body) VALUES($1,'bug','x')", fresh)
	_, after := get(true)
	for k, want := range map[string]int64{
		"users": 2, "newToday": 1, "new7d": 1, "new30d": 1, "active1d": 1, "active7d": 1, "active30d": 2, "openInquiries": 1,
		"books": 0, "sessions": 0,
	} {
		if got := num(after, k) - num(before, k); got != want {
			t.Fatalf("%s grew by %d, want %d", k, got, want)
		}
	}
	// 독서 시간이 분으로 딱 떨어지지 않아도 조회가 된다(sum(bigint)은 numeric이라 나누면 소수가 나온다. 운영에서 이 탭이 500이었다, 2026-12-07)
	ex("INSERT INTO sessions(user_id,id,started_at,ended_at,duration_ms,created_at,updated_at,rev) VALUES($1,'s-odd',now(),now(),150001,now(),now(),1)", fresh)
	code, withRead := get(true)
	if code != 200 {
		t.Fatalf("overview with odd reading time %d %v", code, withRead)
	}
	if got := num(withRead, "readMinutes7d") - num(before, "readMinutes7d"); got < 2 || got > 3 {
		t.Fatalf("readMinutes7d grew by %d, want 2 (150001ms, cut to minutes; 3 if earlier leftovers carried over)", got)
	}
	days := after["days"].([]any)
	if len(days) != 14 {
		t.Fatalf("days %d", len(days))
	}
	first := days[0].(map[string]any)
	if first["date"].(string) != time.Now().In(time.FixedZone("KST", 9*3600)).Format("2006-01-02") || first["signups"].(float64) < 1 {
		t.Fatalf("today row %v", first)
	}
	// 개인을 가리키는 값은 내보내지 않는다
	raw, _ := json.Marshal(after)
	for _, bad := range []string{"userId", "email", "nickname", "token"} {
		if strings.Contains(string(raw), bad) {
			t.Fatalf("overview leaks %q", bad)
		}
	}
}
