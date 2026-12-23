package server

import (
	"context"
	"net/http"
	"sort"
	"time"

	"github.com/jackc/pgx/v5"
)

// 사용자 행동 화면의 나머지 집계: 세션, 화면 흐름, 기능 쓰는 비율, 요일 · 시간대, 앞 기간, 깔때기.
//   - 세션은 화면 기록만으로 자른다: 같은 사람의 앞 화면과 gap분(기본 30분, GA · PostHog 기본값) 넘게 떨어지면 새 세션.
//     앱이 뒤로 간 때를 모르므로 세션 길이는 첫 화면 ~ 마지막 화면이고 실제보다 짧다(마지막 화면에 머문 시간을 모른다)
//   - 화면 흐름은 횟수다(사람 수가 아니다). 같은 화면을 다시 연 것(A→A)은 뺀다. minUsers명보다 적게 지나간 흐름은 숨긴다
//   - 기능 쓰는 비율의 분모는 기간에 화면 기록이 있거나 그 기능을 쓴 사람이다(화면 기록이 없는 옛 앱 사용자도 빠지지 않게)
//   - 한 사람씩의 줄은 내보내지 않는다

type usageFlow struct {
	From  string `json:"from"`
	To    string `json:"to"`
	Count int64  `json:"count"`
	Users int64  `json:"users"`
}

type usageFeature struct {
	Key     string  `json:"key"`
	Users   int64   `json:"users"`
	Count   int64   `json:"count"`
	PerUser float64 `json:"perUser"`
	Once    int64   `json:"once"`    // 1번 쓴 사람
	Few     int64   `json:"few"`     // 2~4번
	Many    int64   `json:"many"`    // 5번 넘게
	Base    int64   `json:"base"`    // 분모(기간 활성 사용자)
	Rate    float64 `json:"rate"`    // users ÷ base
	Source  string  `json:"source"`  // 어디서 셌나
	Deleted bool    `json:"deleted"` // 지운 기록도 셌나
}

// featureKeys는 기능 쓰는 비율의 줄 순서다. 테이블 이름은 여기서만 정한다(요청에서 받지 않는다)
var featureKeys = []struct{ key, source string }{
	{"book", "my_books"}, {"bookmark", "bookmarks"}, {"essay", "essays"}, {"session", "sessions"}, {"post", "community_posts"}, {"payscreen", "events"},
}

