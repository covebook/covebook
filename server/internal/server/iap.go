package server

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
	_ "time/tzdata" // 회계 시간대(Asia/Seoul)를 이미지의 시간대 파일에 기대지 않고 읽는다

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/dj258255/iapkit/kit"
)

// 결제는 결제 키트(github.com/dj258255/iapkit)가 맡는다. 여기에는 책장 한켠만의 것만 둔다: 규칙(무엇을 어디에 얼마나 파는지), 로그인·운영자 확인 연결.

// 지금 플러스인지(이 사람 u). 회원 목록과 안내(팝업) 대상이 쓴다. 결제 키트의 권한 계산(iapEntitlements)과 같은 두 갈래다:
//   - plusSubSQL: 유효한 스토어 구독. 계정을 지워도 스토어 구독은 해지되지 않아 삭제 확인창이 따로 알린다
//   - plusGrantSQL: 유효한 운영자 지급(키트 v0.12.0 iap_grants, 관리자 화면에서 준다). 돈이 오가지 않아 매출 · 장부에는 없다
//
// 키트 마이그레이션은 서버를 켤 때 늘 돌아(migrate.go) 결제 표가 있으면 iap_grants도 있다
const (
	plusSubSQL = "EXISTS(SELECT 1 FROM iap_subscriptions p WHERE p.user_id=u.id AND p.state='paid' AND GREATEST(p.expires_at, p.grace_until) > now())"
	// 유효한 스토어 구독이 시험 결제(TestFlight · 심사 · 샌드박스 계정)뿐이다. 돈이 나가지 않은 구독이라 관리자 화면에서 가른다
	plusSandboxSQL = "(" + plusSubSQL + " AND NOT EXISTS(SELECT 1 FROM iap_subscriptions p WHERE p.user_id=u.id AND p.env='production' AND p.state='paid' AND GREATEST(p.expires_at, p.grace_until) > now()))"
	plusGrantSQL   = "EXISTS(SELECT 1 FROM iap_grants g WHERE g.user_id=u.id AND g.entitlement='plus' AND g.revoked_at IS NULL AND (g.expires_at IS NULL OR g.expires_at > now()))"
)

// covebookIAPRules는 책장 한켠의 규칙이다: 연도 책장마다 추가 선반 3칸까지(책장 6칸 중 3칸 무료, D1).
var covebookIAPRules = iapkit.Rules{
	TargetRequired: true,
	ValidTarget:    covebookShelfYear,
	Cap:            3,
	Hold:           5 * time.Minute,
	Messages: map[string]string{
		"iap_cap_full":       "이 책장의 추가 선반을 모두 열었어요",
		"iap_cap_too_many":   "이 책장에 남은 칸보다 많아요",
		"iap_target_busy":    "이 책장의 선반 결제가 이미 진행 중이에요. 결제가 끝나면 자동으로 반영돼요. 취소했다면 잠시 뒤 다시 시도해 주세요",
		"iap_target_missing": "어느 해 책장의 선반인지 알 수 없어요. 문의해 주시면 확인해 드릴게요",
		"iap_granted_owner":  "결제한 다른 계정에 선반을 넣었어요. 그 계정으로 로그인하면 보여요",
		"iap_owner_refunded": "결제한 계정이 탈퇴해 선반을 열 수 없어요. 결제는 환불돼요",
		"iap_owner_later":    "결제한 계정이 탈퇴해 선반을 열 수 없어요. 결제는 며칠 안에 환불돼요",
		"iap_owner_apple":    "결제한 계정이 탈퇴해 선반을 열 수 없어요. App Store에서 환불을 요청해 주세요",
	},
}

// covebookShelfYear는 연도 책장 값인지 본다. 연도 책장 테이블(bookcases)과 같은 범위이고, "02026"처럼 같은 해가 둘로 나뉘는 모양은 받지 않는다.
func covebookShelfYear(s string) bool {
	y, err := strconv.Atoi(s)
	return err == nil && y >= 2000 && y <= 9999 && strconv.Itoa(y) == s
}

