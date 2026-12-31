package server

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestPushDaytime(t *testing.T) {
	at := func(d, h, m int) time.Time { return time.Date(2026, 12, d, h, m, 0, 0, seoul) }
	for _, c := range []struct{ in, want time.Time }{
		{at(25, 8, 0), at(25, 8, 0)}, {at(25, 20, 59), at(25, 20, 59)},
		{at(25, 21, 0), at(26, 9, 0)}, {at(31, 23, 30), time.Date(2027, 1, 1, 9, 0, 0, 0, seoul)}, {at(25, 3, 0), at(25, 9, 0)},
	} {
		if got := pushDaytime(c.in.UTC()); !got.Equal(c.want) {
			t.Errorf("%v → %v, want %v", c.in, got, c.want)
		}
	}
}

func TestFCMError(t *testing.T) {
	body := func(status, code string) []byte {
		return []byte(`{"error":{"status":"` + status + `","details":[{"@type":"x","errorCode":"` + code + `"}]}}`)
	}
	for _, c := range []struct {
		status      int
		after       string
		raw         []byte
		code        string
		gone, retry bool
		wait        time.Duration
	}{
		{404, "", body("NOT_FOUND", "UNREGISTERED"), "UNREGISTERED", true, false, 0},
		{400, "", body("INVALID_ARGUMENT", "INVALID_ARGUMENT"), "INVALID_ARGUMENT", false, false, 0}, // 우리 글이 틀린 것일 수 있어 기기를 지우지 않는다
		{429, "90", body("RESOURCE_EXHAUSTED", "QUOTA_EXCEEDED"), "QUOTA_EXCEEDED", false, true, 90 * time.Second},
		{401, "", body("UNAUTHENTICATED", "THIRD_PARTY_AUTH_ERROR"), "THIRD_PARTY_AUTH_ERROR", false, true, 0},
		{503, "", []byte("<html>"), "HTTP_503", false, true, 0},
	} {
		e := fcmError(c.status, c.after, c.raw)
		if e.code != c.code || e.gone != c.gone || e.retry != c.retry || e.after != c.wait {
			t.Errorf("%d: %+v", c.status, e)
		}
	}
	if pushBackoff(1) < time.Minute || pushBackoff(4) < 64*time.Minute || pushBackoff(99) > 81*time.Minute {
		t.Error("backoff")
	}
}

func TestPushTextsHaveNoAd(t *testing.T) {
	for k, v := range pushIAPText {
		p := pushInput{Title: v[0], Body: v[1], Link: "notices", NotAd: true}
		if err := p.clean(time.Now()); err != nil {
			t.Errorf("%s: %v", k, err)
		}
		for _, word := range []string{"원", "할인", "다시 구독", "혜택"} {
			if bytes.Contains([]byte(v[0]+v[1]), []byte(word)) {
				t.Errorf("%s: %q가 들어 있다", k, word)
			}
		}
	}
}

