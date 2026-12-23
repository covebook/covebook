package server

import (
	"bytes"
	"context"
	"encoding/json"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 달 길이: 한 달 뒤는 같은 날, 그 날이 없으면 말일(28 · 29 · 30일). Go의 AddDate처럼 다음 달로 넘기지 않는다
func TestAddMonthsClamp(t *testing.T) {
	at := func(y int, m time.Month, d, h int) time.Time { return time.Date(y, m, d, h, 0, 0, 0, kstZone) }
	cases := []struct {
		from time.Time
		n    int
		want time.Time
	}{
		{at(2027, 1, 31, 10), 1, at(2027, 2, 28, 10)},  // 평년 2월
		{at(2028, 1, 31, 10), 1, at(2028, 2, 29, 10)},  // 윤년 2월
		{at(2027, 3, 31, 10), 1, at(2027, 4, 30, 10)},  // 30일 달
		{at(2027, 1, 31, 10), 2, at(2027, 3, 31, 10)},  // 두 달 뒤는 다시 31일(2월에 깎인 것이 번지지 않는다)
		{at(2027, 2, 28, 10), 1, at(2027, 3, 28, 10)},  // 2월 28일에 산 것은 3월 28일(말일로 늘리지 않는다)
		{at(2026, 8, 31, 10), 6, at(2027, 2, 28, 10)},  // 해를 넘는다
		{at(2028, 2, 29, 10), 12, at(2029, 2, 28, 10)}, // 윤일 + 1년
		{at(2026, 12, 15, 10), 1, at(2027, 1, 15, 10)}, // 해 넘김
		{at(2027, 1, 15, 10), -1, at(2026, 12, 15, 10)},
	}
	for _, c := range cases {
		if got := addMonthsClamp(c.from, c.n); !got.Equal(c.want) {
			t.Fatalf("%s + %d달 = %s, 원함 %s", c.from, c.n, got, c.want)
		}
	}
	// 한국 날짜로 센다: UTC로는 1월 31일 20시지만 한국은 2월 1일 05시 → 3월 1일 05시
	utc := time.Date(2027, 1, 31, 20, 0, 0, 0, time.UTC)
	if got := addMonthsClamp(utc, 1); !got.Equal(at(2027, 3, 1, 5)) {
		t.Fatalf("한국 날짜 기준이 아님: %s", got)
	}
	// AddDate는 1월 31일을 3월 3일로 넘긴다(그래서 쓰지 않는다)
	if got := at(2027, 1, 31, 10).AddDate(0, 1, 0); got.Month() != time.March {
		t.Fatalf("AddDate의 동작이 바뀌었다: %s", got)
	}
	for _, c := range []struct {
		y    int
		m    time.Month
		want int
	}{{2027, 2, 28}, {2028, 2, 29}, {2100, 2, 28}, {2000, 2, 29}, {2027, 4, 30}, {2027, 12, 31}, {2027, 1, 31}} {
		if got := daysIn(c.y, c.m); got != c.want {
			t.Fatalf("%d-%02d: %d일, 원함 %d일", c.y, c.m, got, c.want)
		}
	}
}

// 달마다 고객 수와 진행 중인 달의 해지율 추정(DB 없이). 1월 31일에 산 월 구독은 2월 28일에 끝나고(말일),
// 진행 중인 달의 추정은 갱신일이 지난 고객의 해지 비율을 남은 고객에게 적용한다(날 수로 늘리면 달 초에 갱신이 몰릴 때 100%를 넘는다)
func TestPayMonthsProjection(t *testing.T) {
	at := func(m time.Month, d int) time.Time { return time.Date(2027, m, d, 10, 0, 0, 0, kstZone) }
	price := int64(1000 * 1000)
	yearly := int64(12000 * 1000)
	tx := func(start time.Time, months int, p *int64) *payTx {
		return &payTx{at: start, end: addMonthsClamp(start, months), paid: true, currency: "KRW", price: p, months: months}
	}
	renewed := func(first time.Time) []*payTx {
		a := tx(first, 1, &price)
		b := tx(a.end, 1, &price)
		return []*payTx{a, b}
	}
	b := &payBook{now: at(3, 11).Add(2 * time.Hour), cust: map[string][]*payTx{
		"c1": renewed(at(2, 3)),                             // 3월 3일에 갱신함
		"c2": {tx(at(2, 5), 1, &price)},                     // 3월 5일에 끝남(해지)
		"c3": {tx(at(2, 20), 1, &price)},                    // 갱신일 3월 20일이 아직 남음
		"c4": {tx(at(2, 25), 1, &price)},                    // 갱신일 3월 25일이 아직 남음
		"c5": {tx(at(1, 1).AddDate(-1, 5, 0), 12, &yearly)}, // 연 구독(2026-06-01 ~ 2027-06-01): 이 달에 갱신일이 없다
		"c6": {tx(at(1, 31), 1, &price)},                    // 1월 31일 → 2월 28일에 끝남
		"c7": renewed(at(1, 31)),                            // 2월 28일에 갱신 → 3월 28일까지
	}}
	if got := b.cust["c6"][0].end; !got.Equal(at(2, 28)) {
		t.Fatalf("1월 31일 + 1달 = %s", got)
	}
	ms := b.months([]time.Time{time.Date(2027, 2, 1, 0, 0, 0, 0, kstZone), time.Date(2027, 3, 1, 0, 0, 0, 0, kstZone)})
	feb, mar := ms[0], ms[1]
	// 2월(28일): 시작 c5, c6, c7. c6이 2월 28일에 끝나 해지. c1~c4가 신규. 끝난 달이라 추정 없음
	if feb.DaysInMonth != 28 || feb.Partial || feb.StartCustomers != 3 || feb.Churned != 1 || feb.New != 4 || feb.EndCustomers != 6 || feb.ChurnProjected != nil {
		t.Fatalf("2월 %+v", feb)
	}
	// 3월(31일, 11일째): 시작 c1~c5, c7(6명). 갱신일이 지난 사람 c1(갱신), c2(해지) 2명, 남은 사람 c3, c4, c7 3명, c5는 이 달에 갱신일이 없다
	if mar.DaysInMonth != 31 || !mar.Partial || mar.StartCustomers != 6 || mar.Churned != 1 || mar.RenewalsDone != 2 || mar.RenewalsLeft != 3 {
		t.Fatalf("3월 %+v", mar)
	}
	// 지금까지 1/6, 추정 (1 + 3 × 1/2) ÷ 6 = 2.5/6. 날 수로 늘렸다면 1/6 × 31/10.6 ≈ 0.49
	if !near(*mar.ChurnRate, 1.0/6) || mar.ChurnProjected == nil || !near(*mar.ChurnProjected, 2.5/6) {
		t.Fatalf("3월 추정 %v %v", *mar.ChurnRate, mar.ChurnProjected)
	}
	// 갱신일이 몰린 달: 3월 1~3일에 갱신일인 다섯 명 중 셋이 해지 → 날 수로 늘리면 100%를 넘지만 추정은 3/5에 머문다
	early := &payBook{now: at(3, 4), cust: map[string][]*payTx{}}
	for i, d := range []int{1, 1, 2, 2, 3} {
		early.cust[string(rune('a'+i))] = []*payTx{tx(at(2, d), 1, &price)}
		if i < 2 {
			early.cust[string(rune('a'+i))] = renewed(at(2, d))
		}
	}
	e := early.months([]time.Time{time.Date(2027, 3, 1, 0, 0, 0, 0, kstZone)})[0]
	if e.Churned != 3 || e.RenewalsDone != 5 || e.ChurnProjected == nil || !near(*e.ChurnProjected, 0.6) {
		t.Fatalf("몰린 달 %+v %v", e, e.ChurnProjected)
	}
}

// 앱 판 비교는 숫자 마디로 한다(글자 순이면 0.10.0이 0.9.0보다 옛 판이 된다)
func TestCompareVersion(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want int
	}{{"0.10.0", "0.9.0", 1}, {"0.2.0+13", "0.2.0+9", 1}, {"0.2.0", "0.2.0", 0}, {"0.2.0+1", "0.2.0", 1}, {"1.0.0", "0.99.99", 1}, {"", "0.1.0", -1}, {"0.2", "0.2.0", -1}} {
		if got := compareVersion(c.a, c.b); got != c.want {
			t.Fatalf("%q vs %q: %d, 원함 %d", c.a, c.b, got, c.want)
		}
		if got := compareVersion(c.b, c.a); got != -c.want {
			t.Fatalf("%q vs %q (뒤집음): %d", c.b, c.a, got)
		}
	}
}

