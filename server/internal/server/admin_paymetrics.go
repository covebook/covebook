package server

import (
	"context"
	"math"
	"net/http"
	"sort"
	"strconv"
	"time"
)

// 결제 지표(운영자 화면 '결제 현황'의 지표 칸): MRR과 그 변화, 해지율, 유료 전환, 구독 유지, 사용자당 매출.
// 결제 테이블(iap_*)은 읽기만 한다. 운영(production) 거래만 센다. 정의는 research-ops.md 4절(ChartMogul, RevenueCat)을 따른다.
//   - 구독 한 회차의 서비스 기간: 산 때부터 같은 구독의 다음 거래까지. 다만 다음 거래가 주기 끝 + 3일(lapseSlack)보다 늦으면
//     주기 끝에서 끊는다(결제 재시도 끝 복구, 같은 원 거래 번호로 다시 구독). 마지막 회차는 구독 줄의 만료 시각(스토어가 준 값, 유예는 뺀다)까지.
//     둘 다 없으면 요금제 주기로 더하되 말일을 넘기지 않는다(1월 31일 + 한 달 = 2월 28일 또는 29일, addMonthsClamp). 환불되면 환불 시각에서 끝난다
//   - 해지는 서비스 기간이 끝날 때 센다(스토어 구독은 해지해도 기간 끝까지 쓴다)
//   - MRR은 회차 금액 ÷ 주기의 달 수(월 1, 연 12)다. 달의 날 수(28 · 30 · 31일)는 MRR에 들어가지 않는다.
//     날 수는 진행 중인 달의 해지율 추정(그 달 날 수 ÷ 지난 날 수)에만 쓴다
//   - 금액은 소비자가(부가세 포함, 스토어 수수료 전)이고 통화별로 따로 센다. 금액이나 요금제 주기를 모르는 회차는 MRR에서 빼고 수를 따로 준다
//   - 고객: 계정 번호. 탈퇴해 계정이 없는 거래는 구독 하나를 고객 하나로 본다
//   - 거래 줄에는 요금제가 없어 구독 줄의 지금 요금제로 주기를 정한다(요금제를 바꾼 구독은 옛 회차도 지금 주기로 계산된다)
//   - 탈퇴한 계정의 거래(iap_withdrawn_*)도 더한다(매출이 탈퇴로 줄지 않게). 전환율만 지금 있는 계정으로 센다

// addMonthsClamp는 한국 날짜로 n달 뒤의 같은 날을 준다. 그 달에 그 날이 없으면 말일이다(1/31 + 1 = 2/28, 윤년 2/29).
// Go의 AddDate(0, n, 0)은 1월 31일을 3월 3일로 넘기므로 쓰지 않는다.
// 스토어의 실제 갱신일은 스토어가 정하고(구독 줄의 만료 시각, 다음 거래의 시각) 이 함수는 그 값이 없을 때만 쓴다.
// 두 스토어는 말일 뒤가 다르다: 애플은 1/30 → 2/28 → 3/30처럼 원래 날로 돌아가고(App Store Connect 도움말 'Auto-renewable
// subscription information'), 구글은 31일 → 2/28 뒤로 계속 28일이다(Play Billing 'Subscription lifecycle').
// 회차마다 그 회차의 시작에서 더하는 쪽(만료 시각이 없을 때)은 구글 규칙과 같고, 애플은 1~3일 일찍 끝난 것으로 볼 수 있다
func addMonthsClamp(t time.Time, n int) time.Time {
	k := t.In(kstZone)
	y, m, d := k.Date()
	first := time.Date(y, m+time.Month(n), 1, k.Hour(), k.Minute(), k.Second(), k.Nanosecond(), kstZone)
	if last := daysIn(first.Year(), first.Month()); d > last {
		d = last
	}
	return time.Date(first.Year(), first.Month(), d, k.Hour(), k.Minute(), k.Second(), k.Nanosecond(), kstZone)
}

// daysIn은 그 달의 날 수다(2월은 28일이나 29일)
func daysIn(y int, m time.Month) int { return time.Date(y, m+1, 0, 0, 0, 0, 0, time.UTC).Day() }

