package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"math"
	"net/http/httptest"
	"os"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// rejectedIDs는 올리기 응답의 rejected에 적힌 항목 이름이다
func rejectedIDs(out map[string]any) []string {
	ids := []string{}
	list, _ := out["rejected"].([]any)
	for _, x := range list {
		ids = append(ids, x.(map[string]any)["id"].(string))
	}
	return ids
}

// 저장할 수 없는 값은 그 칸만 바로잡는다(앱이 실제로 보낼 수 있는 값들)
func TestTidyRow(t *testing.T) {
	now := time.Date(2026, 12, 17, 3, 0, 0, 0, time.UTC)
	value := func(kindName, name string, item map[string]any) any {
		t.Helper()
		for _, k := range kinds {
			if k.name != kindName {
				continue
			}
			item["updatedAt"] = "2026-12-17T02:00:00Z"
			p, e := parseRow(1, k, "x", item, now)
			if e != nil {
				t.Fatalf("%s.%s %v: %v", kindName, name, item, e)
			}
			for i, f := range fields(k) {
				if f.json == name {
					return p.args[2+i]
				}
			}
		}
		t.Fatalf("no %s.%s", kindName, name)
		return nil
	}
	edition := func(name string, v any) any {
		item := map[string]any{"title": "책", "source": "manual"}
		if a, ok := strings.CutPrefix(name, "art."); ok {
			item["art"] = map[string]any{a: v}
		} else {
			item[name] = v
		}
		return value("editions", name, item)
	}
	for _, c := range []struct {
		name    string
		in, out any
	}{
		{"pageCount", 320.0, 320.0}, {"pageCount", 9788936434267.0, nil}, {"pageCount", 0.0, nil}, {"pageCount", -3.0, nil}, {"widthMm", 0.0, nil}, {"heightMm", 209.6, 210.0},
		{"coverSource", "api", "api"}, {"coverSource", "scan", nil}, {"art.layoutVariant", "spine_z", nil}, {"title", "줄\x00임", "줄임"},
	} {
		if got := edition(c.name, c.in); !reflect.DeepEqual(got, c.out) {
			t.Errorf("edition %s %v → %v, want %v", c.name, c.in, got, c.out)
		}
	}
	book := func(name string, v any) any {
		return value("books", name, map[string]any{"editionId": "e", "status": "read", name: v})
	}
	for _, c := range []struct {
		name    string
		in, out any
	}{
		{"currentPage", 0.0, 0.0}, {"currentPage", -1.0, nil}, {"currentPage", 1e12, nil}, {"rating", 4.0, 4.0}, {"rating", 9.0, nil}, {"shelfHeightMm", 5000.0, nil},
	} {
		if got := book(c.name, c.in); !reflect.DeepEqual(got, c.out) {
			t.Errorf("book %s %v → %v, want %v", c.name, c.in, got, c.out)
		}
	}
	day := func(s string) time.Time { v, _ := time.Parse("2006-01-02", s); return v }
	round := map[string]any{"myBookId": "b", "index": 0.0, "startedAt": "2026-12-17", "finishedAt": "2026-12-16"}
	if got := value("rounds", "startedAt", round); got != day("2026-12-16") {
		t.Errorf("round start %v", got)
	}
	if got := value("rounds", "finishedAt", round); got != day("2026-12-16") {
		t.Errorf("round finish %v", got)
	}
	if got := value("rounds", "index", round); got != 1.0 {
		t.Errorf("round index %v", got)
	}
	session := map[string]any{"startedAt": "2026-12-17T01:00:00Z", "endedAt": "2026-12-17T00:00:00Z", "durationMs": 60000.0, "startPage": -4.0, "pagesRead": 1e15}
	if got := value("sessions", "endedAt", session); got != time.Date(2026, 12, 17, 1, 1, 0, 0, time.UTC) {
		t.Errorf("session end %v", got)
	}
	if value("sessions", "startPage", session) != nil || value("sessions", "pagesRead", session) != nil {
		t.Errorf("session pages")
	}
	if got := value("bookmarks", "page", map[string]any{"myBookId": "b", "text": "글", "page": float64(math.MaxInt32) + 1}); got != nil {
		t.Errorf("bookmark page %v", got)
	}
	if got := notFuture(now.Add(24*time.Hour), now); !got.Equal(now) {
		t.Errorf("future clock %v", got)
	}
	if got := notFuture(now.Add(time.Minute), now); !got.Equal(now.Add(time.Minute)) {
		t.Errorf("slightly fast clock %v", got)
	}
}

