package server

import (
	"context"
	"net/http"
	"slices"
	"sort"
	"time"

	"github.com/jackc/pgx/v5"
)

// 이탈(운영자 화면 '이탈', V34): 가입 주차별 재방문과, 떠난 사람이 왜 · 어디서 떠났는지.
//   - 떠남은 두 가지다. 탈퇴(앱에서 회원탈퇴, Apple 계정에서 연결을 끊음)와 말없이 떠남(idle일 넘게 앱을 쓰지 않음).
//     마지막으로 쓴 때는 화면을 연 시각(last_seen_at)과 로그인 토큰을 쓴 시각 중 늦은 쪽이다(화면 기록을 안 보내는 옛 앱도 쓰고 있으면 떠난 사람이 아니다).
//     말없이 떠난 사람이 다시 오면 그때부터 떠난 사람이 아니다
//   - 떠난 주: 탈퇴는 탈퇴한 주, 말없이 떠남은 마지막으로 앱을 쓴 주. 주는 한국 시간 월요일에 시작한다
//   - 이유는 탈퇴할 때 앱에서 고른 것만 있다(고르지 않으면 none). 말없이 떠난 사람은 이유를 모른다
//   - 어디서: 마지막으로 연 화면(탈퇴는 내 정보 · 계정 화면을 뺀 마지막 화면)과 어디까지 써 봤나(가입만 · 책 등록 · 갈피나 감상 · 결제)
//   - 재방문: 가입 주(W0)부터 n주 뒤(Wn)에 앱을 쓴 사람 수(active_weeks). 탈퇴한 사람도 가입 주 묶음에 남는다(churn_exits.weeks)
//   - 탈퇴 기록(churn_exits)에는 사용자 번호가 없다. 한 사람씩의 줄은 내보내지 않는다(집계만)

// churnReasonKeys는 앱 탈퇴 이유 시트(app/lib/features/settings/withdraw_reason_sheet.dart)의 키다. 순서는 화면 순서
var churnReasonKeys = []string{"rarely", "missing", "hard", "bugs", "price", "otherapp", "privacy", "restart", "other"}

// churnExit는 탈퇴 요청 하나의 이탈 기록에 넣을 값이다
type churnExit struct {
	reason string // 앱에서 고른 이유 키(churnReasonKeys 밖이면 버린다)
	via    string // app | apple | churnViaAdmin(운영자가 지움: 스스로 떠난 사람이 아니라 이탈 기록을 남기지 않는다)
}

const churnViaAdmin = "admin"

// churnAccountScreens는 탈퇴 직전 마지막 화면에서 빼는 화면이다(탈퇴하러 들어온 길이라 늘 같다)
var churnAccountScreens = []string{"/me", "/backup"}

// churnStageSQL은 u.id가 어디까지 써 봤는지를 고르는 SQL이다(깔때기 funnel과 같은 기준: 지운 기록도 센다, 결제는 운영 환경의 환불 안 된 유료 거래)
func churnStageSQL(hasIAP bool) string {
	paid := "false"
	if hasIAP {
		paid = `EXISTS (SELECT 1 FROM iap_purchases p WHERE p.user_id = u.id AND p.env = 'production' AND p.state = 'paid' AND COALESCE(p.offer_kind, '') <> 'free_trial')`
	}
	return `CASE WHEN ` + paid + ` THEN 'paid'
		WHEN EXISTS (SELECT 1 FROM bookmarks WHERE user_id = u.id) OR EXISTS (SELECT 1 FROM essays WHERE user_id = u.id) THEN 'record'
		WHEN EXISTS (SELECT 1 FROM my_books WHERE user_id = u.id) THEN 'book' ELSE 'signup' END`
}

func hasIAPTable(ctx context.Context, q interface {
	QueryRow(context.Context, string, ...any) pgx.Row
}) (bool, error) {
	var ok bool
	err := q.QueryRow(ctx, "SELECT to_regclass('iap_purchases') IS NOT NULL").Scan(&ok)
	return ok, err
}

// recordChurnExit은 탈퇴를 접수하는 트랜잭션 안에서 이탈 기록 한 줄을 만든다(계정 · 화면 기록이 지워지기 전에)
func recordChurnExit(ctx context.Context, tx pgx.Tx, user int64, exit churnExit) error {
	var reason *string
	if slices.Contains(churnReasonKeys, exit.reason) {
		reason = &exit.reason
	}
	via := exit.via
	if via != "apple" {
		via = "app"
	}
	hasIAP, err := hasIAPTable(ctx, tx)
	if err != nil {
		return err
	}
	_, err = tx.Exec(ctx, `WITH u AS (SELECT id, created_at, date_trunc('week', created_at AT TIME ZONE 'Asia/Seoul')::date AS sw FROM users WHERE id = $1)
		INSERT INTO churn_exits(signup_week, days, weeks, last_screen, stage, reason, via)
		SELECT u.sw, GREATEST(0, floor(extract(epoch FROM now() - u.created_at) / 86400))::int,
			COALESCE((SELECT array_agg(k ORDER BY k) FROM (SELECT DISTINCT ((a.week - u.sw) / 7)::smallint AS k FROM active_weeks a WHERE a.user_id = u.id AND a.week >= u.sw) x), '{}'),
			(SELECT name FROM events WHERE user_id = u.id AND NOT (name = ANY($4)) ORDER BY at DESC, id DESC LIMIT 1),
			`+churnStageSQL(hasIAP)+`, $2::text, $3::text
		FROM u`, user, reason, via, churnAccountScreens)
	return err
}

