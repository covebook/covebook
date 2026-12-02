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

// 책장에서 고친 책 크기(V25, 2026-12-02): 높이 · 두께 mm가 그대로 오가고, 말이 안 되는 값은 비우고, 지우면(null) 다른 기기도 비운다
func TestShelfSizeSync(t *testing.T) {
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set TEST_DATABASE_URL to a disposable PostgreSQL database")
	}
	ctx := context.Background()
	db, e := pgxpool.New(ctx, dsn)
	if e != nil {
		t.Fatal(e)
	}
	defer db.Close()
	if e = Migrate(ctx, db); e != nil {
		t.Fatal(e)
	}
	h := New(db).Handler()
	request := func(method, path, token string, body any) (int, map[string]any) {
		t.Helper()
		var data []byte
		if body != nil {
			data, _ = json.Marshal(body)
		}
		req := httptest.NewRequest(method, path, bytes.NewReader(data))
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		var out map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	status, out := request("POST", "/auth/device", "", nil)
	if status != 201 {
		t.Fatalf("device %d %+v", status, out)
	}
	token := out["token"].(string)
	book := func(at string, extra map[string]any) map[string]any {
		b := map[string]any{"id": "b1", "editionId": "ed1", "status": "reading", "updatedAt": at}
		for k, v := range extra {
			b[k] = v
		}
		return map[string]any{"editions": []any{map[string]any{"id": "ed1", "title": "책", "source": "manual", "updatedAt": at}}, "books": []any{b}}
	}
	pulled := func() map[string]any {
		t.Helper()
		_, out := request("GET", "/sync/pull", token, nil)
		for _, x := range out["books"].([]any) {
			if m := x.(map[string]any); m["id"] == "b1" {
				return m
			}
		}
		t.Fatal("no book")
		return nil
	}
	if status, out := request("POST", "/sync/push", token, book("2026-12-02T10:00:00Z", map[string]any{"shelfHeightMm": 196.0, "shelfThickMm": 31.0})); status != 200 {
		t.Fatalf("push %d %+v", status, out)
	}
	if b := pulled(); b["shelfHeightMm"] != 196.0 || b["shelfThickMm"] != 31.0 {
		t.Fatalf("pull %+v", b)
	}
	// 말이 안 되는 값은 비운다
	if status, out := request("POST", "/sync/push", token, book("2026-12-02T11:00:00Z", map[string]any{"shelfHeightMm": 5000.0, "shelfThickMm": 0.0})); status != 200 {
		t.Fatalf("push bad %d %+v", status, out)
	}
	if b := pulled(); b["shelfHeightMm"] != nil || b["shelfThickMm"] != nil {
		t.Fatalf("bad values kept %+v", b)
	}
	// 원래 크기로(칸 없음 = null): 받는 쪽도 칸이 있고 값이 null이라 기기 값을 지운다
	if status, out := request("POST", "/sync/push", token, book("2026-12-02T12:00:00Z", nil)); status != 200 {
		t.Fatalf("push reset %d %+v", status, out)
	}
	b := pulled()
	if _, ok := b["shelfHeightMm"]; !ok || b["shelfHeightMm"] != nil {
		t.Fatalf("reset %+v", b)
	}
	if _, err := db.Exec(ctx, "DELETE FROM users WHERE id=(SELECT user_id FROM my_books WHERE id='b1' AND shelf_height_mm IS NULL ORDER BY updated_at DESC LIMIT 1)"); err != nil {
		t.Errorf("cleanup: %v", err)
	}
}
