package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/dj258255/iapkit/iap"
	"github.com/dj258255/iapkit/kit"
)

// 회계 장부 설정을 읽는 규칙: % 단위, 경계, 틀린 값은 이름을 대며 거절
func TestAccountingFromEnv(t *testing.T) {
	env := func(kv map[string]string) func(string) string { return func(k string) string { return kv[k] } }

	// 비우면 키트 기본값: 시간대만 서울, 부가세 · 수수료 줄 없음, 보관은 키트 기본(10년)
	acc, err := accountingFromEnv(env(nil))
	if err != nil || acc.Timezone != "Asia/Seoul" || acc.VATRates != nil || acc.VATRounding != iapkit.RoundDown || acc.FeeRate != nil || acc.Fees != nil || acc.FeeOnNet || acc.JournalKeepYears != 0 {
		t.Fatalf("기본값: %+v %v", acc, err)
	}
	// 공백만 있어도 빈 값
	if acc, err = accountingFromEnv(env(map[string]string{"IAP_VAT_RATES": "  ", "IAP_FEE_RATES": " ", "IAP_FEE_ON_NET": " ", "IAP_FEE_VAT": " ", "IAP_JOURNAL_KEEP_YEARS": " "})); err != nil || acc.VATRates != nil || acc.FeeRate != nil || acc.Fees != nil {
		t.Fatalf("공백: %+v %v", acc, err)
	}
	for value, want := range map[string]iapkit.Rounding{"down": iapkit.RoundDown, " half_up ": iapkit.RoundHalfUp} {
		settings, err := accountingFromEnv(env(map[string]string{"IAP_VAT_ROUNDING": value}))
		if err != nil || settings.VATRounding != want {
			t.Errorf("IAP_VAT_ROUNDING=%q: %v %v", value, settings.VATRounding, err)
		}
	}
	if _, err := accountingFromEnv(env(map[string]string{"IAP_VAT_ROUNDING": "up"})); err == nil || !strings.Contains(err.Error(), "IAP_VAT_ROUNDING") {
		t.Errorf("IAP_VAT_ROUNDING의 잘못된 값: %v", err)
	}

	vat := []struct {
		in   string
		want map[string]int
		ok   bool
	}{
		{"KR:10", map[string]int{"KR": 1000}, true},
		{"kr:10.5", map[string]int{"KR": 1050}, true},
		{" KR : 10 , JP:10 ,", map[string]int{"KR": 1000, "JP": 1000}, true},
		{"KR:0.25", map[string]int{"KR": 25}, true},
		{"KR:0", map[string]int{"KR": 0}, true},
		{"KR:30", map[string]int{"KR": 3000}, true}, // 상한
		{"KR:30.01", nil, false},
		{"KR:1000", nil, false}, // 만분율로 잘못 넣은 10%: % 단위라 1000%가 되어 켤 때 잡힌다
		{"KR:-1", nil, false},
		{"KR:abc", nil, false},
		{"KR:10.123", nil, false},
		{"KR:10.", nil, false},
		{"KOR:10", nil, false},
		{"K1:10", nil, false},
		{"KR", nil, false},
		{"KR:10,kr:5", nil, false}, // 같은 나라 두 번
	}
	for _, c := range vat {
		acc, err := accountingFromEnv(env(map[string]string{"IAP_VAT_RATES": c.in}))
		if (err == nil) != c.ok {
			t.Errorf("IAP_VAT_RATES=%q: 기대 ok=%v, 오류 %v", c.in, c.ok, err)
			continue
		}
		if !c.ok {
			if !strings.Contains(err.Error(), "IAP_VAT_RATES") {
				t.Errorf("IAP_VAT_RATES=%q: 오류에 변수 이름이 없어요: %v", c.in, err)
			}
			continue
		}
		if fmt.Sprint(acc.VATRates) != fmt.Sprint(c.want) {
			t.Errorf("IAP_VAT_RATES=%q: %v, 기대 %v", c.in, acc.VATRates, c.want)
		}
	}

	fee := []struct {
		in            string
		apple, google int
		ok            bool
	}{
		{"apple:15,google:15", 1500, 1500, true},
		{"Apple:30,GOOGLE:15.5", 3000, 1550, true},
		{"apple:50,google:0.01", 5000, 1, true}, // 상한과 하한
		// 한 스토어만 주거나 0을 주면 거절한다(키트 v0.8.0 때 정한 규칙. 운영 값의 뜻을 바꾸지 않으려고 v0.9.0에서도 그대로 둔다)
		{"Apple:30", 0, 0, false},
		{"google:15.5", 0, 0, false},
		{"apple:15,google:0", 0, 0, false},
		{"apple:50.5,google:15", 0, 0, false},
		{"amazon:10,apple:15,google:15", 0, 0, false},
		{"apple:15,apple:30,google:15", 0, 0, false},
		{"apple:,google:15", 0, 0, false},
		{"apple", 0, 0, false},
	}
	for _, c := range fee {
		acc, err := accountingFromEnv(env(map[string]string{"IAP_FEE_RATES": c.in}))
		if (err == nil) != c.ok {
			t.Errorf("IAP_FEE_RATES=%q: 기대 ok=%v, 오류 %v", c.in, c.ok, err)
			continue
		}
		if !c.ok {
			if !strings.Contains(err.Error(), "IAP_FEE_RATES") {
				t.Errorf("IAP_FEE_RATES=%q: 오류에 변수 이름이 없어요: %v", c.in, err)
			}
			continue
		}
		// 키트 v0.9.0의 스토어별 설정으로 간다. 옛 FeeRate · FeeOnNet(Deprecated)은 쓰지 않는다.
		// IAP_FEE_ON_NET, IAP_FEE_VAT가 없으면 소비자가 전체에, 수수료 부가세 없이(옛 설정과 같은 분개)
		want := map[string]iapkit.StoreFee{"apple": {RateBP: c.apple}, "google": {RateBP: c.google}}
		if acc.FeeRate != nil || acc.FeeOnNet || fmt.Sprint(acc.Fees) != fmt.Sprint(want) {
			t.Errorf("IAP_FEE_RATES=%q: Fees %v FeeRate %v FeeOnNet %v, 기대 %v", c.in, acc.Fees, acc.FeeRate != nil, acc.FeeOnNet, want)
		}
	}

	// IAP_FEE_ON_NET(부가세 뺀 금액에 매길 스토어)과 IAP_FEE_VAT(수수료에 얹는 부가세율 %). 요율은 지어낸 값이다
	const rates = "apple:30,google:15"
	feeOpts := []struct {
		onNet, vat string
		want       map[string]iapkit.StoreFee
		bad        string // 오류에 들어갈 변수 이름(빈 값이면 정상)
	}{
		{"apple,google", "", map[string]iapkit.StoreFee{"apple": {RateBP: 3000, OnNet: true}, "google": {RateBP: 1500, OnNet: true}}, ""},
		{" Apple , ", "", map[string]iapkit.StoreFee{"apple": {RateBP: 3000, OnNet: true}, "google": {RateBP: 1500}}, ""},
		{"", "apple:10", map[string]iapkit.StoreFee{"apple": {RateBP: 3000, VATOnFeeBP: 1000}, "google": {RateBP: 1500}}, ""},
		{"google", "APPLE:10.5,google:0", map[string]iapkit.StoreFee{"apple": {RateBP: 3000, VATOnFeeBP: 1050}, "google": {RateBP: 1500, OnNet: true}}, ""},
		{"", "apple:30", map[string]iapkit.StoreFee{"apple": {RateBP: 3000, VATOnFeeBP: 3000}, "google": {RateBP: 1500}}, ""}, // 상한
		{"amazon", "", nil, "IAP_FEE_ON_NET"},
		{"apple,apple", "", nil, "IAP_FEE_ON_NET"},
		{"apple:1", "", nil, "IAP_FEE_ON_NET"},
		{"", "apple:30.01", nil, "IAP_FEE_VAT"},
		{"", "apple:1000", nil, "IAP_FEE_VAT"}, // 만분율로 잘못 넣은 10%
		{"", "apple:-1", nil, "IAP_FEE_VAT"},
		{"", "apple", nil, "IAP_FEE_VAT"},
		{"", "apple:10,Apple:5", nil, "IAP_FEE_VAT"},
		{"", "amazon:10", nil, "IAP_FEE_VAT"},
	}
	for _, c := range feeOpts {
		acc, err := accountingFromEnv(env(map[string]string{"IAP_FEE_RATES": rates, "IAP_FEE_ON_NET": c.onNet, "IAP_FEE_VAT": c.vat}))
		if c.bad != "" {
			if err == nil || !strings.Contains(err.Error(), c.bad) {
				t.Errorf("IAP_FEE_ON_NET=%q IAP_FEE_VAT=%q: %s 오류여야 해요(%v)", c.onNet, c.vat, c.bad, err)
			}
			continue
		}
		if err != nil || acc.FeeRate != nil || fmt.Sprint(acc.Fees) != fmt.Sprint(c.want) {
			t.Errorf("IAP_FEE_ON_NET=%q IAP_FEE_VAT=%q: %v %v, 기대 %v", c.onNet, c.vat, acc.Fees, err, c.want)
		}
	}
	// 요율 없이 기준이나 수수료 부가세만 주면 넣다 만 설정이라 켜지 않는다
	for _, kv := range []map[string]string{{"IAP_FEE_ON_NET": "apple"}, {"IAP_FEE_VAT": "apple:10"}} {
		for name := range kv {
			if _, err := accountingFromEnv(env(kv)); err == nil || !strings.Contains(err.Error(), name+": needs IAP_FEE_RATES") {
				t.Errorf("IAP_FEE_RATES 없이 %v: %v", kv, err)
			}
		}
	}
	// IAP_FEE_RATES가 틀렸으면 그 오류만(요율이 "없다"고 하지 않는다). 새 변수 자체의 오류는 함께 알려 준다
	if _, err := accountingFromEnv(env(map[string]string{"IAP_FEE_RATES": "apple:15", "IAP_FEE_ON_NET": "apple", "IAP_FEE_VAT": "apple:x"})); err == nil ||
		strings.Contains(err.Error(), "needs IAP_FEE_RATES") || !strings.Contains(err.Error(), "IAP_FEE_RATES: give both") || !strings.Contains(err.Error(), "IAP_FEE_VAT") {
		t.Errorf("틀린 IAP_FEE_RATES와 함께: %v", err)
	}

	for in, want := range map[string]int{"5": 5, "10": 10, "100": 100, "4": -1, "101": -1, "0": -1, "-1": -1, "abc": -1, "10.5": -1} {
		acc, err := accountingFromEnv(env(map[string]string{"IAP_JOURNAL_KEEP_YEARS": in}))
		if want < 0 {
			if err == nil || !strings.Contains(err.Error(), "IAP_JOURNAL_KEEP_YEARS") {
				t.Errorf("IAP_JOURNAL_KEEP_YEARS=%q: 거절해야 해요(%v)", in, err)
			}
			continue
		}
		if err != nil || acc.JournalKeepYears != want {
			t.Errorf("IAP_JOURNAL_KEEP_YEARS=%q: %d %v", in, acc.JournalKeepYears, err)
		}
	}

	// 틀린 것이 여럿이면 모두 알려 준다(한 번 고치고 다시 띄워 다음 것을 찾지 않게)
	_, err = accountingFromEnv(env(map[string]string{"IAP_VAT_RATES": "KR:x", "IAP_FEE_RATES": "apple:99", "IAP_FEE_ON_NET": "amazon", "IAP_FEE_VAT": "apple:x", "IAP_JOURNAL_KEEP_YEARS": "2"}))
	for _, name := range []string{"IAP_VAT_RATES", "IAP_FEE_RATES", "IAP_FEE_ON_NET", "IAP_FEE_VAT", "IAP_JOURNAL_KEEP_YEARS"} {
		if err == nil || !strings.Contains(err.Error(), name) {
			t.Errorf("여러 오류 가운데 %s가 빠졌어요: %v", name, err)
		}
	}
}

