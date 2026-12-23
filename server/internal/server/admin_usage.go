package server

import (
	"net/http"
	"time"

	"github.com/jackc/pgx/v5"
)

// 사용자 행동 분석(운영자 화면 '사용자 행동'): 이미 있는 테이블(events, users, iap_purchases 읽기만)을 센 집계뿐이다.
//   - 한 사람씩 무엇을 봤는지는 주지 않는다(집계만). 사람 수가 작은 칸도 숫자를 그대로 둔다(운영자 몇 명만 보는 화면)
//   - 날짜는 한국 날짜(Asia/Seoul). 기간은 오늘을 포함한 days일이고 한국 날짜 0시에서 시작한다(events_at_idx를 탄다)
//   - 재방문은 가입한 날(0일차)에 화면 기록이 있는 신규 가입자를 기준으로, 1일차 · 7일차에 다시 화면 기록이 있는지 본다.
//     그 날이 아직 끝나지 않았으면(오늘이거나 앞이면) 그 사람은 비율에서 뺀다. 0명이면 rate는 null이다
//   - 결제 화면: 앱의 화면 이름 /me/plans(요금제), /me/subscription(구독 관리), /me/consent(결제 동의). 선반 구매는 시트라서 화면 기록이 없다
var payScreens = []string{"/me/plans", "/me/subscription", "/me/consent"}

type usageScreen struct {
	Name    string  `json:"name"`
	Views   int64   `json:"views"`
	Users   int64   `json:"users"`
	PerUser float64 `json:"perUser"`
}

func scanUsageScreen(row pgx.CollectableRow) (usageScreen, error) {
	var o usageScreen
	err := row.Scan(&o.Name, &o.Views, &o.Users)
	if o.Users > 0 {
		o.PerUser = float64(o.Views) / float64(o.Users)
	}
	return o, err
}