type payTx struct {
	route, orig, txID string
	user              *int64
	product           string
	at                time.Time
	revoked           *time.Time
	paid              bool // state = paid(환불 안 됨)
	currency          string
	price             *int64
	offer             string
	end               time.Time
	months            int // 요금제 주기의 달 수(1, 12). 모르면 0
}

// paying은 돈을 낸 회차다(무료 체험과 0원은 빼고, 금액을 모르는 회차는 낸 것으로 본다)
func (t *payTx) paying() bool {
	return t.offer != "free_trial" && (t.price == nil || *t.price > 0)
}

// mrr은 이 회차의 월 환산 금액(1/1000 단위)이다. 금액이나 주기를 모르면 false
func (t *payTx) mrr() (float64, bool) {
	if t.price == nil || t.months == 0 || t.currency == "" {
		return 0, false
	}
	return float64(*t.price) / float64(t.months), true
}

type paySub struct {
	user         *int64
	product      string
	plan         string
	state        string
	expires      time.Time
	autoRenew    bool
	billingRetry bool
	grace        *time.Time
}

// payBook은 지표를 계산할 거래와 구독이다
type payBook struct {
	now   time.Time
	subs  map[string]*paySub
	byKey map[string][]*payTx // 구독(route, original_id)별 회차, 산 순서
	cust  map[string][]*payTx // 고객별 돈을 낸 회차
}

func subKey(route, orig string) string { return route + "\x00" + orig }

func (b *payBook) customer(t *payTx) string {
	if t.user != nil {
		return "u" + strconv.FormatInt(*t.user, 10)
	}
	return "s" + subKey(t.route, t.orig)
}

func (s *Server) loadPayBook(ctx context.Context) (*payBook, error) {
	b := &payBook{now: time.Now(), subs: map[string]*paySub{}, byKey: map[string][]*payTx{}, cust: map[string][]*payTx{}}
	plans := map[string]int{}
	rows, err := s.DB.Query(ctx, "SELECT route, product_id, plan_id, period FROM iap_plans")
	if err != nil {
		return nil, err
	}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var route, product, plan, period string
			if err := rows.Scan(&route, &product, &plan, &period); err != nil {
				return err
			}
			plans[route+"\x00"+product+"\x00"+plan] = map[string]int{"month": 1, "year": 12}[period]
		}
		return rows.Err()
	}()
	if err != nil {
		return nil, err
	}
	// 구독 줄: 지금 테이블을 나중에 읽어 같은 구독이 두 테이블에 있으면 지금 것이 남는다
	rows, err = s.DB.Query(ctx, `SELECT route, original_id, NULL::bigint, product_id, plan_id, state, expires_at, auto_renew, COALESCE(billing_retry, false), grace_until
			FROM iap_withdrawn_subscriptions WHERE env = 'production'
		UNION ALL SELECT route, original_id, user_id, product_id, plan_id, state, expires_at, auto_renew, COALESCE(billing_retry, false), grace_until
			FROM iap_subscriptions WHERE env = 'production'`)
	if err != nil {
		return nil, err
	}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var route, orig string
			p := &paySub{}
			if err := rows.Scan(&route, &orig, &p.user, &p.product, &p.plan, &p.state, &p.expires, &p.autoRenew, &p.billingRetry, &p.grace); err != nil {
				return err
			}
			b.subs[subKey(route, orig)] = p
		}
		return rows.Err()
	}()
	if err != nil {
		return nil, err
	}
	rows, err = s.DB.Query(ctx, `SELECT route, original_id, transaction_id, user_id, product_id, purchased_at, revoked_at, state, COALESCE(currency, ''), price_milli, COALESCE(offer_kind, '')
			FROM iap_purchases WHERE env = 'production' AND kind = 'subscription'
		UNION ALL SELECT route, original_id, transaction_id, NULL::bigint, product_id, purchased_at, revoked_at, state, COALESCE(currency, ''), price_milli, COALESCE(offer_kind, '')
			FROM iap_withdrawn_purchases WHERE env = 'production' AND kind = 'subscription'`)
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			t := &payTx{}
			var state string
			if err := rows.Scan(&t.route, &t.orig, &t.txID, &t.user, &t.product, &t.at, &t.revoked, &state, &t.currency, &t.price, &t.offer); err != nil {
				return err
			}
			if k := t.route + "\x00" + t.txID; seen[k] {
				continue
			} else {
				seen[k] = true
			}
			t.paid = state == "paid"
			b.byKey[subKey(t.route, t.orig)] = append(b.byKey[subKey(t.route, t.orig)], t)
		}
		return rows.Err()
	}()
	if err != nil {
		return nil, err
	}
	b.link(plans)
	return b, nil
}

