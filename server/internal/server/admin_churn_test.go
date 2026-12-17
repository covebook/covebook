package server

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"testing"
	"time"
)

// 이탈: 화면 기록이 마지막 화면 · 쓴 주를 고치고, 탈퇴는 사용자 번호 없이 이유 · 직전 화면을 남기고, 운영자는 가입 주 · 떠난 주 묶음으로 본다
func TestAdminChurn(t *testing.T) {
	db, ctx := auditTestDB(t)
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	adminSess := adminTestSession(t, "ops")
	t.Setenv("FILE_DIR", t.TempDir())
	t.Setenv("S3_BUCKET", "")
	for _, q := range []string{"DELETE FROM events", "DELETE FROM churn_exits", "DELETE FROM users"} {
		if _, err := db.Exec(ctx, q); err != nil {
			t.Fatal(err)
		}
	}
	s := New(db)
	if err := s.InitializeDeletion(ctx); err != nil {
		t.Fatal(err)
	}
	h := s.Handler()
	call := func(method, path, token string, admin bool, body any) (int, map[string]any) {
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
		return w.Code, out
	}
	account := func() (string, int64) {
		code, out := call("POST", "/auth/device", "", false, nil)
		if code != 201 {
			t.Fatalf("device %d", code)
		}
		id := int64(out["userId"].(float64))
		if _, err := db.Exec(ctx, "INSERT INTO auth_identities(provider, subject, user_id) VALUES('kakao', 'member-' || $1::bigint, $1)", id); err != nil {
			t.Fatal(err)
		}
		return out["token"].(string), id
	}

	// 빈 상태와 잘못된 값
	if code, _ := call("GET", "/admin/churn", "", false, nil); code != 404 {
		t.Fatalf("without login %d", code)
	}
	for _, q := range []string{"weeks=3", "weeks=27", "idle=6", "idle=61", "weeks=x"} {
		if code, _ := call("GET", "/admin/churn?"+q, "", true, nil); code != 400 {
			t.Fatalf("%s %d", q, code)
		}
	}
	code, out := call("GET", "/admin/churn?weeks=4", "", true, nil)
	if code != 200 || len(out["cohorts"].([]any)) != 4 || len(out["byWeek"].([]any)) != 4 || out["total"].(map[string]any)["deleted"].(float64) != 0 {
		t.Fatalf("empty %d %v", code, out)
	}

	// 화면 기록을 받으면 마지막 화면 · 시각과 쓴 주가 고쳐진다. 늦게 온 옛 기록은 마지막 화면을 덮지 않는다
	tokA, a := account()
	if code, out = call("POST", "/events", tokA, false, map[string]any{"events": []map[string]any{{"name": "/book/add", "agoSec": 30}, {"name": "/book", "agoSec": 5}}}); code != 200 || out["saved"].(float64) != 2 {
		t.Fatalf("events %d %v", code, out)
	}
	if code, _ = call("POST", "/events", tokA, false, map[string]any{"events": []map[string]any{{"name": "/essay", "agoSec": 600}}}); code != 200 {
		t.Fatal(code)
	}
	var screen string
	var weeks int
	if err := db.QueryRow(ctx, "SELECT last_screen, (SELECT count(*) FROM active_weeks WHERE user_id=$1) FROM users WHERE id=$1", a).Scan(&screen, &weeks); err != nil {
		t.Fatal(err)
	}
	if screen != "/book" || weeks != 1 {
		t.Fatalf("last screen %q weeks %d", screen, weeks)
	}

	// a: 3주 전 월요일 정오에 가입, 가입 주 · 다음 주에 쓰고 20일 전 '/book'을 마지막으로 말없이 떠남
	week0 := func(back int) time.Time {
		var w time.Time
		if err := db.QueryRow(ctx, `SELECT (date_trunc('week', now() AT TIME ZONE 'Asia/Seoul') - make_interval(weeks => $1) + interval '12 hours') AT TIME ZONE 'Asia/Seoul'`, back).Scan(&w); err != nil {
			t.Fatal(err)
		}
		return w
	}
	signed := week0(3)
	setUser := func(id int64, created, seen time.Time, screen string, activeWeeks ...int) {
		if _, err := db.Exec(ctx, "UPDATE users SET created_at=$2, last_seen_at=$3, last_screen=NULLIF($4,'') WHERE id=$1", id, created, seen, screen); err != nil {
			t.Fatal(err)
		}
		if _, err := db.Exec(ctx, "UPDATE api_tokens SET last_used_at=$2 WHERE user_id=$1", id, seen); err != nil {
			t.Fatal(err)
		}
		if _, err := db.Exec(ctx, "DELETE FROM active_weeks WHERE user_id=$1", id); err != nil {
			t.Fatal(err)
		}
		for _, k := range activeWeeks {
			if _, err := db.Exec(ctx, "INSERT INTO active_weeks VALUES($1, date_trunc('week', $2::timestamptz AT TIME ZONE 'Asia/Seoul')::date + 7 * $3)", id, created, k); err != nil {
				t.Fatal(err)
			}
		}
	}
	setUser(a, signed, time.Now().Add(-20*24*time.Hour), "/book", 0, 1)
	// b: 같은 주 가입, 가입 주와 이번 주에 씀(떠나지 않음)
	_, b := account()
	setUser(b, signed, time.Now(), "tab/shelf", 0, 3)
	// c: 같은 주 가입, 가입 주에 쓰고 갈피를 쓰다 내 정보 → 계정 화면에서 '필요한 기능이 없어요'로 탈퇴
	tokC, c := account()
	if code, _ = call("POST", "/events", tokC, false, map[string]any{"events": []map[string]any{{"name": "/bookmark/new", "agoSec": 40}, {"name": "/me", "agoSec": 20}, {"name": "/backup", "agoSec": 10}}}); code != 200 {
		t.Fatal(code)
	}
	if _, err := db.Exec(ctx, "UPDATE users SET created_at=$2 WHERE id=$1", c, signed); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(ctx, "INSERT INTO active_weeks VALUES($1, date_trunc('week', $2::timestamptz AT TIME ZONE 'Asia/Seoul')::date) ON CONFLICT DO NOTHING", c, signed); err != nil {
		t.Fatal(err)
	}
	if code, _ = call("DELETE", "/me", tokC, false, map[string]any{"confirmation": "DELETE", "reason": "missing"}); code != 202 {
		t.Fatalf("delete %d", code)
	}
	// 같은 요청을 다시 보내도(영수증) 한 줄만
	if code, _ = call("DELETE", "/me", tokC, false, map[string]any{"confirmation": "DELETE", "reason": "missing"}); code != 202 {
		t.Fatalf("delete again %d", code)
	}
	// d: 모르는 이유로 탈퇴하면 이유 없이 남는다
	tokD, _ := account()
	if code, _ = call("DELETE", "/me", tokD, false, map[string]any{"confirmation": "DELETE", "reason": "<script>"}); code != 202 {
		t.Fatalf("delete d %d", code)
	}
	var rows int
	var reason, last *string
	var stage string
	var days int
	var ks []int16
	if err := db.QueryRow(ctx, "SELECT count(*) FROM churn_exits").Scan(&rows); err != nil || rows != 2 {
		t.Fatalf("exits %d %v", rows, err)
	}
	if err := db.QueryRow(ctx, "SELECT reason, last_screen, stage, days, weeks FROM churn_exits WHERE reason IS NOT NULL").Scan(&reason, &last, &stage, &days, &ks); err != nil {
		t.Fatal(err)
	}
	if *reason != "missing" || last == nil || *last != "/bookmark/new" || stage != "signup" || days < 20 || len(ks) != 2 || ks[0] != 0 || ks[1] != 3 {
		t.Fatalf("exit %v %v %s %d %v", *reason, last, stage, days, ks)
	}
	// 탈퇴 기록에는 사용자 번호가 없다
	var cols int
	if err := db.QueryRow(ctx, "SELECT count(*) FROM information_schema.columns WHERE table_name='churn_exits' AND column_name LIKE '%user%'").Scan(&cols); err != nil || cols != 0 {
		t.Fatalf("user column %d %v", cols, err)
	}

	code, out = call("GET", "/admin/churn?weeks=4&idle=14", "", true, nil)
	if code != 200 {
		t.Fatalf("churn %d %v", code, out)
	}
	cohorts := out["cohorts"].([]any)
	first := cohorts[0].(map[string]any)
	// 3주 전 가입 묶음: a · b · c (d는 이번 주 가입). 탈퇴 대기 중인 c는 탈퇴 기록으로만 센다
	ret := first["retained"].([]any)
	if first["size"].(float64) != 3 || len(ret) != 4 || ret[0].(float64) != 3 || ret[1].(float64) != 1 || ret[3].(float64) != 2 {
		t.Fatalf("cohort %v", first)
	}
	if first["deleted"].(float64) != 1 || first["silent"].(float64) != 1 || first["reasons"].(map[string]any)["missing"].(float64) != 1 {
		t.Fatalf("cohort churn %v", first)
	}
	names := map[string]bool{}
	for _, x := range first["screens"].([]any) {
		names[x.(map[string]any)["name"].(string)] = true
	}
	if !names["/book"] || !names["/bookmark/new"] || names["/backup"] {
		t.Fatalf("screens %v", first["screens"])
	}
	total := out["total"].(map[string]any)
	if total["deleted"].(float64) != 2 || total["silent"].(float64) != 1 || total["reasons"].(map[string]any)["none"].(float64) != 1 {
		t.Fatalf("total %v", total)
	}
	// 떠난 주: a는 20일 전 주, c · d는 이번 주
	byWeek := out["byWeek"].([]any)
	last4 := byWeek[3].(map[string]any)
	if last4["deleted"].(float64) != 2 || last4["silent"].(float64) != 0 {
		t.Fatalf("this week %v", last4)
	}
	// 화면 기록이 없어도 로그인 토큰을 쓰고 있으면(옛 앱) 떠난 사람이 아니다
	if _, err := db.Exec(ctx, "UPDATE api_tokens SET last_used_at=now() WHERE user_id=$1", a); err != nil {
		t.Fatal(err)
	}
	if _, out = call("GET", "/admin/churn?weeks=4&idle=14", "", true, nil); out["total"].(map[string]any)["silent"].(float64) != 0 {
		t.Fatalf("token in use %v", out["total"])
	}
	if _, err := db.Exec(ctx, "UPDATE api_tokens SET last_used_at=now()-interval '20 days' WHERE user_id=$1", a); err != nil {
		t.Fatal(err)
	}
	// 말없이 떠남을 30일로 보면 a는 아직 떠난 사람이 아니다
	_, out = call("GET", "/admin/churn?weeks=4&idle=30", "", true, nil)
	if out["total"].(map[string]any)["silent"].(float64) != 0 {
		t.Fatalf("idle 30 %v", out["total"])
	}
}
