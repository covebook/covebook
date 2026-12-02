package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"reflect"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 기록을 지우거나 사진을 바꾸면 쓰지 않게 된 사진을 서버에서도 지운다(files_gc.go)
func TestFileCleanup(t *testing.T) {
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
	srv := New(db)
	h := srv.Handler()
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
	status, out := request("POST", "/auth/device", "", nil)
	if status != 201 {
		t.Fatalf("device %d %+v", status, out)
	}
	token := out["token"].(string)
	push := func(body map[string]any) (int, map[string]any) {
		t.Helper()
		return request("POST", "/sync/push", token, body)
	}
	upload := func(ids ...string) {
		t.Helper()
		for _, id := range ids {
			if status, out := request("PUT", "/files/"+id, token, []byte("jpeg-"+id)); status != 204 {
				t.Fatalf("upload %s %d %+v", id, status, out)
			}
		}
	}
	var user int64
	have := func() map[string]bool {
		t.Helper()
		srv.blobs.Wait()
		rows, err := db.Query(ctx, "SELECT id, storage_key FROM files WHERE user_id=$1", user)
		if err != nil {
			t.Fatal(err)
		}
		defer rows.Close()
		out := map[string]bool{}
		for rows.Next() {
			var id, key string
			if err := rows.Scan(&id, &key); err != nil {
				t.Fatal(err)
			}
			_, err := os.Stat(filePath(key))
			out[id] = err == nil // 행과 저장소 파일이 함께 있어야 있는 것
		}
		return out
	}
	expect := func(step string, want ...string) {
		t.Helper()
		got := have()
		w := map[string]bool{}
		for _, id := range want {
			w[id] = true
		}
		if !reflect.DeepEqual(got, w) {
			t.Fatalf("%s: files %v, want %v", step, got, w)
		}
	}
	mark := func(id, photo, at string) map[string]any {
		m := map[string]any{"id": id, "myBookId": "b1", "text": "갈피 " + id, "updatedAt": at}
		if photo != "" {
			m["photoFileId"] = photo
		}
		return m
	}
	gone := func(id, at string) map[string]any { return map[string]any{"id": id, "deleted": true, "updatedAt": at} }

	upload("cover", "p1", "p2", "p3")
	if err := db.QueryRow(ctx, "SELECT user_id FROM files WHERE id='cover' ORDER BY created_at DESC LIMIT 1").Scan(&user); err != nil {
		t.Fatal(err)
	}
	t1, t2, t3, t4 := "2026-12-02T10:00:00Z", "2026-12-02T11:00:00Z", "2026-12-02T12:00:00Z", "2026-12-02T13:00:00Z"
	base := map[string]any{
		"editions":  []any{map[string]any{"id": "ed1", "title": "책", "source": "manual", "coverFileId": "cover", "updatedAt": t1}},
		"books":     []any{map[string]any{"id": "b1", "editionId": "ed1", "status": "reading", "updatedAt": t1}},
		"bookmarks": []any{mark("m1", "p1", t1), mark("m2", "p2", t1), mark("m3", "cover", t1)},
	}
	if status, out := push(base); status != 200 {
		t.Fatalf("base %d %+v", status, out)
	}
	expect("base", "cover", "p1", "p2", "p3") // p3은 올렸지만 아직 쓰는 기록이 없다(기록 보내기 전): 남긴다

	// 갈피를 지우면 그 사진도 지운다. 다른 기록(판본 표지)도 쓰는 사진은 남긴다
	if status, out := push(map[string]any{"bookmarks": []any{gone("m1", t2), gone("m3", t2)}}); status != 200 {
		t.Fatalf("delete %d %+v", status, out)
	}
	expect("delete", "cover", "p2", "p3")

	// 사진을 바꾸면 옛 사진을 지운다
	if status, out := push(map[string]any{"bookmarks": []any{mark("m2", "p3", t2)}}); status != 200 {
		t.Fatalf("replace %d %+v", status, out)
	}
	expect("replace", "cover", "p3")

	// 서버보다 오래된 기록이 지운 사진을 써도 반영되지 않으니(건너뜀) 거절하지 않는다
	status, out = push(map[string]any{"bookmarks": []any{mark("m2", "p2", t1)}})
	if status != 200 || fmt.Sprint(out["skipped"]) != "[bookmarks:m2]" {
		t.Fatalf("stale %d %+v", status, out)
	}

	// 다른 기기가 지운 갈피를 나중에 고쳐 되살리면 사진이 서버에 없다 → missing_files로 알리고, 다시 올리면 받는다
	status, out = push(map[string]any{"bookmarks": []any{mark("m1", "p1", t3)}})
	ev, _ := out["error"].(map[string]any)
	if status != 409 || ev["code"] != "missing_files" || fmt.Sprint(ev["files"]) != "[p1]" {
		t.Fatalf("revive %d %+v", status, out)
	}
	upload("p1")
	if status, out := push(map[string]any{"bookmarks": []any{mark("m1", "p1", t3)}}); status != 200 {
		t.Fatalf("revive after upload %d %+v", status, out)
	}
	expect("revive", "cover", "p1", "p3")

	// 감상 사진: 빼면 지우고, 감상을 지우면 남은 사진도 지운다
	upload("e1", "e2")
	essay := func(at string, photos ...string) map[string]any {
		ps := []any{}
		for _, p := range photos {
			ps = append(ps, map[string]any{"fileId": p, "ratio": 1.5})
		}
		return map[string]any{"essays": []any{map[string]any{"id": "es1", "myBookId": "b1", "body": "감상", "photos": ps, "updatedAt": at}}}
	}
	if status, out := push(essay(t2, "e1", "e2")); status != 200 {
		t.Fatalf("essay %d %+v", status, out)
	}
	if status, out := push(essay(t3, "e2")); status != 200 {
		t.Fatalf("essay drop photo %d %+v", status, out)
	}
	expect("essay photo", "cover", "p1", "p3", "e2")
	if status, out := push(map[string]any{"essays": []any{gone("es1", t4)}}); status != 200 {
		t.Fatalf("essay delete %d %+v", status, out)
	}
	expect("essay delete", "cover", "p1", "p3")

	// 이 기능 전에 지운 갈피의 사진 · 오래 쓰이지 않은 사진은 정리 작업이 지운다. 갓 올린 사진(기록 보내기 전)은 남긴다
	upload("old1", "old2", "fresh")
	if status, out := push(map[string]any{"bookmarks": []any{mark("m9", "old1", t1)}}); status != 200 {
		t.Fatalf("m9 %d %+v", status, out)
	}
	if _, err := db.Exec(ctx, "UPDATE bookmarks SET deleted_at=now() WHERE user_id=$1 AND id='m9'", user); err != nil { // 옛 서버처럼 사진을 남긴 채 지운 표시
		t.Fatal(err)
	}
	if _, err := db.Exec(ctx, "UPDATE files SET created_at=now() - interval '8 days' WHERE user_id=$1 AND id='old2'", user); err != nil {
		t.Fatal(err)
	}
	n, err := srv.sweepUser(ctx, user)
	if err != nil || n != 2 {
		t.Fatalf("sweep %d %v", n, err)
	}
	expect("sweep", "cover", "p1", "p3", "fresh")
	var photo *string
	if err := db.QueryRow(ctx, "SELECT photo_file_id FROM bookmarks WHERE user_id=$1 AND id='m9'", user).Scan(&photo); err != nil || photo != nil {
		t.Fatalf("deleted row keeps photo %v %v", photo, err)
	}
	if _, err := db.Exec(ctx, "DELETE FROM users WHERE id=$1", user); err != nil {
		t.Fatal(err)
	}
}