type churnScreen struct {
	Name    string `json:"name"` // 빈 글자 = 화면 기록 없음
	Deleted int    `json:"deleted"`
	Silent  int    `json:"silent"`
}

type churnGroup struct {
	Week     string         `json:"week"` // 월요일(YYYY-MM-DD)
	Size     int            `json:"size"` // 가입 주 묶음의 사람 수(떠난 주 묶음은 0)
	Retained []int          `json:"retained,omitempty"`
	Deleted  int            `json:"deleted"`
	Silent   int            `json:"silent"`
	Reasons  map[string]int `json:"reasons"` // 탈퇴 이유(none = 고르지 않음, apple = Apple 계정에서 끊음)
	Stages   map[string]int `json:"stages"`  // 떠난 사람이 어디까지 써 봤나
	Screens  []churnScreen  `json:"screens"` // 떠난 사람의 마지막 화면(많은 순 8개)
	DaysMed  *float64       `json:"daysMedian"`
	screens  map[string]*churnScreen
	days     []float64
}

func newChurnGroup(week string) *churnGroup {
	return &churnGroup{Week: week, Reasons: map[string]int{}, Stages: map[string]int{}, screens: map[string]*churnScreen{}}
}

// add는 떠난 사람 하나를 더한다
func (g *churnGroup) add(deleted bool, reason, stage, screen string, days float64) {
	sc := g.screens[screen]
	if sc == nil {
		sc = &churnScreen{Name: screen}
		g.screens[screen] = sc
	}
	if deleted {
		g.Deleted++
		g.Reasons[reason]++
		sc.Deleted++
	} else {
		g.Silent++
		sc.Silent++
	}
	g.Stages[stage]++
	g.days = append(g.days, days)
}

// done은 화면 목록 · 중앙값을 채운다
func (g *churnGroup) done() {
	list := make([]churnScreen, 0, len(g.screens))
	for _, sc := range g.screens {
		list = append(list, *sc)
	}
	sort.Slice(list, func(i, j int) bool {
		a, b := list[i].Deleted+list[i].Silent, list[j].Deleted+list[j].Silent
		if a != b {
			return a > b
		}
		return list[i].Name < list[j].Name
	})
	if len(list) > 8 {
		list = list[:8]
	}
	g.Screens = list
	if n := len(g.days); n > 0 {
		sort.Float64s(g.days)
		m := g.days[n/2]
		if n%2 == 0 {
			m = (g.days[n/2-1] + g.days[n/2]) / 2
		}
		g.DaysMed = &m
	}
}