// 한 줄이 걸려도 나머지는 저장되고, 사진만 있는 갈피도 지워진다
func TestPushKeepsGoodRows(t *testing.T) {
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
		data, ok := body.([]byte)
		if !ok && body != nil {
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
	_, out := request("POST", "/auth/device", "", nil)
	token := out["token"].(string)
	at := func(min int) string {
		return time.Now().UTC().Add(time.Duration(min-60) * time.Minute).Format(time.RFC3339Nano)
	}
	push := func(body map[string]any) map[string]any {
		t.Helper()
		status, out := request("POST", "/sync/push", token, body)
		if status != 200 {
			t.Fatalf("push %d %+v", status, out)
		}
		return out
	}
	pull := func(kind string) map[string]map[string]any {
		t.Helper()
		_, out := request("GET", "/sync/pull?limit=1000", token, nil)
		got := map[string]map[string]any{}
		for _, x := range out[kind].([]any) {
			m := x.(map[string]any)
			got[m["id"].(string)] = m
		}
		return got
	}
	edition := func(id string, more map[string]any) map[string]any {
		m := map[string]any{"id": id, "title": "책 " + id, "source": "manual", "authors": []any{"가", "나"}, "updatedAt": at(1)}
		for k, v := range more {
			m[k] = v
		}
		return m
	}
	book := func(id, ed string) map[string]any {
		return map[string]any{"id": id, "editionId": ed, "status": "reading", "updatedAt": at(1)}
	}
	// e2는 source를 서버가 모른다(DB 검사), e3은 제목이 비었다(값 검사). 그 둘과 e2에 딸린 책만 빠진다
	out = push(map[string]any{
		"editions": []any{edition("e1", nil), edition("e2", map[string]any{"source": "scan"}), edition("e3", map[string]any{"title": " "}), edition("e4", nil)},
		"books":    []any{book("b1", "e1"), book("b2", "e2"), book("b4", "e4")},
		"rounds": []any{
			map[string]any{"id": "r1", "myBookId": "b1", "index": 1, "startedAt": "2026-12-17", "finishedAt": "2026-12-16", "updatedAt": at(1)},
			map[string]any{"id": "r2", "myBookId": "b2", "index": 1, "updatedAt": at(1)},
		},
	})
	if got := fmt.Sprint(rejectedIDs(out)); got != "[editions:e3 editions:e2 books:b2 rounds:r2]" || out["applied"] != float64(5) {
		t.Fatalf("rejected %s applied %v", got, out["applied"])
	}
	eds := pull("editions")
	if len(eds) != 2 || !reflect.DeepEqual(eds["e4"]["authors"], []any{"가", "나"}) {
		t.Fatalf("editions %+v", eds)
	}
	if r := pull("rounds"); len(r) != 1 || r["r1"]["startedAt"] != "2026-12-16" {
		t.Fatalf("rounds %+v", r)
	}

	// 시계가 앞섰던 폰이 미래 시각으로 남긴 줄(고치기 전에 저장된 것)도 지금 고친 것이 이긴다
	if _, e = db.Exec(ctx, "UPDATE editions SET updated_at=now()+interval '3 days' WHERE id='e4'"); e != nil {
		t.Fatal(e)
	}
	if out = push(map[string]any{"editions": []any{edition("e4", map[string]any{"title": "고친 제목", "updatedAt": at(60)})}}); out["applied"] != float64(1) {
		t.Fatalf("future row kept %+v", out)
	}
	if got := pull("editions")["e4"]["title"]; got != "고친 제목" {
		t.Fatalf("future row title %v", got)
	}

	// 한 폰이 책을 지웠는데 다른 폰이 그 책을 더 늦게 고쳤다: 책이 살아남으니 책 정보 · 장정도 남고, 지운 폰이 다시 받게 skipped로 알린다
	b5 := book("b5", "e5")
	b5["bindingId"] = "d5"
	push(map[string]any{"editions": []any{edition("e5", nil)}, "books": []any{b5}, "bindings": []any{map[string]any{"id": "d5", "myBookId": "b5", "spineColor": "#111111", "motif": "none", "source": "default", "status": "ready", "seed": 0, "updatedAt": at(1)}}})
	b5["note"], b5["updatedAt"] = "더 늦게 고침", at(20)
	push(map[string]any{"books": []any{b5}})
	gone := func(id string, min int) map[string]any {
		return map[string]any{"id": id, "deleted": true, "updatedAt": at(min)}
	}
	erase := func(min int) map[string]any {
		return push(map[string]any{"editions": []any{gone("e5", min)}, "books": []any{gone("b5", min)}, "bindings": []any{gone("d5", min)}})
	}
	if out = erase(10); fmt.Sprint(out["skipped"]) != "[editions:e5 books:b5 bindings:d5]" {
		t.Fatalf("skipped %+v", out)
	}
	if e, d := pull("editions")["e5"], pull("bindings")["d5"]; e["deleted"] == true || d["deleted"] == true {
		t.Fatalf("living book lost its edition %+v %+v", e, d)
	}
	// 그 뒤에 지운 것은 그대로 다 지워진다
	erase(30)
	if e, b, d := pull("editions")["e5"], pull("books")["b5"], pull("bindings")["d5"]; e["deleted"] != true || b["deleted"] != true || d["deleted"] != true {
		t.Fatalf("not deleted %+v %+v %+v", e, b, d)
	}

	// 부모가 없다: 옛 앱에는 요청을 거절해 서재 전체를 다시 올리게 하고, rejected를 아는 앱에는 그 줄만 알린다
	orphan := map[string]any{"books": []any{book("b9", "nope")}}
	if status, out := request("POST", "/sync/push", token, orphan); status != 409 || out["error"].(map[string]any)["code"] != "missing_reference" {
		t.Fatalf("orphan %d %+v", status, out)
	}
	orphan["partial"] = true
	if out = push(orphan); fmt.Sprint(rejectedIDs(out)) != "[books:b9]" || out["rejected"].([]any)[0].(map[string]any)["code"] != "missing_reference" {
		t.Fatalf("partial orphan %+v", out)
	}
	mark := func(id, text string, min int, more map[string]any) map[string]any {
		m := map[string]any{"id": id, "myBookId": "b1", "text": text, "updatedAt": at(min)}
		for k, v := range more {
			m[k] = v
		}
		return m
	}
	// 너무 긴 글: rejected를 아는 앱에는 그 갈피만 알린다(옛 앱은 요청 거절, limits_test)
	out = push(map[string]any{"partial": true, "bookmarks": []any{mark("long", strings.Repeat("가", 10001), 1, nil), mark("ok", "문장", 1, nil)}})
	if fmt.Sprint(rejectedIDs(out)) != "[bookmarks:long]" || out["rejected"].([]any)[0].(map[string]any)["code"] != "too_long" || out["applied"] != float64(1) {
		t.Fatalf("too long %+v", out)
	}

	// 사진만 있는 갈피 지우기(사진 칸을 비워도 남는다), 사진 파일을 잃은 갈피
	if status, out := request("PUT", "/files/photo.jpg", token, []byte("jpeg")); status != 204 {
		t.Fatalf("upload %d %+v", status, out)
	}
	push(map[string]any{"bookmarks": []any{mark("photo", "", 2, map[string]any{"photoFileId": "photo.jpg", "photoRatio": 1.3})}})
	out = push(map[string]any{"bookmarks": []any{map[string]any{"id": "photo", "deleted": true, "updatedAt": at(3)}, mark("lost", "", 3, map[string]any{"page": 12})}})
	if out["applied"] != float64(2) || len(rejectedIDs(out)) != 0 {
		t.Fatalf("photo-only delete %+v", out)
	}
	if status, _ := request("GET", "/files/photo.jpg", token, nil); status != 404 {
		t.Fatalf("deleted photo still there: %d", status)
	}
	if m := pull("bookmarks"); m["photo"]["deleted"] != true || m["lost"]["page"] != float64(12) {
		t.Fatalf("bookmarks %+v", m)
	}
	srv.blobs.Wait()

	// 올린 적 없는 기록의 삭제는 skipped가 아니고, 서버가 더 새로우면 skipped다
	out = push(map[string]any{"bookmarks": []any{map[string]any{"id": "never", "deleted": true, "updatedAt": at(4)}, map[string]any{"id": "ok", "deleted": true, "updatedAt": at(0)}}})
	if !reflect.DeepEqual(out["skipped"], []any{"bookmarks:ok"}) {
		t.Fatalf("skipped %+v", out["skipped"])
	}

	// 시계가 하루 앞선 폰이 고친 뒤 시계를 되돌려 다시 고쳐도 나중 것이 남는다
	future := mark("clock", "앞선 시계", 0, nil)
	future["updatedAt"] = time.Now().UTC().Add(24 * time.Hour).Format(time.RFC3339Nano)
	push(map[string]any{"bookmarks": []any{future}})
	time.Sleep(5 * time.Millisecond)
	later := mark("clock", "되돌린 시계", 0, nil)
	later["updatedAt"] = time.Now().UTC().Format(time.RFC3339Nano)
	push(map[string]any{"bookmarks": []any{later}})
	if got := pull("bookmarks")["clock"]["text"]; got != "되돌린 시계" {
		t.Fatalf("clock %v", got)
	}
	// 하루 한 번 도는 정리도 지나간다
	if _, e = srv.sweepFiles(ctx); e != nil {
		t.Fatal(e)
	}
}