// opsEnv는 운영 지표 시험의 DB와 요청 도우미다
type opsEnv struct {
	session string
	t       *testing.T
	db      *pgxpool.Pool
	ctx     context.Context
	h       http.Handler
	day     time.Time // 오늘 한국 0시
}

func newOpsEnv(t *testing.T) *opsEnv {
	db, ctx := auditTestDB(t)
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	for _, q := range []string{"DELETE FROM events", "DELETE FROM client_errors", "DELETE FROM client_error_groups", "DELETE FROM users"} {
		if _, err := db.Exec(ctx, q); err != nil {
			t.Fatal(err)
		}
	}
	return &opsEnv{t: t, db: db, ctx: ctx, h: New(db).Handler(), session: adminTestSession(t, "ops"), day: kstMidnight(time.Now())}
}

func (e *opsEnv) call(method, path string, admin bool, body any) (int, map[string]any) {
	e.t.Helper()
	var buf bytes.Buffer
	if body != nil {
		_ = json.NewEncoder(&buf).Encode(body)
	}
	req := httptest.NewRequest(method, path, &buf)
	if admin {
		req.Header.Set("X-Admin-Session", e.session)
	}
	w := httptest.NewRecorder()
	e.h.ServeHTTP(w, req)
	out := map[string]any{}
	_ = json.Unmarshal(w.Body.Bytes(), &out)
	return w.Code, out
}

func (e *opsEnv) get(path string) map[string]any {
	e.t.Helper()
	code, out := e.call("GET", path, true, nil)
	if code != 200 {
		e.t.Fatalf("%s: %d %v", path, code, out)
	}
	return out
}

func (e *opsEnv) exec(q string, args ...any) {
	e.t.Helper()
	if _, err := e.db.Exec(e.ctx, q, args...); err != nil {
		e.t.Fatalf("%s: %v", q, err)
	}
}

// user는 그 시각에 가입한 사용자를 만든다
func (e *opsEnv) user(at time.Time) int64 {
	e.t.Helper()
	var id int64
	if err := e.db.QueryRow(e.ctx, "INSERT INTO users(created_at) VALUES($1) RETURNING id", at).Scan(&id); err != nil {
		e.t.Fatal(err)
	}
	// 로그인을 마친 사람만 회원으로 센다(isMember)
	if _, err := e.db.Exec(e.ctx, "INSERT INTO auth_identities(provider, subject, user_id) VALUES('kakao', 'member-' || $1::bigint, $1)", id); err != nil {
		e.t.Fatal(err)
	}
	return id
}

// kday는 오늘에서 d일 전 한국 날짜의 h시 m분이다
func (e *opsEnv) kday(d int, h, m int) time.Time {
	return e.day.AddDate(0, 0, -d).Add(time.Duration(h)*time.Hour + time.Duration(m)*time.Minute)
}

func (e *opsEnv) event(user int64, name string, at time.Time) {
	e.exec("INSERT INTO events(user_id, name, at) VALUES($1, $2, $3)", user, name, at)
}

func (e *opsEnv) book(user int64, id string, at time.Time) {
	e.exec("INSERT INTO editions(user_id,id,title,source,created_at,updated_at,rev) VALUES($1,$2,'T','manual',$3,$3,1) ON CONFLICT DO NOTHING", user, "e"+id, at)
	e.exec("INSERT INTO my_books(user_id,id,edition_id,status,created_at,updated_at,rev) VALUES($1,$2,$3,'want',$4,$4,1)", user, id, "e"+id, at)
}

func num(v any) float64 {
	f, _ := v.(float64)
	return f
}

func near(a, b float64) bool { return math.Abs(a-b) < 1e-6 }

