package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 기록 한도(2026-12-02): 안내 글 · 글 칸 한도 고르기
func TestLimitMessages(t *testing.T) {
	for n, want := range map[int64]string{0: "0", 999: "999", 1000: "1,000", 150000: "150,000", 5368709120: "5,368,709,120"} {
		if got := comma(n); got != want {
			t.Fatalf("comma(%d) = %s", n, got)
		}
	}
	var marks kind
	for _, k := range kinds {
		if k.name == "bookmarks" {
			marks = k
		}
	}
	if l := textLimitOf(marks, field{json: "text"}); l.max != 10000 {
		t.Fatalf("bookmark text %+v", l)
	}
	if l := textLimitOf(marks, field{json: "photoFileId"}); l.max != textMaxDefault {
		t.Fatalf("default %+v", l)
	}
	if got := tooMany(kindMax["bookmarks"]).Error(); got != "갈피는 150,000개까지 남길 수 있어요. 지운 뒤 다시 동기화해 주세요." {
		t.Fatalf("message %s", got)
	}
	if got := tooLong(textMax["essays.body"]).Error(); got != "감상은 40,000자까지 저장할 수 있어요. 줄인 뒤 다시 동기화해 주세요." {
		t.Fatalf("message %s", got)
	}
	for _, k := range kinds {
		if _, ok := kindMax[k.name]; !ok {
			t.Fatalf("%s has no count limit", k.name)
		}
	}
}

// 글 길이 · 개수 · 사진 저장 공간 한도를 실제 요청으로. TEST_DATABASE_URL(버려도 되는 DB)이 있을 때만
func TestLimitsIntegration(t *testing.T) {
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
		switch b := body.(type) {
		case nil:
		case []byte:
			data = b
		default:
			data, _ = json.Marshal(body)
		}
		req := httptest.NewRequest(method, path, bytes.NewReader(data))
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if method == "PUT" {
			req.Header.Set("Content-Type", "image/jpeg")
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		var out map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	errCode := func(out map[string]any) string {
		if e, ok := out["error"].(map[string]any); ok {
			return fmt.Sprint(e["code"])
		}
		return ""
	}
	status, out := request("POST", "/auth/device", "", nil)
	if status != 201 {
		t.Fatalf("device %d %+v", status, out)
	}
	token := out["token"].(string)
	at := "2026-12-02T12:00:00Z"
	base := map[string]any{"editions": []any{map[string]any{"id": "ed1", "title": "책", "source": "manual", "updatedAt": at}}, "books": []any{map[string]any{"id": "b1", "editionId": "ed1", "status": "reading", "updatedAt": at}}}
	if status, out := request("POST", "/sync/push", token, base); status != 200 {
		t.Fatalf("base %d %+v", status, out)
	}
	mark := func(id, text string) map[string]any {
		return map[string]any{"id": id, "myBookId": "b1", "text": text, "updatedAt": at}
	}

	// 글 길이: 갈피 글 10,000자까지(코드 포인트)
	if status, out := request("POST", "/sync/push", token, map[string]any{"bookmarks": []any{mark("m0", strings.Repeat("가", 10000))}}); status != 200 {
		t.Fatalf("10000 runes %d %+v", status, out)
	}
	if status, out := request("POST", "/sync/push", token, map[string]any{"bookmarks": []any{mark("m1", strings.Repeat("가", 10001))}}); status != 400 || errCode(out) != "too_long" {
		t.Fatalf("too long %d %+v", status, out)
	}
	long := map[string]any{"editions": []any{map[string]any{"id": "ed2", "title": strings.Repeat("a", textMaxDefault+1), "source": "manual", "updatedAt": at}}}
	if status, out := request("POST", "/sync/push", token, long); status != 400 || errCode(out) != "too_long" {
		t.Fatalf("default text limit %d %+v", status, out)
	}

	// 개수: 한도를 3으로 줄여 본다(m0 하나가 있다)
	old := kindMax["bookmarks"]
	kindMax["bookmarks"] = countLimit{3, old.topic, old.unit}
	defer func() { kindMax["bookmarks"] = old }()
	if status, out := request("POST", "/sync/push", token, map[string]any{"bookmarks": []any{mark("m2", "둘"), mark("m3", "셋")}}); status != 200 {
		t.Fatalf("up to limit %d %+v", status, out)
	}
	status, out = request("POST", "/sync/push", token, map[string]any{"bookmarks": []any{mark("m4", "넷")}})
	if status != 422 || errCode(out) != "limit" {
		t.Fatalf("over limit %d %+v", status, out)
	}
	// 한도에서도 고치기 · 지우기는 된다, 지우면 다시 남길 수 있다
	later := "2026-12-02T13:00:00Z"
	edit := mark("m2", "고친 둘")
	edit["updatedAt"] = later
	if status, out := request("POST", "/sync/push", token, map[string]any{"bookmarks": []any{edit}}); status != 200 || out["applied"] != float64(1) {
		t.Fatalf("edit at limit %d %+v", status, out)
	}
	if status, out := request("POST", "/sync/push", token, map[string]any{"bookmarks": []any{map[string]any{"id": "m3", "deleted": true, "updatedAt": later}}}); status != 200 {
		t.Fatalf("delete at limit %d %+v", status, out)
	}
	if status, out := request("POST", "/sync/push", token, map[string]any{"bookmarks": []any{mark("m4", "넷")}}); status != 200 {
		t.Fatalf("after delete %d %+v", status, out)
	}
	// 한도를 더 줄여 이미 넘은 계정이 돼도 고치기는 된다
	kindMax["bookmarks"] = countLimit{1, old.topic, old.unit}
	edit["updatedAt"] = "2026-12-02T14:00:00Z"
	if status, out := request("POST", "/sync/push", token, map[string]any{"bookmarks": []any{edit}}); status != 200 {
		t.Fatalf("edit over limit %d %+v", status, out)
	}

	// 사진 저장 공간: 합계 10바이트로 줄여 본다
	oldQuota := fileQuotaBytes
	fileQuotaBytes = 10
	defer func() { fileQuotaBytes = oldQuota }()
	if status, out := request("PUT", "/files/a.jpg", token, []byte("123456")); status != 204 {
		t.Fatalf("first file %d %+v", status, out)
	}
	if status, out := request("PUT", "/files/b.jpg", token, []byte("123456")); status != 413 || errCode(out) != "storage_full" {
		t.Fatalf("over quota %d %+v", status, out)
	}
	// 같은 이름으로 다시 올리면 덮어쓰니 그 파일은 빼고 센다
	if status, out := request("PUT", "/files/a.jpg", token, []byte("1234567890")); status != 204 {
		t.Fatalf("replace %d %+v", status, out)
	}
	if status, out := request("PUT", "/files/c.jpg", token, []byte("1")); status != 413 || errCode(out) != "storage_full" {
		t.Fatalf("full %d %+v", status, out)
	}
}