func TestPush(t *testing.T) {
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
	exec := func(sql string, args ...any) {
		t.Helper()
		if _, err := db.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	count := func(sql string, args ...any) (n int) {
		t.Helper()
		if err := db.QueryRow(ctx, sql, args...).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	exec("DELETE FROM push_messages")
	exec("DELETE FROM push_devices")

	type sent struct {
		Message struct {
			FID          string            `json:"fid"`
			Notification map[string]string `json:"notification"`
			Data         map[string]string `json:"data"`
		} `json:"message"`
	}
	var mu sync.Mutex
	got := map[string][]sent{}
	answer := map[string]int{} // fid → 상태
	fcm := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		var m sent
		_ = json.Unmarshal(raw, &m)
		mu.Lock()
		defer mu.Unlock()
		got[m.Message.FID] = append(got[m.Message.FID], m)
		switch answer[m.Message.FID] {
		case 404:
			w.WriteHeader(404)
			_, _ = w.Write([]byte(`{"error":{"status":"NOT_FOUND","details":[{"errorCode":"UNREGISTERED"}]}}`))
		case 503:
			w.WriteHeader(503)
		default:
			_, _ = w.Write([]byte(`{"name":"x"}`))
		}
	}))
	defer fcm.Close()
	s := New(db)
	s.fcm = &pusher{client: fcm.Client(), url: fcm.URL, project: "p"}
	h := s.Handler()
	admin := adminTestSession(t, "ops")
	do := func(method, path, token, session string, body any) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, path, &buf)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if session != "" {
			req.Header.Set("X-Admin-Session", session)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	want := func(code int, method, path, token, session string, body any) map[string]any {
		t.Helper()
		c, out := do(method, path, token, session, body)
		if c != code {
			t.Fatalf("%s %s: %d %v, want %d", method, path, c, out, code)
		}
		return out
	}
	login := func() (string, int64) {
		var id int64
		if err := db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&id); err != nil {
			t.Fatal(err)
		}
		tx, _ := db.Begin(ctx)
		token, err := issueToken(ctx, tx, id)
		if err != nil {
			t.Fatal(err)
		}
		if err = tx.Commit(ctx); err != nil {
			t.Fatal(err)
		}
		return token, id
	}
	device := func(token, fid string, service, news bool) {
		t.Helper()
		want(204, "PUT", "/push/device", token, "", map[string]any{"fid": fid, "platform": "ios", "service": service, "news": news})
	}
	round := func() {
		t.Helper()
		exec("UPDATE push_messages SET scheduled_at=now() WHERE status='scheduled' AND kind<>'news'") // 밤에 돌려도 같게
		if err := s.pushRound(ctx); err != nil {
			t.Fatal(err)
		}
	}
	a, ua := login()
	b, _ := login()
	c, _ := login()
	d, _ := login()
	want(401, "PUT", "/push/device", "nope", "", map[string]any{})
	want(400, "PUT", "/push/device", a, "", map[string]any{"fid": "short", "platform": "ios", "service": true})
	device(a, "fid-aaaaaaaa", true, true)
	device(b, "fid-bbbbbbbb", true, false)
	device(c, "fid-cccccccc", false, true)
	device(d, "fid-dddddddd", true, true)
	// 같은 폰에 다른 계정으로 로그인하면 그 폰은 새 계정 것이다
	device(c, "fid-dddddddd", false, true)
	if count("SELECT count(*) FROM push_devices") != 3 {
		t.Fatal("같은 기기가 두 계정에 남았다")
	}

	// 소식: 소식을 켠 기기에만. 광고 확인 · 스토어 링크 · 두 번 누르기를 막는다
	news := map[string]any{"title": "점검 안내", "body": "잠시 쉬어요", "link": "notices"}
	want(404, "POST", "/admin/push", "", "", news)
	want(400, "POST", "/admin/push", "", admin, news)
	news["notAd"] = true
	news["link"] = "store"
	want(400, "POST", "/admin/push", "", admin, news)
	news["link"] = "notices"
	if n := want(200, "GET", "/admin/push/audience?audience=all&platform=ios", "", admin, nil); n["people"] != 2.0 || n["devices"] != 2.0 {
		t.Fatalf("대상 %v", n)
	}
	id := int64(want(201, "POST", "/admin/push", "", admin, news)["id"].(float64))
	want(409, "POST", "/admin/push", "", admin, news)
	answer["fid-dddddddd"] = 503
	round()
	if len(got["fid-aaaaaaaa"]) != 1 || len(got["fid-bbbbbbbb"]) != 0 || len(got["fid-dddddddd"]) != 1 {
		t.Fatalf("보낸 곳 %v", got)
	}
	if m := got["fid-aaaaaaaa"][0].Message; m.Data["m"] != strconv.FormatInt(id, 10) || m.Data["link"] != "notices" || m.Notification["title"] != "점검 안내" {
		t.Fatalf("글 %+v", m)
	}
	// 실패한 기기만 나중에 다시. 그사이 지운 앱이면 기기를 지운다
	round()
	if len(got["fid-dddddddd"]) != 1 || count("SELECT count(*) FROM push_messages WHERE id=$1 AND status='sending'", id) != 1 {
		t.Fatal("쉬지 않고 다시 보냈다")
	}
	answer["fid-dddddddd"] = 404
	exec("UPDATE push_deliveries SET next_at=now() WHERE status='pending'")
	round()
	if count("SELECT count(*) FROM push_devices WHERE fid='fid-dddddddd'") != 0 || count("SELECT count(*) FROM push_messages WHERE id=$1 AND status='done'", id) != 1 || len(got["fid-aaaaaaaa"]) != 1 {
		t.Fatal("지운 앱 처리")
	}
	// 받은 소식은 앱 '알림'에 남는다: 보낸 사람에게만. 누르거나 알림에서 보면 읽은 것이 된다
	inbox := func(token string) (mine []map[string]any, unread float64) {
		t.Helper()
		out := want(200, "GET", "/popups?platform=ios", token, "", nil)
		for _, v := range out["items"].([]any) {
			if m := v.(map[string]any); m["id"].(float64) > float64(pushInboxBase) {
				mine = append(mine, m)
			}
		}
		return mine, out["unread"].(float64)
	}
	inA, newA := inbox(a)
	if len(inA) != 1 || inA[0]["title"] != "점검 안내" || inA[0]["unread"] != true || inA[0]["id"] != float64(pushInboxBase+id) || inA[0]["page"].(map[string]any)["button"] != "" {
		t.Fatalf("알림에 남은 소식 %v", inA)
	}
	if next := want(200, "GET", "/popups/next?platform=ios", a, "", nil); next["unread"] != newA {
		t.Fatalf("안 읽은 수 %v, want %v", next["unread"], newA)
	}
	for _, token := range []string{b, c} { // 소식을 끈 사람, 보내지 못한 사람
		if m, _ := inbox(token); len(m) != 0 {
			t.Fatalf("받지 않은 소식이 남았다 %v", m)
		}
	}
	event := "/popups/" + strconv.FormatInt(pushInboxBase+id, 10) + "/events"
	want(404, "POST", event, b, "", map[string]any{"event": "read"})
	want(204, "POST", event, a, "", map[string]any{"event": "read"})
	if m, n := inbox(a); len(m) != 1 || m[0]["unread"] != false || n != newA-1 {
		t.Fatalf("읽은 뒤 %v %v", m, n)
	}
	if count("SELECT count(*) FROM push_deliveries WHERE opened_at IS NOT NULL") != 0 {
		t.Fatal("알림에서 읽은 것을 푸시를 누른 것으로 셌다")
	}
	exec("UPDATE push_deliveries SET read_at=NULL")
	want(204, "POST", "/push/opened", a, "", map[string]any{"id": id})
	if _, n := inbox(a); n != newA-1 {
		t.Fatal("푸시를 눌렀는데 안 읽은 것으로 남았다")
	}
	want(204, "POST", "/push/opened", b, "", map[string]any{"id": id}) // 받지 않은 사람은 세지 않는다
	list := want(200, "GET", "/admin/push", "", admin, nil)
	row := list["items"].([]any)[0].(map[string]any)
	if row["sent"] != 1.0 || row["failed"] != 1.0 || row["opened"] != 1.0 || row["total"] != 2.0 || list["on"] != true {
		t.Fatalf("결과 %v", row)
	}

	// 예약하고 멈춘다. 끝난 것은 멈출 수 없다
	news["title"], news["scheduledAt"] = "예약", time.Now().Add(time.Hour)
	later := int64(want(201, "POST", "/admin/push", "", admin, news)["id"].(float64))
	round()
	want(204, "POST", "/admin/push/"+strconv.FormatInt(later, 10)+"/cancel", "", admin, nil)
	want(409, "POST", "/admin/push/"+strconv.FormatInt(later, 10)+"/cancel", "", admin, nil)
	if len(got["fid-aaaaaaaa"]) != 1 {
		t.Fatal("예약한 때보다 먼저 보냈다")
	}

	// 문의 답변: 물은 사람에게 한 번. 이미 읽었으면 보내지 않는다
	ask := func() int64 {
		var q int64
		if err := db.QueryRow(ctx, "INSERT INTO inquiries(user_id, category, body) VALUES($1,'etc','질문') RETURNING id", ua).Scan(&q); err != nil {
			t.Fatal(err)
		}
		want(200, "POST", "/admin/inquiries/"+strconv.FormatInt(q, 10)+"/reply", "", admin, map[string]any{"reply": "답"})
		return q
	}
	ask()
	round()
	if n := len(got["fid-aaaaaaaa"]); n != 2 || got["fid-aaaaaaaa"][1].Message.Data["link"] != "inquiry" {
		t.Fatalf("답변 푸시 %d", n)
	}
	exec("UPDATE inquiries SET reply_read_at=now() WHERE id=$1", ask())
	round()
	// 로그아웃한 폰에는 보내지 않는다
	ask()
	want(204, "POST", "/auth/logout", a, "", nil)
	round()
	if len(got["fid-aaaaaaaa"]) != 2 {
		t.Fatal("읽은 답변이나 로그아웃한 폰에 보냈다")
	}
	// 로그아웃해 기기가 지워져도 받은 소식은 그 사람 것으로 남는다. 단추는 여는 곳이 있을 때만
	exec("DELETE FROM push_devices")
	exec("UPDATE push_messages SET link='stats' WHERE id=$1", id)
	items, err := s.pushInbox(ctx, ua)
	if err != nil || len(items) != 1 || items[0].Page.Link != "stats" || items[0].Page.Button == "" {
		t.Fatalf("로그아웃 뒤 알림 %+v %v", items, err)
	}
	want(400, "POST", "/admin/push", "", admin, map[string]any{"title": "시험", "test": true}) // 이름 · 비밀번호로 들어온 운영자에게는 앱이 없다
}

