package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 운영 화면의 회원 조회, 서버 상태, 이용 현황 기간, 조작 기록 쪽 넘김
func TestAdminMembers(t *testing.T) {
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
	resetAdminLogin()
	adminSess := adminTestSession(t, "ops")
	h := New(db).Handler()
	call := func(method, path, token string, admin bool, body any) (int, map[string]any, string) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, path, &buf)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if admin {
			req.Header.Set("X-Admin-Session", adminSess)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out, w.Body.String()
	}
	for _, p := range []string{"/admin/users", "/admin/users/1", "/admin/system"} {
		if code, _, _ := call("GET", p, "", false, nil); code != 404 {
			t.Fatalf("로그인 없이 %s: %d", p, code)
		}
	}
	code, out, _ := call("POST", "/auth/device", "", false, nil)
	if code != 201 {
		t.Fatalf("device %d", code)
	}
	token, id := out["token"].(string), int64(out["userId"].(float64))
	nick := fmt.Sprintf("찾을_이름%d", id)
	const mail = "Reader.Kim@example.com"
	if _, err = db.Exec(ctx, "UPDATE users SET nickname=$2 WHERE id=$1", id, nick); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(ctx, "DELETE FROM auth_identities WHERE lower(email)=lower($1)", mail); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(ctx, "INSERT INTO auth_identities(provider, subject, user_id, email) VALUES('google', $1, $2, $3)", fmt.Sprintf("sub-%d", id), id, mail); err != nil {
		t.Fatal(err)
	}
	call("POST", "/events", token, false, map[string]any{"events": []any{map[string]any{"name": "/book", "agoSec": 1}}})
	call("POST", "/inquiries", token, false, map[string]any{"category": "bug", "body": "저장이 안 돼요"})
	// 찾기: 번호, 닉네임(_는 글자 그대로), 이메일(전체가 맞아야 하고 대소문자는 가리지 않는다)
	for find, want := range map[string]float64{fmt.Sprint(id): 1, "찾을_이름" + fmt.Sprint(id): 1, "reader.kim@example.com": 1, "kim@example.com": 0, fmt.Sprintf("찾을x이름%d", id): 0} {
		code, out, raw := call("GET", "/admin/users?q="+find, "", true, nil)
		if code != 200 || out["total"] != want || strings.Contains(raw, mail) != (want == 1) {
			t.Fatalf("찾기 %q: %d %v", find, code, raw)
		}
	}
	_, out, _ = call("GET", "/admin/users?login=google&q="+fmt.Sprint(id), "", true, nil)
	if row := out["items"].([]any)[0].(map[string]any); row["nickname"] != nick || row["logins"].([]any)[0] != "google" || row["role"] != "user" {
		t.Fatalf("목록 줄: %v", row)
	}
	if row := out["items"].([]any)[0].(map[string]any); row["plus"] != false || row["plusGrant"] != false {
		t.Fatalf("지급 전 플러스: %v", row)
	}
	// 운영자 지급(결제 키트 v0.12.0 iap_grants): 스토어 구독(plus)과 따로 plusGrant로 보인다. 회수하면 꺼진다
	if _, err = db.Exec(ctx, "INSERT INTO iap_grants(user_id, entitlement, expires_at, reason, granted_by) VALUES($1, 'plus', now() + interval '1 day', '시험', 'ops')", id); err != nil {
		t.Fatal(err)
	}
	_, out, _ = call("GET", "/admin/users?q="+fmt.Sprint(id), "", true, nil)
	if row := out["items"].([]any)[0].(map[string]any); row["plus"] != false || row["plusGrant"] != true {
		t.Fatalf("지급 뒤 플러스: %v", row)
	}
	if _, err = db.Exec(ctx, "UPDATE iap_grants SET revoked_at=now() WHERE user_id=$1", id); err != nil {
		t.Fatal(err)
	}
	_, out, _ = call("GET", "/admin/users?q="+fmt.Sprint(id), "", true, nil)
	if row := out["items"].([]any)[0].(map[string]any); row["plusGrant"] != false {
		t.Fatalf("회수 뒤 플러스: %v", row)
	}
	// 시험 결제(TestFlight · 샌드박스)로 얻은 구독은 plusSandbox로 가른다. 실제 결제 구독이 하나라도 있으면 꺼진다
	t.Cleanup(func() { _, _ = db.Exec(ctx, "DELETE FROM iap_subscriptions WHERE user_id=$1", id) })
	for _, env := range []string{"sandbox", "production"} {
		if _, err = db.Exec(ctx, `INSERT INTO iap_subscriptions(route,original_id,user_id,product_id,env,state,expires_at,auto_renew,billing_retry)
			VALUES('apple',$1,$2,'test.m',$3,'paid',now() + interval '1 day',true,false)`, fmt.Sprintf("member-%s-%d", env, id), id, env); err != nil {
			t.Fatal(err)
		}
		_, out, _ = call("GET", "/admin/users?q="+fmt.Sprint(id), "", true, nil)
		if row := out["items"].([]any)[0].(map[string]any); row["plus"] != true || row["plusSandbox"] != (env == "sandbox") {
			t.Fatalf("%s 구독: %v", env, row)
		}
	}
	if _, out, _ = call("GET", "/admin/users?login=device&q="+fmt.Sprint(id), "", true, nil); out["total"] != 0.0 {
		t.Fatalf("로그인을 연결한 계정은 기기 계정이 아님: %v", out)
	}
	// 스토어 심사 계정(V48): 주소 모양과 쓴 기간으로 가려 목록과 회원 수에서 빼고, 하루가 지나 다시 쓰거나 운영자가 정하면 달라진다
	if _, err = db.Exec(ctx, "DELETE FROM auth_identities WHERE email='readerkim.48213@gmail.com'"); err != nil {
		t.Fatal(err)
	}
	counts := func() (listed, members, hidden float64) {
		t.Helper()
		_, only, _ := call("GET", "/admin/users?review=only&limit=500", "", true, nil)
		for _, v := range only["items"].([]any) {
			if row := v.(map[string]any); row["id"] == float64(id) && row["reviewer"] == true {
				listed = 1
			}
		}
		_, over, _ := call("GET", "/admin/overview", "", true, nil)
		_, all, _ := call("GET", "/admin/users", "", true, nil)
		sum := over["totals"].(map[string]any)
		if all["total"] != sum["users"] || all["reviewers"] != sum["reviewers"] || only["total"] != sum["reviewers"] {
			t.Fatalf("목록과 이용 현황의 수가 다름: %v %v %v", all["total"], only["total"], sum)
		}
		return listed, sum["users"].(float64), sum["reviewers"].(float64)
	}
	_, users0, hidden0 := counts()
	step := func(what, sql string, reviewer bool) {
		t.Helper()
		if _, err := db.Exec(ctx, sql, id); err != nil {
			t.Fatal(err)
		}
		listed, users, hidden := counts()
		n := 0.0
		if reviewer {
			n = 1
		}
		if listed != n || users != users0-n || hidden != hidden0+n {
			t.Fatalf("%s: 심사 목록 %v, 회원 %v(전 %v), 심사 %v(전 %v)", what, listed, users, users0, hidden, hidden0)
		}
	}
	step("심사 주소", "UPDATE auth_identities SET email='readerkim.48213@gmail.com' WHERE user_id=$1", true)
	step("하루 뒤에도 씀", "UPDATE users SET created_at=now()-interval '2 days' WHERE id=$1", false)
	for _, on := range []bool{true, false} {
		if code, _, raw := call("POST", fmt.Sprintf("/admin/users/%d/reviewer", id), "", true, map[string]any{"reviewer": on}); code != 200 {
			t.Fatalf("심사 계정 표시 %v: %d %s", on, code, raw)
		}
		step(fmt.Sprint("운영자가 정함 ", on), "UPDATE users SET nickname=nickname WHERE id=$1", on)
	}
	if code, _, _ := call("POST", fmt.Sprintf("/admin/users/%d/reviewer", id), "", true, map[string]any{}); code != 400 {
		t.Fatalf("값 없이 표시: %d", code)
	}
	if code, _, _ := call("POST", fmt.Sprintf("/admin/users/%d/reviewer", id), "", false, map[string]any{"reviewer": true}); code != 404 {
		t.Fatalf("로그인 없이 표시: %d", code)
	}
	step("주소를 되돌림", "UPDATE auth_identities SET email='"+mail+"' WHERE user_id=$1", false)
	// 기기 종류: 앱이 홈을 열며 알림을 물을 때 보내는 platform을 그 로그인에 적는다(V44). 적기 전에는 모름, 다시 물으면 바뀐다
	platformRow := func(filter string) (float64, string) {
		t.Helper()
		_, out, raw := call("GET", "/admin/users?platform="+filter+"&q="+fmt.Sprint(id), "", true, nil)
		if out["total"] == 1.0 {
			return 1, fmt.Sprint(out["items"].([]any)[0].(map[string]any)["platforms"])
		}
		if out["total"] != 0.0 {
			t.Fatalf("기기 거르기 %s: %s", filter, raw)
		}
		return 0, ""
	}
	if n, got := platformRow("unknown"); n != 1 || got != "[]" {
		t.Fatalf("적기 전에는 모름이어야 함: %v %s", n, got)
	}
	for _, p := range []string{"android", "ios"} {
		if code, _, _ := call("GET", "/popups/next?platform="+p, token, false, nil); code != 200 {
			t.Fatalf("알림 묻기 %s: %d", p, code)
		}
		if n, got := platformRow(p); n != 1 || got != "["+p+"]" {
			t.Fatalf("기기 %s: %v %s", p, n, got)
		}
	}
	if n, _ := platformRow("android"); n != 0 {
		t.Fatal("한 로그인은 마지막에 알린 기기 하나다")
	}
	if n, _ := platformRow("unknown"); n != 0 {
		t.Fatal("기기를 알면 모름이 아님")
	}
	// 로그인 창을 닫아 빈 계정만 남은 것은 회원이 아니다: 목록 · 가입자 수에 없고, 번호나 '로그인 안 마침'으로 찾으면 보인다(2026-12-17)
	_, before, _ := call("GET", "/admin/overview", "", true, nil)
	_, list, _ := call("GET", "/admin/users", "", true, nil)
	_, dev, _ := call("POST", "/auth/device", "", false, nil)
	empty := int64(dev["userId"].(float64))
	_, after, _ := call("GET", "/admin/overview", "", true, nil)
	_, list2, _ := call("GET", "/admin/users", "", true, nil)
	if fmt.Sprint(before["users"]) != fmt.Sprint(after["users"]) || list["total"] != list2["total"] {
		t.Fatalf("빈 계정을 회원으로 셈: %v -> %v, 목록 %v -> %v", before["users"], after["users"], list["total"], list2["total"])
	}
	for _, q := range []string{"?q=" + fmt.Sprint(empty), "?login=device&q=" + fmt.Sprint(empty)} {
		if _, out, _ = call("GET", "/admin/users"+q, "", true, nil); out["total"] != 1.0 {
			t.Fatalf("빈 계정 찾기 %s: %v", q, out)
		}
	}
	// 로그인을 마치면 회원이다
	if _, err = db.Exec(ctx, "INSERT INTO auth_identities(provider, subject, user_id) VALUES('kakao', $1, $2)", fmt.Sprintf("k-%d", empty), empty); err != nil {
		t.Fatal(err)
	}
	if _, out, _ = call("GET", "/admin/users", "", true, nil); out["total"] != list["total"].(float64)+1 {
		t.Fatalf("로그인을 마친 사람이 목록에 없음: %v", out["total"])
	}
	// 쪽 넘김: next를 before로 주면 더 앞선 번호가 온다
	_, out, _ = call("GET", "/admin/users?limit=1", "", true, nil)
	if next, ok := out["next"].(float64); ok {
		_, out2, _ := call("GET", fmt.Sprintf("/admin/users?limit=1&before=%.0f", next), "", true, nil)
		if out2["items"].([]any)[0].(map[string]any)["id"].(float64) >= next {
			t.Fatalf("다음 쪽: %v", out2)
		}
	}
	for _, p := range []string{"?role=x", "?login=x", "?platform=x", "?sort=x", "?limit=0", "?before=x"} {
		if code, _, _ = call("GET", "/admin/users"+p, "", true, nil); code != 400 {
			t.Fatalf("틀린 조건 %s: %d", p, code)
		}
	}
	// 한 사람: 이메일은 가리지 않는다
	code, out, raw := call("GET", fmt.Sprintf("/admin/users/%d", id), "", true, nil)
	u, _ := out["user"].(map[string]any)
	if code != 200 || u["nickname"] != nick || u["screenViews30d"] != 1.0 || u["activeDays30d"] != 1.0 || len(out["inquiries"].([]any)) != 1 ||
		out["logins"].([]any)[0].(map[string]any)["email"] != "Reader.Kim@example.com" {
		t.Fatalf("상세: %d %v", code, raw)
	}
	if u["devices"] != 1.0 || u["devicesIos"] != 1.0 || u["devicesAndroid"] != 0.0 || fmt.Sprint(u["platforms"]) != "[ios]" {
		t.Fatalf("상세 기기: %v %v %v %v", u["devices"], u["devicesIos"], u["devicesAndroid"], u["platforms"])
	}
	// 이메일이 보이는 목록과 한 사람의 기록은 조회여도 누가 열었는지 조작 기록에 남는다. 주소는 남지 않는다
	var opened, listed, leaked int
	if err = db.QueryRow(ctx, "SELECT count(*) FILTER (WHERE path=$1), count(*) FILTER (WHERE path='/admin/users'), count(*) FILTER (WHERE detail ILIKE '%reader%' OR path ILIKE '%reader%') FROM admin_audit WHERE method='GET'", fmt.Sprintf("/admin/users/%d", id)).Scan(&opened, &listed, &leaked); err != nil || opened != 1 || listed == 0 || leaked != 0 {
		t.Fatalf("조회 기록: 상세 %d, 목록 %d, 주소 %d, %v", opened, listed, leaked, err)
	}
	if code, _, _ = call("GET", "/admin/users/999999999", "", true, nil); code != 404 {
		t.Fatalf("없는 사용자: %d", code)
	}
	// 메모: 상세와 목록에 보이고, 메모 글로도 찾고, 그사이 바뀌었으면 덮어쓰지 않고, 빈 글이면 지운다
	memoPath := fmt.Sprintf("/admin/users/%d/memo", id)
	memo := fmt.Sprintf("환불 문의\n통화함 메모%d", id)
	if code, out, raw := call("POST", memoPath, "", true, map[string]any{"memo": "  " + memo + "\n"}); code != 200 || out["memo"] != memo || out["memoBy"] != "ops" || out["memoAt"] == nil {
		t.Fatalf("메모 적기: %d %s", code, raw)
	}
	if _, out, raw := call("GET", fmt.Sprintf("/admin/users/%d", id), "", true, nil); out["user"].(map[string]any)["memo"] != memo || out["user"].(map[string]any)["memoBy"] != "ops" {
		t.Fatalf("상세의 메모: %s", raw)
	}
	if _, out, raw := call("GET", fmt.Sprintf("/admin/users?q=%s", url.QueryEscape(fmt.Sprintf("통화함 메모%d", id))), "", true, nil); out["total"] != 1.0 || out["items"].([]any)[0].(map[string]any)["memo"] != memo {
		t.Fatalf("메모로 찾기: %s", raw)
	}
	for what, want := range map[string]struct {
		code int
		in   map[string]any
	}{
		"다른 사람이 먼저 고침": {409, map[string]any{"memo": "덮어쓰기", "before": "옛 메모"}},
		"before 없음":    {409, map[string]any{"memo": "덮어쓰기"}},
		"memo 없음":      {400, map[string]any{"before": memo}},
		"너무 김":         {400, map[string]any{"memo": strings.Repeat("가", memberMemoMax+1), "before": memo}},
		"0번 글자":        {400, map[string]any{"memo": "a\x00b", "before": memo}},
	} {
		if code, _, raw := call("POST", memoPath, "", true, want.in); code != want.code {
			t.Fatalf("메모 %s: %d %s", what, code, raw)
		}
	}
	if code, _, _ := call("POST", memoPath, "", false, map[string]any{"memo": "x", "before": memo}); code != 404 {
		t.Fatalf("로그인 없이 메모: %d", code)
	}
	if code, _, _ := call("POST", "/admin/users/999999999/memo", "", true, map[string]any{"memo": "x"}); code != 404 {
		t.Fatalf("없는 사용자의 메모: %d", code)
	}
	// 앱에는 내보내지 않는다
	if code, _, raw := call("GET", "/me", token, false, nil); code != 200 || strings.Contains(raw, "메모") || strings.Contains(raw, "memo") {
		t.Fatalf("내 정보에 메모: %d %s", code, raw)
	}
	if code, out, raw := call("POST", memoPath, "", true, map[string]any{"memo": " ", "before": memo}); code != 200 || out["memo"] != "" {
		t.Fatalf("메모 지우기: %d %s", code, raw)
	}
	var inAudit int
	if err = db.QueryRow(ctx, "SELECT count(*) FROM admin_audit WHERE path=$1 AND detail NOT IN ('memo=saved', 'memo=cleared', '')", memoPath).Scan(&inAudit); err != nil || inAudit != 0 {
		t.Fatalf("조작 기록에 메모 글: %d %v", inAudit, err)
	}
	// 서버 상태
	code, out, _ = call("GET", "/admin/system", "", true, nil)
	dbInfo, _ := out["db"].(map[string]any)
	if code != 200 || dbInfo["schemaVersion"].(float64) < 1 || dbInfo["sizeBytes"].(float64) <= 0 || len(out["tables"].([]any)) == 0 || out["retention"].(map[string]any)["eventsDays"] != float64(eventsKeepDays) {
		t.Fatalf("서버 상태: %d %v", code, out)
	}
	// 이용 현황 기간
	for q, want := range map[string]int{"": 14, "?days=30": 30} {
		if _, out, _ = call("GET", "/admin/overview"+q, "", true, nil); len(out["days"].([]any)) != want {
			t.Fatalf("이용 현황 %q: %d줄", q, len(out["days"].([]any)))
		}
	}
	_, out, _ = call("GET", "/admin/overview?days=all", "", true, nil)
	days := out["days"].([]any)
	if len(days) < 1 || days[0].(map[string]any)["signups"].(float64) < 1 || float64(len(days)) != out["span"] {
		t.Fatalf("전체 기간: %v", out["span"])
	}
	if code, _, _ = call("GET", "/admin/overview?days=0", "", true, nil); code != 400 {
		t.Fatalf("days=0: %d", code)
	}
	// 조작 기록 쪽 넘김
	_, out, _ = call("GET", "/admin/audit?limit=2", "", true, nil)
	items := out["items"].([]any)
	if len(items) == 2 {
		last := items[1].(map[string]any)["id"].(float64)
		_, out, _ = call("GET", fmt.Sprintf("/admin/audit?limit=2&before=%.0f", last), "", true, nil)
		for _, x := range out["items"].([]any) {
			if x.(map[string]any)["id"].(float64) >= last {
				t.Fatalf("더 앞선 줄만 와야 함: %v", x)
			}
		}
	}
	if code, _, _ = call("GET", "/admin/audit?from=2026", "", true, nil); code != 400 {
		t.Fatalf("틀린 from: %d", code)
	}
	if _, out, _ = call("GET", "/admin/audit?to=2000-01-01T00:00:00Z", "", true, nil); len(out["items"].([]any)) != 0 {
		t.Fatalf("2000년 전 기록은 없어야 함: %v", out)
	}
}