// link는 구독마다 회차를 산 순서로 놓고 회차의 주기와 서비스 기간의 끝을 정한 뒤, 돈을 낸 회차를 고객별로 묶는다.
// plans: route\x00product\x00plan → 주기의 달 수
func (b *payBook) link(plans map[string]int) {
	for k, list := range b.byKey {
		sort.Slice(list, func(i, j int) bool { return list[i].at.Before(list[j].at) })
		sub := b.subs[k]
		for i, t := range list {
			plan := ""
			if sub != nil {
				plan = sub.plan
			}
			t.months = plans[t.route+"\x00"+t.product+"\x00"+plan]
			switch {
			case i+1 < len(list):
				t.end = list[i+1].at
				// 다음 거래가 주기보다 한참 늦게 왔으면 그 사이는 끊긴 것이다(결제 재시도 끝에 복구, 같은 원 거래 번호로 다시 구독).
				// 그 사이를 이용 중으로 세면 해지와 복귀가 사라지고 MRR이 부푼다. 말일 차이(애플은 1/31 → 2/28 → 3/31처럼
				// 원래 날로 돌아가 최대 3일 늦다)와 스토어 처리 지연을 넘는 몫(lapseSlack)만 끊김으로 본다. 주기를 모르면 자르지 않는다
				if t.months > 0 {
					if due := addMonthsClamp(t.at, t.months); t.end.After(due.Add(lapseSlack)) {
						t.end = due
					}
				}
			case sub != nil && sub.expires.After(t.at):
				t.end = sub.expires
			case t.months > 0:
				t.end = addMonthsClamp(t.at, t.months)
			default:
				t.end = addMonthsClamp(t.at, 1) // 주기를 모르면 한 달로 본다(MRR에는 넣지 않는다)
			}
			if t.revoked != nil && t.revoked.Before(t.end) {
				t.end = *t.revoked
			}
			if t.paying() {
				c := b.customer(t)
				b.cust[c] = append(b.cust[c], t)
			}
		}
	}
}

// state는 고객의 t 시각 상태다: 돈을 낸 회차가 덮고 있나, 통화별 MRR, 금액을 모르는 회차가 있나
func custState(list []*payTx, t time.Time) (bool, map[string]float64, bool) {
	on, unknown := false, false
	var mrr map[string]float64
	for _, x := range list {
		if !x.at.After(t) && x.end.After(t) {
			on = true
			if v, ok := x.mrr(); ok {
				if mrr == nil {
					mrr = map[string]float64{}
				}
				mrr[x.currency] += v
			} else {
				unknown = true
			}
		}
	}
	return on, mrr, unknown
}

type payMRR struct {
	Currency       string   `json:"currency"`
	Start          int64    `json:"start"`
	End            int64    `json:"end"`
	New            int64    `json:"new"`
	Expansion      int64    `json:"expansion"`
	Contraction    int64    `json:"contraction"`
	Churn          int64    `json:"churn"`
	Reactivation   int64    `json:"reactivation"`
	GrossChurnRate *float64 `json:"grossChurnRate"` // (해지 + 감소) ÷ 시작 MRR
	Projected      *float64 `json:"grossChurnProjected"`
}

type payRevenue struct {
	Currency      string   `json:"currency"`
	Subscriptions int64    `json:"subscriptions"` // 그 달에 산 구독 회차 합계(환불된 것도)
	Products      int64    `json:"products"`      // 그 달에 산 한 번 사는 상품 합계
	Refunds       int64    `json:"refunds"`       // 그 달에 환불된 금액(산 달과 관계없이)
	Net           int64    `json:"net"`           // 구독 + 상품 - 환불
	ARPU          *float64 `json:"arpu"`          // net ÷ 그 달 화면 기록이 있는 사람
	ARPPU         *float64 `json:"arppu"`         // net ÷ 그 달 돈을 낸 사람
}

