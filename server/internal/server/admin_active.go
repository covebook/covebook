package server

import (
	"context"
	"net/http"
	"sort"
	"strconv"
	"time"
)

// 이용 현황 지표(운영자 화면 '이용 현황'): 활성 사용자, 끈끈함, 신규 · 유지 · 복귀 · 이탈, 가입 주차별 재방문표, N일차 재방문, 활성화 후보.
//   - 새로 모으는 것은 없다. 화면 기록(events, 90일)과 가입 시각(users), 기록 테이블(my_books 등)을 센다
//   - 활동 = 그날 화면 기록이 1건 이상. 하루와 주의 경계는 한국 시간(Asia/Seoul), 주는 월요일에 시작한다
//   - 정의는 research-ops.md 1절(PostHog lifecycle, Mixpanel retention)을 따른다
//   - 사람 수가 적어도 숫자를 감추지 않는다. 비율마다 분모를 같이 준다(화면이 분자/분모를 함께 보인다)
//   - 계산 방법: 기간의 (사용자, 한국 날짜) 쌍을 DB에서 한 번 묶어 받고(events_at_idx), 창 계산은 메모리에서 한다.
//     쌍의 수는 사용자 수 × 활동한 날 수(90일 이하)라서 한 사람씩의 줄을 훑는 것보다 훨씬 적다

// kstZone은 한국 시간이다. 일광 절약 시간이 없어 고정 9시간으로 둔다(서버에 시간대 자료가 없어도 된다)
var kstZone = time.FixedZone("KST", 9*3600)

// kstMidnight는 t가 속한 한국 날짜의 0시다
func kstMidnight(t time.Time) time.Time {
	y, m, d := t.In(kstZone).Date()
	return time.Date(y, m, d, 0, 0, 0, 0, kstZone)
}

// intParam은 정수 쿼리 값을 읽는다. 비어 있으면 def, 범위 밖이거나 숫자가 아니면 bad
func intParam(r *http.Request, key string, def, min, max int) (int, error) {
	v := r.URL.Query().Get(key)
	if v == "" {
		return def, nil
	}
	n, err := strconv.Atoi(v)
	if err != nil || n < min || n > max {
		return 0, bad
	}
	return n, nil
}

// activity는 origin(한국 날짜 0시)부터 오늘까지 사람마다 활동한 날의 표다. 날은 origin에서 센 번호(0부터)다
type activity struct {
	origin time.Time
	today  int
	act    map[int64][]bool // 사람 → 날마다 활동했는지(길이 today+1)
	signup map[int64]int    // origin 뒤에 가입한 사람 → 가입한 날 번호
}

func (s *Server) loadActivity(ctx context.Context, origin time.Time) (*activity, error) {
	a := &activity{origin: origin, today: int(kstMidnight(time.Now()).Sub(origin).Hours()/24 + 0.5), act: map[int64][]bool{}, signup: map[int64]int{}}
	day := origin.Format("2006-01-02")
	rows, err := s.DB.Query(ctx, `SELECT user_id, ((at AT TIME ZONE 'Asia/Seoul')::date - $2::date) FROM events WHERE at >= $1 AND user_id NOT IN `+reviewerIDs+` GROUP BY 1, 2`, origin, day)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var u int64
		var d int
		if err := rows.Scan(&u, &d); err != nil {
			return nil, err
		}
		if d < 0 || d > a.today {
			continue // 앱이 말한 시각이 앞날이면(기기 시계) 버린다
		}
		b := a.act[u]
		if b == nil {
			b = make([]bool, a.today+1)
			a.act[u] = b
		}
		b[d] = true
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	rows, err = s.DB.Query(ctx, `SELECT id, ((created_at AT TIME ZONE 'Asia/Seoul')::date - $2::date) FROM users u WHERE created_at >= $1 AND `+isMember, origin, day)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var u int64
		var d int
		if err := rows.Scan(&u, &d); err != nil {
			return nil, err
		}
		a.signup[u] = d
	}
	return a, rows.Err()
}

// date는 날 번호의 한국 날짜다
func (a *activity) date(d int) string { return a.origin.AddDate(0, 0, d).Format("2006-01-02") }

// retStart는 화면 기록이 하루 내내 남아 있는 가장 이른 날 번호다(90일 보관)
func (a *activity) retStart() int { return a.today - (eventsKeepDays - 1) }

// any는 b에서 [from, to] 사이에 활동한 날이 있는지 본다(범위는 표 안으로 자른다)
func anyDay(b []bool, from, to int) bool {
	if from < 0 {
		from = 0
	}
	if to >= len(b) {
		to = len(b) - 1
	}
	for d := from; d <= to; d++ {
		if b[d] {
			return true
		}
	}
	return false
}