// 이용 현황: DAU · WAU · MAU, 끈끈함, 앞 기간, 며칠 왔나, 신규 · 유지 · 복귀 · 이탈, 30일 넘게 안 온 사람
func TestAdminActive(t *testing.T) {
	e := newOpsEnv(t)
	if code, _ := e.call("GET", "/admin/active", false, nil); code != 404 {
		t.Fatalf("로그인 없이 %d", code)
	}
	for _, q := range []string{"days=6", "days=91", "days=x"} {
		if code, _ := e.call("GET", "/admin/active?"+q, true, nil); code != 400 {
			t.Fatalf("%s: %d", q, code)
		}
	}
	// 빈 상태: 0으로 나누지 않는다
	out := e.get("/admin/active?days=7")
	if out["latest"].(map[string]any)["stickiness"] != nil || out["period"].(map[string]any)["active"].(float64) != 0 {
		t.Fatalf("빈 상태 %v", out)
	}
	// u1: 20일 전 가입. 1 · 2일 전(이번 기간), 8 · 9일 전(앞 기간), 15일 전에 옴
	// u2: 3일 전 가입. 3 · 1일 전에 옴. u3: 40일 전 가입, 10일 전에만 옴(앞 기간). u4: 오늘 가입, 오늘 옴
	u1, u2, u3, u4 := e.user(e.kday(20, 9, 0)), e.user(e.kday(3, 9, 0)), e.user(e.kday(40, 9, 0)), e.user(e.kday(0, 0, 1))
	days := map[int64][]int{u1: {1, 2, 8, 9, 15}, u2: {3, 1}, u3: {10}, u4: {0}}
	for u, ds := range days {
		for _, d := range ds {
			e.event(u, "/book", e.kday(d, 0, 30))
			e.event(u, "tab/shelf", e.kday(d, 0, 40)) // 같은 날 두 번 와도 하루로 센다
		}
	}
	out = e.get("/admin/active?days=7")
	p, pv := out["period"].(map[string]any), out["prev"].(map[string]any)
	// 이번 기간(오늘 포함 7일): u1, u2, u4. 앞 기간(8~14일 전): u1, u3
	if p["active"].(float64) != 3 || pv["active"].(float64) != 2 || out["prevPartial"] != false {
		t.Fatalf("기간 활성 %v / %v", p, pv)
	}
	// 끝난 날(1~6일 전)의 DAU: 3일 전 1, 2일 전 1, 1일 전 2 → 4 ÷ 6일
	if !near(num(p["avgDau"]), 4.0/6) || p["days"].(float64) != 6 {
		t.Fatalf("평균 DAU %v", p)
	}
	// 앞 기간 DAU: 10일 전 1, 9일 전 1, 8일 전 1 → 3 ÷ 7일
	if !near(num(pv["avgDau"]), 3.0/7) {
		t.Fatalf("앞 기간 평균 DAU %v", pv)
	}
	if p["signups"].(float64) != 2 || pv["signups"].(float64) != 0 {
		t.Fatalf("가입 %v / %v", p, pv)
	}
	// 어제: DAU 2(u1, u2), WAU 2, MAU(28일) 3(u1, u2, u3) → 끈끈함 2/3
	l := out["latest"].(map[string]any)
	if l["dau"].(float64) != 2 || l["wau"].(float64) != 2 || l["mau"].(float64) != 3 || !near(num(l["stickiness"]), 2.0/3) || l["partial"] != false {
		t.Fatalf("어제 %v", l)
	}
	daily := out["daily"].([]any)
	if len(daily) != 7 || daily[6].(map[string]any)["date"] != e.day.Format("2006-01-02") || daily[6].(map[string]any)["dau"].(float64) != 1 || daily[6].(map[string]any)["signups"].(float64) != 1 {
		t.Fatalf("날짜별 %v", daily)
	}
	// 최근 7일 중 며칠 왔나: u1 2일, u2 2일, u4 1일
	ad := out["activeDays"].([]any)
	if ad[0].(map[string]any)["users"].(float64) != 1 || ad[1].(map[string]any)["users"].(float64) != 2 || ad[2].(map[string]any)["users"].(float64) != 0 {
		t.Fatalf("며칠 왔나 %v", ad)
	}
	// 이번 주(월요일부터 오늘까지) 온 사람 = 신규 + 유지 + 복귀. 오늘 가입한 u4는 신규다
	mon := (int(e.day.Weekday()) + 6) % 7 // 오늘이 월요일에서 며칠 지났나
	var thisWeek float64
	for _, ds := range days {
		for _, d := range ds {
			if d <= mon {
				thisWeek++
				break
			}
		}
	}
	life := out["lifecycle"].([]any)
	last := life[len(life)-1].(map[string]any)
	if last["inProgress"] != true || last["new"].(float64) < 1 || last["new"].(float64)+last["returning"].(float64)+last["resurrecting"].(float64) != thisWeek {
		t.Fatalf("이번 주 %v (온 사람 %v)", last, thisWeek)
	}
	// 30일 넘게 안 온 사람: 토큰이 없으면 가입 시각으로 센다 → 40일 전 가입한 u3
	if in := out["inactive30"].(map[string]any); in["users"].(float64) != 1 || in["total"].(float64) != 4 {
		t.Fatalf("30일 %v", in)
	}
	// 90일을 고르면 앞 기간은 보관 기간 밖이다
	if out = e.get("/admin/active?days=90"); out["prevPartial"] != true || len(out["daily"].([]any)) != 90 {
		t.Fatalf("90일 %v", out["prevPartial"])
	}
}

// 가입 주차별 재방문표와 N일차 곡선, 활성화 후보
func TestAdminRetention(t *testing.T) {
	e := newOpsEnv(t)
	if code, _ := e.call("GET", "/admin/retention", false, nil); code != 404 {
		t.Fatalf("로그인 없이 %d", code)
	}
	for _, q := range []string{"weeks=0", "weeks=13", "mode=x"} {
		if code, _ := e.call("GET", "/admin/retention?"+q, true, nil); code != 400 {
			t.Fatalf("%s: %d", q, code)
		}
	}
	// 두 주 전 주(월요일 ws)에 세 사람이 가입했다. c1: 가입한 날과 7일 뒤에 옴. c2: 가입한 날과 오늘 옴. c3: 안 옴
	mon := (int(e.day.Weekday()) + 6) % 7
	ws := 14 + mon // 두 주 전 월요일이 오늘에서 며칠 전인가
	c1, c2, c3 := e.user(e.kday(ws, 10, 0)), e.user(e.kday(ws, 11, 0)), e.user(e.kday(ws, 12, 0))
	_ = c3
	e.event(c1, "/book", e.kday(ws, 10, 30))
	e.event(c1, "/book", e.kday(ws-7, 10, 30))
	e.event(c2, "/book", e.kday(ws, 11, 30))
	e.event(c2, "/book", e.kday(0, 0, 1))
	// 활성화: c1은 가입한 날 독서 기록을 남겼다
	e.exec(`INSERT INTO sessions(user_id,id,started_at,ended_at,duration_ms,created_at,updated_at,rev) VALUES($1,'s1',$2,$2,1000,$2,$2,1)`, c1, e.kday(ws, 10, 40))

	cell := func(out map[string]any, week string, k int) map[string]any {
		for _, c := range out["cohorts"].([]any) {
			if c.(map[string]any)["week"] == week {
				return c.(map[string]any)["cells"].([]any)[k].(map[string]any)
			}
		}
		t.Fatalf("코호트 %s 없음: %v", week, out["cohorts"])
		return nil
	}
	week := e.kday(ws, 0, 0).Format("2006-01-02")
	on := e.get("/admin/retention?weeks=4&mode=on")
	// 정확히 그 주: 0주차 c1, c2(2/3), 1주차 c1(1/3), 2주차는 이번 주라 아직 안 끝남
	if c := cell(on, week, 0); c["active"].(float64) != 2 || c["size"].(float64) != 3 || c["done"] != true {
		t.Fatalf("on 0주차 %v", c)
	}
	if c := cell(on, week, 1); c["active"].(float64) != 1 || c["done"] != true {
		t.Fatalf("on 1주차 %v", c)
	}
	if c := cell(on, week, 2); c["done"] != false || c["active"].(float64) != 1 {
		t.Fatalf("on 2주차(진행 중) %v", c)
	}
	// 평균 행: 끝난 칸만, 크기로 가중. 1주차는 이 코호트만 끝났다 → 1/3
	if a := on["average"].([]any)[1].(map[string]any); a["active"].(float64) != 1 || a["size"].(float64) != 3 || !near(num(a["rate"]), 1.0/3) {
		t.Fatalf("평균 %v", a)
	}
	after := e.get("/admin/retention?weeks=4")
	// 그 주나 그 뒤: 1주차에 c1(7일 뒤), c2(오늘) → 2/3
	if after["mode"] != "after" || cell(after, week, 1)["active"].(float64) != 2 {
		t.Fatalf("after 1주차 %v", cell(after, week, 1))
	}
	// N일차: 7일차에 정확히 온 사람 c1, 7일차나 그 뒤에 온 사람 c1, c2. 분모는 세 사람 다
	p7 := after["curve"].([]any)[6].(map[string]any)
	if p7["day"].(float64) != 7 || p7["eligible"].(float64) != 3 || p7["on"].(float64) != 1 || p7["after"].(float64) != 2 {
		t.Fatalf("7일차 %v", p7)
	}
	// 활성화: 독서 기록을 남긴 c1은 7~13일차에 왔고, 안 남긴 c2 · c3는 안 왔다
	act := after["activation"].(map[string]any)
	if act["cohort"].(float64) != 3 {
		t.Fatalf("활성화 코호트 %v", act)
	}
	for _, c := range act["candidates"].([]any) {
		c := c.(map[string]any)
		if c["key"] == "session" && (c["did"].(float64) != 1 || c["didReturned"].(float64) != 1 || c["not"].(float64) != 2 || c["notReturned"].(float64) != 0) {
			t.Fatalf("독서 기록 후보 %v", c)
		}
		if c["key"] == "book" && c["did"].(float64) != 0 {
			t.Fatalf("책 후보 %v", c)
		}
	}
}