type payMonth struct {
	Month          string           `json:"month"`
	Partial        bool             `json:"partial"`
	DaysInMonth    int              `json:"daysInMonth"`
	DaysElapsed    float64          `json:"daysElapsed"`
	StartCustomers int64            `json:"startCustomers"`
	EndCustomers   int64            `json:"endCustomers"`
	New            int64            `json:"new"`
	Reactivated    int64            `json:"reactivated"`
	Churned        int64            `json:"churned"`
	ChurnRate      *float64         `json:"churnRate"`          // churned ÷ startCustomers
	ChurnProjected *float64         `json:"churnRateProjected"` // 진행 중인 달의 추정(아래 project 참고)
	RenewalsDone   int64            `json:"renewalsDone"`       // 진행 중인 달: 갱신일이 지난 시작 고객(해지한 사람 포함)
	RenewalsLeft   int64            `json:"renewalsLeft"`       // 진행 중인 달: 갱신일이 아직 남은 시작 고객
	ChurnReasons   map[string]int64 `json:"churnReasons"`       // 해지한 고객의 지금 구독 줄로 본 까닭(어림): voluntary, billing, refund, unknown
	UnknownPrice   int64            `json:"unknownPrice"`       // 달 끝에 이용 중이지만 금액이나 주기를 몰라 MRR에서 뺀 고객
	MRR            []payMRR         `json:"mrr"`
	Revenue        []payRevenue     `json:"revenue"`
	Paying         int64            `json:"payingUsers"`
	MAU            *int64           `json:"mau"` // 그 달 화면 기록이 있는 사람. 보관 기간(90일) 밖의 달은 null
}

func rnd(v float64) int64 { return int64(math.Round(v)) }