// newIAPKit은 환경 변수로 결제 키트를 만든다. 결제 스위치가 꺼져 있으면 경로가 없는 키트다.
// 회계 설정이 틀리면 오류를 돌려준다. 서버는 켜지지 않는다(main이 ConfigError를 본다).
// 틀린 세율로 분개가 적히면 고칠 수 없어서(적은 분개는 고치지 않고 반대 분개로만 바로잡는다) 켜기 전에 막는다.
func (s *Server) newIAPKit() (*iapkit.Kit, error) {
	acc, err := accountingFromEnv(os.Getenv)
	if err != nil {
		acc = iapkit.Accounting{Timezone: covebookAccountingTZ}
	}
	k := iapkit.New(s.DB, iapkit.StoresFromEnv(), covebookIAPRules, iapkit.SandboxFromEnv(), iapkit.WithAccounting(acc))
	s.wireIAPKit(k)
	return k, err
}

// wireIAPKit은 키트에 책장한켠의 로그인 · 운영자 확인 · 경보를 붙인다(시험이 가짜 스토어로 만든 키트에도 같은 연결을 쓴다).
func (s *Server) wireIAPKit(k *iapkit.Kit) {
	k.Auth = func(w http.ResponseWriter, r *http.Request) (int64, bool) {
		user, err := s.userAny(r) // 정지 중에도 이미 낸 돈의 확인과 환불은 멈추지 않는다
		if err != nil {
			fail(w, err)
			return 0, false
		}
		return user, true
	}
	k.Admin = adminOK
	// 장부의 마감 · 다시 열기 · 검토 · 조정 분개 · 대사 처리에 누가 했는지 남긴다. 조작 기록(admin_audit)의 actor와 같은 이름이다:
	// 등급 세션은 "user:<번호>", 이름 · 비밀번호 세션은 그 이름. 이메일 같은 개인정보는 들어가지 않는다.
	// 이름이 "admin"인 비밀번호 세션은 키트가 이름 없는 것으로 보고, 검토의 "마감한 사람과 다른 사람" 조건을 보지 못한다(separationChecked=false)
	k.AdminName = func(r *http.Request) string {
		name, _ := adminWho(r)
		return name
	}
	if s.alerts != nil {
		k.OnAlert = s.alerts.Send // 결제 경보를 디스코드로도 보낸다(alert.go)
	}
}

// 회계 장부 설정(결제 키트 v0.7.0의 WithAccounting. 수수료는 v0.9.0의 스토어별 설정 Accounting.Fees).
//   - 시간대는 Asia/Seoul로 고정한다. 분개가 어느 달에 들어가는지를 정하고, 첫 실행이 지금까지의 거래를 모두 채우므로 나중에 바꾸지 않는다
//   - 부가세율 · 수수료율(과 수수료 기준 · 수수료 부가세) · 보관 연수는 환경 변수로 받는다. 비우면 키트 기본값이다: 부가세 · 수수료 줄 없이 총액(소비자가)만 적고, 분개는 10년 남긴다
//   - 값은 세무사 확인 뒤 사람이 넣는다(plan.json userDecisions). 한 번 적힌 분개는 바뀐 값으로 다시 적히지 않는다
const covebookAccountingTZ = "Asia/Seoul"

// 비율은 % 단위로 받고(10 = 10%, 소수 둘째 자리까지) 키트에는 만분율(10% = 1000)로 넘긴다.
// % 단위로 받는 까닭: 만분율로 받으면 10%를 "10"으로 잘못 넣었을 때 0.1%로 조용히 적힌다. 상한은 그런 실수를 켤 때 잡으려는 것이다
// (부가세가 30%를 넘는 나라는 없고, 스토어 수수료는 30%다)
const (
	maxVATPercent  = 30
	maxFeePercent  = 50
	minKeepYears   = 5 // 키트의 하한과 같다. 그보다 작게 주면 키트가 조용히 5로 올리므로 여기서 먼저 거절한다
	maxKeepYears   = 100
	accountingHelp = "(see server/.env.example)"
)

var (
	percentRe = regexp.MustCompile(`^(\d{1,3})(?:\.(\d{1,2}))?$`)
	countryRe = regexp.MustCompile(`^[A-Za-z]{2}$`)
)

// percentToBP는 "10", "10.5", "0.25" 같은 % 값을 만분율로 바꾼다(10 → 1000, 10.5 → 1050, 0.25 → 25).
func percentToBP(v string, max int) (int, bool) {
	m := percentRe.FindStringSubmatch(v)
	if m == nil {
		return 0, false
	}
	whole, _ := strconv.Atoi(m[1])
	frac := 0
	if m[2] != "" {
		frac, _ = strconv.Atoi(m[2])
		if len(m[2]) == 1 {
			frac *= 10
		}
	}
	bp := whole*100 + frac
	return bp, bp <= max*100
}