// 회계 설정이 틀리면 서버를 켜지 않는다(main이 ConfigError로 멈춘다). 맞으면 오류가 없다
func TestAccountingConfigErrorStopsServer(t *testing.T) {
	t.Setenv("IAP_ENABLED", "")
	t.Setenv("LLM_KEYS", "")
	t.Setenv("IAP_FEE_RATES", "")
	t.Setenv("IAP_FEE_ON_NET", "")
	t.Setenv("IAP_FEE_VAT", "")
	t.Setenv("IAP_JOURNAL_KEEP_YEARS", "")
	t.Setenv("IAP_VAT_RATES", "KR:ten")
	if s := New(nil); s.ConfigError == nil || !strings.Contains(s.ConfigError.Error(), "IAP_VAT_RATES") {
		t.Fatalf("틀린 부가세율로 켜졌어요: %v", s.ConfigError)
	}
	t.Setenv("IAP_VAT_RATES", "KR:10")
	t.Setenv("IAP_FEE_VAT", "apple:10")
	if s := New(nil); s.ConfigError == nil || !strings.Contains(s.ConfigError.Error(), "IAP_FEE_VAT") {
		t.Fatalf("요율 없이 수수료 부가세만 주었는데 켜졌어요: %v", s.ConfigError)
	}
	t.Setenv("IAP_FEE_RATES", "apple:15,google:15")
	t.Setenv("IAP_FEE_ON_NET", "apple,google")
	t.Setenv("IAP_JOURNAL_KEEP_YEARS", "10")
	if s := New(nil); s.ConfigError != nil {
		t.Fatalf("맞는 설정인데 오류: %v", s.ConfigError)
	}
}