// months는 range 안의 달마다 MRR 변화와 해지를 센다
func (b *payBook) months(starts []time.Time) []payMonth {
	out := make([]payMonth, 0, len(starts))
	for _, ms := range starts {
		me := time.Date(ms.Year(), ms.Month()+1, 1, 0, 0, 0, 0, kstZone)
		end := me
		m := payMonth{Month: ms.Format("2006-01"), DaysInMonth: daysIn(ms.Year(), ms.Month()), ChurnReasons: map[string]int64{}}
		if b.now.Before(me) {
			end = b.now
			m.Partial = true
		}
		m.DaysElapsed = math.Round(end.Sub(ms).Hours()/24*10) / 10
		by := map[string]*payMRR{}
		get := func(cur string) *payMRR {
			if by[cur] == nil {
				by[cur] = &payMRR{Currency: cur}
			}
			return by[cur]
		}
		for _, list := range b.cust {
			s0, a, _ := custState(list, ms)
			// 달 끝 시각은 다음 달 첫 순간 바로 앞이다(회차는 [시작, 끝)이라 달 끝에 갱신된 회차와 끝난 회차가 겹치지 않게)
			e1, z, unknown := custState(list, end.Add(-time.Nanosecond))
			if e1 && unknown && len(z) == 0 {
				m.UnknownPrice++
			}
			for c, v := range a {
				get(c).Start += rnd(v)
			}
			for c, v := range z {
				get(c).End += rnd(v)
			}
			switch {
			case s0 && !e1:
				m.Churned++
				for c, v := range a {
					get(c).Churn += rnd(v)
				}
				m.ChurnReasons[b.churnReason(list, ms, end)]++
			case !s0 && e1:
				before := false
				for _, x := range list {
					if x.at.Before(ms) {
						before = true
						break
					}
				}
				if before {
					m.Reactivated++
				} else {
					m.New++
				}
				for c, v := range z {
					if before {
						get(c).Reactivation += rnd(v)
					} else {
						get(c).New += rnd(v)
					}
				}
			case s0 && e1:
				cs := map[string]bool{}
				for c := range a {
					cs[c] = true
				}
				for c := range z {
					cs[c] = true
				}
				for c := range cs {
					if d := z[c] - a[c]; d > 0 {
						get(c).Expansion += rnd(d)
					} else if d < 0 {
						get(c).Contraction += rnd(-d)
					}
				}
			}
			if s0 {
				m.StartCustomers++
				// 진행 중인 달에서 갱신일(달 시작에 이어지던 회차의 끝)이 지났는지
				if m.Partial {
					var due time.Time
					for _, x := range list {
						if !x.at.After(ms) && x.end.After(ms) && x.end.After(due) {
							due = x.end
						}
					}
					switch {
					case !e1 || due.Before(end):
						m.RenewalsDone++
					case due.Before(me):
						m.RenewalsLeft++
					}
				}
			}
			if e1 {
				m.EndCustomers++
			}
		}
		m.ChurnRate = ratio(m.Churned, m.StartCustomers)
		// 진행 중인 달의 해지율 추정. 월 구독은 해지가 갱신일에 몰리므로 지난 날 수로 늘리지 않고(달 초에 갱신이 몰리면 100%를 넘는다)
		// 갱신일이 지난 고객의 해지 비율을 갱신일이 남은 고객에게도 적용한다: (해지 + 남은 고객 × 해지 ÷ 지난 고객) ÷ 시작 고객.
		// 연 구독처럼 이 달에 갱신일이 없는 고객은 해지할 기회가 없어 분모에만 든다. 갱신일이 지난 고객이 없으면 추정하지 않는다
		factor := 0.0
		if m.Partial && m.RenewalsDone > 0 && m.StartCustomers > 0 && m.Churned > 0 {
			factor = (float64(m.Churned) + float64(m.RenewalsLeft)*float64(m.Churned)/float64(m.RenewalsDone)) / float64(m.Churned)
		}
		project := func(v *float64) *float64 {
			if v == nil || !m.Partial || m.RenewalsDone == 0 {
				return nil
			}
			p := *v
			if factor > 0 {
				p = math.Min(1, p*factor)
			}
			return &p
		}
		m.ChurnProjected = project(m.ChurnRate)
		for _, x := range by {
			if x.Start > 0 {
				v := float64(x.Churn+x.Contraction) / float64(x.Start)
				x.GrossChurnRate = &v
				x.Projected = project(x.GrossChurnRate) // 금액 해지율에도 같은 배수를 쓴 어림(감액도 같이 늘린다)
			}
			m.MRR = append(m.MRR, *x)
		}
		sort.Slice(m.MRR, func(i, j int) bool { return m.MRR[i].Currency < m.MRR[j].Currency })
		if m.MRR == nil {
			m.MRR = []payMRR{}
		}
		out = append(out, m)
	}
	return out
}

// churnReason은 해지한 고객의 마지막 회차와 그 구독의 지금 줄로 까닭을 어림한다(줄은 지금 상태라 그때와 다를 수 있다)
func (b *payBook) churnReason(list []*payTx, from, to time.Time) string {
	var last *payTx
	for _, x := range list {
		if x.end.After(from) && !x.end.After(to) && (last == nil || x.end.After(last.end)) {
			last = x
		}
	}
	if last == nil {
		return "unknown"
	}
	if last.revoked != nil {
		return "refund"
	}
	sub := b.subs[subKey(last.route, last.orig)]
	switch {
	case sub == nil:
		return "unknown"
	case sub.state == "revoked":
		return "refund"
	case sub.billingRetry:
		return "billing"
	case !sub.autoRenew:
		return "voluntary"
	}
	return "unknown"
}

type payCell struct {
	N        int   `json:"n"` // n번째 갱신(1 = 첫 갱신)
	Eligible int64 `json:"eligible"`
	Retained int64 `json:"retained"`
	Complete bool  `json:"complete"` // 코호트 모두가 갱신 기회를 지났다
}

type payCohort struct {
	Month    string    `json:"month"`
	Size     int64     `json:"size"`
	Refunded int64     `json:"firstRefunded"` // 첫 결제가 환불된 구독
	Cells    []payCell `json:"cells"`
}

// renewalGrace는 갱신일이 지나고 이만큼 기다린 뒤에 분모에 넣는다(스토어의 갱신 처리와 알림이 늦게 오는 몫)
const renewalGrace = 3 * 24 * time.Hour

