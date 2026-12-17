package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"reflect"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 계정에 저장하는 꾸미기 · 목록: 다른 폰에서 받고, 늦게 고친 쪽이 남고, 모르는 이름 · 긴 값은 그 줄만 빠진다.
// 지난해 책장은 다음 해 1월 7일까지 고친 것만 받는다
func TestAccountPrefsAndBookcaseEdit(t *testing.T) {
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
	h := New(db).Handler()
	request := func(method, path, token string, body any) (int, map[string]any) {
		t.Helper()
		data, _ := json.Marshal(body)
		if body == nil {
			data = nil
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
	_, acc := request("POST", "/auth/device", "", nil)
	token := acc["token"].(string)
	_, acc2 := request("POST", "/auth/device", "", nil)
	stranger := acc2["token"].(string)
	pref := func(key, value, at string) map[string]any {
		return map[string]any{"key": key, "value": value, "updatedAt": at}
	}
	push := func(body map[string]any) map[string]any {
		t.Helper()
		status, out := request("POST", "/sync/push", token, body)
		if status != 200 {
			t.Fatalf("push %d %+v", status, out)
		}
		return out
	}
	pull := func(tok string, since int) map[string]any {
		t.Helper()
		status, out := request("GET", fmt.Sprintf("/sync/pull?since=%d", since), tok, nil)
		if status != 200 {
			t.Fatalf("pull %d %+v", status, out)
		}
		return out
	}

	if list := pull(token, 0)["prefs"]; !reflect.DeepEqual(list, []any{}) {
		t.Fatalf("빈 계정도 prefs 칸이 있어야 앱이 올린다: %+v", list)
	}
	out := push(map[string]any{"partial": true, "prefs": []any{
		pref("skin", "maple,white,sage", "2026-12-17T01:00:00Z"),
		pref("spine:mb_abc123", "photo", "2026-12-17T01:00:00.5Z"),
		pref("password", "x", "2026-12-17T01:00:00Z"),
		pref("read-list", strings.Repeat("가", maxPrefRunes+1), "2026-12-17T01:00:00Z"),
		pref("read-list", "[]", "어제"),
	}})
	if out["applied"] != float64(2) || !reflect.DeepEqual(rejectedIDs(out), []string{"prefs:password", "prefs:read-list", "prefs:read-list"}) {
		t.Fatalf("push %+v", out)
	}
	rev := int(out["rev"].(float64))
	got := pull(token, 0)
	want := []any{pref("skin", "maple,white,sage", "2026-12-17T01:00:00Z"), pref("spine:mb_abc123", "photo", "2026-12-17T01:00:00.5Z")}
	if !reflect.DeepEqual(got["prefs"], want) || int(got["rev"].(float64)) != rev {
		t.Fatalf("pull %+v", got)
	}
	if l := pull(stranger, 0)["prefs"].([]any); len(l) != 0 {
		t.Fatalf("다른 계정에 보였다 %+v", l)
	}
	// 옛 값은 건너뛰고, 더 늦은 값만 바꾼다
	out = push(map[string]any{"prefs": []any{pref("skin", "old,old,old", "2026-12-16T01:00:00Z"), pref("spine:mb_abc123", "", "2026-12-17T02:00:00Z")}})
	if out["applied"] != float64(1) || !reflect.DeepEqual(out["skipped"], []any{"prefs:skin"}) {
		t.Fatalf("늦게 고친 쪽 %+v", out)
	}
	if l := pull(token, rev)["prefs"]; !reflect.DeepEqual(l, []any{pref("spine:mb_abc123", "", "2026-12-17T02:00:00Z")}) {
		t.Fatalf("바뀐 것만 %+v", l)
	}

	// 지난해 책장 고치기
	at := "2025-12-20T12:00:00Z"
	push(map[string]any{
		"editions": []any{map[string]any{"id": "ed1", "title": "Book", "source": "manual", "updatedAt": at}},
		"books":    []any{map[string]any{"id": "b1", "editionId": "ed1", "status": "read", "updatedAt": at}, map[string]any{"id": "b2", "editionId": "ed1", "status": "read", "updatedAt": at}},
	})
	bookcase := func(updated, pose string) map[string]any {
		return map[string]any{
			"id": "bc-2025", "year": 2025, "createdAt": "2026-01-01T00:00:05Z", "updatedAt": updated,
			"shelves":    []any{map[string]any{"id": "s1", "order": 0}},
			"placements": []any{map[string]any{"bookId": "b1", "shelfId": "s1", "order": 0, "pose": pose, "tilt": 0}},
			"drawer":     []any{"b2"},
			"books":      []any{map[string]any{"bookId": "b1", "status": "read"}, map[string]any{"bookId": "b2", "status": "read"}},
		}
	}
	pose := func() string {
		c := pull(token, 0)["bookcases"].([]any)[0].(map[string]any)
		return c["placements"].([]any)[0].(map[string]any)["pose"].(string)
	}
	for _, c := range []struct {
		name, updated, pose, now string
		applied                  float64
	}{
		{"처음 남긴 것", "2026-01-01T00:00:05Z", "spine", "spine", 1},
		{"다른 기기가 스스로 남긴 것", "2026-01-01T00:00:05Z", "front", "spine", 0},
		{"1월 5일에 고친 것", "2026-01-05T03:00:00Z", "front", "front", 1},
		{"그보다 먼저 고친 것", "2026-01-04T03:00:00Z", "horizontal", "front", 0},
		{"1월 7일 밤에 고친 것", "2026-01-07T14:59:00Z", "horizontal", "horizontal", 1},
		{"기한이 지나 고친 것", "2026-01-09T03:00:00Z", "spine", "horizontal", 0},
	} {
		if out = push(map[string]any{"bookcases": []any{bookcase(c.updated, c.pose)}}); out["applied"] != c.applied || pose() != c.now {
			t.Fatalf("%s: %+v, 지금 %s", c.name, out, pose())
		}
	}
	if _, err = db.Exec(ctx, "DELETE FROM users WHERE id=(SELECT user_id FROM account_prefs WHERE key='skin')"); err != nil {
		t.Fatal(err)
	}
	var n int
	if err = db.QueryRow(ctx, "SELECT (SELECT count(*) FROM account_prefs)+(SELECT count(*) FROM bookcases WHERE id='bc-2025')").Scan(&n); err != nil || n != 0 {
		t.Fatalf("계정을 지운 뒤 %d %v", n, err)
	}
}
