package server

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 관리자가 AI로 책 목록 읽기를 켜고 끄기, 한 사람의 이메일 전체 보기. 둘 다 조작 기록에 남는다
func TestAdminAISwitchAndEmail(t *testing.T) {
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
	if _, err = db.Exec(ctx, "DELETE FROM app_settings WHERE name='ai_import'"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = db.Exec(context.Background(), "DELETE FROM app_settings WHERE name='ai_import'") })
	resetAdminLogin()
	sess := adminTestSession(t, "ops")
	t.Setenv("LLM_KEYS", "gemini:test-key")
	t.Setenv("GEMINI_MODEL", "test-model")
	on := New(db).Handler()
	t.Setenv("LLM_KEYS", "")
	off := New(db).Handler()
	t.Setenv("LLM_KEYS", "openai:test-key")
	t.Setenv("OPENAI_MODEL", "test-model")
	other := New(db).Handler() // 처리방침에 적은 Google 키가 아니면 쓰지 않는다
	type answer struct {
		code int
		out  map[string]any
		raw  string
	}
	call := func(h http.Handler, method, path, body string, admin bool) answer {
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		if admin {
			req.Header.Set("X-Admin-Session", sess)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		a := answer{code: w.Code, out: map[string]any{}, raw: w.Body.String()}
		_ = json.Unmarshal(w.Body.Bytes(), &a.out)
		return a
	}
	keys := func(h http.Handler) any {
		return call(h, "GET", "/healthz", "", false).out["llmKeys"]
	}
	if a, b, c := keys(on), keys(off), keys(other); a != 1.0 || b != 0.0 || c != 0.0 {
		t.Fatalf("처음에는 키가 있으면 켜짐: %v %v %v", a, b, c)
	}
	// 로그인하지 않으면 없는 경로, 값이 없으면 400
	if a := call(on, "POST", "/admin/ai", `{"enabled":false}`, false); a.code != 404 {
		t.Fatalf("로그인 없이: %d", a.code)
	}
	if a := call(on, "POST", "/admin/ai", `{}`, true); a.code != 400 {
		t.Fatalf("값 없음: %d", a.code)
	}
	if a := call(on, "POST", "/admin/ai", `{"enabled":false}`, true); a.code != 200 || a.out["enabled"] != false || a.out["connected"] != true || a.out["updatedBy"] != "ops" {
		t.Fatalf("끄기: %d %v", a.code, a.raw)
	}
	if k := keys(on); k != 0.0 {
		t.Fatalf("끄면 바로 0: %v", k)
	}
	ai, _ := call(on, "GET", "/admin/system", "", true).out["ai"].(map[string]any)
	if ai["enabled"] != false || ai["connected"] != true || ai["updatedAt"] == nil {
		t.Fatalf("서버 상태: %v", ai)
	}
	if a := call(on, "POST", "/admin/ai", `{"enabled":true}`, true); a.code != 200 || keys(on) != 1.0 {
		t.Fatalf("켜기: %d %v", a.code, a.raw)
	}
	// 키가 없는 서버는 켜도 쓰이지 않는다
	if a := call(off, "POST", "/admin/ai", `{"enabled":true}`, true); a.out["connected"] != false || keys(off) != 0.0 {
		t.Fatalf("키 없음: %v", a.raw)
	}

	// 이메일 전체 보기
	var id int64
	if err = db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&id); err != nil {
		t.Fatal(err)
	}
	path := fmt.Sprintf("/admin/users/%d/email", id)
	if a := call(on, "POST", path, "", true); a.code != 404 {
		t.Fatalf("연결한 로그인이 없음: %d", a.code)
	}
	if _, err = db.Exec(ctx, "INSERT INTO auth_identities(provider,subject,user_id,email) VALUES('google',$1,$2,'Reader.Kim@example.com'),('kakao',$1,$2,NULL)", fmt.Sprintf("email-%d", id), id); err != nil {
		t.Fatal(err)
	}
	if a := call(on, "POST", path, "", false); a.code != 404 || strings.Contains(a.raw, "Reader") {
		t.Fatalf("로그인 없이 이메일: %d %s", a.code, a.raw)
	}
	a := call(on, "POST", path, "", true)
	if a.code != 200 || !strings.Contains(a.raw, "Reader.Kim@example.com") || len(a.out["logins"].([]any)) != 2 {
		t.Fatalf("이메일 전체: %d %s", a.code, a.raw)
	}
	// 조작 기록: 누가 봤는지만 남고 주소는 남지 않는다
	var seen, leaked, turned int
	if err = db.QueryRow(ctx, `SELECT count(*) FILTER (WHERE path=$1 AND actor='ops' AND status=200), count(*) FILTER (WHERE detail ILIKE '%reader%' OR path ILIKE '%reader%'),
		count(*) FILTER (WHERE path='/admin/ai' AND detail IN ('ai=on','ai=off')) FROM admin_audit`, path).Scan(&seen, &leaked, &turned); err != nil || seen != 1 || leaked != 0 || turned < 3 {
		t.Fatalf("조작 기록: 봄 %d, 주소 %d, 켜고 끔 %d, %v", seen, leaked, turned, err)
	}
}