// lapseSlack는 회차의 끝(시작 + 주기, 말일에서 멈춤)과 다음 거래 사이가 이보다 길면 끊긴 것으로 보는 여유다.
// 애플은 말일 뒤 원래 날로 돌아가 다음 거래가 우리 계산보다 최대 3일 늦을 수 있다(1/31 → 2/28 → 3/31).
// 스토어의 결제 유예(grace, 이용은 됨)가 3일보다 길게 켜져 있으면 유예 끝에 복구된 회차도 끊김으로 셀 수 있다(서비스 기간에서 유예를 빼는 원칙과 같다)
const lapseSlack = renewalGrace

// retention은 첫 결제 달별로 구독이 n번째 갱신까지 남았는지 센다(RevenueCat 구독 유지 차트). period: 1(월) 또는 12(연)
func (b *payBook) retention(period, cells int, from time.Time) []payCohort {
	byMonth := map[string]*payCohort{}
	var order []string
	for _, list := range b.byKey {
		var paid []*payTx
		for _, x := range list {
			if x.paying() {
				paid = append(paid, x)
			}
		}
		if len(paid) == 0 || paid[0].months != period || paid[0].at.Before(from) {
			continue
		}
		first := paid[0]
		key := first.at.In(kstZone).Format("2006-01")
		c := byMonth[key]
		if c == nil {
			c = &payCohort{Month: key, Cells: make([]payCell, cells)}
			for i := range c.Cells {
				c.Cells[i] = payCell{N: i + 1, Complete: true}
			}
			byMonth[key] = c
			order = append(order, key)
		}
		c.Size++
		if first.revoked != nil {
			c.Refunded++
		}
		// 첫 결제부터 끊김 없이 이어진 회차만 센다. 끊긴 뒤 같은 원 거래 번호로 다시 산 것은 갱신이 아니라 다시 구독이다
		// (RevenueCat: 재구독은 새 구독). 환불된 회차는 그 자리에서 끝나므로(end = 환불 시각) 그 뒤 회차도 끊긴 것이 된다
		kept := 0
		for i, x := range paid {
			if i > 0 && x.at.After(paid[i-1].end) {
				break
			}
			if x.paid {
				kept++
			}
		}
		for i := range c.Cells {
			n := i + 1
			// 첫 결제일에서 n주기 뒤(애플 규칙). 구글은 말일 뒤 갱신일이 이보다 1~3일 이를 수 있어, 이 날로 기다리면 늦게 셀 뿐 일찍 세지 않는다
			if addMonthsClamp(first.at, n*period).Add(renewalGrace).After(b.now) {
				c.Cells[i].Complete = false
				continue
			}
			c.Cells[i].Eligible++
			if kept >= n+1 {
				c.Cells[i].Retained++
			}
		}
	}
	sort.Strings(order)
	out := make([]payCohort, 0, len(order))
	for _, k := range order {
		out = append(out, *byMonth[k])
	}
	return out
}

