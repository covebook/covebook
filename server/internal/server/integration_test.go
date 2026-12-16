package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"github.com/jackc/pgx/v5/pgxpool"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
)

func TestIntegration(t *testing.T) {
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
	if e = Migrate(ctx, db); e != nil {
		t.Fatal(e)
	}
	t.Setenv("FILE_DIR", t.TempDir())
	t.Setenv("S3_BUCKET", "")
	t.Setenv("YES24_API_KEY", "")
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
			req.Header.Set("Content-Type", "image/png")
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		var out map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	account := func() string {
		status, body := request("POST", "/auth/device", "", nil)
		if status != 201 {
			t.Fatalf("device %d %+v", status, body)
		}
		return body["token"].(string)
	}
	one, two := account(), account()
	if status, _ := request("GET", "/me", "", nil); status != 401 {
		t.Fatalf("unauthorized: %d", status)
	}
	if status, body := request("PUT", "/files/a.png", one, []byte("image")); status != 204 {
		t.Fatalf("upload %d %+v", status, body)
	}
	if status, _ := request("GET", "/files/a.png", two, nil); status != 404 {
		t.Fatalf("cross-user file: %d", status)
	}
	at := "2026-10-01T12:00:00Z"
	body := map[string]any{"editions": []any{map[string]any{"id": "ed1", "title": "Book", "authors": []string{"A", "B"}, "source": "manual", "updatedAt": at}}, "books": []any{map[string]any{"id": "book1", "editionId": "ed1", "status": "reading", "currentPage": 12, "updatedAt": at}}, "bookmarks": []any{map[string]any{"id": "mark1", "myBookId": "book1", "text": "hello", "photoFileId": "a.png", "sessionId": "session1", "savedAt": at, "updatedAt": at}}, "layout": map[string]any{"layoutJson": "{\"shelves\":[]}", "version": 2, "updatedAt": at}}
	if status, out := request("POST", "/sync/push", one, body); status != 200 || out["applied"] != float64(4) {
		t.Fatalf("push %d %+v", status, out)
	}
	seen := map[string]bool{}
	since := 0
	for i := 0; i < 10; i++ {
		status, out := request("GET", fmt.Sprintf("/sync/pull?since=%d&limit=1", since), one, nil)
		if status != 200 {
			t.Fatalf("pull %d %+v", status, out)
		}
		for _, key := range []string{"editions", "books", "bookmarks"} {
			for _, v := range out[key].([]any) {
				item := v.(map[string]any)
				seen[item["id"].(string)] = true
				// V9: 갈피의 독서 기록 연결·아껴둔 때가 그대로 돌아온다
				if item["id"] == "mark1" && (item["sessionId"] != "session1" || item["savedAt"] == nil) {
					t.Fatalf("bookmark V9 fields %+v", item)
				}
			}
		}
		if out["layout"] != nil {
			seen["layout"] = true
		}
		since = int(out["rev"].(float64))
		if !out["more"].(bool) {
			break
		}
	}
	for _, key := range []string{"ed1", "book1", "mark1", "layout"} {
		if !seen[key] {
			t.Fatalf("missing %s in pages: %v", key, seen)
		}
	}
	if status, out := request("GET", "/sync/pull", two, nil); status != 200 || len(out["books"].([]any)) != 0 {
		t.Fatalf("cross-user sync %d %+v", status, out)
	}
	stale := map[string]any{"books": []any{map[string]any{"id": "book1", "editionId": "ed1", "status": "read", "updatedAt": "2026-01-01T00:00:00Z"}}}
	if status, out := request("POST", "/sync/push", one, stale); status != 200 || len(out["skipped"].([]any)) != 1 {
		t.Fatalf("stale %d %+v", status, out)
	}
	invalid := map[string]any{"editions": []any{map[string]any{"id": "rollback", "title": "temp", "source": "manual", "updatedAt": at}}, "books": []any{map[string]any{"id": "bad", "editionId": "missing", "status": "read", "updatedAt": at}}}
	if status, out := request("POST", "/sync/push", one, invalid); status != 409 {
		t.Fatalf("missing reference %d %+v", status, out)
	}
	if _, out := request("GET", "/sync/pull", one, nil); len(out["editions"].([]any)) != 1 {
		t.Fatalf("transaction not rolled back %+v", out)
	}
	// V19 긴 감상: 제목 없이도 저장되고, 받기에 늘 'essays' 목록이 있다(앱이 감상을 아는 서버인지 이것으로 안다)
	essay := map[string]any{"essays": []any{map[string]any{"id": "essay1", "myBookId": "book1", "body": "긴 감상 본문", "createdAt": at, "updatedAt": at}}}
	if status, out := request("POST", "/sync/push", one, essay); status != 200 || out["applied"] != float64(1) {
		t.Fatalf("essay push %d %+v", status, out)
	}
	if _, out := request("GET", "/sync/pull", one, nil); len(out["essays"].([]any)) != 1 || out["essays"].([]any)[0].(map[string]any)["body"] != "긴 감상 본문" || out["essays"].([]any)[0].(map[string]any)["title"] != nil {
		t.Fatalf("essay pull %+v", out["essays"])
	}
	if _, out := request("GET", "/sync/pull", two, nil); out["essays"] == nil || len(out["essays"].([]any)) != 0 {
		t.Fatalf("essay list must exist and be per user %+v", out["essays"])
	}
	orphan := map[string]any{"essays": []any{map[string]any{"id": "essay2", "myBookId": "missing", "body": "x", "updatedAt": at}}}
	if status, out := request("POST", "/sync/push", one, orphan); status != 409 {
		t.Fatalf("essay missing book %d %+v", status, out)
	}
	// V21 책 태그(text[]) · 감상 사진(jsonb): 보낸 그대로 받고, 빈 목록 · 없는 칸은 null
	tagged := map[string]any{
		"books":  []any{map[string]any{"id": "book_tags", "editionId": "ed1", "status": "reading", "tags": []any{"소설", "다시 읽기"}, "updatedAt": at}},
		"essays": []any{map[string]any{"id": "essay_photo", "myBookId": "book_tags", "body": "사진 감상", "photos": []any{map[string]any{"fileId": "essay_a.jpg", "ratio": 0.75}, map[string]any{"fileId": "essay_b.png"}}, "updatedAt": at}},
	}
	// 감상 사진도 서버에 있는 사진만 쓴다(files_gc.go: 없으면 missing_files로 다시 올리게 한다)
	if status, out := request("POST", "/sync/push", one, tagged); status != 409 || fmt.Sprint(out["error"].(map[string]any)["files"]) != "[essay_a.jpg essay_b.png]" {
		t.Fatalf("photos before upload %d %+v", status, out)
	}
	for _, id := range []string{"essay_a.jpg", "essay_b.png"} {
		if status, body := request("PUT", "/files/"+id, one, []byte("image")); status != 204 {
			t.Fatalf("essay photo upload %d %+v", status, body)
		}
	}
	if status, out := request("POST", "/sync/push", one, tagged); status != 200 || out["applied"] != float64(2) {
		t.Fatalf("tags/photos push %d %+v", status, out)
	}
	if _, out := request("GET", "/sync/pull", one, nil); true {
		var book, photoEssay, plain map[string]any
		for _, x := range out["books"].([]any) {
			if m := x.(map[string]any); m["id"] == "book_tags" {
				book = m
			}
		}
		for _, x := range out["essays"].([]any) {
			switch m := x.(map[string]any); m["id"] {
			case "essay_photo":
				photoEssay = m
			case "essay1":
				plain = m
			}
		}
		if book == nil || fmt.Sprint(book["tags"]) != "[소설 다시 읽기]" {
			t.Fatalf("tags pull %+v", book)
		}
		if photoEssay == nil || fmt.Sprint(photoEssay["photos"]) != "[map[fileId:essay_a.jpg ratio:0.75] map[fileId:essay_b.png]]" {
			t.Fatalf("photos pull %+v", photoEssay)
		}
		if plain == nil || plain["photos"] != nil {
			t.Fatalf("essay without photos must be null %+v", plain)
		}
	}
	// V22 문의: 하루(한국 시간 0시 기준) 3개까지, 사람마다 따로 센다
	if status, out := request("GET", "/inquiries/today", one, nil); status != 200 || out["used"] != float64(0) || out["limit"] != float64(3) || out["resetAt"] == nil {
		t.Fatalf("inquiry today %d %+v", status, out)
	}
	for i := 1; i <= 3; i++ {
		status, out := request("POST", "/inquiries", one, map[string]any{"category": "bug", "body": fmt.Sprintf("문의 %d", i), "replyEmail": "reader@example.com", "appVersion": "0.2.0", "platform": "android", "osVersion": "16"})
		if status != 201 || out["used"] != float64(i) {
			t.Fatalf("inquiry %d: %d %+v", i, status, out)
		}
	}
	// 응답을 잃고 다시 보낸 같은 글은 새로 남지 않는다(한도를 다 쓴 뒤여도 받은 것으로 답한다)
	if status, out := request("POST", "/inquiries", one, map[string]any{"category": "bug", "body": "문의 3"}); status != 201 || out["used"] != float64(3) {
		t.Fatalf("resent inquiry %d %+v", status, out)
	}
	if status, out := request("POST", "/inquiries", one, map[string]any{"category": "bug", "body": "네 번째"}); status != 429 || out["error"].(map[string]any)["code"] != "inquiry_limit" {
		t.Fatalf("4th inquiry must be refused %d %+v", status, out)
	}
	if status, out := request("GET", "/inquiries/today", one, nil); status != 200 || out["used"] != float64(3) {
		t.Fatalf("inquiry today after 3 %d %+v", status, out)
	}
	if status, _ := request("POST", "/inquiries", two, map[string]any{"category": "idea", "body": "다른 사람은 따로"}); status != 201 {
		t.Fatalf("other user inquiry %d", status)
	}
	if status, _ := request("POST", "/inquiries", two, map[string]any{"category": "money", "body": "x"}); status != 400 {
		t.Fatalf("unknown category %d", status)
	}
	if status, _ := request("POST", "/inquiries", "", map[string]any{"category": "bug", "body": "x"}); status != 401 {
		t.Fatalf("inquiry needs login %d", status)
	}
	// V23 답장: 운영자가 DB에 답을 적으면 앱이 '새 답변'으로 받고, 문의하기를 열면 읽음
	if _, err := db.Exec(context.Background(), "UPDATE inquiries SET reply='다크 모드는 준비하고 있어요', replied_at=now(), status='answered' WHERE body='문의 1'"); err != nil {
		t.Fatal(err)
	}
	if status, out := request("GET", "/inquiries", one, nil); status != 200 || out["unread"] != float64(1) || len(out["items"].([]any)) != 3 {
		t.Fatalf("my inquiries %d %+v", status, out)
	} else {
		var answered map[string]any
		for _, x := range out["items"].([]any) {
			if m := x.(map[string]any); m["body"] == "문의 1" {
				answered = m
			}
		}
		if answered == nil || answered["reply"] != "다크 모드는 준비하고 있어요" || answered["unread"] != true || answered["status"] != "answered" {
			t.Fatalf("answered inquiry %+v", answered)
		}
	}
	if status, _ := request("POST", "/inquiries/read", one, nil); status != 200 {
		t.Fatalf("read replies %d", status)
	}
	if _, out := request("GET", "/inquiries", one, nil); out["unread"] != float64(0) {
		t.Fatalf("replies must be read %+v", out)
	}
	if _, out := request("GET", "/inquiries", two, nil); len(out["items"].([]any)) != 1 || out["unread"] != float64(0) {
		t.Fatalf("other user's inquiries %+v", out)
	}
	badTags := map[string]any{"books": []any{map[string]any{"id": "book_tags", "editionId": "ed1", "status": "reading", "tags": []any{""}, "updatedAt": at}}}
	if status, out := request("POST", "/sync/push", one, badTags); status != 200 || out["applied"] != float64(0) || fmt.Sprint(rejectedIDs(out)) != "[books:book_tags]" {
		t.Fatalf("empty tag name must be rejected %d %+v", status, out)
	}

	extended := map[string]any{
		"bindings": []any{map[string]any{"id": "binding1", "myBookId": "book1", "spineColor": "#abcdef", "motif": "leaf", "material": "linen", "coverArtId": "cover1", "source": "custom", "status": "ready", "seed": 12, "updatedAt": at}},
		"rounds":   []any{map[string]any{"id": "round1", "myBookId": "book1", "index": 1, "startedAt": "2026-10-01", "paused": false, "updatedAt": at}},
		"sessions": []any{map[string]any{"id": "session1", "myBookId": "book1", "roundId": "round1", "startedAt": at, "endedAt": "2026-10-01T12:01:00Z", "durationMs": 60000, "startPage": 1, "pagesRead": 3, "updatedAt": at}},
	}
	if status, out := request("POST", "/sync/push", one, extended); status != 200 || out["applied"] != float64(3) {
		t.Fatalf("extended push %d %+v", status, out)
	}
	if status, out := request("GET", "/sync/pull", one, nil); status != 200 {
		t.Fatalf("extended pull %d %+v", status, out)
	} else {
		edition := out["editions"].([]any)[0].(map[string]any)
		authors := edition["authors"].([]any)
		if len(authors) != 2 || authors[0] != "A" || authors[1] != "B" {
			t.Fatalf("authors: %v", authors)
		}
		binding := out["bindings"].([]any)[0].(map[string]any)
		if binding["material"] != "linen" || binding["coverArtId"] != "cover1" {
			t.Fatalf("binding %+v", binding)
		}
		round := out["rounds"].([]any)[0].(map[string]any)
		if round["startedAt"] != "2026-10-01" {
			t.Fatalf("round %+v", round)
		}
		session := out["sessions"].([]any)[0].(map[string]any)
		if session["durationMs"] != float64(60000) || session["startPage"] != float64(1) || session["pagesRead"] != float64(3) {
			t.Fatalf("session %+v", session)
		}
	}
	deleted := map[string]any{"bookmarks": []any{map[string]any{"id": "mark1", "deleted": true, "updatedAt": "2026-10-02T12:00:00Z"}}}
	if status, out := request("POST", "/sync/push", one, deleted); status != 200 || out["applied"] != float64(1) {
		t.Fatalf("delete %d %+v", status, out)
	}
	if status, out := request("GET", "/sync/pull", one, nil); status != 200 || out["bookmarks"].([]any)[0].(map[string]any)["deleted"] != true {
		t.Fatalf("tombstone %d %+v", status, out)
	}
	if status, out := request("GET", "/books/9790000000018", "", nil); status != 200 || out["thicknessClass"] != "thin" {
		t.Fatalf("mock book %d %+v", status, out)
	}
	if status, out := request("POST", "/auth/kakao/start", one, map[string]string{"returnUrl": "chaekjang://auth/kakao"}); status != http.StatusServiceUnavailable || out["error"].(map[string]any)["code"] != "not_configured" {
		t.Fatalf("kakao %d %+v", status, out)
	}
}