// 깔때기: 단계 수, 차례(앞 단계 뒤의 기록만), 창, 걸린 시간 중앙값, 앞 기간
func TestAdminFunnel(t *testing.T) {
	e := newOpsEnv(t)
	t.Cleanup(func() { _, _ = e.db.Exec(e.ctx, "DELETE FROM iap_purchases WHERE transaction_id = 'funnel-1'") })
	if code, _ := e.call("GET", "/admin/funnel", false, nil); code != 404 {
		t.Fatalf("로그인 없이 %d", code)
	}
	for _, q := range []string{"days=0", "days=91", "window=0", "window=31"} {
		if code, _ := e.call("GET", "/admin/funnel?"+q, true, nil); code != 400 {
			t.Fatalf("%s: %d", q, code)
		}
	}
	t0 := e.kday(3, 1, 0)
	h := time.Hour
	f1, f2, f3, f4 := e.user(t0), e.user(t0), e.user(e.kday(5, 1, 0)), e.user(t0)
	_ = f4 // 아무것도 안 함
	// f1: 1시간 뒤 책, 2시간 뒤 갈피, 3시간 뒤 결제 화면, 4시간 뒤 결제
	e.book(f1, "b1", t0.Add(h))
	e.exec("INSERT INTO bookmarks(user_id,id,my_book_id,body,created_at,updated_at,rev) VALUES($1,'m1','b1','문장',$2,$2,1)", f1, t0.Add(2*h))
	e.event(f1, "/me/plans", t0.Add(3*h))
	e.exec(`INSERT INTO iap_purchases(route,transaction_id,original_id,user_id,product_id,kind,env,state,purchased_at,currency,price_milli)
		VALUES('apple','funnel-1','funnel-1',$1,'p','product','production','paid',$2,'KRW',1000)`, f1, t0.Add(4*h))
	// f2: 30분 뒤 결제 화면(책보다 앞이라 세지 않는다), 1시간 뒤 책, 하루 뒤 감상
	e.event(f2, "/me/plans", t0.Add(30*time.Minute))
	e.book(f2, "b2", t0.Add(h))
	e.exec("INSERT INTO essays(user_id,id,my_book_id,body,created_at,updated_at,rev) VALUES($1,'s2','b2','감상',$2,$2,1)", f2, t0.Add(24*h))
	// f3: 5일 전 가입, 3일 뒤 책
	e.book(f3, "b3", e.kday(5, 1, 0).Add(72*h))
	// 앞 기간(8~14일 전) 가입 한 사람
	e.user(e.kday(10, 1, 0))

	out := e.get("/admin/funnel?days=7&window=7")
	steps := out["steps"].([]any)
	want := []float64{4, 3, 2, 1, 1}
	for i, s := range steps {
		if s.(map[string]any)["users"].(float64) != want[i] {
			t.Fatalf("단계 %d: %v", i, steps)
		}
	}
	// 책까지: f1 1시간, f2 1시간, f3 3일 → 중앙값 1시간. 기록까지: f1 1시간, f2 23시간 → 12시간
	if num(steps[1].(map[string]any)["medianSeconds"]) != 3600 || num(steps[2].(map[string]any)["medianSeconds"]) != 12*3600 || steps[0].(map[string]any)["medianSeconds"] != nil {
		t.Fatalf("걸린 시간 %v", steps)
	}
	if out["cohort"].(float64) != 4 || out["prev"].(map[string]any)["cohort"].(float64) != 1 || out["prevPartial"] != false {
		t.Fatalf("코호트 %v", out)
	}
	// 창 2일: f3의 책(3일 뒤)은 빠진다
	out = e.get("/admin/funnel?days=7&window=2")
	if steps = out["steps"].([]any); steps[1].(map[string]any)["users"].(float64) != 2 {
		t.Fatalf("창 2일 %v", steps)
	}
}

// 사용자 행동: 세션 자르기, 화면 흐름(최소 인원), 들어온 화면, 기능 쓰는 비율, 요일 · 시간, 앞 기간
func TestAdminUsageExtra(t *testing.T) {
	e := newOpsEnv(t)
	for _, q := range []string{"gap=4", "gap=121", "minUsers=0", "minUsers=51"} {
		if code, _ := e.call("GET", "/admin/usage?"+q, true, nil); code != 400 {
			t.Fatalf("%s: %d", q, code)
		}
	}
	g1, g2 := e.user(e.kday(30, 1, 0)), e.user(e.kday(30, 1, 0))
	for _, x := range []struct {
		u    int64
		name string
		h, m int
	}{{g1, "/book", 12, 0}, {g1, "/book/add", 12, 5}, {g1, "/book", 12, 10}, {g1, "tab/shelf", 13, 0}, {g1, "/book", 13, 1}, {g2, "/book", 12, 0}, {g2, "/book/add", 12, 3}} {
		e.event(x.u, x.name, e.kday(1, x.h, x.m))
	}
	e.event(g1, "/book", e.kday(10, 12, 0)) // 앞 기간
	e.book(g1, "b1", e.kday(1, 12, 5))
	out := e.get("/admin/usage?days=7&gap=30&minUsers=1")
	// 세션(30분): g1은 12:00~12:10과 13:00~13:01 두 번, g2는 한 번 → 3번, 2명, 세션당 화면 7/3, 길이 600 · 60 · 180초 → 중앙값 180
	s := out["sessions"].(map[string]any)
	if s["count"].(float64) != 3 || s["users"].(float64) != 2 || !near(num(s["screensPerSession"]), 7.0/3) || num(s["medianSeconds"]) != 180 || !near(num(s["perUser"]), 1.5) {
		t.Fatalf("세션 %v", s)
	}
	flow := func(out map[string]any, from, to string) map[string]any {
		for _, f := range out["flows"].([]any) {
			if f.(map[string]any)["from"] == from && f.(map[string]any)["to"] == to {
				return f.(map[string]any)
			}
		}
		return nil
	}
	if f := flow(out, "/book", "/book/add"); f == nil || f["count"].(float64) != 2 || f["users"].(float64) != 2 {
		t.Fatalf("흐름 %v", out["flows"])
	}
	if f := flow(out, "/book/add", "/book"); f == nil || f["count"].(float64) != 1 {
		t.Fatalf("흐름 %v", out["flows"])
	}
	if flow(out, "/book", "tab/shelf") != nil { // 50분 떨어져 다른 세션
		t.Fatalf("세션을 넘은 흐름 %v", out["flows"])
	}
	if len(out["flows"].([]any)) != 3 {
		t.Fatalf("흐름 수 %v", out["flows"])
	}
	entry := out["entries"].([]any)[0].(map[string]any)
	if entry["to"] != "/book" || entry["count"].(float64) != 2 {
		t.Fatalf("들어온 화면 %v", out["entries"])
	}
	// 최소 2명: 두 사람이 다 지난 /book → /book/add만 남는다
	if out2 := e.get("/admin/usage?days=7&gap=30&minUsers=2"); len(out2["flows"].([]any)) != 1 {
		t.Fatalf("최소 인원 %v", out2["flows"])
	}
	// 60분: g1은 한 세션이 되어 /book → tab/shelf 흐름이 생긴다
	out60 := e.get("/admin/usage?days=7&gap=60&minUsers=1")
	if out60["sessions"].(map[string]any)["count"].(float64) != 2 || flow(out60, "/book", "tab/shelf") == nil {
		t.Fatalf("60분 %v", out60["sessions"])
	}
	// 기능: 책을 넣은 사람 g1 → 활성 2명 중 1명
	for _, f := range out["features"].([]any) {
		f := f.(map[string]any)
		if f["key"] == "book" && (f["users"].(float64) != 1 || f["base"].(float64) != 2 || !near(num(f["rate"]), 0.5) || f["once"].(float64) != 1) {
			t.Fatalf("책 %v", f)
		}
		if f["key"] == "essay" && f["users"].(float64) != 0 {
			t.Fatalf("감상 %v", f)
		}
	}
	// 요일 · 시간: 어제 12시 5번(2명), 13시 2번(1명)
	dow := int(e.kday(1, 12, 0).Weekday())
	if dow == 0 {
		dow = 7
	}
	var at12, at13 map[string]any
	for _, c := range out["heatmap"].([]any) {
		c := c.(map[string]any)
		if int(c["dow"].(float64)) == dow && c["hour"].(float64) == 12 {
			at12 = c
		}
		if int(c["dow"].(float64)) == dow && c["hour"].(float64) == 13 {
			at13 = c
		}
	}
	if at12 == nil || at12["views"].(float64) != 5 || at12["users"].(float64) != 2 || at13 == nil || at13["views"].(float64) != 2 {
		t.Fatalf("시간대 %v", out["heatmap"])
	}
	if pv := out["prev"].(map[string]any); pv["users"].(float64) != 1 || pv["views"].(float64) != 1 || out["prevPartial"] != false {
		t.Fatalf("앞 기간 %v", pv)
	}
}