// 운영자 이름이 키트에 간다(마감 · 검토 · 조정 분개에 누가 했는지). 조작 기록과 같은 이름이다
func TestIAPKitAdminName(t *testing.T) {
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	s := New(nil)
	if s.IAP.AdminName == nil {
		t.Fatal("AdminName이 연결되지 않았어요")
	}
	req := httptest.NewRequest("GET", "/admin/iap/ledger/periods", nil)
	req.Header.Set("X-Admin-Session", adminTestSession(t, "ops-b"))
	if got := s.IAP.AdminName(req); got != "ops-b" {
		t.Fatalf("세션 이름: %q", got)
	}
	session, err := adminNewSession("ops-login", 0, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	req = httptest.NewRequest("GET", "/admin/iap/ledger/periods", nil)
	req.Header.Set("X-Admin-Session", session)
	if got := s.IAP.AdminName(req); got != "ops-login" {
		t.Fatalf("세션 이름: %q", got)
	}
	req = httptest.NewRequest("GET", "/admin/iap/ledger/periods", nil)
	req.Header.Set("X-Admin-Session", "wrong")
	if got := s.IAP.AdminName(req); got != "" {
		t.Fatalf("틀린 세션인데 이름: %q", got)
	}
}

// fakeStore는 결제를 켠 키트를 시험에서 만들려는 가짜 스토어다. 스토어를 부르는 경로는 이 시험에서 쓰지 않는다
type fakeStore struct{}

func (fakeStore) Route() iap.Route { return iap.RouteApple }
func (fakeStore) AppID() string    { return "test.app" }
func (fakeStore) Verify(iap.Kind, string) (iap.Ref, error) {
	return iap.Ref{}, errors.New("fake store")
}
func (fakeStore) Lookup(context.Context, iap.Ref) (iap.Purchase, error) {
	return iap.Purchase{}, errors.New("fake store")
}
func (fakeStore) Subscription(context.Context, string) (iap.Purchase, error) {
	return iap.Purchase{}, errors.New("fake store")
}
func (fakeStore) Confirm(context.Context, iap.Ref, string, bool) error { return nil }

// ledgerTestKit은 따로 만든 스키마 안에 결제 테이블을 두고 가짜 스토어로 결제를 켠 키트를 만든다(키트 시험과 같은 방식).
// 장부 테이블은 지울 수 없어(트리거) 시험이 끝나면 스키마째 지운다. 조작 기록은 원래 DB(admin_audit)에 남는다
func ledgerTestKit(t *testing.T, ctx context.Context, dsn string) *pgxpool.Pool {
	t.Helper()
	admin, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	schema := fmt.Sprintf("cove_ledger_test_%d_%d", os.Getpid(), time.Now().UnixNano()%1_000_000)
	if _, err = admin.Exec(ctx, "CREATE SCHEMA "+schema); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_, _ = admin.Exec(context.Background(), "DROP SCHEMA "+schema+" CASCADE")
		admin.Close()
	})
	u, err := url.Parse(dsn)
	if err != nil {
		t.Fatal(err)
	}
	q := u.Query()
	q.Set("search_path", schema)
	u.RawQuery = q.Encode()
	kdb, err := pgxpool.New(ctx, u.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(kdb.Close)
	if _, err = kdb.Exec(ctx, "CREATE TABLE users (id BIGSERIAL PRIMARY KEY)"); err != nil {
		t.Fatal(err)
	}
	if err = iapkit.Migrate(ctx, kdb, iapkit.WithModules(iapkit.ModuleLedger)); err != nil {
		t.Fatal(err)
	}
	return kdb
}

