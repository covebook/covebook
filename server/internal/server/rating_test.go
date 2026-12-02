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

// 별점 반 개 단위(V24, 2026-12-02)
func TestHalfStar(t *testing.T) {
	f := func(v float64) *float64 { return &v }
	for in, want := range map[float64]float64{3: 3, 3.5: 3.5, 3.7: 3.5, 3.76: 4, 0.5: 0.5, 5: 5} {
		if got := halfStar(f(in)); got == nil || *got != want {
			t.Fatalf("halfStar(%v) = %v, want %v", in, got, want)
		}
	}
	for _, in := range []float64{0, 0.2, 5.3, 9, -1} {
		if got := halfStar(f(in)); got != nil {
			t.Fatalf("halfStar(%v) = %v, want nil", in, *got)
		}
	}
	if halfStar(nil) != nil {
		t.Fatal("nil")
	}
}

// 내 책 · 연도 책장의 반 개 별점이 그대로 오가고, 옛 앱의 정수 · 0.5 간격이 아닌 값은 맞춰 받는다. TEST_DATABASE_URL이 있을 때만
func TestHalfStarSync(t *testing.T) {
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
	t.Setenv("FILE_DIR", t.TempDir())
	t.Setenv("S3_BUCKET", "")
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
	// 다른 시험(연도 책장)이 DB 전체의 책장 수를 센다: 끝나면 이 계정을 지운다
	defer func() {
		if _, err := db.Exec(ctx, "DELETE FROM users WHERE id=(SELECT user_id FROM bookcases WHERE id='bc-2023')"); err != nil {
			t.Errorf("cleanup: %v", err)
		}
	}()
	at := "2026-12-02T12:00:00Z"
	push := map[string]any{
		"editions": []any{map[string]any{"id": "ed1", "title": "책", "source": "manual", "updatedAt": at}, map[string]any{"id": "ed2", "title": "책 둘", "source": "manual", "updatedAt": at}, map[string]any{"id": "ed3", "title": "책 셋", "source": "manual", "updatedAt": at}},
		"books": []any{
			map[string]any{"id": "b1", "editionId": "ed1", "status": "read", "rating": 3.5, "updatedAt": at},
			map[string]any{"id": "b2", "editionId": "ed2", "status": "read", "rating": 4, "updatedAt": at},
			map[string]any{"id": "b3", "editionId": "ed3", "status": "read", "rating": 2.3, "updatedAt": at},
		},
	}
	if status, out := request("POST", "/sync/push", token, push); status != 200 {
		t.Fatalf("push %d %+v", status, out)
	}
	_, out = request("GET", "/sync/pull", token, nil)
	got := map[string]any{}
	for _, v := range out["books"].([]any) {
		b := v.(map[string]any)
		got[b["id"].(string)] = b["rating"]
	}
	if got["b1"] != 3.5 || got["b2"] != 4.0 || got["b3"] != 2.5 {
		t.Fatalf("ratings %+v", got)
	}
	// 0은 별점 없음(앱이 지울 때는 null을 보내지만 옛 값도 받아 준다)
	zero := map[string]any{"books": []any{map[string]any{"id": "b2", "editionId": "ed2", "status": "read", "rating": 0, "updatedAt": "2026-12-02T13:00:00Z"}}}
	if status, out := request("POST", "/sync/push", token, zero); status != 200 {
		t.Fatalf("zero %d %+v", status, out)
	}
	// 연도 책장: 반 개 별점이 그대로 남는다
	cases := map[string]any{"bookcases": []any{map[string]any{"id": "bc-2023", "year": 2023, "createdAt": at, "updatedAt": at, "shelves": []any{}, "placements": []any{}, "drawer": []any{},
		"books": []any{map[string]any{"bookId": "b1", "status": "read", "rating": 4.5}, map[string]any{"bookId": "b2", "status": "read", "rating": 7}}}}}
	if status, out := request("POST", "/sync/push", token, cases); status != 200 {
		t.Fatalf("bookcase push %d %+v", status, out)
	}
	_, out = request("GET", "/sync/pull", token, nil)
	list, _ := out["bookcases"].([]any)
	if len(list) != 1 {
		t.Fatalf("bookcases %+v", out["bookcases"])
	}
	ratings := map[string]any{}
	for _, v := range list[0].(map[string]any)["books"].([]any) {
		b := v.(map[string]any)
		ratings[b["bookId"].(string)] = b["rating"]
	}
	if ratings["b1"] != 4.5 || ratings["b2"] != nil {
		t.Fatalf("bookcase ratings %+v", ratings)
	}
}