// adminPayMetrics는 결제 지표를 준다. GET /admin/paymetrics?months=12 (1~24)
// 결제 테이블이 없으면(키트를 쓰지 않는 서버) available=false만 준다
func (s *Server) adminPayMetrics(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	months, err := intParam(r, "months", 12, 1, 24)
	if err != nil {
		return err
	}
	ctx := r.Context()
	var has bool
	if err := s.DB.QueryRow(ctx, "SELECT to_regclass('iap_purchases') IS NOT NULL AND to_regclass('iap_withdrawn_purchases') IS NOT NULL").Scan(&has); err != nil {
		return err
	}
	if !has {
		writeJSON(w, 200, map[string]any{"available": false})
		return nil
	}
	b, err := s.loadPayBook(ctx)
	if err != nil {
		return err
	}
	k := b.now.In(kstZone)
	thisMonth := time.Date(k.Year(), k.Month(), 1, 0, 0, 0, 0, kstZone)
	starts := make([]time.Time, months)
	for i := range starts {
		starts[i] = time.Date(thisMonth.Year(), thisMonth.Month()-time.Month(months-1-i), 1, 0, 0, 0, 0, kstZone)
	}
	from := starts[0]
	list := b.months(starts)
	idx := map[string]int{}
	for i, m := range list {
		idx[m.Month] = i
	}
	// 애플이 일부만 돌려준 환불은 그 비율(refund_milli_percent, 40% = 40000)만 뺀다. 비율이 없으면 전액이다
	// 달마다 매출(구독, 한 번 사는 상품, 환불)과 돈을 낸 사람, 화면 기록이 있는 사람
	rows, err := s.DB.Query(ctx, `WITH a AS (
			SELECT route, original_id, user_id, kind, state, currency, price_milli, offer_kind, purchased_at, revoked_at, refund_milli_percent FROM iap_purchases WHERE env = 'production'
			UNION ALL SELECT route, original_id, NULL, kind, state, currency, price_milli, offer_kind, purchased_at, revoked_at, refund_milli_percent FROM iap_withdrawn_purchases WHERE env = 'production')
		SELECT to_char(purchased_at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM'), COALESCE(currency, ''),
			COALESCE(sum(price_milli) FILTER (WHERE kind = 'subscription'), 0)::bigint, COALESCE(sum(price_milli) FILTER (WHERE kind = 'product'), 0)::bigint, 0::bigint
		FROM a WHERE purchased_at >= $1 GROUP BY 1, 2
		UNION ALL SELECT to_char(revoked_at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM'), COALESCE(currency, ''), 0, 0,
			COALESCE(sum(round(price_milli::numeric * COALESCE(refund_milli_percent, 100000) / 100000)), 0)::bigint
		FROM a WHERE revoked_at >= $1 GROUP BY 1, 2`, from)
	if err != nil {
		return err
	}
	rev := map[string]map[string]*payRevenue{}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var month, cur string
			var sub, prod, refund int64
			if err := rows.Scan(&month, &cur, &sub, &prod, &refund); err != nil {
				return err
			}
			if rev[month] == nil {
				rev[month] = map[string]*payRevenue{}
			}
			x := rev[month][cur]
			if x == nil {
				x = &payRevenue{Currency: cur}
				rev[month][cur] = x
			}
			x.Subscriptions += sub
			x.Products += prod
			x.Refunds += refund
		}
		return rows.Err()
	}()
	if err != nil {
		return err
	}
	rows, err = s.DB.Query(ctx, `WITH a AS (
			SELECT route, original_id, user_id, state, price_milli, offer_kind, purchased_at FROM iap_purchases WHERE env = 'production'
			UNION ALL SELECT route, original_id, NULL, state, price_milli, offer_kind, purchased_at FROM iap_withdrawn_purchases WHERE env = 'production')
		SELECT to_char(purchased_at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM'), count(DISTINCT COALESCE('u' || user_id::text, 's' || route || ':' || original_id))
		FROM a WHERE purchased_at >= $1 AND state = 'paid' AND COALESCE(offer_kind, '') <> 'free_trial' AND COALESCE(price_milli, 1) > 0 GROUP BY 1`, from)
	if err != nil {
		return err
	}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var month string
			var n int64
			if err := rows.Scan(&month, &n); err != nil {
				return err
			}
			if i, ok := idx[month]; ok {
				list[i].Paying = n
			}
		}
		return rows.Err()
	}()
	if err != nil {
		return err
	}
	retStart := kstMidnight(b.now).AddDate(0, 0, -(eventsKeepDays - 1))
	rows, err = s.DB.Query(ctx, `SELECT to_char(at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM'), count(DISTINCT user_id) FROM events WHERE at >= $1 AND user_id NOT IN `+reviewerIDs+` GROUP BY 1`, from)
	if err != nil {
		return err
	}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var month string
			var n int64
			if err := rows.Scan(&month, &n); err != nil {
				return err
			}
			if i, ok := idx[month]; ok && !starts[i].Before(retStart) {
				v := n
				list[i].MAU = &v
			}
		}
		return rows.Err()
	}()
	if err != nil {
		return err
	}
	for i := range list {
		list[i].Revenue = []payRevenue{}
		for _, x := range rev[list[i].Month] {
			x.Net = x.Subscriptions + x.Products - x.Refunds
			if list[i].MAU != nil && *list[i].MAU > 0 {
				v := float64(x.Net) / float64(*list[i].MAU)
				x.ARPU = &v
			}
			if list[i].Paying > 0 {
				v := float64(x.Net) / float64(list[i].Paying)
				x.ARPPU = &v
			}
			list[i].Revenue = append(list[i].Revenue, *x)
		}
		sort.Slice(list[i].Revenue, func(a, c int) bool { return list[i].Revenue[a].Currency < list[i].Revenue[c].Currency })
	}
	// 유료 전환: 가입한 달별로 첫 결제(운영, 환불 안 됨, 무료 체험 아님)를 한 사람. 30일 안과 지금까지
	type conv struct {
		Month    string `json:"month"`
		Signups  int64  `json:"signups"`
		Within30 int64  `json:"within30"`
		ToDate   int64  `json:"toDate"`
		Complete bool   `json:"complete30"` // 그 달 가입자 모두가 30일을 지났다
	}
	rows, err = s.DB.Query(ctx, `SELECT to_char(u.created_at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM'), count(*),
			count(*) FILTER (WHERE f.first < u.created_at + interval '30 days'), count(f.first)
		FROM users u LEFT JOIN LATERAL (SELECT min(p.purchased_at) AS first FROM iap_purchases p WHERE p.user_id = u.id AND p.env = 'production'
			AND p.state = 'paid' AND COALESCE(p.offer_kind, '') <> 'free_trial' AND COALESCE(p.price_milli, 1) > 0) f ON true
		WHERE u.created_at >= $1 AND `+isMember+` GROUP BY 1 ORDER BY 1`, from)
	if err != nil {
		return err
	}
	convs := []conv{}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var c conv
			if err := rows.Scan(&c.Month, &c.Signups, &c.Within30, &c.ToDate); err != nil {
				return err
			}
			if t, err := time.ParseInLocation("2006-01", c.Month, kstZone); err == nil {
				c.Complete = !time.Date(t.Year(), t.Month()+1, 1, 0, 0, 0, 0, kstZone).Add(30 * 24 * time.Hour).After(b.now)
			}
			convs = append(convs, c)
		}
		return rows.Err()
	}()
	if err != nil {
		return err
	}
	// 지금: 이용 중인 구독과 고객, MRR, 유예 · 재시도 · 해지 예약
	now := map[string]any{}
	var custs, unknown int64
	mrrNow := map[string]float64{}
	for _, l := range b.cust {
		on, mrr, unk := custState(l, b.now)
		if on {
			custs++
			if unk && len(mrr) == 0 {
				unknown++
			}
		}
		for c, v := range mrr {
			mrrNow[c] += v
		}
	}
	var grace, retry, off, activeSubs int64
	for _, sub := range b.subs {
		live := sub.state == "paid" && sub.expires.After(b.now)
		if live || (sub.grace != nil && sub.grace.After(b.now)) {
			activeSubs++
		}
		if sub.grace != nil && sub.grace.After(b.now) && !sub.expires.After(b.now) {
			grace++
		}
		if sub.billingRetry && sub.state != "paid" {
			retry++
		}
		if live && !sub.autoRenew {
			off++
		}
	}
	type cm struct {
		Currency string `json:"currency"`
		MRR      int64  `json:"mrr"`
	}
	mrrs := []cm{}
	for c, v := range mrrNow {
		mrrs = append(mrrs, cm{c, rnd(v)})
	}
	sort.Slice(mrrs, func(i, j int) bool { return mrrs[i].Currency < mrrs[j].Currency })
	now["customers"], now["unknownPrice"], now["mrr"] = custs, unknown, mrrs
	now["activeSubscriptions"], now["inGrace"], now["billingRetry"], now["autoRenewOff"] = activeSubs, grace, retry, off
	writeJSON(w, 200, map[string]any{
		"available": true, "months": months, "from": from, "now": now, "monthly": list, "conversion": convs,
		"retention":     map[string]any{"month": b.retention(1, 12, from), "year": b.retention(12, 3, from), "graceDays": int(renewalGrace.Hours() / 24)},
		"retentionDays": eventsKeepDays,
	})
	return nil
}