// 앱 오류: 오류 없는 사용자 비율, 상태와 메모, 해결 뒤 더 새 판에서 다시 나타남, 조작 기록
func TestAdminErrorStatus(t *testing.T) {
	e := newOpsEnv(t)
	e.exec("DELETE FROM admin_audit")
	device := func() (string, int64) {
		code, out := e.call("POST", "/auth/device", false, nil)
		if code != 201 {
			t.Fatalf("device %d", code)
		}
		return out["token"].(string), int64(out["userId"].(float64))
	}
	send := func(token, app string) {
		var buf bytes.Buffer
		_ = json.NewEncoder(&buf).Encode(map[string]any{"app": app, "os": "android 14", "errors": []any{map[string]any{"kind": "dart", "type": "StateError", "message": "x", "stack": testStack, "screen": "/book", "agoSec": 0}}})
		req := httptest.NewRequest("POST", "/errors", &buf)
		req.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		e.h.ServeHTTP(w, req)
		if w.Code != 200 {
			t.Fatalf("errors %d %s", w.Code, w.Body.String())
		}
	}
	a, aID := device()
	b, bID := device()
	c, cID := device()
	// 1분 전으로 두면 자정 바로 뒤에는 어제 것이 된다(2026-12-22 0시 CI)
	for _, u := range []int64{aID, bID, cID} {
		e.event(u, "/book", time.Now())
	}
	send(a, "0.2.0")
	out := e.get("/admin/errors?days=7")
	// 앱을 쓴 사람 3명 중 1명이 오류 → 오류 없는 사용자 2/3
	per := out["period"].(map[string]any)
	if per["users"].(float64) != 1 || per["activeUsers"].(float64) != 3 || !near(num(per["errorFree"]), 2.0/3) || out["prevPartial"] != false {
		t.Fatalf("오류 없는 사용자 %v", per)
	}
	day := out["daily"].([]any)[len(out["daily"].([]any))-1].(map[string]any)
	if day["activeUsers"].(float64) != 3 || day["users"].(float64) != 1 {
		t.Fatalf("오늘 %v", day)
	}
	g := out["groups"].([]any)[0].(map[string]any)
	fp := g["fingerprint"].(string)
	if g["state"].(map[string]any)["status"] != "open" || g["users24h"].(float64) != 1 {
		t.Fatalf("묶음 %v", g)
	}
	path := "/admin/errors/" + fp + "/status"
	if code, _ := e.call("POST", path, false, map[string]any{"status": "resolved"}); code != 404 {
		t.Fatalf("로그인 없이 %d", code)
	}
	for _, body := range []any{map[string]any{}, map[string]any{"status": "done"}, map[string]any{"note": strings.Repeat("가", errorNoteMax+1)}} {
		if code, _ := e.call("POST", path, true, body); code != 400 {
			t.Fatalf("%v: %d", body, code)
		}
	}
	if code, _ := e.call("POST", "/admin/errors/ZZ/status", true, map[string]any{"status": "ignored"}); code != 400 {
		t.Fatalf("모양이 틀린 지문 %d", code)
	}
	if code, _ := e.call("POST", "/admin/errors/0123abcd/status", true, map[string]any{"status": "ignored"}); code != 404 {
		t.Fatalf("없는 묶음 %d", code)
	}
	code, res := e.call("POST", path, true, map[string]any{"status": "resolved"})
	st := res["state"].(map[string]any)
	if code != 200 || st["status"] != "resolved" || st["resolvedVersion"] != "0.2.0" || st["regressed"] != false || st["updatedBy"] != "ops" {
		t.Fatalf("해결 %d %v", code, res)
	}
	// 메모만 바꿔도 상태는 그대로
	if code, res = e.call("POST", path, true, map[string]any{"note": "  다음 판에서 고침  "}); code != 200 || res["state"].(map[string]any)["status"] != "resolved" || res["state"].(map[string]any)["note"] != "다음 판에서 고침" {
		t.Fatalf("메모 %d %v", code, res)
	}
	// 같은 판(업데이트 안 한 사람)에서 다시 나면 다시 나타남이 아니다
	send(b, "0.2.0")
	st = e.get("/admin/errors?days=7")["groups"].([]any)[0].(map[string]any)["state"].(map[string]any)
	if st["regressed"] != false || st["oldVersionHits"].(float64) != 1 {
		t.Fatalf("같은 판 %v", st)
	}
	// 더 새 판(0.10.0 > 0.2.0, 글자 순으로는 앞)에서 나면 다시 나타남
	send(c, "0.10.0")
	out = e.get("/admin/errors?days=7")
	st = out["groups"].([]any)[0].(map[string]any)["state"].(map[string]any)
	if st["regressed"] != true || st["regressedVersion"] != "0.10.0" || out["counts"].(map[string]any)["regressed"].(float64) != 1 {
		t.Fatalf("다시 나타남 %v", st)
	}
	if v := out["versions"].([]any); len(v) != 2 || v[0].(map[string]any)["version"] != "0.10.0" || v[1].(map[string]any)["users"].(float64) != 2 {
		t.Fatalf("판별 %v", v)
	}
	// 상세에도 상태가 붙는다
	if d := e.get("/admin/errors/" + fp + "?days=7"); d["state"].(map[string]any)["regressed"] != true {
		t.Fatalf("상세 %v", d["state"])
	}
	// 미해결로 되돌리면 해결 판이 지워지고 다시 나타남도 아니다
	if code, res = e.call("POST", path, true, map[string]any{"status": "open"}); code != 200 || res["state"].(map[string]any)["resolvedVersion"] != "" || res["state"].(map[string]any)["regressed"] != false {
		t.Fatalf("되돌리기 %d %v", code, res)
	}
	// 조작 기록: 누가, 경로, 바꾼 것(메모 글은 남기지 않는다)
	var n int
	var detail string
	if err := e.db.QueryRow(e.ctx, "SELECT count(*), string_agg(detail, '|' ORDER BY id) FROM admin_audit WHERE path=$1 AND status=200 AND actor='ops'", path).Scan(&n, &detail); err != nil {
		t.Fatal(err)
	}
	if n != 3 || detail != "status=resolved|note|status=open" || strings.Contains(detail, "고침") {
		t.Fatalf("조작 기록 %d %q", n, detail)
	}
	if out = e.get("/admin/errors?days=30"); out["prevPartial"] != true {
		t.Fatalf("30일 앞 기간 %v", out["prevPartial"])
	}
}

