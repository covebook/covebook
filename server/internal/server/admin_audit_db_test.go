package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

func auditTestDB(t *testing.T) (*pgxpool.Pool, context.Context) {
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
	return db, ctx
}

// 조작 기록: 바꾸는 요청과 로그인 · 로그아웃이 DB에 남고, 비밀 값은 없고, 3년 지난 줄은 지워진다
func TestAdminAuditDB(t *testing.T) {
	db, ctx := auditTestDB(t)
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	t.Setenv("ADMIN_TOKEN", "")
	t.Setenv("ADMIN_TOKENS", "jeonghwan:token-j")
	t.Setenv("ADMIN_USERS", "beomsu:"+adminHash(t, "correct horse", adminMinIters))
	if _, err := db.Exec(ctx, "DELETE FROM admin_audit"); err != nil {
		t.Fatal(err)
	}
	h := New(db).Handler()
	do := func(method, path string, hdr map[string]string, body any) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, path, &buf)
		for k, v := range hdr {
			req.Header.Set(k, v)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	rowsOf := func() []map[string]any {
		_, out := do("GET", "/admin/audit?limit=500", map[string]string{"X-Admin-Token": "token-j"}, nil)
		var rows []map[string]any
		for _, it := range out["items"].([]any) {
			rows = append(rows, it.(map[string]any))
		}
		return rows
	}
	// 등급 변경(대상 번호는 경로, 바뀐 등급은 detail)과 2단계 초기화
	var target int64
	if err := db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&target); err != nil {
		t.Fatal(err)
	}
	tok := map[string]string{"X-Admin-Token": "token-j"}
	if code, _ := do("POST", "/admin/users/"+itoa(int(target))+"/role", tok, map[string]string{"role": "user"}); code != 200 {
		t.Fatalf("role %d", code)
	}
	if code, _ := do("POST", "/admin/users/"+itoa(int(target))+"/totp/reset", tok, nil); code != 200 {
		t.Fatalf("reset %d", code)
	}
	// 읽기와 토큰이 틀린 요청은 남지 않는다
	do("GET", "/admin/overview", tok, nil)
	do("POST", "/admin/users/1/role", map[string]string{"X-Admin-Token": "wrong"}, map[string]string{"role": "admin"})
	// 로그인: 틀린 비밀번호(이름이 설정에 있음) · 모르는 이름 · 성공, 그리고 로그아웃
	if code, _ := do("POST", "/admin/login", nil, map[string]string{"name": "beomsu", "password": "SECRET-WRONG-PW"}); code != 401 {
		t.Fatalf("bad login %d", code)
	}
	if code, _ := do("POST", "/admin/login", nil, map[string]string{"name": "typed-password-here", "password": "x"}); code != 401 {
		t.Fatalf("unknown login %d", code)
	}
	code, out := do("POST", "/admin/login", nil, map[string]string{"name": "beomsu", "password": "correct horse"})
	if code != 200 {
		t.Fatalf("login %d", code)
	}
	session := out["session"].(string)
	if code, _ := do("POST", "/admin/logout", map[string]string{"X-Admin-Session": session}, nil); code != 200 {
		t.Fatalf("logout %d", code)
	}
	rows := rowsOf()
	// 최신순: 로그아웃, 로그인 성공, 모르는 이름 실패, 비밀번호 실패, 초기화, 등급 변경
	want := []struct {
		actor, method, path, detail string
		status                      float64
	}{
		{"beomsu", "POST", "/admin/logout", "", 200},
		{"beomsu", "LOGIN", "/admin/login", "password", 200},
		{"(unknown)", "LOGIN", "/admin/login", "password", 401},
		{"beomsu", "LOGIN", "/admin/login", "password", 401},
		{"jeonghwan", "POST", "/admin/users/" + itoa(int(target)) + "/totp/reset", "reset=false", 200},
		{"jeonghwan", "POST", "/admin/users/" + itoa(int(target)) + "/role", "role=user", 200},
	}
	// /admin/audit 읽기 자체는 GET이라 남지 않는다
	if len(rows) != len(want) {
		t.Fatalf("rows %d: %v", len(rows), rows)
	}
	for i, w := range want {
		g := rows[i]
		if g["actor"] != w.actor || g["method"] != w.method || g["path"] != w.path || g["detail"] != w.detail || g["status"] != w.status {
			t.Fatalf("row %d: got %v want %+v", i, g, w)
		}
	}
	raw, _ := json.Marshal(rows)
	for _, secret := range []string{"SECRET-WRONG-PW", "correct horse", "token-j", "typed-password-here", session} {
		if strings.Contains(string(raw), secret) {
			t.Fatalf("secret %q in audit rows", secret)
		}
	}
	// 조회 상한
	if code, _ := do("GET", "/admin/audit?limit=501", tok, nil); code != 400 {
		t.Fatalf("limit 501 %d", code)
	}
	if code, _ := do("GET", "/admin/audit?limit=0", tok, nil); code != 400 {
		t.Fatalf("limit 0 %d", code)
	}
	if code, _ := do("GET", "/admin/audit", nil, nil); code != 404 {
		t.Fatalf("audit without login %d", code)
	}
	if _, out = do("GET", "/admin/audit?limit=2", tok, nil); len(out["items"].([]any)) != 2 {
		t.Fatalf("limit 2: %v", out)
	}
	// 등급 세션의 사용자 번호: 세션이 가진 번호가 user_id 칸에 남는다. 그 계정이 지워져도 기록은 남는다
	var admin int64
	if err := db.QueryRow(ctx, "INSERT INTO users(role) VALUES('admin') RETURNING id").Scan(&admin); err != nil {
		t.Fatal(err)
	}
	roleSession, err := adminNewSession("user:"+itoa(int(admin)), admin, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if code, _ := do("POST", "/admin/users/"+itoa(int(target))+"/totp/reset", map[string]string{"X-Admin-Session": roleSession}, nil); code != 200 {
		t.Fatalf("reset by role session %d", code)
	}
	var got int64
	if err = db.QueryRow(ctx, "SELECT user_id FROM admin_audit WHERE actor=$1 ORDER BY id DESC LIMIT 1", "user:"+itoa(int(admin))).Scan(&got); err != nil || got != admin {
		t.Fatalf("user_id %d err %v", got, err)
	}
	if _, err = db.Exec(ctx, "DELETE FROM users WHERE id=$1", admin); err != nil {
		t.Fatal(err)
	}
	if err = db.QueryRow(ctx, "SELECT user_id FROM admin_audit WHERE actor=$1 ORDER BY id DESC LIMIT 1", "user:"+itoa(int(admin))).Scan(&got); err != nil || got != admin {
		t.Fatalf("audit lost with the account: %d %v", got, err)
	}
	// 3년 지난 줄만 지운다
	if _, err = db.Exec(ctx, "UPDATE admin_audit SET at = now() - interval '3 years 1 day' WHERE method='LOGIN'"); err != nil {
		t.Fatal(err)
	}
	auditCleaned.at = auditCleaned.at.AddDate(0, 0, -1)
	New(db).adminAuditCleanup(ctx)
	var login, other int
	if err = db.QueryRow(ctx, "SELECT count(*) FILTER (WHERE method='LOGIN'), count(*) FILTER (WHERE method<>'LOGIN') FROM admin_audit").Scan(&login, &other); err != nil || login != 0 || other == 0 {
		t.Fatalf("cleanup left %d login, %d other, %v", login, other, err)
	}
}

// DB에 못 써도 원래 요청은 그대로 처리된다
func TestAdminAuditSurvivesDBFailure(t *testing.T) {
	db, ctx := auditTestDB(t)
	t.Setenv("ADMIN_TOKEN", "")
	t.Setenv("ADMIN_TOKENS", "jeonghwan:token-j")
	s := New(db)
	h := s.Handler()
	var target int64
	if err := db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&target); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(ctx, "ALTER TABLE admin_audit RENAME TO admin_audit_off"); err != nil {
		t.Fatal(err)
	}
	defer db.Exec(ctx, "ALTER TABLE admin_audit_off RENAME TO admin_audit")
	req := httptest.NewRequest("POST", "/admin/users/"+itoa(int(target))+"/totp/reset", nil)
	req.Header.Set("X-Admin-Token", "token-j")
	w := httptest.NewRecorder()
	h.ServeHTTP(w, req)
	if w.Code != 200 {
		t.Fatalf("request blocked by audit failure: %d", w.Code)
	}
}
