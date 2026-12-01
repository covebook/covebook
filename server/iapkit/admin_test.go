package iapkit

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/yuntyu01/chaekjang-hankyeon/server/iapkit/iap"
)

func (e *iapEnv) admin(method, path, token string) (int, map[string]any, string) {
	e.t.Helper()
	req := httptest.NewRequest(method, path, nil)
	if token != "" {
		req.Header.Set("X-Admin-Token", token)
	}
	rec := httptest.NewRecorder()
	e.h.ServeHTTP(rec, req)
	out := map[string]any{}
	_ = json.Unmarshal(rec.Body.Bytes(), &out)
	return rec.Code, out, rec.Body.String()
}

// 운영자는 한 사용자의 결제 기록을 본다(이슈 #51). 토큰이 없으면 없는 경로이고, 구매 토큰은 응답에 나오지 않는다
func TestIAPAdminUser(t *testing.T) {
	e := newIAPEnv(t)
	token, user := e.user()
	_, other := e.user()
	tok := iapTestID(t, "secret-purchase-token")
	e.google.Purchases[tok] = e.shelfPurchase(tok, e.shelfToken(token, 2026))
	if code, body := e.submit(token, "google", e.shelf, tok, false); code != 200 {
		t.Fatalf("지급: %d %v", code, body)
	}
	path := fmt.Sprintf("/admin/iap/users/%d", user)
	if code, _, _ := e.admin("GET", path, "anything"); code != 404 {
		t.Fatalf("운영자 토큰 설정 없이: %d", code)
	}
	t.Setenv("ADMIN_TOKEN", "test-admin-token")
	if code, _, _ := e.admin("GET", path, "wrong"); code != 404 {
		t.Fatalf("틀린 토큰: %d", code)
	}
	code, out, raw := e.admin("GET", path, "test-admin-token")
	purchases, _ := out["purchases"].([]any)
	if code != 200 || len(purchases) != 1 {
		t.Fatalf("사용자 조회: %d %v", code, out)
	}
	row := purchases[0].(map[string]any)
	if row["product_id"] != e.shelf || row["state"] != "paid" || row["route"] != "google" || row["id"].(float64) <= 0 {
		t.Fatalf("거래 줄: %v", row)
	}
	if strings.Contains(raw, tok) {
		t.Fatal("응답에 구매 토큰이 들어 있음")
	}
	for _, k := range []string{"subscriptions", "notifications", "notices"} {
		if _, ok := out[k].([]any); !ok {
			t.Fatalf("%s가 목록이 아님: %v", k, out[k])
		}
	}
	// 알림의 오류 문구(거래 ID가 들어 있다)는 나가지 않고 실패 여부만 나간다
	if _, err := e.db.Exec(e.ctx, `INSERT INTO iap_notifications(route, notification_id, kind, payload, target_kind, target_id, error, attempts)
		VALUES('google', $1, 'test', '{}', 'product', $2, $3, 1)`, iapTestID(t, "n"), tok, "거래 조회 "+tok+": 실패"); err != nil {
		t.Fatal(err)
	}
	_, out, raw = e.admin("GET", path, "test-admin-token")
	notes, _ := out["notifications"].([]any)
	if len(notes) != 1 || notes[0].(map[string]any)["has_error"] != true || strings.Contains(raw, tok) {
		t.Fatalf("알림 줄: %v", notes)
	}
	// 다른 사용자의 줄은 섞이지 않는다
	if _, out, _ = e.admin("GET", fmt.Sprintf("/admin/iap/users/%d", other), "test-admin-token"); len(out["purchases"].([]any)) != 0 {
		t.Fatalf("다른 사용자에게 거래가 보임: %v", out["purchases"])
	}
	if code, _, _ = e.admin("GET", "/admin/iap/users/abc", "test-admin-token"); code != 400 {
		t.Fatalf("숫자가 아닌 번호: %d", code)
	}
}

// 운영자의 다시 묻기는 스토어의 답만 반영한다(이슈 #51). 환불 알림을 놓친 거래를 다시 물으면 환불로 닫힌다
func TestIAPAdminResync(t *testing.T) {
	e := newIAPEnv(t)
	token, user := e.user()
	tok := iapTestID(t, "resync")
	e.google.Purchases[tok] = e.shelfPurchase(tok, e.shelfToken(token, 2026))
	e.submit(token, "google", e.shelf, tok, false)
	var id int64
	if err := e.db.QueryRow(e.ctx, "SELECT id FROM iap_purchases WHERE user_id=$1 AND transaction_id=$2", user, tok).Scan(&id); err != nil {
		t.Fatal(err)
	}
	path := fmt.Sprintf("/admin/iap/purchases/%d/resync", id)
	if code, _, _ := e.admin("POST", path, "anything"); code != 404 {
		t.Fatalf("운영자 토큰 설정 없이: %d", code)
	}
	t.Setenv("ADMIN_TOKEN", "test-admin-token")
	state := func() string {
		t.Helper()
		var s string
		if err := e.db.QueryRow(e.ctx, "SELECT state FROM iap_purchases WHERE id=$1", id).Scan(&s); err != nil {
			t.Fatal(err)
		}
		return s
	}
	// 스토어가 그대로면 바뀌는 것이 없다
	if code, out, _ := e.admin("POST", path, "test-admin-token"); code != 200 || state() != "paid" || out["purchase"].(map[string]any)["state"] != "paid" {
		t.Fatalf("그대로인 거래: %d %v", code, out)
	}
	// 스토어 조회가 실패하면 502이고 원장은 그대로다
	e.google.Err = errors.New("구글 장애")
	if code, _, _ := e.admin("POST", path, "test-admin-token"); code != 502 || state() != "paid" {
		t.Fatalf("스토어 장애: %d %s", code, state())
	}
	e.google.Err = nil
	// 스토어가 환불이라고 답하면 환불로 닫는다
	p := e.google.Purchases[tok]
	p.State = iap.StateRevoked
	e.google.Purchases[tok] = p
	code, out, raw := e.admin("POST", path, "test-admin-token")
	if code != 200 || state() != "revoked" || out["purchase"].(map[string]any)["state"] != "revoked" {
		t.Fatalf("환불된 거래: %d %v", code, out)
	}
	if strings.Contains(raw, tok) {
		t.Fatal("응답에 구매 토큰이 들어 있음")
	}
	if code, _, _ = e.admin("POST", "/admin/iap/purchases/999999999/resync", "test-admin-token"); code != 404 {
		t.Fatalf("없는 줄: %d", code)
	}
}