// usageExtra는 adminUsage에 붙는 세션 · 흐름 · 기능 · 시간대 · 앞 기간 집계를 만든다
func (s *Server) usageExtra(ctx context.Context, start time.Time, days, gap, minUsers int) (map[string]any, error) {
	out := map[string]any{"gapMinutes": gap, "minUsers": minUsers}
	// 앞 기간: 바로 앞의 같은 길이. 화면 기록 보관(90일) 밖에 걸치면 prevPartial
	prevStart := start.AddDate(0, 0, -days)
	var pu, pv, ps int64
	if err := s.DB.QueryRow(ctx, `SELECT (SELECT count(DISTINCT user_id) FROM events WHERE at >= $1 AND at < $2 AND user_id NOT IN `+reviewerIDs+`), (SELECT count(*) FROM events WHERE at >= $1 AND at < $2 AND user_id NOT IN `+reviewerIDs+`),
			(SELECT count(*) FROM users u WHERE created_at >= $1 AND created_at < $2 AND `+isMember+`)`, prevStart, start).Scan(&pu, &pv, &ps); err != nil {
		return nil, err
	}
	out["prev"] = map[string]any{"from": prevStart, "users": pu, "views": pv, "signups": ps}
	out["prevPartial"] = prevStart.Before(kstMidnight(time.Now()).AddDate(0, 0, -(eventsKeepDays - 1)))

	// 세션
	const marked = `WITH e AS (SELECT id, user_id, name, at, lag(at) OVER w AS pat, lag(name) OVER w AS pname, lead(at) OVER w AS nat
			FROM events WHERE at >= $1 AND user_id NOT IN ` + reviewerIDs + ` WINDOW w AS (PARTITION BY user_id ORDER BY at, id)),
		m AS (SELECT *, (pat IS NULL OR at - pat > make_interval(mins => $2)) AS first, (nat IS NULL OR nat - at > make_interval(mins => $2)) AS last FROM e)`
	var sessions, sessionUsers int64
	var perSession, medianSec *float64
	if err := s.DB.QueryRow(ctx, marked+`,
		k AS (SELECT user_id, at, sum(first::int) OVER (PARTITION BY user_id ORDER BY at, id ROWS UNBOUNDED PRECEDING) AS sid FROM m),
		x AS (SELECT user_id, sid, count(*) AS n, extract(epoch FROM max(at) - min(at)) AS secs FROM k GROUP BY 1, 2)
		SELECT count(*), count(DISTINCT user_id), avg(n)::float8, (percentile_cont(0.5) WITHIN GROUP (ORDER BY secs))::float8 FROM x`, start, gap).Scan(&sessions, &sessionUsers, &perSession, &medianSec); err != nil {
		return nil, err
	}
	out["sessions"] = map[string]any{"count": sessions, "users": sessionUsers, "perUser": ratio(sessions, sessionUsers), "screensPerSession": perSession, "medianSeconds": medianSec}

	// 화면 흐름(A→B), 들어온 화면(세션 첫 화면), 나간 화면(세션 마지막 화면)
	rows, err := s.DB.Query(ctx, marked+`
		SELECT 'flow', pname, name, count(*), count(DISTINCT user_id) FROM m WHERE NOT first AND pname <> name GROUP BY 2, 3 HAVING count(DISTINCT user_id) >= $3
		UNION ALL SELECT 'entry', '', name, count(*), count(DISTINCT user_id) FROM m WHERE first GROUP BY 3 HAVING count(DISTINCT user_id) >= $3
		UNION ALL SELECT 'exit', name, '', count(*), count(DISTINCT user_id) FROM m WHERE last GROUP BY 2 HAVING count(DISTINCT user_id) >= $3`, start, gap, minUsers)
	if err != nil {
		return nil, err
	}
	flows, entries, exits := []usageFlow{}, []usageFlow{}, []usageFlow{}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var kind string
			var f usageFlow
			if err := rows.Scan(&kind, &f.From, &f.To, &f.Count, &f.Users); err != nil {
				return err
			}
			switch kind {
			case "flow":
				flows = append(flows, f)
			case "entry":
				entries = append(entries, f)
			default:
				exits = append(exits, f)
			}
		}
		return rows.Err()
	}()
	if err != nil {
		return nil, err
	}
	top := func(list []usageFlow, n int) []usageFlow {
		sort.SliceStable(list, func(i, j int) bool {
			if list[i].Count != list[j].Count {
				return list[i].Count > list[j].Count
			}
			return list[i].From+">"+list[i].To < list[j].From+">"+list[j].To
		})
		if len(list) > n {
			return list[:n]
		}
		return list
	}
	out["flows"], out["entries"], out["exits"] = top(flows, 50), top(entries, 12), top(exits, 12)

	// 기능 쓰는 비율
	feats := map[string]*usageFeature{}
	var base, evUsers int64
	rows, err = s.DB.Query(ctx, `WITH ev AS (SELECT DISTINCT user_id FROM events WHERE at >= $1 AND user_id NOT IN `+reviewerIDs+`),
		f AS (SELECT 'book' AS k, user_id, count(*) AS n FROM my_books WHERE created_at >= $1 AND user_id NOT IN `+reviewerIDs+` GROUP BY user_id
			UNION ALL SELECT 'bookmark', user_id, count(*) FROM bookmarks WHERE created_at >= $1 AND user_id NOT IN `+reviewerIDs+` GROUP BY user_id
			UNION ALL SELECT 'essay', user_id, count(*) FROM essays WHERE created_at >= $1 AND user_id NOT IN `+reviewerIDs+` GROUP BY user_id
			UNION ALL SELECT 'session', user_id, count(*) FROM sessions WHERE started_at >= $1 AND user_id NOT IN `+reviewerIDs+` GROUP BY user_id
			UNION ALL SELECT 'post', user_id, count(*) FROM community_posts WHERE created_at >= $1 AND user_id NOT IN `+reviewerIDs+` GROUP BY user_id
			UNION ALL SELECT 'payscreen', user_id, count(*) FROM events WHERE at >= $1 AND name = ANY($2) AND user_id NOT IN `+reviewerIDs+` GROUP BY user_id),
		b AS (SELECT user_id FROM ev UNION SELECT user_id FROM f)
		SELECT (SELECT count(*) FROM b), (SELECT count(*) FROM ev), k, count(*), sum(n)::bigint,
			count(*) FILTER (WHERE n = 1), count(*) FILTER (WHERE n BETWEEN 2 AND 4), count(*) FILTER (WHERE n >= 5)
		FROM f GROUP BY k
		UNION ALL SELECT (SELECT count(*) FROM b), (SELECT count(*) FROM ev), '', 0, 0, 0, 0, 0`, start, payScreens)
	if err != nil {
		return nil, err
	}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var f usageFeature
			if err := rows.Scan(&base, &evUsers, &f.Key, &f.Users, &f.Count, &f.Once, &f.Few, &f.Many); err != nil {
				return err
			}
			if f.Key != "" {
				feats[f.Key] = &f
			}
		}
		return rows.Err()
	}()
	if err != nil {
		return nil, err
	}
	features := make([]usageFeature, 0, len(featureKeys))
	for _, k := range featureKeys {
		f := usageFeature{Key: k.key}
		if got := feats[k.key]; got != nil {
			f = *got
		}
		f.Source, f.Base, f.Deleted = k.source, base, k.source != "events"
		if f.Users > 0 {
			f.PerUser = float64(f.Count) / float64(f.Users)
		}
		if base > 0 {
			f.Rate = float64(f.Users) / float64(base)
		}
		features = append(features, f)
	}
	out["features"] = features
	out["featureBase"] = map[string]int64{"users": base, "withScreens": evUsers}

	// 요일 × 시간(한국 시간). 요일은 1=월 ~ 7=일
	type cell struct {
		Dow   int   `json:"dow"`
		Hour  int   `json:"hour"`
		Views int64 `json:"views"`
		Users int64 `json:"users"`
	}
	rows, err = s.DB.Query(ctx, `SELECT extract(isodow FROM at AT TIME ZONE 'Asia/Seoul')::int, extract(hour FROM at AT TIME ZONE 'Asia/Seoul')::int, count(*), count(DISTINCT user_id)
		FROM events WHERE at >= $1 AND user_id NOT IN `+reviewerIDs+` GROUP BY 1, 2 ORDER BY 1, 2`, start)
	if err != nil {
		return nil, err
	}
	heat, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (cell, error) {
		var c cell
		err := row.Scan(&c.Dow, &c.Hour, &c.Views, &c.Users)
		return c, err
	})
	if err != nil {
		return nil, err
	}
	if heat == nil {
		heat = []cell{}
	}
	out["heatmap"] = heat
	return out, nil
}