// splitPairs는 "a:b,c:d"를 쌍으로 나눈다. 빈 항목(끝의 쉼표)은 건너뛴다.
func splitPairs(name, v string, each func(k, val string) error) error {
	for _, item := range strings.Split(v, ",") {
		item = strings.TrimSpace(item)
		if item == "" {
			continue
		}
		k, val, ok := strings.Cut(item, ":")
		if !ok {
			return fmt.Errorf("%s: %q needs KEY:PERCENT %s", name, item, accountingHelp)
		}
		if err := each(strings.TrimSpace(k), strings.TrimSpace(val)); err != nil {
			return err
		}
	}
	return nil
}

// feeStore는 수수료 설정의 스토어 이름을 맞춘다(대소문자 무시). apple, google이 아니면 false.
func feeStore(name string) (string, bool) {
	route := strings.ToLower(strings.TrimSpace(name))
	return route, route == "apple" || route == "google"
}

// feeOnNetFromEnv는 IAP_FEE_ON_NET(부가세를 뺀 금액에 수수료를 매길 스토어, 쉼표로)을 읽는다. 비우면 빈 표다.
func feeOnNetFromEnv(getenv func(string) string) (map[string]bool, error) {
	out := map[string]bool{}
	for _, item := range strings.Split(getenv("IAP_FEE_ON_NET"), ",") {
		if strings.TrimSpace(item) == "" {
			continue
		}
		route, ok := feeStore(item)
		if !ok {
			return nil, fmt.Errorf("IAP_FEE_ON_NET: store %q must be apple or google, e.g. apple,google %s", strings.TrimSpace(item), accountingHelp)
		}
		if out[route] {
			return nil, fmt.Errorf("IAP_FEE_ON_NET: %s appears twice %s", route, accountingHelp)
		}
		out[route] = true
	}
	return out, nil
}

// feeVATFromEnv는 IAP_FEE_VAT(스토어:수수료에 얹는 부가세율 %)를 읽어 만분율로 준다. 비우면 빈 표다.
// 상한은 부가세율과 같다(maxVATPercent). 만분율로 잘못 넣은 값(apple:1000)을 켤 때 잡는다. 0은 "없음"으로 받는다(IAP_VAT_RATES와 같다)
func feeVATFromEnv(getenv func(string) string) (map[string]int, error) {
	out := map[string]int{}
	v := strings.TrimSpace(getenv("IAP_FEE_VAT"))
	if v == "" {
		return out, nil
	}
	err := splitPairs("IAP_FEE_VAT", v, func(name, p string) error {
		route, ok := feeStore(name)
		if !ok {
			return fmt.Errorf("IAP_FEE_VAT: store %q must be apple or google %s", name, accountingHelp)
		}
		bp, ok := percentToBP(p, maxVATPercent)
		if !ok {
			return fmt.Errorf("IAP_FEE_VAT: %s=%q must be a percent 0-%d with up to 2 decimals, e.g. apple:10 for 10%% %s", route, p, maxVATPercent, accountingHelp)
		}
		if _, dup := out[route]; dup {
			return fmt.Errorf("IAP_FEE_VAT: %s appears twice %s", route, accountingHelp)
		}
		out[route] = bp
		return nil
	})
	if err != nil {
		return nil, err
	}
	return out, nil
}

