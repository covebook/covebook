package server

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 책장한켠의 결제 규칙: 대상은 연도 책장, 책장 테이블(bookcases)과 같은 범위, 같은 해가 둘로 나뉘는 모양은 받지 않는다.
func TestCovebookIAPRules(t *testing.T) {
	for y, ok := range map[string]bool{"2026": true, "2000": true, "9999": true, "1999": false, "10000": false, "02026": false, "": false, "abc": false, "+2026": false} {
		if covebookShelfYear(y) != ok {
			t.Errorf("covebookShelfYear(%q) 기대 %v", y, ok)
		}
	}
	if r := covebookIAPRules; !r.TargetRequired || r.Cap != 3 || r.Hold <= 0 || r.ValidTarget == nil {
		t.Fatalf("규칙: %+v", r)
	}
	// 앱이 문구를 주는 오류는 선반·책장 말로 쓴다(키트 기본 문구가 아니라)
	for _, code := range []string{"iap_cap_full", "iap_cap_too_many", "iap_target_busy", "iap_target_missing", "iap_granted_owner", "iap_owner_refunded", "iap_owner_later", "iap_owner_apple"} {
		if covebookIAPRules.Messages[code] == "" {
			t.Errorf("문구 없음: %s", code)
		}
	}
}

// 결제 스위치가 꺼진 서버: 결제 경로가 없고 healthz가 iap=false를 알린다(앱은 이것으로 결제 화면을 숨긴다)
func TestIAPOffByDefault(t *testing.T) {
	t.Setenv("IAP_ENABLED", "")
	h := New(nil).Handler()
	for _, path := range []string{"/iap/me", "/iap/purchases"} {
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest("GET", path, nil))
		if rec.Code != 404 && rec.Code != 405 {
			t.Fatalf("%s: 꺼져 있는데 %d", path, rec.Code)
		}
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest("GET", "/healthz", nil))
	var health map[string]any
	_ = json.Unmarshal(rec.Body.Bytes(), &health)
	if health["iap"] != false {
		t.Fatalf("healthz iap=%v", health["iap"])
	}
}

// 서버를 켜면 파는 상품과 요금제가 DB에 들어 있다. 다시 켜도 그대로이고, 운영자가 고친 줄은 되돌리지 않는다
func TestIAPCatalogSeed(t *testing.T) {
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set TEST_DATABASE_URL to a disposable PostgreSQL database")
	}
	ctx := context.Background()
	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = Migrate(ctx, db); err != nil {
		t.Fatal(err)
	}
	count := func() (products, plans int) {
		if err := db.QueryRow(ctx, `SELECT (SELECT count(*) FROM iap_products WHERE product_id LIKE 'app.covebook.%'),
			(SELECT count(*) FROM iap_plans WHERE product_id LIKE 'app.covebook.%')`).Scan(&products, &plans); err != nil {
			t.Fatal(err)
		}
		return
	}
	if p, pl := count(); p != len(covebookIAPCatalog.Subscriptions)+len(covebookIAPCatalog.OneTimes) || pl != len(covebookIAPCatalog.Plans) {
		t.Fatalf("seeded %d products %d plans", p, pl)
	}
	// 구독은 권한을, 한 번 사는 상품은 수량을 준다(테이블의 CHECK와 같은 규칙)
	var entitlement *string
	var units *int
	var consume bool
	if err = db.QueryRow(ctx, `SELECT entitlement, units, consume FROM iap_products WHERE route='google' AND product_id='app.covebook.shelf.3'`).Scan(&entitlement, &units, &consume); err != nil || entitlement != nil || units == nil || *units != 3 || !consume {
		t.Fatalf("shelf.3: %v %v %v %v", entitlement, units, consume, err)
	}
	if err = db.QueryRow(ctx, `SELECT entitlement, units FROM iap_products WHERE route='apple' AND product_id='app.covebook.plus.yearly'`).Scan(&entitlement, &units); err != nil || entitlement == nil || *entitlement != "plus" || units != nil {
		t.Fatalf("plus.yearly: %v %v %v", entitlement, units, err)
	}
	// 운영자가 꺼 둔 상품을 다시 켜지 않는다
	if _, err = db.Exec(ctx, `UPDATE iap_products SET active=false WHERE route='apple' AND product_id='app.covebook.shelf.1'`); err != nil {
		t.Fatal(err)
	}
	defer db.Exec(ctx, `UPDATE iap_products SET active=true WHERE route='apple' AND product_id='app.covebook.shelf.1'`)
	if err = Migrate(ctx, db); err != nil {
		t.Fatal(err)
	}
	var active bool
	if err = db.QueryRow(ctx, `SELECT active FROM iap_products WHERE route='apple' AND product_id='app.covebook.shelf.1'`).Scan(&active); err != nil || active {
		t.Fatalf("seed turned a disabled product back on: %v %v", active, err)
	}
	if p, pl := count(); p != len(covebookIAPCatalog.Subscriptions)+len(covebookIAPCatalog.OneTimes) || pl != len(covebookIAPCatalog.Plans) {
		t.Fatalf("second run changed counts: %d %d", p, pl)
	}
}