// 결제 지표: 달마다 시작 · 끝 고객, 신규 · 복귀 · 해지, MRR 변화, 매출과 사용자당 매출, 유료 전환, 구독 유지(지어낸 금액)
func TestAdminPayMetrics(t *testing.T) {
	e := newOpsEnv(t)
	for _, q := range []string{"DELETE FROM iap_purchases", "DELETE FROM iap_withdrawn_purchases", "DELETE FROM iap_subscriptions", "DELETE FROM iap_withdrawn_subscriptions"} {
		e.exec(q)
	}
	e.exec(`INSERT INTO iap_products(route, product_id, kind, entitlement) VALUES('apple','test.m','subscription','plus'), ('apple','test.y','subscription','plus') ON CONFLICT DO NOTHING`)
	e.exec(`INSERT INTO iap_plans(route, product_id, plan_id, period) VALUES('apple','test.m','','month'), ('apple','test.y','','year') ON CONFLICT DO NOTHING`)
	t.Cleanup(func() {
		for _, q := range []string{"DELETE FROM iap_purchases", "DELETE FROM iap_withdrawn_purchases", "DELETE FROM iap_subscriptions", "DELETE FROM iap_withdrawn_subscriptions",
			"DELETE FROM iap_plans WHERE product_id IN ('test.m','test.y')", "DELETE FROM iap_products WHERE product_id IN ('test.m','test.y')"} {
			_, _ = e.db.Exec(e.ctx, q)
		}
	})
	if code, _ := e.call("GET", "/admin/paymetrics", false, nil); code != 404 {
		t.Fatalf("로그인 없이 %d", code)
	}
	for _, q := range []string{"months=0", "months=25"} {
		if code, _ := e.call("GET", "/admin/paymetrics?"+q, true, nil); code != 400 {
			t.Fatalf("%s: %d", q, code)
		}
	}
	k := time.Now().In(kstZone)
	ms := func(n int) time.Time { return time.Date(k.Year(), k.Month()+time.Month(n), 1, 0, 0, 0, 0, kstZone) }
	d := 24 * time.Hour
	now := time.Now()
	old := ms(-3).Add(-time.Hour)
	ua, ub, uc, ue, uf := e.user(old), e.user(old), e.user(ms(-1).Add(d)), e.user(old), e.user(old)
	ug := e.user(ms(-1).Add(d)) // 가입만 함
	_ = ug
	tx := func(table string, user any, orig, id, product string, at time.Time, state string, revoked any, price int64, offer any, kind string) {
		cols := "route,transaction_id,original_id,product_id,kind,env,state,purchased_at,revoked_at,currency,price_milli,offer_kind"
		vals := "'apple',$1,$2,$3,$9,'production',$4,$5,$6,'KRW',$7,$8"
		args := []any{id, orig, product, state, at, revoked, price, offer, kind}
		if table == "iap_purchases" {
			cols += ",user_id"
			vals += ",$10"
			args = append(args, user)
		} else {
			cols += ",id"
			vals += ",nextval('iap_purchases_id_seq')"
		}
		e.exec("INSERT INTO "+table+"("+cols+") VALUES("+vals+")", args...)
	}
	sub := func(table string, user any, orig, product, state string, expires time.Time, auto bool, retry bool) {
		if table == "iap_subscriptions" {
			e.exec(`INSERT INTO iap_subscriptions(route,original_id,user_id,product_id,env,state,expires_at,auto_renew,billing_retry) VALUES('apple',$1,$2,$3,'production',$4,$5,$6,$7)`, orig, user, product, state, expires, auto, retry)
			return
		}
		e.exec(`INSERT INTO iap_withdrawn_subscriptions(id,route,original_id,product_id,env,state,expires_at,auto_renew,billing_retry) VALUES(nextval('iap_subscriptions_id_seq'),'apple',$1,$2,'production',$3,$4,$5,$6)`, orig, product, state, expires, auto, retry)
	}
	P := "iap_purchases"
	// A: 월 3000, 석 달 동안 갱신, 지금도 이용 중
	tx(P, ua, "A", "A1", "test.m", ms(-3).Add(d), "paid", nil, 3000, nil, "subscription")
	tx(P, ua, "A", "A2", "test.m", ms(-2).Add(d), "paid", nil, 3000, nil, "subscription")
	tx(P, ua, "A", "A3", "test.m", ms(-1).Add(d), "paid", nil, 3000, nil, "subscription")
	sub("iap_subscriptions", ua, "A", "test.m", "paid", now.Add(10*d), true, false)
	// B: 두 달 전에 한 번, 자동 갱신을 꺼서 지난달에 끝남
	tx(P, ub, "B", "B1", "test.m", ms(-2).Add(2*d), "paid", nil, 3000, nil, "subscription")
	sub("iap_subscriptions", ub, "B", "test.m", "inactive", addMonthsClamp(ms(-2).Add(2*d), 1), false, false)
	// C: 지난달 연 12000(월 1000)
	tx(P, uc, "C", "C1", "test.y", ms(-1).Add(3*d), "paid", nil, 12000, nil, "subscription")
	sub("iap_subscriptions", uc, "C", "test.y", "paid", now.Add(300*d), true, false)
	// D: 두 달 전에 사고 나흘 뒤 환불(같은 달에 시작하고 끝나 시작 · 끝 고객에 없다)
	tx(P, uf, "D", "D1", "test.m", ms(-2).Add(d), "revoked", ms(-2).Add(5*d), 3000, nil, "subscription")
	sub("iap_subscriptions", uf, "D", "test.m", "revoked", ms(-2).Add(5*d), false, false)
	// D1은 일부(40%)만 환불됐다: 환불 매출은 3000이 아니라 1200이다
	e.exec("UPDATE iap_purchases SET refund_milli_percent=40000 WHERE transaction_id='D1'")
	// E1: 석 달 전에 사고 결제 재시도 끝에 두 달 전 끝남. E2: 같은 사람이 지난달 다시 삼(복귀). 해지 예약 중
	tx(P, ue, "E1", "E11", "test.m", ms(-3).Add(d), "paid", nil, 3000, nil, "subscription")
	sub("iap_subscriptions", ue, "E1", "test.m", "inactive", ms(-2).Add(d), true, true)
	tx(P, ue, "E2", "E21", "test.m", ms(-1).Add(4*d), "paid", nil, 3000, nil, "subscription")
	sub("iap_subscriptions", ue, "E2", "test.m", "paid", now.Add(5*d), false, false)
	// F: 무료 체험(돈을 내지 않아 세지 않는다)과 지난달 한 번 사는 상품 1000
	tx(P, uf, "F", "F1", "test.m", ms(-1).Add(d), "paid", nil, 0, "free_trial", "subscription")
	tx(P, uf, "G1", "G1", "shelf", ms(-1).Add(2*d), "paid", nil, 1000, nil, "product")
	// W: 탈퇴한 계정의 구독(옮겨진 줄). 두 달 전에 사고 지난달에 끝남
	tx("iap_withdrawn_purchases", nil, "W", "W1", "test.m", ms(-2).Add(d), "paid", nil, 3000, nil, "subscription")
	sub("iap_withdrawn_subscriptions", nil, "W", "test.m", "inactive", ms(-1).Add(d), false, false)
	// 지난달 화면 기록: ua, ub
	e.event(ua, "/book", ms(-1).Add(5*d+12*time.Hour))
	e.event(ub, "/book", ms(-1).Add(5*d+12*time.Hour))

	out := e.get("/admin/paymetrics?months=3")
	months := out["monthly"].([]any)
	if out["available"] != true || len(months) != 3 {
		t.Fatalf("달 수 %v", out)
	}
	m2, m1 := months[0].(map[string]any), months[1].(map[string]any)
	if m2["month"] != ms(-2).Format("2006-01") || m1["partial"] != false || months[2].(map[string]any)["partial"] != true {
		t.Fatalf("달 %v %v", m2["month"], m1["partial"])
	}
	krw := func(m map[string]any) map[string]any {
		for _, x := range m["mrr"].([]any) {
			if x.(map[string]any)["currency"] == "KRW" {
				return x.(map[string]any)
			}
		}
		t.Fatalf("KRW 없음 %v", m["mrr"])
		return nil
	}
	// 두 달 전: 시작 A, E1(2명). 끝 A, B, W(3명). 신규 B, W. 해지 E1(결제 재시도)
	if m2["startCustomers"].(float64) != 2 || m2["endCustomers"].(float64) != 3 || m2["new"].(float64) != 2 || m2["reactivated"].(float64) != 0 || m2["churned"].(float64) != 1 ||
		!near(num(m2["churnRate"]), 0.5) || m2["churnReasons"].(map[string]any)["billing"].(float64) != 1 || m2["daysInMonth"].(float64) != float64(daysIn(ms(-2).Year(), ms(-2).Month())) {
		t.Fatalf("두 달 전 %v", m2)
	}
	if x := krw(m2); x["start"].(float64) != 6000 || x["end"].(float64) != 9000 || x["new"].(float64) != 6000 || x["churn"].(float64) != 3000 || !near(num(x["grossChurnRate"]), 0.5) {
		t.Fatalf("두 달 전 MRR %v", x)
	}
	// 지난달: 시작 A, B, W. 끝 A, C, E2. 신규 C, 복귀 E2(같은 사람이 전에 냈다), 해지 B, W(자동 갱신 끔)
	if m1["startCustomers"].(float64) != 3 || m1["endCustomers"].(float64) != 3 || m1["new"].(float64) != 1 || m1["reactivated"].(float64) != 1 || m1["churned"].(float64) != 2 ||
		!near(num(m1["churnRate"]), 2.0/3) || m1["churnReasons"].(map[string]any)["voluntary"].(float64) != 2 || m1["churnRateProjected"] != nil {
		t.Fatalf("지난달 %v", m1)
	}
	// MRR: 9000 → 7000(A 3000 + C 12000÷12 + E2 3000). 신규 1000, 복귀 3000, 해지 6000
	if x := krw(m1); x["start"].(float64) != 9000 || x["end"].(float64) != 7000 || x["new"].(float64) != 1000 || x["reactivation"].(float64) != 3000 || x["churn"].(float64) != 6000 || !near(num(x["grossChurnRate"]), 6000.0/9000) {
		t.Fatalf("지난달 MRR %v", x)
	}
	// 매출: 지난달 구독 3000 + 12000 + 3000 + 0, 상품 1000, 환불 없음 → 19000. 돈을 낸 사람 ua, uc, ue, uf(상품) 4명, 화면 기록 2명
	rev := m1["revenue"].([]any)[0].(map[string]any)
	if rev["subscriptions"].(float64) != 18000 || rev["products"].(float64) != 1000 || rev["refunds"].(float64) != 0 || rev["net"].(float64) != 19000 ||
		m1["payingUsers"].(float64) != 4 || num(m1["mau"]) != 2 || num(rev["arpu"]) != 9500 || num(rev["arppu"]) != 4750 {
		t.Fatalf("지난달 매출 %v %v", rev, m1)
	}
	// 두 달 전: 구독 A2 + B + D + W = 12000, 환불 D 3000의 40% 1200 → 10800. 돈을 낸 사람(환불 뺌) A, B, W
	rev = m2["revenue"].([]any)[0].(map[string]any)
	if rev["subscriptions"].(float64) != 12000 || rev["refunds"].(float64) != 1200 || rev["net"].(float64) != 10800 || m2["payingUsers"].(float64) != 3 {
		t.Fatalf("두 달 전 매출 %v %v", rev, m2["payingUsers"])
	}
	// 유료 전환: 지난달 가입 uc, ug 중 30일 안에 낸 사람 uc
	var conv map[string]any
	for _, c := range out["conversion"].([]any) {
		if c.(map[string]any)["month"] == ms(-1).Format("2006-01") {
			conv = c.(map[string]any)
		}
	}
	if conv == nil || conv["signups"].(float64) != 2 || conv["within30"].(float64) != 1 || conv["toDate"].(float64) != 1 {
		t.Fatalf("전환 %v", out["conversion"])
	}
	// 구독 유지(월): 두 달 전 첫 결제 B, D, W. 첫 결제 환불 D. 첫 갱신: 셋 다 기회가 지났고 아무도 갱신하지 않음
	ret := out["retention"].(map[string]any)
	var co map[string]any
	for _, c := range ret["month"].([]any) {
		if c.(map[string]any)["month"] == ms(-2).Format("2006-01") {
			co = c.(map[string]any)
		}
	}
	if co == nil || co["size"].(float64) != 3 || co["firstRefunded"].(float64) != 1 {
		t.Fatalf("유지 코호트 %v", ret["month"])
	}
	if c := co["cells"].([]any)[0].(map[string]any); c["eligible"].(float64) != 3 || c["retained"].(float64) != 0 || c["complete"] != true {
		t.Fatalf("첫 갱신 %v", c)
	}
	// 연 구독 C는 첫 갱신 기회가 아직 오지 않았다
	if y := ret["year"].([]any); len(y) != 1 || y[0].(map[string]any)["cells"].([]any)[0].(map[string]any)["complete"] != false {
		t.Fatalf("연 유지 %v", y)
	}
	// 지금: 이용 중 A, C, E2. MRR 7000. 해지 예약 E2, 결제 재시도 E1
	nw := out["now"].(map[string]any)
	if nw["customers"].(float64) != 3 || nw["activeSubscriptions"].(float64) != 3 || nw["autoRenewOff"].(float64) != 1 || nw["billingRetry"].(float64) != 1 ||
		nw["mrr"].([]any)[0].(map[string]any)["mrr"].(float64) != 7000 {
		t.Fatalf("지금 %v", nw)
	}
}