// week는 날 번호가 든 주(월요일 시작)의 번호다. weekStart는 그 주 월요일의 날 번호
func (a *activity) week(d int) int {
	off := (int(a.origin.Weekday()) + 6) % 7 // origin이 월요일에서 며칠 지났나
	x := d + off
	if x < 0 {
		return -((-x + 6) / 7)
	}
	return x / 7
}
func (a *activity) weekStart(w int) int {
	return w*7 - (int(a.origin.Weekday())+6)%7
}

func ratio(n, of int64) *float64 {
	if of == 0 {
		return nil
	}
	v := float64(n) / float64(of)
	return &v
}

// adminActive는 이용 현황 지표를 준다. GET /admin/active?days=28 (7~90)
// 기간(오늘 포함 days일)과 바로 앞의 같은 길이 기간을 견준다. 앞 기간이 보관 기간(90일) 밖으로 나가면 prevPartial이 true다.
func (s *Server) adminActive(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	days, err := intParam(r, "days", 28, 7, eventsKeepDays)
	if err != nil {
		return err
	}
	ctx := r.Context()
	today := kstMidnight(time.Now())
	// 앞 기간의 첫날에도 28일 창을 세려고 27일 더 앞부터 읽는다(보관 기간 밖은 어차피 비어 있다)
	origin := today.AddDate(0, 0, -(2*days - 1 + 27))
	a, err := s.loadActivity(ctx, origin)
	if err != nil {
		return err
	}
	T := a.today
	S := T - days + 1
	P := S - days
	ret := a.retStart()
	n := T + 1
	dau, wau, mau := make([]int64, n), make([]int64, n), make([]int64, n)
	var active, prevActive int64
	hist := make([]int64, 8) // 최근 7일 중 며칠 왔나(1~7)
	for _, b := range a.act {
		pre := make([]int, n+1)
		for d := 0; d < n; d++ {
			pre[d+1] = pre[d]
			if b[d] {
				pre[d+1]++
			}
		}
		in := func(from, to int) bool {
			if from < 0 {
				from = 0
			}
			if to < from {
				return false
			}
			return pre[to+1]-pre[from] > 0
		}
		for d := 0; d < n; d++ {
			if b[d] {
				dau[d]++
			}
			if in(d-6, d) {
				wau[d]++
			}
			if in(d-27, d) {
				mau[d]++
			}
		}
		if in(S, T) {
			active++
		}
		if in(P, S-1) {
			prevActive++
		}
		if c := pre[T+1] - pre[max(0, T-6)]; c > 0 {
			hist[c]++
		}
	}
	// 기간 묶음: 끝난 날만으로 평균을 낸다(오늘은 아직 안 끝났다). 끈끈함은 28일 창이 보관 기간 안에 다 든 날만 쓴다
	type sum struct {
		Active     int64    `json:"active"`     // 기간 안에 한 번이라도 온 사람
		AvgDAU     *float64 `json:"avgDau"`     // 끝난 날의 하루 활성 사용자 평균
		Stickiness *float64 `json:"stickiness"` // 끝난 날의 DAU ÷ 그날까지 28일 활성 사용자 평균
		Signups    int64    `json:"signups"`
		Days       int      `json:"days"` // 평균에 쓴 날 수
	}
	period := func(from, to int, act int64) sum {
		o := sum{Active: act}
		var tot int64
		var stick float64
		var nd, ns int
		for d := from; d <= to && d < T; d++ {
			if d < ret || d < 0 {
				continue
			}
			tot += dau[d]
			nd++
			if d-27 >= ret && mau[d] > 0 {
				stick += float64(dau[d]) / float64(mau[d])
				ns++
			}
		}
		if nd > 0 {
			v := float64(tot) / float64(nd)
			o.AvgDAU = &v
		}
		if ns > 0 {
			v := stick / float64(ns)
			o.Stickiness = &v
		}
		o.Days = nd
		for _, sd := range a.signup {
			if sd >= from && sd <= to {
				o.Signups++
			}
		}
		return o
	}
	// 가입 수는 보관 기간과 관계없이 남는 users에서 센다(앞 기간도 정확하다)
	cur, prev := period(S, T, active), period(P, S-1, prevActive)
	type day struct {
		Date    string `json:"date"`
		DAU     int64  `json:"dau"`
		WAU     int64  `json:"wau"`
		MAU     int64  `json:"mau"`
		Signups int64  `json:"signups"`
		Partial bool   `json:"partial"` // 28일 창의 앞부분이 보관 기간(90일) 밖이라 WAU · MAU가 적게 나왔다
	}
	signupsByDay := map[int]int64{}
	for _, sd := range a.signup {
		signupsByDay[sd]++
	}
	daily := make([]day, 0, days)
	for d := S; d <= T; d++ {
		daily = append(daily, day{Date: a.date(d), DAU: dau[d], WAU: wau[d], MAU: mau[d], Signups: signupsByDay[d], Partial: d-27 < ret})
	}
	// 어제(끝난 마지막 날)의 값
	y := T - 1
	latest := map[string]any{"date": a.date(y), "dau": dau[y], "wau": wau[y], "mau": mau[y], "stickiness": ratio(dau[y], mau[y]), "partial": y-27 < ret}
	// 주마다 신규 · 유지 · 복귀 · 이탈(PostHog lifecycle). 이탈은 앞 주에 왔고 이번 주에 안 온 사람이다
	type life struct {
		Week         string `json:"week"` // 그 주 월요일(한국 날짜)
		New          int64  `json:"new"`
		Returning    int64  `json:"returning"`
		Resurrecting int64  `json:"resurrecting"`
		Dormant      int64  `json:"dormant"`
		InProgress   bool   `json:"inProgress"` // 이번 주(아직 안 끝남)
		Unsure       bool   `json:"unsure"`     // 앞 주가 보관 기간 밖에 걸쳐 유지 · 복귀 · 이탈이 덜 정확하다
	}
	var lifecycle []life
	for wk := a.week(S); wk <= a.week(T); wk++ {
		ws := a.weekStart(wk)
		o := life{Week: a.date(ws), InProgress: wk == a.week(T), Unsure: ws-7 < ret}
		for u, b := range a.act {
			now, before := anyDay(b, ws, ws+6), anyDay(b, ws-7, ws-1)
			sd, joined := a.signup[u]
			isNew := joined && a.week(sd) == wk
			switch {
			case now && isNew:
				o.New++
			case now && before:
				o.Returning++
			case now:
				o.Resurrecting++
			case before:
				o.Dormant++
			}
		}
		lifecycle = append(lifecycle, o)
	}
	type bin struct {
		Days  int   `json:"days"`
		Users int64 `json:"users"`
	}
	activeDays := make([]bin, 0, 7)
	for i := 1; i <= 7; i++ {
		activeDays = append(activeDays, bin{i, hist[i]})
	}
	// 30일 넘게 안 온 사람(지금 한 장면). 로그인 토큰을 마지막으로 쓴 시각(한 시간에 한 번 갱신)으로 센다
	var total, idle int64
	if err := s.DB.QueryRow(ctx, `SELECT count(*), count(*) FILTER (WHERE COALESCE((SELECT max(t.last_used_at) FROM api_tokens t WHERE t.user_id = u.id), u.created_at) < now() - interval '30 days') FROM users u WHERE `+isMember).Scan(&total, &idle); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{
		"days": days, "from": a.origin.AddDate(0, 0, S), "today": a.date(T), "retentionDays": eventsKeepDays,
		"period": cur, "prev": prev, "prevPartial": P < ret, "latest": latest,
		"daily": daily, "lifecycle": lifecycle, "activeDays": activeDays,
		"inactive30": map[string]int64{"users": idle, "total": total},
	})
	return nil
}