// adminUsage는 기간 안의 사용 집계를 준다. GET /admin/usage?days=14 (1~90)&gap=30 (세션을 자르는 분, 5~120)&minUsers=2 (흐름에 보일 최소 사람 수, 1~50)
// 세션 · 화면 흐름 · 기능 쓰는 비율 · 요일과 시간대 · 앞 기간은 admin_behavior.go의 usageExtra가 만든다
func (s *Server) adminUsage(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	days, err := intParam(r, "days", 14, 1, eventsKeepDays)
	if err != nil {
		return err
	}
	gap, err := intParam(r, "gap", 30, 5, 120)
	if err != nil {
		return err
	}
	minUsers, err := intParam(r, "minUsers", 2, 1, 50)
	if err != nil {
		return err
	}
	ctx := r.Context()
	var start time.Time
	if err := s.DB.QueryRow(ctx, "SELECT ((now() AT TIME ZONE 'Asia/Seoul')::date - ($1::int - 1))::timestamp AT TIME ZONE 'Asia/Seoul'", days).Scan(&start); err != nil {
		return err
	}

	// 날마다: 활성 사용자(그날 화면 기록이 있는 사람), 화면 열람 수, 신규 가입. 없는 날은 0
	type day struct {
		Date    string `json:"date"`
		Users   int64  `json:"users"`
		Views   int64  `json:"views"`
		Signups int64  `json:"signups"`
	}
	rows, err := s.DB.Query(ctx, `WITH d AS (
			SELECT generate_series((now() AT TIME ZONE 'Asia/Seoul')::date - ($2::int - 1), (now() AT TIME ZONE 'Asia/Seoul')::date, interval '1 day')::date AS day),
		ev AS (SELECT (at AT TIME ZONE 'Asia/Seoul')::date AS day, count(*) AS views, count(DISTINCT user_id) AS users FROM events WHERE at >= $1 AND user_id NOT IN `+reviewerIDs+` GROUP BY 1),
		su AS (SELECT (created_at AT TIME ZONE 'Asia/Seoul')::date AS day, count(*) AS n FROM users u WHERE created_at >= $1 AND `+isMember+` GROUP BY 1)
		SELECT to_char(d.day, 'YYYY-MM-DD'), COALESCE(ev.users,0), COALESCE(ev.views,0), COALESCE(su.n,0)
		FROM d LEFT JOIN ev USING (day) LEFT JOIN su USING (day) ORDER BY d.day`, start, days)
	if err != nil {
		return err
	}
	daily, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (day, error) {
		var o day
		err := row.Scan(&o.Date, &o.Users, &o.Views, &o.Signups)
		return o, err
	})
	if err != nil {
		return err
	}

	// 기간 전체: 기록을 남긴 사람 수, 열람 수
	var users, views int64
	if err = s.DB.QueryRow(ctx, "SELECT count(DISTINCT user_id), count(*) FROM events WHERE at >= $1 AND user_id NOT IN "+reviewerIDs, start).Scan(&users, &views); err != nil {
		return err
	}

	// 화면별: 열람 수, 사람 수, 사람당 평균
	rows, err = s.DB.Query(ctx, `SELECT name, count(*), count(DISTINCT user_id) FROM events WHERE at >= $1 AND user_id NOT IN `+reviewerIDs+`
		GROUP BY name ORDER BY count(*) DESC, name LIMIT 200`, start)
	if err != nil {
		return err
	}
	screens, err := pgx.CollectRows(rows, scanUsageScreen)
	if err != nil {
		return err
	}

	// 재방문
	var signups, day0, e1, r1, e7, r7 int64
	err = s.DB.QueryRow(ctx, `WITH c AS (SELECT id, (created_at AT TIME ZONE 'Asia/Seoul')::date AS d FROM users u WHERE created_at >= $1 AND `+isMember+`),
		e AS (SELECT DISTINCT user_id, (at AT TIME ZONE 'Asia/Seoul')::date AS d FROM events WHERE at >= $1 AND user_id IN (SELECT id FROM c)),
		t AS (SELECT (now() AT TIME ZONE 'Asia/Seoul')::date AS today),
		base AS (SELECT c.id, c.d FROM c JOIN e ON e.user_id = c.id AND e.d = c.d)
		SELECT (SELECT count(*) FROM c), count(*),
			count(*) FILTER (WHERE b.d + 1 < t.today),
			count(*) FILTER (WHERE b.d + 1 < t.today AND EXISTS (SELECT 1 FROM e WHERE e.user_id = b.id AND e.d = b.d + 1)),
			count(*) FILTER (WHERE b.d + 7 < t.today),
			count(*) FILTER (WHERE b.d + 7 < t.today AND EXISTS (SELECT 1 FROM e WHERE e.user_id = b.id AND e.d = b.d + 7))
		FROM base b, t`, start).Scan(&signups, &day0, &e1, &r1, &e7, &r7)
	if err != nil {
		return err
	}
	rate := func(n, of int64) *float64 {
		if of == 0 {
			return nil
		}
		v := float64(n) / float64(of)
		return &v
	}
	type back struct {
		Eligible int64    `json:"eligible"`
		Returned int64    `json:"returned"`
		Rate     *float64 `json:"rate"`
	}

	// 결제 화면까지 간 사람과 같은 기간의 실제 구매자(결제 테이블은 읽기만)
	rows, err = s.DB.Query(ctx, `SELECT name, count(*), count(DISTINCT user_id) FROM events WHERE at >= $1 AND name = ANY($2) AND user_id NOT IN `+reviewerIDs+`
		GROUP BY name ORDER BY name`, start, payScreens)
	if err != nil {
		return err
	}
	payRows, err := pgx.CollectRows(rows, scanUsageScreen)
	if err != nil {
		return err
	}
	var payUsers int64
	if err = s.DB.QueryRow(ctx, "SELECT count(DISTINCT user_id) FROM events WHERE at >= $1 AND name = ANY($2) AND user_id NOT IN "+reviewerIDs, start, payScreens).Scan(&payUsers); err != nil {
		return err
	}
	var buyers, buyersViewed int64
	var hasIAP bool
	if err = s.DB.QueryRow(ctx, "SELECT to_regclass('iap_purchases') IS NOT NULL").Scan(&hasIAP); err != nil {
		return err
	}
	if hasIAP {
		// 샌드박스는 뺀다(매출 집계와 같은 기준). 환불된 거래도 '샀다'로 센다
		if err = s.DB.QueryRow(ctx, `SELECT count(DISTINCT p.user_id),
				count(DISTINCT p.user_id) FILTER (WHERE EXISTS (SELECT 1 FROM events e WHERE e.user_id = p.user_id AND e.at >= $1 AND e.name = ANY($2)))
			FROM iap_purchases p WHERE p.env = 'production' AND p.user_id IS NOT NULL AND p.purchased_at >= $1`, start, payScreens).Scan(&buyers, &buyersViewed); err != nil {
			return err
		}
	}
	if payRows == nil {
		payRows = []usageScreen{}
	}
	if screens == nil {
		screens = []usageScreen{}
	}

	out, err := s.usageExtra(ctx, start, days, gap, minUsers)
	if err != nil {
		return err
	}
	out["days"] = days
	out["from"] = start
	out["users"] = users
	out["views"] = views
	out["daily"] = daily
	out["screens"] = screens
	out["retention"] = map[string]any{
		"signups": signups, "activeOnSignupDay": day0,
		"day1": back{e1, r1, rate(r1, e1)}, "day7": back{e7, r7, rate(r7, e7)},
	}
	out["payment"] = map[string]any{
		"screens": payRows, "users": payUsers,
		"buyers": buyers, "buyersViewed": buyersViewed,
	}
	writeJSON(w, 200, out)
	return nil
}