// 말일과 끊김(DB 없이): 애플은 1/31 → 2/28 → 3/31로 원래 날로 돌아가고 구글은 2/28 뒤로 계속 28일이다. 둘 다 끊김이 아니다.
// 같은 원 거래 번호로 석 달 쉬고 다시 산 구독은 쉬는 동안 고객이 아니다(해지 뒤 복귀). 첫 갱신으로 세지 않는다
func TestPayBookMonthEnds(t *testing.T) {
	at := func(m time.Month, d int) time.Time { return time.Date(2027, m, d, 10, 0, 0, 0, kstZone) }
	price := int64(3000 * 1000)
	uA, uG, uL := int64(1), int64(2), int64(3)
	mk := func(route, orig string, user *int64, times ...time.Time) []*payTx {
		var out []*payTx
		for i, x := range times {
			p := price
			out = append(out, &payTx{route: route, orig: orig, txID: orig + string(rune('0'+i)), user: user, product: "m", at: x, paid: true, currency: "KRW", price: &p})
		}
		return out
	}
	b := &payBook{now: at(7, 1), cust: map[string][]*payTx{},
		subs: map[string]*paySub{
			subKey("apple", "A"):  {product: "m", state: "paid", expires: at(4, 30), autoRenew: true},
			subKey("google", "G"): {product: "m", state: "paid", expires: at(5, 28), autoRenew: true},
			subKey("apple", "L"):  {product: "m", state: "paid", expires: at(6, 10), autoRenew: false},
		},
		byKey: map[string][]*payTx{
			subKey("apple", "A"):  mk("apple", "A", &uA, at(1, 31), at(2, 28), at(3, 31)),
			subKey("google", "G"): mk("google", "G", &uG, at(1, 31), at(2, 28), at(3, 28), at(4, 28)),
			subKey("apple", "L"):  mk("apple", "L", &uL, at(1, 10), at(5, 10)),
		}}
	b.link(map[string]int{"apple\x00m\x00": 1, "google\x00m\x00": 1})
	wantEnds := map[string][]time.Time{
		"A": {at(2, 28), at(3, 31), at(4, 30)},
		"G": {at(2, 28), at(3, 28), at(4, 28), at(5, 28)},
		"L": {at(2, 10), at(6, 10)}, // 1월 10일 회차는 2월 10일에 끝난다(다음 거래 5월 10일까지 이어 보지 않는다)
	}
	for orig, want := range wantEnds {
		route := "apple"
		if orig == "G" {
			route = "google"
		}
		for i, x := range b.byKey[subKey(route, orig)] {
			if !x.end.Equal(want[i]) {
				t.Fatalf("%s %d회차 끝 %s, 원함 %s", orig, i+1, x.end, want[i])
			}
		}
	}
	var starts []time.Time
	for m := time.February; m <= time.June; m++ {
		starts = append(starts, time.Date(2027, m, 1, 0, 0, 0, 0, kstZone))
	}
	ms := b.months(starts)
	// 2월: A, G, L 시작, L이 2월 10일에 끝나 해지. 3월: A, G. 4월: A가 4월 30일에 끝나 해지.
	// 5월: L이 다시 사서 복귀, G가 5월 28일에 끝나 해지. 6월: L이 6월 10일에 끝나 해지
	type want struct{ start, churn, react, end int64 }
	for i, w := range []want{{3, 1, 0, 2}, {2, 0, 0, 2}, {2, 1, 0, 1}, {1, 1, 1, 1}, {1, 1, 0, 0}} {
		m := ms[i]
		if m.StartCustomers != w.start || m.Churned != w.churn || m.Reactivated != w.react || m.EndCustomers != w.end {
			t.Fatalf("%s: 시작 %d 해지 %d 복귀 %d 끝 %d, 원함 %+v", m.Month, m.StartCustomers, m.Churned, m.Reactivated, m.EndCustomers, w)
		}
	}
	// 3월(31일)과 4월(30일)의 시작 MRR은 같다(날 수와 상관없다)
	if ms[1].MRR[0].Start != ms[2].MRR[0].Start || ms[1].MRR[0].Start != 2*3000*1000 {
		t.Fatalf("MRR %+v %+v", ms[1].MRR, ms[2].MRR)
	}
	// 구독 유지: 1월 코호트 셋. 첫 갱신 A, G는 함, L은 끊긴 뒤 다시 샀으니 갱신이 아니다. 셋째 갱신은 G만
	ret := b.retention(1, 3, time.Date(2027, 1, 1, 0, 0, 0, 0, kstZone))
	if len(ret) != 1 || ret[0].Size != 3 || ret[0].Cells[0].Eligible != 3 || ret[0].Cells[0].Retained != 2 || ret[0].Cells[2].Retained != 1 { // 셋째 갱신은 G만(A는 4월 30일에 끝남)
		t.Fatalf("유지 %+v", ret)
	}
}