// adminRetention은 가입 주차별 재방문표, N일차 재방문 곡선, 활성화 후보 비교를 준다.
// GET /admin/retention?weeks=8&mode=after|on (weeks 1~12)
//   - mode=on: 정확히 그 주에 왔나. mode=after(기본): 그 주나 그 뒤에 한 번이라도 왔나(독서 앱은 쓰는 주기가 길어 이쪽이 덜 낮게 나온다)
//   - 아직 안 끝난 주의 칸은 done=false다. 평균 행은 끝난 칸만, 코호트 크기로 가중한다
//   - 보관 기간(90일) 안에서 시작한 주의 코호트만 낸다
func (s *Server) adminRetention(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	weeks, err := intParam(r, "weeks", 8, 1, 12)
	if err != nil {
		return err
	}
	mode := r.URL.Query().Get("mode")
	if mode == "" {
		mode = "after"
	}
	if mode != "after" && mode != "on" {
		return bad
	}
	ctx := r.Context()
	origin := kstMidnight(time.Now()).AddDate(0, 0, -(eventsKeepDays - 1))
	a, err := s.loadActivity(ctx, origin)
	if err != nil {
		return err
	}
	T := a.today
	type cell struct {
		Active int64 `json:"active"`
		Size   int64 `json:"size"`
		Done   bool  `json:"done"` // 그 주가 끝났다
	}
	type cohort struct {
		Week  string `json:"week"`
		Size  int64  `json:"size"`
		Cells []cell `json:"cells"` // 0주차부터
	}
	byWeek := map[int][]int64{}
	for u, sd := range a.signup {
		byWeek[a.week(sd)] = append(byWeek[a.week(sd)], u)
	}
	cur := a.week(T)
	cohorts := []cohort{}
	avgN, avgD := make([]int64, weeks+1), make([]int64, weeks+1)
	for wk := cur - weeks; wk <= cur; wk++ {
		ws := a.weekStart(wk)
		if ws < 0 {
			continue // 주의 앞부분이 보관 기간 밖
		}
		members := byWeek[wk]
		c := cohort{Week: a.date(ws), Size: int64(len(members)), Cells: []cell{}}
		for k := 0; k <= weeks && wk+k <= cur; k++ {
			from, to := ws+7*k, ws+7*k+6
			if mode == "after" {
				to = T
			}
			var n int64
			for _, u := range members {
				if b := a.act[u]; b != nil && anyDay(b, from, to) {
					n++
				}
			}
			done := wk+k < cur
			c.Cells = append(c.Cells, cell{Active: n, Size: c.Size, Done: done})
			if done {
				avgN[k] += n
				avgD[k] += c.Size
			}
		}
		cohorts = append(cohorts, c)
	}
	type avg struct {
		Week   int      `json:"week"`
		Active int64    `json:"active"`
		Size   int64    `json:"size"`
		Rate   *float64 `json:"rate"`
	}
	average := make([]avg, 0, weeks+1)
	for k := 0; k <= weeks; k++ {
		average = append(average, avg{k, avgN[k], avgD[k], ratio(avgN[k], avgD[k])})
	}
	// N일차 재방문(1~28일): 그 날이 끝난 가입자만 분모에 넣는다
	type point struct {
		Day      int   `json:"day"`
		Eligible int64 `json:"eligible"`
		On       int64 `json:"on"`    // 정확히 N일째에 왔다
		After    int64 `json:"after"` // N일째나 그 뒤에 왔다
	}
	curve := make([]point, 0, 28)
	for N := 1; N <= 28; N++ {
		p := point{Day: N}
		for u, sd := range a.signup {
			if sd+N >= T {
				continue
			}
			p.Eligible++
			b := a.act[u]
			if b == nil {
				continue
			}
			if b[sd+N] {
				p.On++
			}
			if anyDay(b, sd+N, T) {
				p.After++
			}
		}
		curve = append(curve, p)
	}
	// 활성화 후보: 가입 뒤 7일 안에 그 일을 한 사람과 안 한 사람이 8~14일째(7~13일차)에 다시 왔는지 견준다(Lenny: 2배 넘게 차이 나면 후보)
	// 14일이 지난 가입자만 본다. 지운 기록(deleted_at)도 '했다'로 센다(한 적이 있으니까)
	type cand struct {
		Key          string `json:"key"`
		Did          int64  `json:"did"`
		DidReturned  int64  `json:"didReturned"`
		Not          int64  `json:"not"`
		NotReturned  int64  `json:"notReturned"`
		ReturnWindow string `json:"returnWindow"`
	}
	var ids []int64
	for u, sd := range a.signup {
		if sd <= T-14 {
			ids = append(ids, u)
		}
	}
	sort.Slice(ids, func(i, j int) bool { return ids[i] < ids[j] })
	keys := []string{"book", "bookmark", "essay", "session", "any"}
	cands := make([]cand, len(keys))
	for i, k := range keys {
		cands[i] = cand{Key: k, ReturnWindow: "7-13"}
	}
	if len(ids) > 0 {
		rows, err := s.DB.Query(ctx, `SELECT u.id,
				EXISTS(SELECT 1 FROM my_books x WHERE x.user_id = u.id AND x.created_at < u.created_at + interval '7 days'),
				EXISTS(SELECT 1 FROM bookmarks x WHERE x.user_id = u.id AND x.created_at < u.created_at + interval '7 days'),
				EXISTS(SELECT 1 FROM essays x WHERE x.user_id = u.id AND x.created_at < u.created_at + interval '7 days'),
				EXISTS(SELECT 1 FROM sessions x WHERE x.user_id = u.id AND x.created_at < u.created_at + interval '7 days')
			FROM users u WHERE u.id = ANY($1)`, ids)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var u int64
			var f [4]bool
			if err := rows.Scan(&u, &f[0], &f[1], &f[2], &f[3]); err != nil {
				return err
			}
			sd := a.signup[u]
			back := false
			if b := a.act[u]; b != nil {
				back = anyDay(b, sd+7, sd+13)
			}
			did := []bool{f[0], f[1], f[2], f[3], f[0] || f[1] || f[2]}
			for i := range cands {
				if did[i] {
					cands[i].Did++
					if back {
						cands[i].DidReturned++
					}
				} else {
					cands[i].Not++
					if back {
						cands[i].NotReturned++
					}
				}
			}
		}
		if err := rows.Err(); err != nil {
			return err
		}
	}
	writeJSON(w, 200, map[string]any{
		"weeks": weeks, "mode": mode, "today": a.date(T), "retentionDays": eventsKeepDays,
		"cohorts": cohorts, "average": average, "curve": curve,
		"activation": map[string]any{"cohort": len(ids), "candidates": cands},
	})
	return nil
}
