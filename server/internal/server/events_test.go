package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 화면 기록: 정해진 모양의 이름만 저장하고, 운영자는 합계만 본다
func TestEvents(t *testing.T) {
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
	t.Setenv("ADMIN_TOKEN", "admin-secret")
	if _, err = db.Exec(ctx, "DELETE FROM events"); err != nil {
		t.Fatal(err)
	}
	s := New(db)
	h := s.Handler()
	call := func(method, path, token string, admin bool, body any) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, path, &buf)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if admin {
			req.Header.Set("X-Admin-Token", "admin-secret")
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	account := func() (string, int64) {
		code, out := call("POST", "/auth/device", "", false, nil)
		if code != 201 {
			t.Fatalf("device %d", code)
		}
		return out["token"].(string), int64(out["userId"].(float64))
	}
	ev := func(names ...any) map[string]any {
		list := []any{}
		for _, n := range names {
			list = append(list, map[string]any{"name": n, "agoSec": 5})
		}
		return map[string]any{"events": list}
	}
	a, aID := account()
	b, _ := account()
	if code, _ := call("POST", "/events", "", false, ev("/book")); code != 401 {
		t.Fatalf("without login %d", code)
	}
	// 모르는 모양(내용이 섞인 이름, 대문자, 너무 긴 것)은 버리고 나머지만 저장한다
	code, out := call("POST", "/events", a, false, ev("/book", "/book", "tab/home", "/book/어린 왕자", "/search?q=secret", "/Book", "tab/home/x", "/a/b/c/d/e", "", "/me/plans"))
	if code != 200 || out["saved"].(float64) != 4 {
		t.Fatalf("save %d %v", code, out)
	}
	if code, out := call("POST", "/events", b, false, ev("/book")); code != 200 || out["saved"].(float64) != 1 {
		t.Fatalf("save b %d %v", code, out)
	}
	// 시각이 이상한 것과 너무 큰 묶음은 받지 않는다
	if code, out := call("POST", "/events", a, false, map[string]any{"events": []any{map[string]any{"name": "/book", "agoSec": -1}, map[string]any{"name": "/book", "agoSec": eventsMaxAgo + 1}}}); code != 200 || out["saved"].(float64) != 0 {
		t.Fatalf("bad time %d %v", code, out)
	}
	big := make([]any, eventsPerRequest+1)
	for i := range big {
		big[i] = "/book"
	}
	if code, _ := call("POST", "/events", a, false, ev(big...)); code != 400 {
		t.Fatalf("too many %d", code)
	}
	if code, _ := call("GET", "/admin/events", "", false, nil); code != 404 {
		t.Fatalf("admin without login %d", code)
	}
	if code, _ := call("GET", "/admin/events?days=0", "", true, nil); code != 400 {
		t.Fatalf("days=0 %d", code)
	}
	code, out = call("GET", "/admin/events", "", true, nil)
	items := out["items"].([]any)
	first := items[0].(map[string]any)
	if code != 200 || out["users"].(float64) != 2 || len(items) != 3 || first["name"] != "/book" || first["views"].(float64) != 3 || first["users"].(float64) != 2 {
		t.Fatalf("admin events %d %v", code, out)
	}
	// 하루 상한: 남는 자리만큼만 들어간다
	if _, err = db.Exec(ctx, "INSERT INTO events(user_id,name) SELECT $1, '/book' FROM generate_series(1,$2)", aID, eventsPerDay-4-2); err != nil {
		t.Fatal(err)
	}
	if code, out := call("POST", "/events", a, false, ev("/me", "/me", "/me", "/me", "/me")); code != 200 || out["saved"].(float64) != 2 {
		t.Fatalf("daily cap %d %v", code, out)
	}
	// 시각을 24시간 전으로 말해도 상한을 피하지 못한다(상한은 서버가 받은 시각으로 센다, V32)
	if code, out := call("POST", "/events", a, false, map[string]any{"events": []any{map[string]any{"name": "/me", "agoSec": eventsMaxAgo}}}); code != 200 || out["saved"].(float64) != 0 {
		t.Fatalf("backdated past cap %d %v", code, out)
	}
	// 90일 지난 줄은 지운다
	if _, err = db.Exec(ctx, "UPDATE events SET at = now() - interval '91 days' WHERE user_id=$1 AND name='/me'", aID); err != nil {
		t.Fatal(err)
	}
	eventsCleaned.at = eventsCleaned.at.AddDate(0, 0, -1)
	s.eventsCleanup(ctx)
	var old, kept int
	if err = db.QueryRow(ctx, "SELECT count(*) FILTER (WHERE name='/me'), count(*) FROM events WHERE user_id=$1", aID).Scan(&old, &kept); err != nil || old != 0 || kept == 0 {
		t.Fatalf("cleanup left %d old, %d kept, %v", old, kept, err)
	}
	// 계정을 지우면 기록도 지워진다
	if _, err = db.Exec(ctx, "DELETE FROM users WHERE id=$1", aID); err != nil {
		t.Fatal(err)
	}
	if err = db.QueryRow(ctx, "SELECT count(*) FROM events WHERE user_id=$1", aID).Scan(&kept); err != nil || kept != 0 {
		t.Fatalf("events survived the account: %d %v", kept, err)
	}
}
