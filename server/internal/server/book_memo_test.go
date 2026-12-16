package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 책 메모(V36, 2026-12-16): 글이 그대로 오가고, 이 칸을 모르는 옛 앱이 책을 고쳐 보내도 남고, 빈 글을 보내면 지우고, 너무 길면 거절한다
func TestBookMemoSync(t *testing.T) {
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
		b := map[string]any{"id": "memo1", "editionId": "memoed1", "status": "reading", "updatedAt": at}
		for k, v := range extra {
			b[k] = v
		}
		return map[string]any{"editions": []any{map[string]any{"id": "memoed1", "title": "책", "source": "manual", "updatedAt": at}}, "books": []any{b}}
	}
	pulled := func() map[string]any {
		t.Helper()
		_, out := request("GET", "/sync/pull", token, nil)
		for _, x := range out["books"].([]any) {
			if m := x.(map[string]any); m["id"] == "memo1" {
				return m
			}
		}
		t.Fatal("no book")
		return nil
	}
	push := func(at string, extra map[string]any) (int, map[string]any) {
		t.Helper()
		return request("POST", "/sync/push", token, book(at, extra))
	}
	memo := "싱클레어: 화자\n데미안: 전학생"
	if status, out := push("2026-12-16T10:00:00Z", map[string]any{"memo": memo}); status != 200 {
		t.Fatalf("push %d %+v", status, out)
	}
	if b := pulled(); b["memo"] != memo {
		t.Fatalf("pull %+v", b)
	}
	// 옛 앱: 칸을 보내지 않는다. 별점만 바뀌고 메모는 남는다
	if status, out := push("2026-12-16T11:00:00Z", map[string]any{"rating": 4.0}); status != 200 {
		t.Fatalf("push old app %d %+v", status, out)
	}
	if b := pulled(); b["memo"] != memo || b["rating"] != 4.0 {
		t.Fatalf("old app erased the memo %+v", b)
	}
	// 지움은 빈 글
	if status, out := push("2026-12-16T12:00:00Z", map[string]any{"memo": ""}); status != 200 {
		t.Fatalf("push clear %d %+v", status, out)
	}
	if b := pulled(); b["memo"] != "" {
		t.Fatalf("clear %+v", b)
	}
	if status, _ := push("2026-12-16T13:00:00Z", map[string]any{"memo": strings.Repeat("가", 10001)}); status != 400 {
		t.Fatalf("too long %d", status)
	}
	if _, err := db.Exec(ctx, "DELETE FROM users WHERE id=(SELECT user_id FROM my_books WHERE id='memo1' ORDER BY updated_at DESC LIMIT 1)"); err != nil {
		t.Errorf("cleanup: %v", err)
	}
}