// accountingFromEnv는 장부 설정을 환경 변수에서 읽는다. 틀린 값이 하나라도 있으면 무엇이 틀렸는지 모두 모아 오류로 준다.
//
//	IAP_VAT_RATES          나라:부가세율(%), 쉼표로 여럿. 예 KR:10. 소비자가에 부가세가 들어 있다고 보고 뗀다. 없는 나라는 부가세 줄이 없다
//	IAP_VAT_ROUNDING       통화 최소 단위로 내림(down, 기본) 또는 사사오입(half_up)
//	IAP_FEE_RATES          스토어:수수료율(%), 예 apple:15,google:15. 넣으면 두 스토어 모두, 0보다 크게(아래 주석). 아래 두 값이 없으면 소비자가 전체에 매긴다
//	IAP_FEE_ON_NET         소비자가에서 부가세(구매 분개의 vat_payable)를 뺀 금액에 수수료를 매길 스토어, 쉼표로. 예 apple,google. 없는 스토어는 소비자가 전체에
//	IAP_FEE_VAT            스토어:수수료에 얹는 부가세율(%), 예 apple:10. 공제받는 매입세액(input_vat, 부가세대급금)으로 적는다. 없는 스토어는 수수료 부가세가 없다
//	IAP_JOURNAL_KEEP_YEARS 분개와 정산 보고서를 남기는 해 수(5~100). 비우면 키트 기본 10년
//
// IAP_FEE_ON_NET, IAP_FEE_VAT는 IAP_FEE_RATES를 거드는 값이라 IAP_FEE_RATES 없이 주면 설정 오류다(요율 없이 기준만 정한 셈이라).
// 셋은 키트 v0.9.0의 스토어별 설정(Accounting.Fees)으로 넘긴다. 옛 FeeRate · FeeOnNet(Deprecated)은 쓰지 않는다.
// 두 값이 없으면 옛 설정(FeeRate, FeeOnNet 꺼짐)과 같은 분개가 나온다: 수수료 = 소비자가 × 요율, 수수료 부가세 없음, 메모 "fee <n>bp"
func accountingFromEnv(getenv func(string) string) (iapkit.Accounting, error) {
	acc := iapkit.Accounting{Timezone: covebookAccountingTZ}
	if _, err := time.LoadLocation(covebookAccountingTZ); err != nil {
		return acc, fmt.Errorf("accounting timezone %s: %v", covebookAccountingTZ, err)
	}
	var errs []error
	switch strings.TrimSpace(getenv("IAP_VAT_ROUNDING")) {
	case "", "down":
		acc.VATRounding = iapkit.RoundDown
	case "half_up":
		acc.VATRounding = iapkit.RoundHalfUp
	default:
		errs = append(errs, fmt.Errorf("IAP_VAT_ROUNDING: use down or half_up %s", accountingHelp))
	}
	if v := strings.TrimSpace(getenv("IAP_VAT_RATES")); v != "" {
		rates := map[string]int{}
		err := splitPairs("IAP_VAT_RATES", v, func(c, p string) error {
			if !countryRe.MatchString(c) {
				return fmt.Errorf("IAP_VAT_RATES: %q is not a two-letter country code like KR %s", c, accountingHelp)
			}
			c = strings.ToUpper(c)
			bp, ok := percentToBP(p, maxVATPercent)
			if !ok {
				return fmt.Errorf("IAP_VAT_RATES: %s=%q must be a percent 0-%d with up to 2 decimals, e.g. KR:10 for 10%% %s", c, p, maxVATPercent, accountingHelp)
			}
			if _, dup := rates[c]; dup {
				return fmt.Errorf("IAP_VAT_RATES: %s appears twice %s", c, accountingHelp)
			}
			rates[c] = bp
			return nil
		})
		if err != nil {
			errs = append(errs, err)
		} else if len(rates) > 0 {
			acc.VATRates = rates
		}
	}
	onNet, onNetErr := feeOnNetFromEnv(getenv)
	feeVAT, feeVATErr := feeVATFromEnv(getenv)
	for _, err := range []error{onNetErr, feeVATErr} {
		if err != nil {
			errs = append(errs, err)
		}
	}
	if v := strings.TrimSpace(getenv("IAP_FEE_RATES")); v != "" {
		fees := map[string]int{}
		err := splitPairs("IAP_FEE_RATES", v, func(route, p string) error {
			route = strings.ToLower(route)
			if route != "apple" && route != "google" {
				return fmt.Errorf("IAP_FEE_RATES: store %q must be apple or google %s", route, accountingHelp)
			}
			bp, ok := percentToBP(p, maxFeePercent)
			if !ok || bp == 0 {
				return fmt.Errorf("IAP_FEE_RATES: %s=%q must be a percent above 0 up to %d with up to 2 decimals, e.g. apple:15 for 15%% %s", route, p, maxFeePercent, accountingHelp)
			}
			if _, dup := fees[route]; dup {
				return fmt.Errorf("IAP_FEE_RATES: %s appears twice %s", route, accountingHelp)
			}
			fees[route] = bp
			return nil
		})
		// 두 스토어를 모두 받는다. 이 규칙은 키트 v0.7.0~v0.8.0 때 정했다: 그때 키트는 수수료율 0인 거래(빠진 스토어 포함)를
		// 1분마다 처음부터 다시 살펴, 한 스토어만 주면 장부 단계의 30초를 수수료 단계가 다 써서 환불 분개가 밀릴 수 있었다.
		// v0.9.0의 키트는 Fees에 없는 스토어를 수수료 단계에서 보지 않아 그 걱정은 없어졌지만, 운영에 이미 넣었을 수 있는 값의 뜻을
		// 바꾸지 않으려고 규칙은 그대로 둔다
		if err == nil && len(fees) > 0 && (fees["apple"] == 0 || fees["google"] == 0) {
			err = fmt.Errorf("IAP_FEE_RATES: give both stores, e.g. apple:15,google:15 (a store left out is rechecked every minute) %s", accountingHelp)
		}
		if err != nil {
			errs = append(errs, err)
		} else if len(fees) > 0 {
			// 같은 거래에는 늘 같은 값을 준다(키트 규칙). 값을 바꿔 다시 띄우면 아직 수수료 분개가 없는 거래부터 새 값이 쓰인다
			acc.Fees = map[string]iapkit.StoreFee{}
			for route, bp := range fees {
				acc.Fees[route] = iapkit.StoreFee{RateBP: bp, OnNet: onNet[route], VATOnFeeBP: feeVAT[route]}
			}
		}
	} else {
		// 수수료 기준과 수수료 부가세는 요율이 있어야 뜻이 있다. 요율 없이 주면 넣다 만 설정으로 보고 켜지 않는다
		if strings.TrimSpace(getenv("IAP_FEE_ON_NET")) != "" {
			errs = append(errs, fmt.Errorf("IAP_FEE_ON_NET: needs IAP_FEE_RATES (the fee rates of both stores) %s", accountingHelp))
		}
		if strings.TrimSpace(getenv("IAP_FEE_VAT")) != "" {
			errs = append(errs, fmt.Errorf("IAP_FEE_VAT: needs IAP_FEE_RATES (the fee rates of both stores) %s", accountingHelp))
		}
	}
	if v := strings.TrimSpace(getenv("IAP_JOURNAL_KEEP_YEARS")); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < minKeepYears || n > maxKeepYears {
			errs = append(errs, fmt.Errorf("IAP_JOURNAL_KEEP_YEARS: %q must be a whole number of years %d-%d, or empty for 10 %s", v, minKeepYears, maxKeepYears, accountingHelp))
		} else {
			acc.JournalKeepYears = n
		}
	}
	return acc, errors.Join(errs...)
}

