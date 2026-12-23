package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 관리자가 AI로 책 목록 읽기를 켜고 끄기. 조작 기록에 남는다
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

	// 조작 기록에 켜고 끈 것이 남는다
	var turned int
	if err = db.QueryRow(ctx, "SELECT count(*) FROM admin_audit WHERE path='/admin/ai' AND detail IN ('ai=on','ai=off')").Scan(&turned); err != nil || turned < 3 {
		t.Fatalf("조작 기록: 켜고 끔 %d, %v", turned, err)
	}
}
