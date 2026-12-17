package server

import (
	"encoding/json"
	"net/http/httptest"
	"testing"
)

// 사용자 행동 집계: 날짜별 활성 사용자, 화면별 사람 수, 재방문, 결제 화면
func TestAdminUsage(t *testing.T) {
	db, ctx := auditTestDB(t)
	adminSess := adminTestSession(t, "ops")
	h := New(db).Handler()
	get := func(path string, admin bool) (int, map[string]any) {
		req := httptest.NewRequest("GET", path, nil)
		if admin {
			req.Header.Set("X-Admin-Session", adminSess)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	// 빈 상태: 0으로 나누지 않고 rate는 null
	if _, err := db.Exec(ctx, "DELETE FROM events"); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(ctx, "DELETE FROM users"); err != nil {
		t.Fatal(err)
	}
	if code, _ := get("/admin/usage", false); code != 404 {
		t.Fatalf("without login %d", code)
	}
	for _, q := range []string{"days=0", "days=91", "days=x"} {
		if code, _ := get("/admin/usage?"+q, true); code != 400 {
			t.Fatalf("%s %d", q, code)
		}
	}
	code, out := get("/admin/usage?days=7", true)
	ret := out["retention"].(map[string]any)
	if code != 200 || len(out["daily"].([]any)) != 7 || ret["day1"].(map[string]any)["rate"] != nil || ret["day7"].(map[string]any)["rate"] != nil || out["users"].(float64) != 0 {
		t.Fatalf("empty %d %v", code, out)
	}
	// 사용자 4명: a(5일 전 가입), b(5일 전 가입, 다음 날 · 5일 뒤 안 옴), c(오늘 가입), d(10일 전 가입 · 기간 밖)
	mk := func(daysAgo int) int64 {
		var id int64
		if err := db.QueryRow(ctx, "INSERT INTO users(created_at) VALUES(now() - make_interval(days => $1)) RETURNING id", daysAgo).Scan(&id); err != nil {
			t.Fatal(err)
		}
		if _, err := db.Exec(ctx, "INSERT INTO auth_identities(provider, subject, user_id) VALUES('kakao', 'member-' || $1::bigint, $1)", id); err != nil {
			t.Fatal(err)
		}
		return id
	}
	a, b, c, d := mk(5), mk(5), mk(0), mk(10)
	// a가 새 폰에서 로그인하며 남긴 빈 기기 계정: 기존 계정으로 합쳐졌으니 가입자로 세지 않는다
	if _, err := db.Exec(ctx, "INSERT INTO account_predecessors(source_id,target_id) VALUES($1,$2)", mk(0), a); err != nil {
		t.Fatal(err)
	}
	ev := func(user int64, name string, daysAgo int) {
		// 한낮(KST 12시 근처)이 되도록 날짜 경계에서 먼 시각을 쓴다
		if _, err := db.Exec(ctx, `INSERT INTO events(user_id,name,at) VALUES($1,$2,
			(((now() AT TIME ZONE 'Asia/Seoul')::date - $3::int)::timestamp + interval '12 hours') AT TIME ZONE 'Asia/Seoul')`, user, name, daysAgo); err != nil {
			t.Fatal(err)
		}
	}
	ev(a, "/book", 5) // 가입한 날
	ev(a, "/me/plans", 5)
	ev(a, "tab/shelf", 4) // 1일차 재방문
	ev(a, "/book", 0)     // 5일 뒤(7일차 아직 아님)
	ev(b, "/book", 5)
	ev(c, "/book", 0)
	ev(c, "/me/plans", 0)
	ev(d, "/book", 8) // 기간 7일 밖
	// 구매: a는 결제 화면을 열었고 샀다. d는 샀지만 이 기간 화면 기록이 없다. 샌드박스는 세지 않는다
	buy := func(user int64, env, tx string) {
		if _, err := db.Exec(ctx, `INSERT INTO iap_purchases(route,transaction_id,original_id,user_id,product_id,kind,env,state,purchased_at)
			VALUES('apple',$1,$1,$2,'p','product',$3,'paid',now())`, tx, user, env); err != nil {
			t.Fatal(err)
		}
	}
	buy(a, "production", "t1")
	buy(d, "production", "t2")
	buy(c, "sandbox", "t3")
	t.Cleanup(func() { _, _ = db.Exec(ctx, "DELETE FROM iap_purchases WHERE transaction_id IN ('t1','t2','t3')") })

	code, out = get("/admin/usage?days=7", true)
	if code != 200 {
		t.Fatalf("usage %d %v", code, out)
	}
	if out["users"].(float64) != 3 || out["views"].(float64) != 7 {
		t.Fatalf("totals %v", out)
	}
	daily := out["daily"].([]any)
	first, last := daily[0].(map[string]any), daily[6].(map[string]any) // 오래된 날부터
	if first["date"].(string) >= last["date"].(string) {
		t.Fatalf("order %v %v", first, last)
	}
	if last["users"].(float64) != 2 || last["views"].(float64) != 3 || last["signups"].(float64) != 1 {
		t.Fatalf("today %v", last)
	}
	// 5일 전: a, b 열람 3번(a 2 + b 1), 가입 2명
	five := daily[1].(map[string]any)
	if five["users"].(float64) != 2 || five["views"].(float64) != 3 || five["signups"].(float64) != 2 {
		t.Fatalf("5 days ago %v", five)
	}
	screens := out["screens"].([]any)
	top := screens[0].(map[string]any)
	if top["name"] != "/book" || top["views"].(float64) != 4 || top["users"].(float64) != 3 {
		t.Fatalf("screens %v", screens)
	}
	if top["perUser"].(float64) < 1.33 || top["perUser"].(float64) > 1.34 {
		t.Fatalf("perUser %v", top)
	}
	// 재방문: 0일차에 기록이 있는 가입자 a, b, c(d는 기간 밖). 1일차를 따질 수 있는 사람은 a, b(c는 오늘 가입)
	ret = out["retention"].(map[string]any)
	d1 := ret["day1"].(map[string]any)
	d7 := ret["day7"].(map[string]any)
	if ret["signups"].(float64) != 3 || ret["activeOnSignupDay"].(float64) != 3 || d1["eligible"].(float64) != 2 || d1["returned"].(float64) != 1 || d1["rate"].(float64) != 0.5 {
		t.Fatalf("retention %v", ret)
	}
	if d7["eligible"].(float64) != 0 || d7["rate"] != nil {
		t.Fatalf("day7 %v", d7)
	}
	// 결제: 화면을 연 사람 a, c. 실결제 구매자 a, d 중 이 기간 화면 기록이 있는 사람은 a뿐(d는 기간 밖 기록뿐)
	pay := out["payment"].(map[string]any)
	if pay["users"].(float64) != 2 || pay["buyers"].(float64) != 2 || pay["buyersViewed"].(float64) != 1 {
		t.Fatalf("payment %v", pay)
	}
	ps := pay["screens"].([]any)
	if len(ps) != 1 || ps[0].(map[string]any)["name"] != "/me/plans" || ps[0].(map[string]any)["users"].(float64) != 2 {
		t.Fatalf("pay screens %v", ps)
	}
	// 개인 단위 값은 응답에 없다
	if _, ok := out["items"]; ok {
		t.Fatalf("unexpected list %v", out)
	}
}