// StartIAPWorker는 결제 정기 처리를 돌린다. 결제가 꺼져 있으면 아무 일도 하지 않는다.
func (s *Server) StartIAPWorker(ctx context.Context) { s.IAP.StartWorker(ctx) }

// 책장 한켠이 파는 것. 스토어 콘솔에 만든 상품 ID와 글자까지 같아야 한다(가격은 스토어에만 있고 여기에 없다).
// 구독의 요금제 주기에서 애플은 상품 ID가 곧 요금제라 요금제 칸이 비어 있다.
// 구글의 기본 요금제 ID(monthly, yearly)가 콘솔과 다르면 서버가 주기를 몰라 /admin/iap/stats의 noPlan이 0이 아니게 된다(그때 여기를 고친다)
var covebookIAPCatalog = iapkit.Catalog{
	Subscriptions: []iapkit.Subscription{
		{Route: "apple", ProductID: "app.covebook.plus.monthly", Entitlement: "plus"},
		{Route: "apple", ProductID: "app.covebook.plus.yearly", Entitlement: "plus"},
		{Route: "google", ProductID: "app.covebook.plus", Entitlement: "plus"},
	},
	OneTimes: []iapkit.OneTime{
		{Route: "apple", ProductID: "app.covebook.shelf.1", Units: 1},
		{Route: "apple", ProductID: "app.covebook.shelf.3", Units: 3},
		{Route: "google", ProductID: "app.covebook.shelf.1", Units: 1},
		{Route: "google", ProductID: "app.covebook.shelf.3", Units: 3},
	},
	Plans: []iapkit.Plan{
		{Route: "apple", ProductID: "app.covebook.plus.monthly", PlanID: "", Period: "month"},
		{Route: "apple", ProductID: "app.covebook.plus.yearly", PlanID: "", Period: "year"},
		{Route: "google", ProductID: "app.covebook.plus", PlanID: "monthly", Period: "month"},
		{Route: "google", ProductID: "app.covebook.plus", PlanID: "yearly", Period: "year"},
	},
}

// seedIAPCatalog는 위 목록에서 DB에 없는 줄만 넣는다(iapkit.Seed). 서버를 켤 때마다 돈다.
func seedIAPCatalog(ctx context.Context, db *pgxpool.Pool) error {
	return iapkit.Seed(ctx, db, covebookIAPCatalog)
}