// 결제 고지: 바로 알아야 하는 것만, 한 번만, 아직 맞을 때만
func TestPushFromNotices(t *testing.T) {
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
	exec := func(sql string, args ...any) {
		t.Helper()
		if _, err := db.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	exec("DELETE FROM push_messages")
	var user int64
	if err = db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&user); err != nil {
		t.Fatal(err)
	}
	n := 0
	note := func(kind, env, age string, read bool) {
		t.Helper()
		n++
		exec(`INSERT INTO iap_notices(user_id, kind, template, env, dedupe_key, created_at, read_at) VALUES($1,$2,'T7',$3,$4,now()-$5::interval,CASE WHEN $6 THEN now() END)`,
			user, kind, env, "push-test-"+strconv.Itoa(n), age, read)
	}
	note("subscription_refunded", "production", "5 minutes", false) // 보낸다
	note("expired", "production", "5 minutes", false)               // 보낸다(구독이 없다)
	note("payment_failed", "production", "5 minutes", false)        // 유예 중인 구독이 없다: 이미 해결됐다
	note("purchase_done", "production", "5 minutes", false)         // 화면에서 봤다
	note("product_refunded", "production", "5 minutes", true)       // 읽었다
	note("product_refunded", "production", "2 days", false)         // 하루가 지났다
	note("product_refunded", "production", "1 second", false)       // 아직 1분이 안 됐다
	note("product_refunded", "sandbox", "5 minutes", false)         // 샌드박스를 보이지 않는 서버
	t.Setenv("IAP_ALLOW_SANDBOX", "")
	s := New(db)
	for range 2 {
		if err = s.pushFromNotices(ctx); err != nil {
			t.Fatal(err)
		}
	}
	rows, err := db.Query(ctx, "SELECT title FROM push_messages WHERE kind='iap' AND user_id=$1 ORDER BY title", user)
	if err != nil {
		t.Fatal(err)
	}
	var titles []string
	for rows.Next() {
		var v string
		_ = rows.Scan(&v)
		titles = append(titles, v)
	}
	if len(titles) != 2 || titles[0] != pushIAPText["subscription_refunded"][0] && titles[1] != pushIAPText["subscription_refunded"][0] {
		t.Fatalf("만든 글 %v", titles)
	}
	// 밤새 기다리는 동안 알림함에서 읽었으면 기기로 나누지 않는다
	exec("UPDATE iap_notices SET read_at=now() WHERE user_id=$1", user)
	exec("UPDATE push_messages SET scheduled_at=now()")
	s.fcm = &pusher{}
	if err = s.pushRound(ctx); err != nil {
		t.Fatal(err)
	}
	var left int
	if err = db.QueryRow(ctx, "SELECT (SELECT count(*) FROM push_deliveries)+(SELECT count(*) FROM push_messages WHERE status<>'done')").Scan(&left); err != nil || left != 0 {
		t.Fatalf("left=%d %v", left, err)
	}
}