// funnelStep은 깔때기 한 단계의 결과다
type funnelStep struct {
	Key           string   `json:"key"`
	Users         int64    `json:"users"`
	MedianSeconds *float64 `json:"medianSeconds"` // 앞 단계에서 이 단계까지 걸린 시간의 중앙값(넘어온 사람만)
}

// funnelKeys는 깔때기 단계다: 가입 → 첫 책 → 첫 갈피나 감상 → 결제 화면 → 결제
var funnelKeys = []string{"signup", "book", "record", "payscreen", "purchase"}

// funnel은 가입 시각이 [from, to)인 사람들이 가입 뒤 window 안에 단계를 차례로 거쳤는지 센다.
// 단계마다 앞 단계를 지난 뒤의 첫 기록을 본다(PostHog의 sequential). 지운 기록도 센다. 결제는 운영 환경에서 환불되지 않은 거래만 센다
func (s *Server) funnel(ctx context.Context, from, to time.Time, window time.Duration) (int64, []funnelStep, error) {
	var hasIAP bool
	if err := s.DB.QueryRow(ctx, "SELECT to_regclass('iap_purchases') IS NOT NULL").Scan(&hasIAP); err != nil {
		return 0, nil, err
	}
	buy := "NULL::timestamptz"
	if hasIAP {
		buy = `(SELECT min(p.purchased_at) FROM iap_purchases p WHERE p.user_id = d.id AND p.env = 'production' AND p.state = 'paid'
			AND COALESCE(p.offer_kind, '') <> 'free_trial' AND p.purchased_at >= d.t3)`
	}
	rows, err := s.DB.Query(ctx, `WITH c AS (SELECT id, created_at AS t0 FROM users u WHERE created_at >= $1 AND created_at < $2 AND `+isMember+`),
		a AS (SELECT c.id, c.t0, CASE WHEN b.t IS NULL THEN NULL ELSE GREATEST(c.t0, b.t) END AS t1
			FROM c LEFT JOIN LATERAL (SELECT min(created_at) AS t FROM my_books WHERE user_id = c.id) b ON true),
		b AS (SELECT a.*, (SELECT min(t) FROM (SELECT created_at AS t FROM bookmarks WHERE user_id = a.id AND created_at >= a.t1
			UNION ALL SELECT created_at FROM essays WHERE user_id = a.id AND created_at >= a.t1) x) AS t2 FROM a),
		d AS (SELECT b.*, (SELECT min(e.at) FROM events e WHERE e.user_id = b.id AND e.name = ANY($3) AND e.at >= b.t2) AS t3 FROM b)
		SELECT t0, t1, t2, t3, `+buy+` FROM d`, from, to, payScreens)
	if err != nil {
		return 0, nil, err
	}
	defer rows.Close()
	n := len(funnelKeys)
	counts := make([]int64, n)
	waits := make([][]float64, n)
	var cohort int64
	for rows.Next() {
		var t [5]*time.Time
		if err := rows.Scan(&t[0], &t[1], &t[2], &t[3], &t[4]); err != nil {
			return 0, nil, err
		}
		cohort++
		end := t[0].Add(window)
		counts[0]++
		for k := 1; k < n; k++ {
			if t[k] == nil || t[k].After(end) {
				break
			}
			counts[k]++
			waits[k] = append(waits[k], t[k].Sub(*t[k-1]).Seconds())
		}
	}
	if err := rows.Err(); err != nil {
		return 0, nil, err
	}
	steps := make([]funnelStep, n)
	for k := range steps {
		steps[k] = funnelStep{Key: funnelKeys[k], Users: counts[k]}
		if w := waits[k]; len(w) > 0 {
			sort.Float64s(w)
			m := w[len(w)/2]
			if len(w)%2 == 0 {
				m = (w[len(w)/2-1] + w[len(w)/2]) / 2
			}
			steps[k].MedianSeconds = &m
		}
	}
	return cohort, steps, nil
}