// 결제를 켠 서버에서 장부 · 대사 경로를 끝까지 불러 본다: 회계 시간대가 서울로 가고, 운영자 이름이 분개 · 마감 · 검토에 남고,
// 바꾸는 요청이 조작 기록에 남되 올린 파일 본문과 요청 본문은 남지 않는다
func TestLedgerRoutesWithKit(t *testing.T) {
	db, ctx := auditTestDB(t)
	dsn := os.Getenv("TEST_DATABASE_URL")
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	opsA, opsB := adminTestSession(t, "ops-a"), adminTestSession(t, "ops-b")
	t.Setenv("IAP_VAT_RATES", "KR:10")
	t.Setenv("IAP_FEE_RATES", "apple:15,google:15")
	t.Setenv("IAP_FEE_ON_NET", "apple")
	t.Setenv("IAP_FEE_VAT", "")
	t.Setenv("IAP_JOURNAL_KEEP_YEARS", "")
	kdb := ledgerTestKit(t, ctx, dsn)

	s := New(db)
	if s.ConfigError != nil {
		t.Fatal(s.ConfigError)
	}
	acc, err := accountingFromEnv(os.Getenv)
	if err != nil {
		t.Fatal(err)
	}
	kit := iapkit.New(kdb, map[iap.Route]iap.Store{iap.RouteApple: fakeStore{}}, covebookIAPRules, false, iapkit.WithAccounting(acc))
	s.wireIAPKit(kit)
	s.IAP = kit
	h := s.Handler()
	started := time.Now().Add(-time.Second)

	do := func(method, path, session string, body []byte) (int, map[string]any) {
		req := httptest.NewRequest(method, path, bytes.NewReader(body))
		if session != "" {
			req.Header.Set("X-Admin-Session", session)
		}
		if body != nil && !strings.Contains(path, "/recon/reports") {
			req.Header.Set("Content-Type", "application/json")
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	js := func(v any) []byte { b, _ := json.Marshal(v); return b }

	// 운영자가 아니면 없는 경로처럼 404
	if code, _ := do("GET", "/admin/iap/ledger/health", "", nil); code != 404 {
		t.Fatalf("운영자 아닌데 health %d", code)
	}
	code, health := do("GET", "/admin/iap/ledger/health", opsA, nil)
	if code != 200 {
		t.Fatalf("health %d %v", code, health)
	}
	cfg, _ := health["config"].(map[string]any)
	if cfg["timezone"] != "Asia/Seoul" || cfg["fee"] != true || fmt.Sprint(cfg["vatRates"]) != "map[KR:1000]" || cfg["problem"] != nil {
		t.Fatalf("키트가 받은 회계 설정: %v", cfg)
	}
	// 수수료는 키트 v0.9.0의 스토어별 설정으로 간다(옛 FeeRate가 아니다)
	if cfg["feeSource"] != "stores" || cfg["feeLegacyIgnored"] != nil ||
		fmt.Sprint(cfg["fees"]) != "map[apple:map[onNet:true rateBP:1500 rateFunc:false vatOnFeeBP:0] google:map[onNet:false rateBP:1500 rateFunc:false vatOnFeeBP:0]]" {
		t.Fatalf("키트가 받은 수수료 설정: %v", cfg)
	}
	if code, p := do("GET", "/admin/iap/ledger/periods", opsA, nil); code != 200 || p["timezone"] != "Asia/Seoul" {
		t.Fatalf("periods %d %v", code, p)
	}
	period := time.Now().In(time.FixedZone("KST", 9*3600)).Format("2006-01")
	errCode := func(out map[string]any) any { e, _ := out["error"].(map[string]any); return e["code"] }

	// 조정 분개: 사유는 분개의 메모로 가지만 조작 기록에는 가지 않는다. 적은 사람은 ops-a
	const bodyMarker = "audit-body-marker-7f3a"
	code, adj := do("POST", "/admin/iap/ledger/adjustments", opsA, js(map[string]any{
		"period": period, "currency": "KRW", "reason": "시험 조정 " + bodyMarker, "requestId": "cove-test-1",
		"lines": []map[string]any{{"account": "adjustment", "debitMilli": 1000000}, {"account": "cash", "creditMilli": 1000000}},
	}))
	if code != 201 || adj["posted"] != true {
		t.Fatalf("adjustment %d %v", code, adj)
	}
	code, list := do("GET", "/admin/iap/ledger/journal?kind=adjustment", opsA, nil)
	items, _ := list["items"].([]any)
	if code != 200 || len(items) != 1 || items[0].(map[string]any)["actor"] != "ops-a" {
		t.Fatalf("조정 분개를 적은 사람: %d %v", code, list)
	}
	// 합이 0이 아니면 거절(화면도 먼저 보지만 서버가 최종)
	if code, out := do("POST", "/admin/iap/ledger/adjustments", opsA, js(map[string]any{
		"period": period, "currency": "KRW", "reason": "합이 안 맞음",
		"lines": []map[string]any{{"account": "adjustment", "debitMilli": 1000000}, {"account": "cash", "creditMilli": 900000}},
	})); code != 400 || errCode(out) != "ledger_unbalanced" {
		t.Fatalf("불균형 조정 %d %v", code, out)
	}
	// 키트 v0.9.0: 달이 없으면 400(전에는 지금 달에 적었다), 금액이 통화의 최소 단위가 아니면 400 ledger_amount_unit(KRW 0.5원)
	if code, out := do("POST", "/admin/iap/ledger/adjustments", opsA, js(map[string]any{
		"currency": "KRW", "reason": "달 없음",
		"lines": []map[string]any{{"account": "adjustment", "debitMilli": 1000000}, {"account": "cash", "creditMilli": 1000000}},
	})); code != 400 || errCode(out) != "bad_request" {
		t.Fatalf("달 없는 조정 %d %v", code, out)
	}
	if code, out := do("POST", "/admin/iap/ledger/adjustments", opsA, js(map[string]any{
		"period": period, "currency": "KRW", "reason": "원 미만",
		"lines": []map[string]any{{"account": "adjustment", "debitMilli": 1000500}, {"account": "input_vat", "creditMilli": 1000500}},
	})); code != 400 || errCode(out) != "ledger_amount_unit" {
		t.Fatalf("원 미만 조정 %d %v", code, out)
	}
	// 시산표: 차변 = 대변
	code, tb := do("GET", "/admin/iap/ledger/trial-balance?period="+period, opsA, nil)
	if code != 200 || tb["balanced"] != true {
		t.Fatalf("trial-balance %d %v", code, tb)
	}
	accountPath := "/admin/iap/ledger/accounts/adjustment?period=" + period + "&currency=KRW"
	if code, _ := do("GET", accountPath, "", nil); code != 404 {
		t.Fatalf("로그인 없는 원장 조회: %d", code)
	}
	code, account := do("GET", accountPath, opsA, nil)
	if code != 200 || account["closingMilli"] != float64(1000000) {
		t.Fatalf("계정별 원장: %d %v", code, account)
	}
	var trialClosing any
	for _, raw := range tb["rows"].([]any) {
		row := raw.(map[string]any)
		if row["account"] == "adjustment" && row["currency"] == "KRW" {
			trialClosing = row["closingMilli"]
		}
	}
	if trialClosing != account["closingMilli"] {
		t.Fatalf("시산표와 계정별 원장이 다름: %v != %v", trialClosing, account["closingMilli"])
	}
	code, general := do("GET", "/admin/iap/ledger/general?year="+period[:4]+"&currency=KRW", opsA, nil)
	if code != 200 {
		t.Fatalf("총계정원장: %d %v", code, general)
	}
	var generalClosing any
	for _, raw := range general["accounts"].([]any) {
		row := raw.(map[string]any)
		if row["account"] != "adjustment" {
			continue
		}
		for _, rawMonth := range row["months"].([]any) {
			month := rawMonth.(map[string]any)
			if month["period"] == period {
				generalClosing = month["closingMilli"]
			}
		}
	}
	if generalClosing != account["closingMilli"] {
		t.Fatalf("총계정원장과 계정별 원장이 다름: %v != %v", generalClosing, account["closingMilli"])
	}

	// 마감 · 검토 · 다시 열기: 마감한 사람은 검토할 수 없고 다른 사람은 된다(이름이 있어 separationChecked=true)
	if code, c := do("POST", "/admin/iap/ledger/periods/2020-01/close", opsA, js(map[string]string{"reason": "시험 마감"})); code != 200 || c["closedBy"] != "ops-a" {
		t.Fatalf("close %d %v", code, c)
	}
	if code, r := do("POST", "/admin/iap/ledger/periods/2020-01/review", opsA, nil); code != 409 {
		t.Fatalf("마감한 사람이 검토했어요: %d %v", code, r)
	}
	if code, r := do("POST", "/admin/iap/ledger/periods/2020-01/review", opsB, nil); code != 200 || r["separationChecked"] != true || r["reviewedBy"] != "ops-b" {
		t.Fatalf("review %d %v", code, r)
	}
	if code, _ := do("POST", "/admin/iap/ledger/periods/2020-01/reopen", opsB, js(map[string]string{"reason": " "})); code != 400 {
		t.Fatalf("사유 없이 다시 열었어요 %d", code)
	}
	if code, r := do("POST", "/admin/iap/ledger/periods/2020-01/reopen", opsB, js(map[string]string{"reason": "시험으로 다시 엶"})); code != 200 {
		t.Fatalf("reopen %d %v", code, r)
	}

	// 보관 삭제 보류(키트 v0.9.0): 사유 필수, 걸면 달 목록의 holdUntil과 기록(action hold)에 남고, null로 푼다
	holdPath := "/admin/iap/ledger/periods/" + period + "/hold"
	until := time.Now().UTC().AddDate(1, 0, 0).Format("2006-01-02")
	if code, out := do("POST", holdPath, opsA, js(map[string]any{"until": until, "reason": " "})); code != 400 || errCode(out) != "ledger_reason_required" {
		t.Fatalf("사유 없는 보류 %d %v", code, out)
	}
	if code, out := do("POST", holdPath, opsA, js(map[string]any{"until": until, "reason": "시험 보류"})); code != 200 || out["holdUntil"] != until {
		t.Fatalf("보류 걸기 %d %v", code, out)
	}
	code, periods := do("GET", "/admin/iap/ledger/periods", opsA, nil)
	held := ""
	for _, raw := range periods["items"].([]any) {
		if p := raw.(map[string]any); p["period"] == period {
			held, _ = p["holdUntil"].(string)
		}
	}
	first, _ := periods["log"].([]any)[0].(map[string]any)
	if code != 200 || held != until || first["action"] != "hold" || first["holdUntil"] != until || first["actor"] != "ops-a" {
		t.Fatalf("보류가 달 목록 · 기록에 없어요: %d %v", code, periods)
	}
	if cc, ok := periods["closeCheck"].(map[string]any); !ok || cc["period"] == nil {
		t.Fatalf("closeCheck가 없어요: %v", periods["closeCheck"])
	}
	if code, out := do("POST", holdPath, opsA, js(map[string]any{"until": nil, "reason": "시험 보류 풂"})); code != 200 || out["holdUntil"] != nil {
		t.Fatalf("보류 풀기 %d %v", code, out)
	}

	// 보고서 올리기: 칸이 없는 파일이라 400이지만 조작 기록에는 남는다. 파일 본문과 이름은 남지 않고 종류와 달만 남는다
	const fileMarker = "file-body-marker-91c2"
	if code, r := do("POST", "/admin/iap/recon/reports?kind=google_earnings&period=2026-11&name=earnings_202611-"+fileMarker+".csv", opsA,
		[]byte("Not,A,Report\n"+fileMarker+",1,2\n")); code != 400 {
		t.Fatalf("칸 없는 보고서 %d %v", code, r)
	}
	if code, _ := do("GET", "/admin/iap/recon/reports", opsA, nil); code != 200 {
		t.Fatalf("reports %d", code)
	}

	rows, err := db.Query(ctx, "SELECT method, path, status, detail FROM admin_audit WHERE actor IN ('ops-a','ops-b') AND at >= $1 ORDER BY id", started)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	got := map[string]string{}
	for rows.Next() {
		var method, path, detail string
		var status int
		if err = rows.Scan(&method, &path, &status, &detail); err != nil {
			t.Fatal(err)
		}
		if strings.Contains(path+detail, bodyMarker) || strings.Contains(path+detail, fileMarker) {
			t.Fatalf("조작 기록에 본문이 들어갔어요: %s %s %q", method, path, detail)
		}
		got[fmt.Sprintf("%s %s %d", method, path, status)] = detail
	}
	for key, detail := range map[string]string{
		"POST /admin/iap/ledger/adjustments 201":            "",
		"POST /admin/iap/ledger/adjustments 400":            "",
		"POST /admin/iap/ledger/periods/2020-01/close 200":  "",
		"POST /admin/iap/ledger/periods/2020-01/review 409": "",
		"POST /admin/iap/ledger/periods/2020-01/review 200": "",
		"POST /admin/iap/ledger/periods/2020-01/reopen 400": "",
		"POST /admin/iap/ledger/periods/2020-01/reopen 200": "",
		"POST " + holdPath + " 400":                         "",
		"POST " + holdPath + " 200":                         "",
		"POST /admin/iap/recon/reports 400":                 "kind=google_earnings period=2026-11",
	} {
		d, ok := got[key]
		if !ok {
			t.Errorf("조작 기록에 없어요: %s (있는 것: %v)", key, got)
		} else if d != detail {
			t.Errorf("%s의 설명 %q, 기대 %q", key, d, detail)
		}
	}
	// 조회(GET)는 남기지 않는다
	for key := range got {
		if strings.HasPrefix(key, "GET ") {
			t.Errorf("조회가 조작 기록에 남았어요: %s", key)
		}
	}
}

// 조작 기록의 설명은 정해진 모양의 종류 · 달만 옮긴다
func TestAuditKitDetail(t *testing.T) {
	for path, want := range map[string]string{
		"/admin/iap/recon/reports?kind=apple_financial&period=2026-10&name=a.txt": "kind=apple_financial period=2026-10",
		"/admin/iap/recon/reports?kind=apple_financial&period=2026-10x":           "",
		"/admin/iap/recon/reports?kind=Bad Kind&period=2026-10":                   "",
		"/admin/iap/recon/reports":                                                "",
		"/admin/iap/recon/reconcile?kind=apple_financial&period=2026-10":          "",
	} {
		if got := auditKitDetail(httptest.NewRequest("POST", strings.ReplaceAll(path, " ", "%20"), nil)); got != want {
			t.Errorf("%s: %q, 기대 %q", path, got, want)
		}
	}
	if got := auditKitDetail(httptest.NewRequest("GET", "/admin/iap/recon/reports?kind=apple_financial&period=2026-10", nil)); got != "" {
		t.Errorf("GET에 설명: %q", got)
	}
}

// feeJournal은 따로 만든 스키마에 운영 거래 하나(지어낸 소비자가 11,000원, 나라 KR)를 넣고 결제 키트의 정기 처리로 분개를 적게 한 뒤,
// 수수료 분개의 계정별 금액(차변 − 대변), 메모, 그 거래의 받을 돈(store_receivable) 잔액을 준다.
// 거래는 스토어 확인을 마친 한 번 사는 상품이라 정기 처리의 다른 단계는 스토어를 부르지 않는다
func feeJournal(t *testing.T, ctx context.Context, dsn string, acc iapkit.Accounting) (lines map[string]int64, memo string, receivable int64) {
	t.Helper()
	kdb := ledgerTestKit(t, ctx, dsn)
	if _, err := kdb.Exec(ctx, `INSERT INTO iap_purchases (route, transaction_id, original_id, product_id, kind, env, state, purchased_at, confirmed_at, currency, price_milli, country)
		VALUES ('apple', 'fee-test-1', 'fee-test-1', 'app.covebook.shelf.1', 'product', 'production', 'paid', now() - interval '1 hour', now(), 'KRW', 11000000, 'KR')`); err != nil {
		t.Fatal(err)
	}
	kit := iapkit.New(kdb, map[iap.Route]iap.Store{iap.RouteApple: fakeStore{}}, covebookIAPRules, false, iapkit.WithAccounting(acc))
	wctx, stop := context.WithCancel(ctx)
	kit.StartWorker(wctx) // 켜자마자 한 바퀴 돈다. 장부 단계가 구매 · 수수료 분개를 적는다
	defer stop()
	deadline := time.Now().Add(20 * time.Second)
	for {
		var n int
		if err := kdb.QueryRow(ctx, `SELECT count(*) FROM iap_journal WHERE kind = 'fee'`).Scan(&n); err != nil {
			t.Fatal(err)
		}
		if n > 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("20초 안에 수수료 분개가 적히지 않았어요")
		}
		time.Sleep(100 * time.Millisecond)
	}
	stop()
	rows, err := kdb.Query(ctx, `SELECT l.account, (l.debit_milli - l.credit_milli)::bigint, coalesce(j.memo, '')
		FROM iap_journal j JOIN iap_journal_lines l ON l.journal_id = j.id WHERE j.kind = 'fee'`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	lines = map[string]int64{}
	for rows.Next() {
		var account string
		var amount int64
		if err = rows.Scan(&account, &amount, &memo); err != nil {
			t.Fatal(err)
		}
		lines[account] += amount
	}
	if err = rows.Err(); err != nil {
		t.Fatal(err)
	}
	if err = kdb.QueryRow(ctx, `SELECT coalesce(sum(l.debit_milli - l.credit_milli), 0)::bigint FROM iap_journal j JOIN iap_journal_lines l ON l.journal_id = j.id
		WHERE j.transaction_id = 'fee-test-1' AND l.account = 'store_receivable'`).Scan(&receivable); err != nil {
		t.Fatal(err)
	}
	return lines, memo, receivable
}

// 환경 변수의 수수료 설정이 실제 분개로 어떻게 적히는지(요율은 계산을 보이려고 지어낸 값이다. 권고값이 아니다).
//   - IAP_FEE_ON_NET, IAP_FEE_VAT가 없으면 키트 v0.8.0까지의 옛 설정(FeeRate, FeeOnNet 꺼짐)과 같은 분개: 소비자가 11,000 × 30% = 3,300
//   - 둘 다 주면 부가세를 뺀 10,000 × 30% = 3,000, 수수료 부가세 10% = 300, 받을 돈 11,000 − 3,300 = 7,700
func TestFeeJournalFromEnv(t *testing.T) {
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set TEST_DATABASE_URL to a disposable PostgreSQL database")
	}
	ctx := context.Background()
	env := func(kv map[string]string) func(string) string { return func(k string) string { return kv[k] } }

	legacy := iapkit.Accounting{Timezone: covebookAccountingTZ, VATRates: map[string]int{"KR": 1000},
		FeeRate: func(in iapkit.FeeInput) int { return map[string]int{"apple": 3000, "google": 3000}[in.Route] }} // 이 서버가 v0.8.0에서 만들던 모양
	plain, err := accountingFromEnv(env(map[string]string{"IAP_VAT_RATES": "KR:10", "IAP_FEE_RATES": "apple:30,google:30"}))
	if err != nil {
		t.Fatal(err)
	}
	oldLines, oldMemo, oldRecv := feeJournal(t, ctx, dsn, legacy)
	newLines, newMemo, newRecv := feeJournal(t, ctx, dsn, plain)
	want := map[string]int64{"store_fee": 3300000, "store_receivable": -3300000}
	if fmt.Sprint(oldLines) != fmt.Sprint(want) || oldMemo != "fee 3000bp" || oldRecv != 7700000 {
		t.Fatalf("옛 설정의 분개가 예상과 달라요: %v %q %d", oldLines, oldMemo, oldRecv)
	}
	if fmt.Sprint(newLines) != fmt.Sprint(oldLines) || newMemo != oldMemo || newRecv != oldRecv {
		t.Fatalf("새 변수가 없는데 옛 분개와 달라요: %v %q %d, 옛 %v %q %d", newLines, newMemo, newRecv, oldLines, oldMemo, oldRecv)
	}

	full, err := accountingFromEnv(env(map[string]string{"IAP_VAT_RATES": "KR:10", "IAP_FEE_RATES": "apple:30,google:30",
		"IAP_FEE_ON_NET": "apple,google", "IAP_FEE_VAT": "apple:10"}))
	if err != nil {
		t.Fatal(err)
	}
	lines, memo, recv := feeJournal(t, ctx, dsn, full)
	if want := map[string]int64{"store_fee": 3000000, "input_vat": 300000, "store_receivable": -3300000}; fmt.Sprint(lines) != fmt.Sprint(want) {
		t.Fatalf("부가세 뺀 금액 · 수수료 부가세의 분개: %v, 기대 %v", lines, want)
	}
	if memo != "fee 3000bp on net, vat on fee 1000bp" || recv != 7700000 {
		t.Fatalf("메모 %q, 받을 돈 %d(기대 7,700,000)", memo, recv)
	}
}
