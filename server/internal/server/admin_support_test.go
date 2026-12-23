package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 결제 문의 기록(#51): 운영자만 쓰고, 적은 사람과 조작 기록이 남고, 회신 시각은 한 번 남으면 바뀌지 않고, 닫은 뒤 3년 지난 줄만 지워진다
func TestAdminSupportCases(t *testing.T) {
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
	if _, err = db.Exec(ctx, "DELETE FROM support_cases"); err != nil {
		t.Fatal(err)
	}
	adminSess := adminTestSession(t, "ops")
	srv := New(db)
	h := srv.Handler()
	call := func(method, path string, body any, admin bool) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, path, &buf)
		if admin {
			req.Header.Set("X-Admin-Session", adminSess)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	var user int64
	if err = db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&user); err != nil {
		t.Fatal(err)
	}
	valid := map[string]any{"channel": "email", "kind": "refund", "summary": "환불했는데 선반이 남아 있다는 문의", "userId": user}

	// 운영자가 아니면 없는 경로처럼 답한다
	for _, c := range []struct{ method, path string }{{"GET", "/admin/support"}, {"POST", "/admin/support"}, {"POST", "/admin/support/1"}} {
		if code, _ := call(c.method, c.path, valid, false); code != 404 {
			t.Fatalf("%s %s without admin: %d", c.method, c.path, code)
		}
	}
	// 틀린 입력
	for name, body := range map[string]map[string]any{
		"unknown channel": {"channel": "phone", "kind": "refund", "summary": "x"},
		"unknown kind":    {"channel": "email", "kind": "gift", "summary": "x"},
		"empty summary":   {"channel": "email", "kind": "refund", "summary": "  "},
		"long summary":    {"channel": "email", "kind": "refund", "summary": strings.Repeat("가", supportSummaryMax+1)},
		"bad user":        {"channel": "email", "kind": "refund", "summary": "x", "userId": 0},
		"future":          {"channel": "email", "kind": "refund", "summary": "x", "receivedAt": time.Now().Add(time.Hour)},
	} {
		if code, _ := call("POST", "/admin/support", body, true); code != 400 {
			t.Fatalf("%s: %d", name, code)
		}
	}
	if code, _ := call("GET", "/admin/support?status=everything", nil, true); code != 400 {
		t.Fatalf("unknown status %d", code)
	}

	code, out := call("POST", "/admin/support", valid, true)
	if code != 201 {
		t.Fatalf("create %d %v", code, out)
	}
	id := int64(out["id"].(float64))
	path := "/admin/support/" + jsonNumber(id)
	var by string
	var acked *time.Time
	if err = db.QueryRow(ctx, "SELECT created_by, acked_at FROM support_cases WHERE id=$1", id).Scan(&by, &acked); err != nil {
		t.Fatal(err)
	}
	if by == "" || acked != nil {
		t.Fatalf("created_by=%q acked=%v", by, acked)
	}
	code, out = call("GET", "/admin/support", nil, true)
	if items := out["items"].([]any); code != 200 || len(items) != 1 || int64(items[0].(map[string]any)["userId"].(float64)) != user {
		t.Fatalf("open list %d %v", code, out)
	}

	// 앱 문의에서 남긴 기록: 회신 시각은 적은 때가 아니라 문의에 답한 때고, 문의 목록에 기록 번호가 나온다
	var asked int64
	replied := time.Now().Add(-48 * time.Hour).Truncate(time.Second)
	if err = db.QueryRow(ctx, "INSERT INTO inquiries(user_id,category,body,status,reply,replied_at) VALUES($1,'payment','환불해 주세요','answered','답',$2) RETURNING id", user, replied).Scan(&asked); err != nil {
		t.Fatal(err)
	}
	caseOf := func() any {
		_, list := call("GET", "/admin/inquiries?status=answered", nil, true)
		for _, x := range list["items"].([]any) {
			if m := x.(map[string]any); int64(m["id"].(float64)) == asked {
				return m["supportCaseId"]
			}
		}
		t.Fatal("inquiry not listed")
		return nil
	}
	if got := caseOf(); got != nil {
		t.Fatalf("case before recording %v", got)
	}
	code, out = call("POST", "/admin/support", map[string]any{"channel": "app", "kind": "refund", "summary": "환불 문의", "userId": user, "inquiryId": asked, "acked": true}, true)
	if code != 201 {
		t.Fatalf("create from inquiry %d %v", code, out)
	}
	if got := caseOf(); got != out["id"] {
		t.Fatalf("case after recording %v want %v", got, out["id"])
	}
	if err = db.QueryRow(ctx, "SELECT acked_at FROM support_cases WHERE id=$1", int64(out["id"].(float64))).Scan(&acked); err != nil || acked == nil || !acked.Equal(replied) {
		t.Fatalf("acked %v want %v (%v)", acked, replied, err)
	}
	if _, err = db.Exec(ctx, "DELETE FROM support_cases WHERE inquiry_id=$1", asked); err != nil {
		t.Fatal(err)
	}

	// 빈 요청, 회신 취소는 받지 않는다
	if code, _ = call("POST", path, map[string]any{}, true); code != 400 {
		t.Fatalf("empty update %d", code)
	}
	if code, _ = call("POST", path, map[string]any{"acked": false}, true); code != 400 {
		t.Fatalf("un-ack %d", code)
	}
	if code, _ = call("POST", "/admin/support/999999999", map[string]any{"acked": true}, true); code != 404 {
		t.Fatalf("missing case %d", code)
	}

	// 회신 시각은 처음 남긴 값 그대로다
	if code, out = call("POST", path, map[string]any{"acked": true}, true); code != 200 || out["ackedAt"] == nil {
		t.Fatalf("ack %d %v", code, out)
	}
	first := out["ackedAt"].(string)
	if _, err = db.Exec(ctx, "UPDATE support_cases SET acked_at = acked_at - interval '2 days' WHERE id=$1", id); err != nil {
		t.Fatal(err)
	}
	if code, out = call("POST", path, map[string]any{"acked": true, "action": "스토어에 다시 물어 환불 반영"}, true); code != 200 {
		t.Fatalf("ack again %d", code)
	}
	if again := out["ackedAt"].(string); again == first || out["action"] != "스토어에 다시 물어 환불 반영" {
		t.Fatalf("ackedAt should stay at the stored value (moved back 2 days), got %s (first %s), action %v", again, first, out["action"])
	}
	var kept time.Time
	if err = db.QueryRow(ctx, "SELECT acked_at FROM support_cases WHERE id=$1", id).Scan(&kept); err != nil {
		t.Fatal(err)
	}
	if time.Since(kept) < 47*time.Hour {
		t.Fatalf("acked_at was overwritten: %v", kept)
	}

	// 끝내면 목록이 옮겨가고, 다시 열 수 있다
	if code, out = call("POST", path, map[string]any{"closed": true}, true); code != 200 || out["closedAt"] == nil {
		t.Fatalf("close %d %v", code, out)
	}
	if _, out = call("GET", "/admin/support", nil, true); len(out["items"].([]any)) != 0 {
		t.Fatalf("closed case still open: %v", out)
	}
	if _, out = call("GET", "/admin/support?status=closed", nil, true); len(out["items"].([]any)) != 1 {
		t.Fatalf("closed list: %v", out)
	}
	if code, out = call("POST", path, map[string]any{"closed": false}, true); code != 200 || out["closedAt"] != nil {
		t.Fatalf("reopen %d %v", code, out)
	}

	// 찾기: 사용자 번호와 종류로, 열린 것과 닫은 것을 함께 본다
	if code, out = call("POST", "/admin/support", map[string]any{"channel": "store", "kind": "double_charge", "summary": "두 번 결제됐다는 문의"}, true); code != 201 {
		t.Fatalf("second case %d %v", code, out)
	}
	second := int64(out["id"].(float64))
	if code, _ = call("POST", "/admin/support/"+strconv.FormatInt(second, 10), map[string]any{"closed": true}, true); code != 200 {
		t.Fatalf("close second %d", code)
	}
	ids := func(query string) []int64 {
		t.Helper()
		code, out := call("GET", "/admin/support?"+query, nil, true)
		if code != 200 {
			t.Fatalf("%s: %d %v", query, code, out)
		}
		var got []int64
		for _, it := range out["items"].([]any) {
			got = append(got, int64(it.(map[string]any)["id"].(float64)))
		}
		return got
	}
	for query, want := range map[string][]int64{
		"status=all": {second, id}, // 최근에 받은 순
		"status=all&userId=" + strconv.FormatInt(user, 10):                    {id},
		"status=all&kind=double_charge":                                       {second},
		"status=all&kind=sub_state":                                           nil,
		"status=open&kind=double_charge":                                      nil, // 닫은 줄은 열린 목록의 찾기에 나오지 않는다
		"status=closed&kind=double_charge":                                    {second},
		"status=all&kind=refund&userId=" + strconv.FormatInt(user, 10):        {id},
		"status=all&kind=double_charge&userId=" + strconv.FormatInt(user, 10): nil,
	} {
		if got := ids(query); !slices.Equal(got, want) {
			t.Fatalf("%s: got %v, want %v", query, got, want)
		}
	}
	for _, query := range []string{"status=all&userId=abc", "status=all&userId=0", "status=all&userId=-3", "status=all&kind=gift", "status=all&kind=refund'--", "status=everything"} {
		if code, _ = call("GET", "/admin/support?"+strings.ReplaceAll(query, "'", "%27"), nil, true); code != 400 {
			t.Fatalf("%s: %d", query, code)
		}
	}
	if code, _ = call("POST", "/admin/support/"+strconv.FormatInt(second, 10), map[string]any{"closed": false}, true); code != 200 {
		t.Fatalf("reopen second %d", code)
	}
	if _, err = db.Exec(ctx, "DELETE FROM support_cases WHERE id=$1", second); err != nil {
		t.Fatal(err)
	}

	// 없는 사용자 번호로는 적을 수 없다
	if code, _ = call("POST", "/admin/support", map[string]any{"channel": "email", "kind": "refund", "summary": "x", "userId": 999999999}, true); code != 400 {
		t.Fatalf("unknown user %d", code)
	}
	// 계정이 지워지면 줄은 남고 연결만 끊긴다
	if _, err = db.Exec(ctx, "DELETE FROM users WHERE id=$1", user); err != nil {
		t.Fatal(err)
	}
	if _, out = call("GET", "/admin/support", nil, true); len(out["items"].([]any)) != 1 || out["items"].([]any)[0].(map[string]any)["userId"] != nil {
		t.Fatalf("after account erase: %v", out)
	}

	// 조작 기록에 남는다(본문은 없다)
	var n int
	if err = db.QueryRow(ctx, "SELECT count(*) FROM admin_audit WHERE path=$1 AND status=200 AND detail <> '' AND detail NOT LIKE '%환불%'", path).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n < 3 {
		t.Fatalf("audit rows for %s: %d", path, n)
	}

	// 닫은 뒤 3년 지난 줄만 지운다. 열린 줄은 오래돼도 남는다
	if _, err = db.Exec(ctx, `INSERT INTO support_cases(received_at, channel, kind, summary, closed_at, created_by) VALUES
		(now() - interval '5 years', 'email', 'refund', 'old closed', now() - interval '3 years 1 day', 't'),
		(now() - interval '5 years', 'email', 'refund', 'recent closed', now() - interval '2 years 11 months', 't'),
		(now() - interval '5 years', 'email', 'refund', 'old open', NULL, 't')`); err != nil {
		t.Fatal(err)
	}
	supportCleaned.Lock()
	supportCleaned.at = time.Time{}
	supportCleaned.Unlock()
	srv.supportCleanup(ctx)
	rows, err := db.Query(ctx, "SELECT summary FROM support_cases WHERE created_by='t' ORDER BY summary")
	if err != nil {
		t.Fatal(err)
	}
	var left []string
	for rows.Next() {
		var s string
		_ = rows.Scan(&s)
		left = append(left, s)
	}
	if strings.Join(left, ",") != "old open,recent closed" {
		t.Fatalf("after cleanup: %v", left)
	}
}

func jsonNumber(n int64) string {
	b, _ := json.Marshal(n)
	return string(b)
}