// adminFunnel은 가입 → 첫 책 → 첫 갈피나 감상 → 결제 화면 → 결제 깔때기를 준다.
// GET /admin/funnel?days=30&window=7 (days 1~90, window 1~30일)
// 기간 안에 가입한 사람이 대상이고, 바로 앞의 같은 길이 기간에 가입한 사람과 견준다.
// 결제 화면 단계는 화면 기록(90일 보관)으로 보므로 앞 기간이 보관 기간 밖에 걸치면 prevPartial이 true다.
func (s *Server) adminFunnel(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	days, err := intParam(r, "days", 30, 1, eventsKeepDays)
	if err != nil {
		return err
	}
	win, err := intParam(r, "window", 7, 1, 30)
	if err != nil {
		return err
	}
	ctx := r.Context()
	today := kstMidnight(time.Now())
	start := today.AddDate(0, 0, -(days - 1))
	end := today.AddDate(0, 0, 1)
	prevStart := start.AddDate(0, 0, -days)
	window := time.Duration(win) * 24 * time.Hour
	cohort, steps, err := s.funnel(ctx, start, end, window)
	if err != nil {
		return err
	}
	prevCohort, prevSteps, err := s.funnel(ctx, prevStart, start, window)
	if err != nil {
		return err
	}
	// 창이 아직 다 지나지 않은 가입자(최근 window일 안의 가입)는 앞으로 단계가 늘 수 있다
	var open int64
	if err := s.DB.QueryRow(ctx, "SELECT count(*) FROM users u WHERE created_at >= $1 AND created_at >= now() - make_interval(days => $2) AND "+isMember, start, win).Scan(&open); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{
		"days": days, "window": win, "from": start, "cohort": cohort, "steps": steps, "openWindow": open,
		"prev":        map[string]any{"from": prevStart, "cohort": prevCohort, "steps": prevSteps},
		"prevPartial": prevStart.Before(today.AddDate(0, 0, -(eventsKeepDays - 1))), "retentionDays": eventsKeepDays,
	})
	return nil
}
