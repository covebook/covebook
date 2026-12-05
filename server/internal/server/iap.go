package server

import (
	"context"
	"fmt"
	"net/http"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/yuntyu01/chaekjang-hankyeon/server/iapkit"
)

// 결제는 결제 키트(server/iapkit)가 맡는다. 여기에는 책장 한켠만의 것만 둔다: 규칙(무엇을 어디에 얼마나 파는지), 로그인·운영자 확인 연결.

// covebookIAPRules는 책장 한켠의 규칙이다: 연도 책장마다 추가 선반 3칸까지(책장 6칸 중 3칸 무료, D1).
var covebookIAPRules = iapkit.Rules{
	TargetRequired: true,
	ValidTarget:    covebookShelfYear,
	Cap:            3,
	Hold:           5 * time.Minute,
	Messages: map[string]string{
		"iap_cap_full":       "이 책장의 추가 선반을 모두 열었어요",
		"iap_cap_too_many":   "이 책장에 남은 칸보다 많아요",
		"iap_target_busy":    "다른 기기에서 이 책장의 선반을 결제하고 있어요. 잠시 뒤 다시 시도해 주세요",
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
func (s *Server) newIAPKit() *iapkit.Kit {
	k := iapkit.New(s.DB, iapkit.StoresFromEnv(), covebookIAPRules, iapkit.SandboxFromEnv())
	k.Auth = func(w http.ResponseWriter, r *http.Request) (int64, bool) {
		user, err := s.user(r)
		if err != nil {
			fail(w, err)
			return 0, false
		}
		return user, true
	}
	k.Admin = adminOK
	if s.alerts != nil {
		k.OnAlert = s.alerts.Send // 결제 경보를 디스코드로도 보낸다(alert.go)
	}
	return k
}

// StartIAPWorker는 결제 정기 처리를 돌린다. 결제가 꺼져 있으면 아무 일도 하지 않는다.
func (s *Server) StartIAPWorker(ctx context.Context) { s.IAP.StartWorker(ctx) }

// 책장 한켠이 파는 것. 스토어 콘솔에 만든 상품 ID와 글자까지 같아야 한다(가격은 스토어에만 있고 여기에 없다).
// 줄이 없는 상품은 서버가 모르는 상품이라 구매를 받아도 아무것도 주지 못한다. 그래서 사람이 운영 DB에 손으로 넣지 않고 서버가 켤 때 채운다.
type iapCatalogProduct struct {
	route, id, kind, entitlement string
	units                        int
}

var covebookIAPProducts = []iapCatalogProduct{
	{"apple", "app.covebook.plus.monthly", "subscription", "plus", 0},
	{"apple", "app.covebook.plus.yearly", "subscription", "plus", 0},
	{"apple", "app.covebook.shelf.1", "product", "", 1},
	{"apple", "app.covebook.shelf.3", "product", "", 3},
	{"google", "app.covebook.plus", "subscription", "plus", 0},
	{"google", "app.covebook.shelf.1", "product", "", 1},
	{"google", "app.covebook.shelf.3", "product", "", 3},
}

// covebookIAPPlans는 구독의 결제 주기다(route, 상품, 요금제, 주기). 애플은 상품 ID가 곧 요금제라 요금제 칸이 비어 있다.
// 구글의 기본 요금제 ID(monthly, yearly)가 콘솔과 다르면 서버가 주기를 몰라 /admin/iap/stats의 noPlan이 0이 아니게 된다(그때 여기를 고친다)
var covebookIAPPlans = [][4]string{
	{"apple", "app.covebook.plus.monthly", "", "month"},
	{"apple", "app.covebook.plus.yearly", "", "year"},
	{"google", "app.covebook.plus", "monthly", "month"},
	{"google", "app.covebook.plus", "yearly", "year"},
}

// seedIAPCatalog는 위 목록에서 DB에 없는 줄만 넣는다. 이미 있는 줄은 건드리지 않는다
// (운영자가 팔지 않게 꺼 둔 상품 active=false를 서버가 다시 켜면 안 된다). 목록에서 뺀 상품의 줄도 지우지 않는다(이미 산 것은 인정해야 한다)
func seedIAPCatalog(ctx context.Context, db *pgxpool.Pool) error {
	tx, err := db.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	for _, p := range covebookIAPProducts {
		var entitlement, units any
		if p.kind == "subscription" {
			entitlement = p.entitlement
		} else {
			units = p.units
		}
		if _, err = tx.Exec(ctx, `INSERT INTO iap_products(route, product_id, kind, entitlement, units, consume)
			VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT (route, product_id) DO NOTHING`, p.route, p.id, p.kind, entitlement, units, p.kind == "product"); err != nil {
			return fmt.Errorf("iap catalog %s/%s: %w", p.route, p.id, err)
		}
	}
	for _, p := range covebookIAPPlans {
		if _, err = tx.Exec(ctx, `INSERT INTO iap_plans(route, product_id, plan_id, period)
			VALUES($1,$2,$3,$4) ON CONFLICT (route, product_id, plan_id) DO NOTHING`, p[0], p[1], p[2], p[3]); err != nil {
			return fmt.Errorf("iap catalog plan %s/%s/%s: %w", p[0], p[1], p[2], err)
		}
	}
	return tx.Commit(ctx)
}