// 같은 원 거래 번호로 쉬었다가 다시 산 구독(DB와 경로로). 쉬는 달에는 고객이 아니고, 끊긴 달에 해지, 다시 산 달에 복귀다
func TestAdminPayMetricsLapse(t *testing.T) {
	e := newOpsEnv(t)
	for _, q := range []string{"DELETE FROM iap_purchases", "DELETE FROM iap_withdrawn_purchases", "DELETE FROM iap_subscriptions", "DELETE FROM iap_withdrawn_subscriptions"} {
		e.exec(q)
	}
	e.exec(`INSERT INTO iap_products(route, product_id, kind, entitlement) VALUES('apple','test.m','subscription','plus') ON CONFLICT DO NOTHING`)
	e.exec(`INSERT INTO iap_plans(route, product_id, plan_id, period) VALUES('apple','test.m','','month') ON CONFLICT DO NOTHING`)
	t.Cleanup(func() {
		for _, q := range []string{"DELETE FROM iap_purchases", "DELETE FROM iap_subscriptions",
			"DELETE FROM iap_plans WHERE product_id = 'test.m'", "DELETE FROM iap_products WHERE product_id = 'test.m'"} {
			_, _ = e.db.Exec(e.ctx, q)
		}
	})
	k := time.Now().In(kstZone)
	ms := func(n int) time.Time { return time.Date(k.Year(), k.Month()+time.Month(n), 1, 0, 0, 0, 0, kstZone) }
	d := 24 * time.Hour
	u := e.user(ms(-5))
	for i, at := range []time.Time{ms(-4).Add(d), ms(-1).Add(d)} {
		e.exec(`INSERT INTO iap_purchases(route,transaction_id,original_id,product_id,kind,env,state,purchased_at,currency,price_milli,user_id)
			VALUES('apple',$1,'L','test.m','subscription','production','paid',$2,'KRW',3000,$3)`, "L"+string(rune('1'+i)), at, u)
	}
	e.exec(`INSERT INTO iap_subscriptions(route,original_id,user_id,product_id,env,state,expires_at,auto_renew,billing_retry) VALUES('apple','L',$1,'test.m','production','paid',$2,true,false)`, u, time.Now().Add(10*d))
	out := e.get("/admin/paymetrics?months=5")
	months := out["monthly"].([]any)
	m3, m2, m1 := months[1].(map[string]any), months[2].(map[string]any), months[3].(map[string]any)
	if m3["startCustomers"].(float64) != 1 || m3["churned"].(float64) != 1 || m3["endCustomers"].(float64) != 0 {
		t.Fatalf("석 달 전(끊긴 달) %v", m3)
	}
	if m2["startCustomers"].(float64) != 0 || m2["endCustomers"].(float64) != 0 || len(m2["mrr"].([]any)) != 0 {
		t.Fatalf("두 달 전(쉰 달) %v", m2)
	}
	if m1["reactivated"].(float64) != 1 || m1["new"].(float64) != 0 {
		t.Fatalf("지난달(다시 산 달) %v", m1)
	}
	co := out["retention"].(map[string]any)["month"].([]any)
	if len(co) != 1 {
		t.Fatalf("유지 %v", co)
	}
	if c := co[0].(map[string]any)["cells"].([]any)[0].(map[string]any); c["eligible"].(float64) != 1 || c["retained"].(float64) != 0 {
		t.Fatalf("첫 갱신 %v", c)
	}
}