// adminChurn은 이탈 집계를 준다. GET /admin/churn?weeks=12 (가입 주 묶음 수 4~26)&idle=14 (말없이 떠났다고 볼 날 수 7~60)
func (s *Server) adminChurn(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	weeks, err := intParam(r, "weeks", 12, 4, 26)
	if err != nil {
		return err
	}
	idle, err := intParam(r, "idle", 14, 7, 60)
	if err != nil {
		return err
	}
	ctx := r.Context()
	var thisWeek time.Time
	var start, now time.Time
	if err = s.DB.QueryRow(ctx, `SELECT date_trunc('week', now() AT TIME ZONE 'Asia/Seoul')::date,
		(date_trunc('week', now() AT TIME ZONE 'Asia/Seoul') - make_interval(weeks => $1 - 1)) AT TIME ZONE 'Asia/Seoul', now()`, weeks).Scan(&thisWeek, &start, &now); err != nil {
		return err
	}
	firstWeek := thisWeek.AddDate(0, 0, -7*(weeks-1))
	hasIAP, err := hasIAPTable(ctx, s.DB)
	if err != nil {
		return err
	}
	// 가입 주가 기간 안이거나, 기간 안에 떠났을 수 있는 사람(기간 안에 앱을 썼거나 탈퇴함)
	// 탈퇴를 접수했지만 아직 지우지 않은 계정은 탈퇴 기록(churn_exits)으로만 센다
	pending := map[int64]bool{}
	s.deletionMu.RLock()
	for _, e := range s.deletions {
		if e.CompletedAt == nil {
			pending[e.UserID] = true
		}
	}
	s.deletionMu.RUnlock()
	rows, err := s.DB.Query(ctx, `SELECT u.id, false, date_trunc('week', u.created_at AT TIME ZONE 'Asia/Seoul')::date, u.created_at, u.seen,
			COALESCE(u.last_screen, ''), `+churnStageSQL(hasIAP)+`, '',
			COALESCE((SELECT array_agg(((a.week - date_trunc('week', u.created_at AT TIME ZONE 'Asia/Seoul')::date) / 7)::int) FROM active_weeks a WHERE a.user_id = u.id), '{}')
		FROM (SELECT id, created_at, last_seen_at, role, store_reviewer, suspended_at, relink, last_screen, GREATEST(last_seen_at, (SELECT max(last_used_at) FROM api_tokens WHERE user_id = users.id)) AS seen FROM users) u
		WHERE (u.created_at >= $1 OR u.seen >= $1) AND `+isMember+`
		UNION ALL
		SELECT 0, true, signup_week, left_at - make_interval(days => days), left_at, COALESCE(last_screen, ''), stage,
			CASE WHEN via = 'apple' THEN 'apple' ELSE COALESCE(reason, 'none') END, weeks::int[]
		FROM churn_exits WHERE signup_week >= $2 OR left_at >= $1`, start, firstWeek)
	if err != nil {
		return err
	}
	defer rows.Close()
	cohorts := map[string]*churnGroup{}
	byWeek := map[string]*churnGroup{}
	total := newChurnGroup("")
	weekOf := func(t time.Time) time.Time {
		k := t.In(kstZone)
		d := time.Date(k.Year(), k.Month(), k.Day(), 0, 0, 0, 0, time.UTC)
		return d.AddDate(0, 0, -((int(d.Weekday()) + 6) % 7))
	}
	idleCut := now.Add(-time.Duration(idle) * 24 * time.Hour)
	var active int
	for rows.Next() {
		var id int64
		var deleted bool
		var sw, created, last time.Time
		var screen, stage, reason string
		var ks []int32
		if err = rows.Scan(&id, &deleted, &sw, &created, &last, &screen, &stage, &reason, &ks); err != nil {
			return err
		}
		if !deleted && pending[id] {
			continue
		}
		key := sw.Format("2006-01-02")
		// 가입 주 묶음: 기간 안에 가입한 사람만
		var c *churnGroup
		if !sw.Before(firstWeek) {
			if c = cohorts[key]; c == nil {
				c = newChurnGroup(key)
				c.Retained = make([]int, int(thisWeek.Sub(sw).Hours()/24/7)+1)
				cohorts[key] = c
			}
			c.Size++
			seen := map[int32]bool{}
			for _, k := range ks {
				if k >= 0 && int(k) < len(c.Retained) && !seen[k] {
					seen[k] = true
					c.Retained[k]++
				}
			}
		}
		gone := deleted || last.Before(idleCut)
		if !gone {
			if !last.Before(start) {
				active++
			}
			continue
		}
		days := last.Sub(created).Hours() / 24
		if days < 0 {
			days = 0
		}
		if c != nil {
			c.add(deleted, reason, stage, screen, days)
		}
		// 떠난 주 묶음: 기간 안에 떠난 사람만
		lw := weekOf(last)
		if lw.Before(firstWeek) {
			continue
		}
		lk := lw.Format("2006-01-02")
		g := byWeek[lk]
		if g == nil {
			g = newChurnGroup(lk)
			byWeek[lk] = g
		}
		g.add(deleted, reason, stage, screen, days)
		total.add(deleted, reason, stage, screen, days)
	}
	if err = rows.Err(); err != nil {
		return err
	}
	// 빈 주도 줄을 둔다(오래된 주 → 이번 주)
	cohortList := make([]*churnGroup, 0, weeks)
	weekList := make([]*churnGroup, 0, weeks)
	for i := 0; i < weeks; i++ {
		wk := firstWeek.AddDate(0, 0, 7*i)
		key := wk.Format("2006-01-02")
		c := cohorts[key]
		if c == nil {
			c = newChurnGroup(key)
			c.Retained = make([]int, weeks-i)
		}
		c.done()
		cohortList = append(cohortList, c)
		g := byWeek[key]
		if g == nil {
			g = newChurnGroup(key)
		}
		g.done()
		weekList = append(weekList, g)
	}
	total.done()
	var exitsSince *time.Time
	if err = s.DB.QueryRow(ctx, "SELECT min(left_at) FROM churn_exits").Scan(&exitsSince); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{
		"weeks": weeks, "idle": idle, "from": start, "thisWeek": thisWeek.Format("2006-01-02"),
		"reasonKeys": churnReasonKeys, "stageKeys": []string{"signup", "book", "record", "paid"},
		"cohorts": cohortList, "byWeek": weekList, "total": total, "active": active, "exitsSince": exitsSince,
	})
	return nil
}
