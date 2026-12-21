package server

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 홈 팝업: 켜기 전에는 안 보이고, 정한 횟수 · 사이 · 대상 · 기간 · '다시 보지 않기'를 지키고, 본 사람 수를 센다
func TestPopups(t *testing.T) {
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
	if _, err = db.Exec(ctx, "DELETE FROM popups"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = db.Exec(ctx, "DELETE FROM popups; DELETE FROM popup_images") })
	admin := adminTestSession(t, "ops")
	h := New(db).Handler()
	do := func(method, path, token, session string, body io.Reader) (int, []byte, string) {
		req := httptest.NewRequest(method, path, body)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if session != "" {
			req.Header.Set("X-Admin-Session", session)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		return w.Code, w.Body.Bytes(), w.Header().Get("Content-Type")
	}
	js := func(method, path, token, session string, body any) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		code, raw, _ := do(method, path, token, session, &buf)
		out := map[string]any{}
		_ = json.Unmarshal(raw, &out)
		return code, out
	}
	join := func() (int64, string) {
		code, out := js("POST", "/auth/device", "", "", nil)
		if code != 201 && code != 200 {
			t.Fatalf("device %d %v", code, out)
		}
		return int64(out["userId"].(float64)), out["token"].(string)
	}
	user, tok := join()
	_, other := join()
	next := func(token, platform string) map[string]any {
		t.Helper()
		code, out := js("GET", "/popups/next?platform="+platform, token, "", nil)
		if code != 200 {
			t.Fatalf("next %d %v", code, out)
		}
		p, _ := out["popup"].(map[string]any)
		return p
	}
	base := func(over map[string]any) map[string]any {
		m := map[string]any{"title": "새 기능이 나왔어요", "body": "위젯이 세 가지로 늘었어요.", "audience": "all", "platform": "all", "maxShows": 2, "every": "open"}
		for k, v := range over {
			m[k] = v
		}
		return m
	}
	create := func(over map[string]any) string {
		t.Helper()
		code, out := js("POST", "/admin/popups", "", admin, base(over))
		if code != 201 {
			t.Fatalf("create %d %v", code, out)
		}
		return jsonNumber(int64(out["id"].(float64)))
	}
	enable := func(id string, on bool) {
		t.Helper()
		if code, out := js("POST", "/admin/popups/"+id+"/enabled", "", admin, map[string]any{"enabled": on}); code != 204 {
			t.Fatalf("enabled %d %v", code, out)
		}
	}
	event := func(id, token, name string) {
		t.Helper()
		if code, out := js("POST", "/popups/"+id+"/events", token, "", map[string]any{"event": name}); code != 204 {
			t.Fatalf("event %s %d %v", name, code, out)
		}
	}
	gone := func(id string) {
		t.Helper()
		if code, _ := js("DELETE", "/admin/popups/"+id, "", admin, nil); code != 204 {
			t.Fatalf("delete %d", code)
		}
	}

	// 운영자가 아니면 없는 경로처럼 답한다. 앱 경로는 로그인이 있어야 한다
	for _, c := range []struct{ method, path string }{{"GET", "/admin/popups"}, {"POST", "/admin/popups"}, {"POST", "/admin/popups/images"}, {"POST", "/admin/popups/1"}, {"POST", "/admin/popups/1/enabled"}, {"DELETE", "/admin/popups/1"}} {
		if code, _ := js(c.method, c.path, tok, "", base(nil)); code != 404 {
			t.Fatalf("%s %s without admin: %d", c.method, c.path, code)
		}
	}
	if code, _ := js("GET", "/popups/next?platform=ios", "", "", nil); code != 401 {
		t.Fatalf("next without login %d", code)
	}
	if code, _ := js("GET", "/popups/next?platform=web", tok, "", nil); code != 400 {
		t.Fatalf("unknown platform %d", code)
	}

	// 틀린 값
	now := time.Now()
	for name, over := range map[string]map[string]any{
		"no title":          {"title": "  "},
		"long title":        {"title": strings.Repeat("가", popupTitleMax+1)},
		"long body":         {"body": strings.Repeat("가", popupBodyMax+1)},
		"button only":       {"button": "보기"},
		"link only":         {"link": "books"},
		"http link":         {"button": "보기", "link": "http://example.com"},
		"unknown screen":    {"button": "보기", "link": "secret"},
		"script link":       {"button": "보기", "link": "javascript:alert(1)"},
		"unknown audience":  {"audience": "everyone"},
		"too many":          {"maxShows": 101},
		"negative":          {"maxShows": -1},
		"unknown every":     {"every": "hour"},
		"ends before start": {"startsAt": now, "endsAt": now.Add(-time.Hour)},
		"missing image":     {"image": strings.Repeat("a", 32)},
		"long detail":       {"detail": strings.Repeat("가", popupDetailMax+1)},
		"hidden detail":     {"detail": "자세한 글", "inbox": false},
		"store in inbox":    {"button": "보기", "link": "store", "maxShows": 1, "inbox": true},
		"store twice":       {"button": "보기", "link": "store", "maxShows": 2},
		"store unlimited":   {"button": "보기", "link": "store", "maxShows": 0},
		// V45: 왼쪽 단추 · 게시물 · 알림 한 줄 · 팝업 끄기
		"left without right":     {"leftButton": "나중에"},
		"left link without text": {"button": "보기", "link": "books", "leftLink": "read"},
		"left http":              {"button": "보기", "link": "books", "leftButton": "가기", "leftLink": "http://example.com"},
		"left store in inbox":    {"button": "보기", "link": "books", "leftButton": "사기", "leftLink": "store", "maxShows": 1, "inbox": true},
		"long left":              {"button": "보기", "link": "books", "leftButton": strings.Repeat("가", popupButtonMax+1)},
		"page button only":       {"pageButton": "보기"},
		"page opens page":        {"pageButton": "보기", "pageLink": "page"},
		"page store in inbox":    {"pageButton": "사기", "pageLink": "store", "inbox": true},
		"nowhere":                {"showPopup": false, "inbox": false},
		"hidden page title":      {"pageTitle": "게시물", "inbox": false},
		"bad page image":         {"pageImage": "../x"},
		"missing page image":     {"pageImage": strings.Repeat("b", 32)},
		"long inbox title":       {"inboxTitle": strings.Repeat("가", popupTitleMax+1)},
	} {
		if code, _ := js("POST", "/admin/popups", "", admin, base(over)); code != 400 {
			t.Fatalf("%s: %d", name, code)
		}
	}

	// 만들면 꺼져 있다 → 켜면 보인다 → 두 번 보면 끝. 다른 사람에게는 그대로 보인다
	id := create(map[string]any{"title": strings.Repeat("가", popupTitleMax)})
	if p := next(tok, "ios"); p != nil {
		t.Fatalf("off popup shown %v", p)
	}
	enable(id, true)
	if p := next(tok, "ios"); p == nil || p["again"] != true || p["body"] != "위젯이 세 가지로 늘었어요." || p["image"] != "" {
		t.Fatalf("first %v", p)
	}
	event(id, tok, "shown")
	if p := next(tok, "ios"); p == nil || p["again"] != false {
		t.Fatalf("last time %v", p)
	}
	event(id, tok, "shown")
	if p := next(tok, "ios"); p != nil {
		t.Fatalf("shown more than maxShows %v", p)
	}
	if next(other, "ios") == nil {
		t.Fatal("another user should still see it")
	}
	// 횟수를 늘리면 이미 본 사람에게 다시 보인다
	if code, _ := js("POST", "/admin/popups/"+id, "", admin, base(map[string]any{"maxShows": 3})); code != 204 {
		t.Fatalf("update %d", code)
	}
	if next(tok, "ios") == nil {
		t.Fatal("raised maxShows should show again")
	}
	// '다시 보지 않기'는 남은 횟수가 있어도 끝
	event(id, tok, "hide")
	if p := next(tok, "ios"); p != nil {
		t.Fatalf("hidden popup shown %v", p)
	}
	event(id, other, "shown")
	event(id, other, "click")
	code, out := js("GET", "/admin/popups", "", admin, nil)
	row := out["items"].([]any)[0].(map[string]any)
	if code != 200 || row["people"].(float64) != 2 || row["shows"].(float64) != 3 || row["clicked"].(float64) != 1 || row["hidden"].(float64) != 1 || row["enabled"] != true || row["createdBy"] == "" {
		t.Fatalf("list %d %v", code, row)
	}
	// 끄면 바로 안 보인다
	enable(id, false)
	if p := next(other, "ios"); p != nil {
		t.Fatalf("turned off popup shown %v", p)
	}
	if code, _ = js("POST", "/popups/"+id+"/events", tok, "", map[string]any{"event": "bought"}); code != 400 {
		t.Fatalf("unknown event %d", code)
	}
	gone(id)
	if code, _ = js("POST", "/popups/"+id+"/events", tok, "", map[string]any{"event": "shown"}); code != 404 {
		t.Fatalf("event of a deleted popup %d", code)
	}

	// 제한 없음(0) · 하루에 한 번: 오늘 봤으면 안 보이고, 어제 봤으면(한국 시간 자정이 지나면) 보인다
	id = create(map[string]any{"maxShows": 0, "every": "day"})
	enable(id, true)
	event(id, tok, "shown")
	if p := next(tok, "android"); p != nil {
		t.Fatalf("daily popup twice a day %v", p)
	}
	back := func(d string) {
		t.Helper()
		if _, err := db.Exec(ctx, "UPDATE popup_views SET last_at = now() - $2::interval WHERE user_id=$1", user, d); err != nil {
			t.Fatal(err)
		}
	}
	back("24 hours")
	if p := next(tok, "android"); p == nil || p["again"] != true {
		t.Fatalf("daily popup next day %v", p)
	}
	// 일주일에 한 번
	if code, _ = js("POST", "/admin/popups/"+id, "", admin, base(map[string]any{"maxShows": 0, "every": "week"})); code != 204 {
		t.Fatalf("update %d", code)
	}
	back("6 days")
	if p := next(tok, "android"); p != nil {
		t.Fatalf("weekly popup after 6 days %v", p)
	}
	back("8 days")
	if next(tok, "android") == nil {
		t.Fatal("weekly popup after 8 days")
	}
	gone(id)

	// 기간 · 기기 · 대상
	for _, c := range []struct {
		name string
		over map[string]any
		want bool
	}{
		{"not started", map[string]any{"startsAt": now.Add(time.Hour)}, false},
		{"ended", map[string]any{"endsAt": now.Add(-time.Minute)}, false},
		{"in period", map[string]any{"startsAt": now.Add(-time.Hour), "endsAt": now.Add(time.Hour)}, true},
		{"android only", map[string]any{"platform": "android"}, false},
		{"ios only", map[string]any{"platform": "ios"}, true},
		{"free", map[string]any{"audience": "free"}, true},
		{"plus", map[string]any{"audience": "plus"}, false},
		{"admin", map[string]any{"audience": "admin"}, false},
		{"store once", map[string]any{"button": "보기", "link": "store", "maxShows": 1}, true},
	} {
		id = create(c.over)
		enable(id, true)
		if got := next(tok, "ios") != nil; got != c.want {
			t.Fatalf("%s: shown=%v", c.name, got)
		}
		gone(id)
	}
	// 운영자 지급(결제 키트 v0.12.0 iap_grants)도 플러스다: 플러스 대상 안내를 받고 무료 대상 안내는 받지 않는다
	if _, err = db.Exec(ctx, "INSERT INTO iap_grants(user_id, entitlement, expires_at, reason, granted_by) VALUES($1, 'plus', NULL, '시험', 'ops')", user); err != nil {
		t.Fatal(err)
	}
	for audience, want := range map[string]bool{"free": false, "plus": true} {
		id = create(map[string]any{"audience": audience})
		enable(id, true)
		if got := next(tok, "ios") != nil; got != want {
			t.Fatalf("지급받은 사람에게 %s 안내: shown=%v", audience, got)
		}
		gone(id)
	}
	if _, err = db.Exec(ctx, "DELETE FROM iap_grants WHERE user_id=$1", user); err != nil {
		t.Fatal(err)
	}
	// 운영자 계정에만 보이는 확인용
	id = create(map[string]any{"audience": "admin"})
	enable(id, true)
	if _, err = db.Exec(ctx, "UPDATE users SET role='admin' WHERE id=$1", user); err != nil {
		t.Fatal(err)
	}
	if next(tok, "ios") == nil || next(other, "ios") != nil {
		t.Fatal("admin popup should reach only admins")
	}
	// 여럿이면 최근에 만든 것부터
	newer := create(map[string]any{"title": "나중에 만든 것"})
	enable(newer, true)
	if p := next(tok, "ios"); p == nil || p["title"] != "나중에 만든 것" {
		t.Fatalf("newest first %v", p)
	}
	gone(id)
	gone(newer)

	// 알림에 남기기(V40): 켜면 안 읽은 안내로 목록에 있고, 읽으면 점이 꺼지고, 끄거나 기간이 끝나도 받은 사람에게만 남고, 지우면 사라진다
	inbox := func(token string) ([]map[string]any, int) {
		t.Helper()
		code, out := js("GET", "/popups?platform=ios", token, "", nil)
		if code != 200 {
			t.Fatalf("inbox %d %v", code, out)
		}
		items := []map[string]any{}
		for _, x := range out["items"].([]any) {
			items = append(items, x.(map[string]any))
		}
		return items, int(out["unread"].(float64))
	}
	unread := func(token string) int {
		t.Helper()
		code, out := js("GET", "/popups/next?platform=ios", token, "", nil)
		if code != 200 {
			t.Fatalf("next %d %v", code, out)
		}
		return int(out["unread"].(float64))
	}
	if code, _ := js("GET", "/popups?platform=ios", "", "", nil); code != 401 {
		t.Fatalf("inbox without login %d", code)
	}
	if code, _ := js("GET", "/popups?platform=web", tok, "", nil); code != 400 {
		t.Fatalf("inbox unknown platform %d", code)
	}
	id = create(map[string]any{"detail": "첫 문단\n\n둘째 문단", "button": "자세히 보기", "link": "page"})
	if items, n := inbox(tok); len(items) != 0 || n != 0 {
		t.Fatalf("off popup in inbox %v", items)
	}
	enable(id, true)
	if items, n := inbox(tok); n != 1 || len(items) != 1 || items[0]["unread"] != true || items[0]["detail"] != "첫 문단\n\n둘째 문단" || items[0]["link"] != "page" || items[0]["at"] == nil {
		t.Fatalf("inbox %v %d", items, n)
	}
	if p := next(tok, "ios"); p == nil || p["unread"] != true || p["detail"] == "" || unread(tok) != 1 {
		t.Fatalf("next with unread %v", p)
	}
	event(id, tok, "shown") // 창을 보고 닫기만 하면 점은 그대로다
	if unread(tok) != 1 {
		t.Fatal("closing the popup should keep the dot")
	}
	event(id, tok, "read")
	if items, n := inbox(tok); n != 0 || len(items) != 1 || items[0]["unread"] != false || unread(tok) != 0 || unread(other) != 1 {
		t.Fatalf("after read %v %d", items, n)
	}
	enable(id, false)
	if items, _ := inbox(tok); len(items) != 1 {
		t.Fatal("received notice should stay after turning off")
	}
	if items, n := inbox(other); len(items) != 0 || n != 0 {
		t.Fatalf("never received but in inbox %v", items)
	}
	_, out = js("GET", "/admin/popups", "", admin, nil)
	if row = out["items"].([]any)[0].(map[string]any); row["read"].(float64) != 1 || row["inbox"] != true || row["detail"] == "" {
		t.Fatalf("admin row %v", row)
	}
	gone(id)
	if items, _ := inbox(tok); len(items) != 0 {
		t.Fatal("deleted popup stays in inbox")
	}
	// 단추나 '다시 보지 않기'를 눌러도 읽은 것, 알림에 남기지 않는 팝업과 구매 권유는 점을 켜지 않는다
	for _, c := range []struct {
		over  map[string]any
		event string
		want  int
	}{
		{nil, "click", 0}, {nil, "hide", 0}, {nil, "shown", 1},
		{map[string]any{"inbox": false}, "shown", 0},
		{map[string]any{"button": "보기", "link": "store", "maxShows": 1}, "shown", 0},
	} {
		id = create(c.over)
		enable(id, true)
		event(id, tok, c.event)
		if items, n := inbox(tok); n != c.want || (c.over != nil && len(items) != 0) {
			t.Fatalf("%v %s: unread=%d items=%v", c.over, c.event, n, items)
		}
		gone(id)
	}

	// V45: 팝업 · 알림 한 줄 · 게시물이 따로. 비운 칸은 팝업 것, 옛 앱의 detail은 게시물 글에서 팝업 내용과 겹치는 앞부분을 뺀 것
	id = create(map[string]any{"button": "보러 가기", "link": "books", "leftButton": "자세히", "leftLink": "page",
		"inboxTitle": "알림 제목", "inboxBody": "알림 내용", "pageTitle": "게시물 제목", "detail": "위젯이 세 가지로 늘었어요.\n\n게시물에만 있는 글", "pageButton": "문의하기", "pageLink": "inquiry"})
	enable(id, true)
	p := next(tok, "ios")
	inboxOf, _ := p["inbox"].(map[string]any)
	page, _ := p["page"].(map[string]any)
	if p == nil || p["leftButton"] != "자세히" || p["leftLink"] != "page" || p["button"] != "보러 가기" || p["detail"] != "게시물에만 있는 글" ||
		inboxOf["title"] != "알림 제목" || inboxOf["body"] != "알림 내용" || page["title"] != "게시물 제목" || page["button"] != "문의하기" || page["link"] != "inquiry" {
		t.Fatalf("parts %v", p)
	}
	event(id, tok, "left")
	_, out = js("GET", "/admin/popups", "", admin, nil)
	if row = out["items"].([]any)[0].(map[string]any); row["leftClicked"].(float64) != 1 || row["clicked"].(float64) != 0 || row["read"].(float64) != 1 || row["leftButton"] != "자세히" || row["showPopup"] != true {
		t.Fatalf("left click %v", row)
	}
	gone(id)
	// 비우면 팝업 것
	id = create(nil)
	enable(id, true)
	p = next(other, "ios")
	inboxOf, _ = p["inbox"].(map[string]any)
	page, _ = p["page"].(map[string]any)
	if inboxOf["title"] != "새 기능이 나왔어요" || inboxOf["body"] != "위젯이 세 가지로 늘었어요." || page["title"] != "새 기능이 나왔어요" || page["body"] != "위젯이 세 가지로 늘었어요." || p["detail"] != "" || p["leftButton"] != "" {
		t.Fatalf("fallback %v", p)
	}
	gone(id)
	// 팝업을 끄면 알림에만 남는다
	id = create(map[string]any{"showPopup": false})
	enable(id, true)
	if p := next(other, "ios"); p != nil {
		t.Fatalf("popup off but shown %v", p)
	}
	if items, n := inbox(other); len(items) != 1 || n != 1 {
		t.Fatalf("inbox only %v %d", items, n)
	}
	gone(id)
	// 알림에 남기지 않으면 알림 한 줄은 저장하지 않는다
	id = create(map[string]any{"inbox": false, "inboxTitle": "버릴 제목"})
	_, out = js("GET", "/admin/popups", "", admin, nil)
	if row = out["items"].([]any)[0].(map[string]any); row["inboxTitle"] != "" {
		t.Fatalf("inbox title kept %v", row)
	}
	gone(id)

	// 그림: 종류는 내용으로 보고, 로그인 없이 받고, 안 쓰는 그림은 하루 뒤에 지운다
	png := append([]byte("\x89PNG\r\n\x1a\n"), bytes.Repeat([]byte{1}, 64)...)
	upload := func(data []byte) (int, string) {
		code, raw, _ := do("POST", "/admin/popups/images", "", admin, bytes.NewReader(data))
		var out struct {
			ID string `json:"id"`
		}
		_ = json.Unmarshal(raw, &out)
		return code, out.ID
	}
	if code, _ := upload([]byte("<svg onload=alert(1)>")); code != 400 {
		t.Fatalf("svg %d", code)
	}
	if code, _ := upload(append([]byte("\x89PNG\r\n\x1a\n"), make([]byte, popupImageMax)...)); code != 413 {
		t.Fatalf("big image %d", code)
	}
	code, img := upload(png)
	if code != 201 || img == "" {
		t.Fatalf("upload %d %q", code, img)
	}
	if code, again := upload(png); code != 201 || again != img {
		t.Fatalf("same image again %d %q", code, again)
	}
	if code, raw, typ := do("GET", "/popups/images/"+img, "", "", nil); code != 200 || typ != "image/png" || !bytes.Equal(raw, png) {
		t.Fatalf("get image %d %s", code, typ)
	}
	id = create(map[string]any{"image": img})
	enable(id, true)
	if p := next(tok, "ios"); p == nil || p["image"] != img {
		t.Fatalf("popup with image %v", p)
	}
	if _, err = db.Exec(ctx, "UPDATE popup_images SET created_at = now() - interval '2 days'"); err != nil {
		t.Fatal(err)
	}
	if code, _ = js("POST", "/admin/popups/"+id, "", admin, base(map[string]any{"image": img})); code != 204 {
		t.Fatalf("update with image %d", code)
	}
	if code, _, _ = do("GET", "/popups/images/"+img, "", "", nil); code != 200 {
		t.Fatalf("image in use was removed %d", code)
	}
	// 게시물 그림: 비우면 팝업 그림, none이면 없음, 따로 고르면 그 그림(그 그림도 쓰는 동안은 지우지 않는다)
	if code, _ = js("POST", "/admin/popups/"+id, "", admin, base(map[string]any{"image": img, "pageImage": "none"})); code != 204 {
		t.Fatalf("page without image %d", code)
	}
	if p := next(other, "ios"); p == nil || p["image"] != img || p["page"].(map[string]any)["image"] != "" {
		t.Fatalf("page image none %v", p)
	}
	if code, _ = js("POST", "/admin/popups/"+id, "", admin, base(map[string]any{"pageImage": img})); code != 204 {
		t.Fatalf("page image only %d", code)
	}
	if p := next(other, "ios"); p == nil || p["image"] != "" || p["page"].(map[string]any)["image"] != img {
		t.Fatalf("page image only %v", p)
	}
	if code, _, _ = do("GET", "/popups/images/"+img, "", "", nil); code != 200 {
		t.Fatalf("page image in use was removed %d", code)
	}
	gone(id)
	if code, _, _ = do("GET", "/popups/images/"+img, "", "", nil); code != 404 {
		t.Fatalf("unused image kept %d", code)
	}

	// 탈퇴하면 본 기록도 지워진다(계정을 지울 때 막히지 않는다)
	id = create(nil)
	enable(id, true)
	event(id, tok, "shown")
	if _, err = db.Exec(ctx, "DELETE FROM users WHERE id=$1", user); err != nil {
		t.Fatal(err)
	}
	var left int
	if err = db.QueryRow(ctx, "SELECT count(*) FROM popup_views WHERE user_id=$1", user).Scan(&left); err != nil || left != 0 {
		t.Fatalf("views left %d %v", left, err)
	}
}
