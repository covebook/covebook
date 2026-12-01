package iapkit

import (
	"context"
	"errors"
	"log"
	"net/http"
	"strconv"

	"github.com/jackc/pgx/v5"

	"github.com/yuntyu01/chaekjang-hankyeon/server/iapkit/iap"
)

// 문의 응대용 운영자 경로(이슈 #51). 운영 DB를 직접 열지 않고 한 사용자의 결제 기록을 보고, 거래 한 건을 스토어에 다시 물어 맞춘다.
// 운영자 토큰이 없으면 없는 경로처럼 답한다(iapAdminStats와 같다).
//   - 구매 토큰과 거래 ID는 내보내지 않는다. 구매 토큰은 그 자체가 구매 증거다. 줄은 번호(id)로 가리킨다.
//   - 손으로 권한을 주거나 뺏는 길은 없다. 다시 묻기는 알림을 받았을 때와 같은 함수를 부르므로 결과는 스토어의 답이다.

// iapAdminRows는 쿼리 결과를 칸 이름 그대로의 JSON으로 만든다. 줄이 없으면 빈 목록이다
func iapAdminRows(ctx context.Context, q dbtx, sql string, args ...any) ([]map[string]any, error) {
	rows, err := q.Query(ctx, sql, args...)
	if err != nil {
		return nil, err
	}
	out, err := pgx.CollectRows(rows, pgx.RowToMap)
	if err != nil {
		return nil, err
	}
	if out == nil {
		out = []map[string]any{}
	}
	return out, nil
}

// iapAdminUser는 한 사용자의 거래, 구독, 받은 알림, 보낸 고지를 준다. GET /admin/iap/users/{id}
// 샌드박스 줄도 보인다(env로 구분). 알림은 최근 50건이다.
// 알림의 오류 문구는 내보내지 않고 오류가 있었는지(has_error)만 준다. 오류 문구에 애플 거래 ID가 들어 있다(자세한 것은 서버 로그)
func (s *Kit) iapAdminUser(w http.ResponseWriter, r *http.Request) error {
	if !s.adminOK(r) {
		return notFound
	}
	user, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || user <= 0 {
		return bad
	}
	ctx := r.Context()
	out := map[string]any{"userId": user}
	for name, sql := range map[string]string{
		"purchases": `SELECT id, route, product_id, kind, env, state, target, over_cap, purchased_at, revoked_at, confirmed_at,
				refund_requested_at, refund_attempts, currency, price_milli
			FROM iap_purchases WHERE user_id=$1 ORDER BY purchased_at DESC, id DESC LIMIT 200`,
		"subscriptions": `SELECT id, route, product_id, plan_id, env, state, expires_at, grace_until, auto_renew, updated_at
			FROM iap_subscriptions WHERE user_id=$1 ORDER BY expires_at DESC`,
		"notifications": `SELECT n.id, n.route, n.kind, n.result, (coalesce(n.error,'') <> '') AS has_error, n.attempts, n.received_at, n.processed_at
			FROM iap_notifications n
			WHERE (n.route, n.original_id) IN (SELECT route, original_id FROM iap_subscriptions WHERE user_id=$1)
			   OR (n.route, n.target_id) IN (SELECT route, transaction_id FROM iap_purchases WHERE user_id=$1)
			ORDER BY n.received_at DESC LIMIT 50`,
		"notices": `SELECT kind, template, env, created_at, read_at FROM iap_notices WHERE user_id=$1 ORDER BY created_at DESC LIMIT 100`,
	} {
		rows, err := iapAdminRows(ctx, s.DB, sql, user)
		if err != nil {
			return err
		}
		out[name] = rows
	}
	writeJSON(w, 200, out)
	return nil
}

// iapAdminResync는 원장의 거래 한 줄을 스토어에 다시 묻고 그 답으로 맞춘다. POST /admin/iap/purchases/{id}/resync
// 쓰는 때: 환불받았는데 권한이 남았다, 구독 상태가 스토어와 다르다는 문의(세팅 가이드 12-3).
// 구독의 거래면 그 구독 1건을, 한 번 사는 상품이면 그 거래를 묻는다. 알림 처리와 같은 함수라서 스토어가 말한 것만 반영된다.
// 응답: {"result": 처리 메모, "purchase": 맞춘 뒤의 그 줄}. 스토어 조회가 실패하면 502다(바뀐 것 없음)
func (s *Kit) iapAdminResync(w http.ResponseWriter, r *http.Request) error {
	if !s.adminOK(r) {
		return notFound
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		return bad
	}
	ctx := r.Context()
	var route, kind, key, original string
	err = s.DB.QueryRow(ctx, `SELECT route, kind, transaction_id, original_id FROM iap_purchases WHERE id=$1`, id).Scan(&route, &kind, &key, &original)
	if errors.Is(err, pgx.ErrNoRows) {
		return notFound
	}
	if err != nil {
		return err
	}
	store, ok := s.IAP[iap.Route(route)]
	if !ok {
		return apiError{409, "iap_store_off", "이 스토어는 지금 꺼져 있어요"}
	}
	var note string
	if kind == string(iap.KindSubscription) {
		note, err = s.iapSyncSubscription(ctx, store, original)
	} else {
		note, err = s.iapSyncPurchase(ctx, store, iap.Ref{Kind: iap.KindProduct, ID: key})
	}
	// 언제 무엇을 다시 물었는지는 서버 로그에 남는다(운영자 토큰이 하나라 누구인지는 문의 기록 시트로 맞춰 본다)
	log.Printf("iap admin resync: purchase=%d route=%s kind=%s note=%q err=%v", id, route, kind, note, err)
	if err != nil {
		return apiError{502, "iap_store_unavailable", "스토어에 다시 묻지 못했어요. 잠시 뒤 다시 해 주세요"}
	}
	rows, err := iapAdminRows(ctx, s.DB, `SELECT id, route, product_id, kind, env, state, target, over_cap, purchased_at, revoked_at, confirmed_at
		FROM iap_purchases WHERE id=$1`, id)
	if err != nil {
		return err
	}
	out := map[string]any{"result": note}
	if len(rows) == 1 {
		out["purchase"] = rows[0]
	}
	writeJSON(w, 200, out)
	return nil
}
