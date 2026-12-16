package server

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"strings"
	"testing"
)

// 이용 정지와 삭제: 정지하면 앱 요청이 막히고(문의 · 내 정보 · 탈퇴는 됨), 풀면 그대로 이어진다. 운영자 계정은 건드리지 못한다
func TestAdminModeration(t *testing.T) {
	db, ctx := auditTestDB(t)
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	t.Setenv("S3_BUCKET", "")
	t.Setenv("FILE_DIR", t.TempDir())
	sess := adminTestSession(t, "jeonghwan")
	s := New(db)
	if err := s.InitializeDeletion(ctx); err != nil {
		t.Fatal(err)
	}
	h := s.Handler()
	do := func(method, path, header, value string, body any) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, path, &buf)
		if header != "" {
			req.Header.Set(header, value)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	app := func(method, path, token string, body any) (int, string, string) {
		code, out := do(method, path, "Authorization", "Bearer "+token, body)
		e, _ := out["error"].(map[string]any)
		c, _ := e["code"].(string)
		m, _ := e["message"].(string)
		return code, c, m
	}
	ops := func(method, path string, body any) (int, map[string]any) {
		return do(method, path, "X-Admin-Session", sess, body)
	}
	join := func() (int64, string) {
		code, out := do("POST", "/auth/device", "", "", nil)
		if code != 201 {
			t.Fatalf("device %d", code)
		}
		return int64(out["userId"].(float64)), out["token"].(string)
	}
	id, token := join()
	path := fmt.Sprintf("/admin/users/%d", id)
	stop := map[string]any{"suspended": true, "reason": " 다른 사람 계정을 씀 "}

	// 로그인하지 않으면 없는 경로. 틀린 요청은 400, 없는 사람은 404
	for _, c := range [][2]string{{"POST", path + "/suspension"}, {"DELETE", path}} {
		if code, _ := do(c[0], c[1], "", "", stop); code != 404 {
			t.Fatalf("%v 로그인 없이 %d", c, code)
		}
	}
	for name, body := range map[string]any{"까닭 없음": map[string]any{"suspended": true}, "빈 까닭": map[string]any{"suspended": true, "reason": "  "},
		"상태 없음": map[string]any{"reason": "x"}, "긴 까닭": map[string]any{"suspended": true, "reason": strings.Repeat("가", suspendReasonMax+1)}} {
		if code, _ := ops("POST", path+"/suspension", body); code != 400 {
			t.Fatalf("%s: %d", name, code)
		}
	}
	if code, _ := ops("POST", "/admin/users/999999999/suspension", stop); code != 404 {
		t.Fatalf("없는 사람 정지 %d", code)
	}
	if code, _ := ops("DELETE", "/admin/users/999999999", nil); code != 404 {
		t.Fatalf("없는 사람 삭제 %d", code)
	}

	// 정지: 동기화는 막히고, 앱이 보여 줄 문구가 간다. 내 정보와 문의는 된다
	if code, _, _ := app("GET", "/sync/pull", token, nil); code != 200 {
		t.Fatalf("정지 전 %d", code)
	}
	if code, out := ops("POST", path+"/suspension", stop); code != 200 || out["suspended"] != true {
		t.Fatalf("정지 %d %v", code, out)
	}
	if code, c, m := app("GET", "/sync/pull", token, nil); code != 403 || c != "account_suspended" || !strings.Contains(m, "정지된 계정") {
		t.Fatalf("정지 중 동기화 %d %q %q", code, c, m)
	}
	for _, p := range []string{"/me", "/inquiries/today", "/inquiries"} {
		if code, _, _ := app("GET", p, token, nil); code != 200 {
			t.Fatalf("정지 중 %s %d", p, code)
		}
	}
	if code, _, _ := app("POST", "/inquiries", token, map[string]any{"category": "other", "body": "왜 정지됐나요?"}); code/100 != 2 {
		t.Fatalf("정지 중 문의 %d", code)
	}
	// 목록과 상세에 보인다. 까닭은 상세에만
	_, out := ops("GET", "/admin/users?status=suspended&q="+fmt.Sprint(id), nil)
	if out["total"] != 1.0 || out["items"].([]any)[0].(map[string]any)["suspendedAt"] == nil {
		t.Fatalf("정지 목록 %v", out)
	}
	if _, out = ops("GET", "/admin/users?status=active&q="+fmt.Sprint(id), nil); out["total"] != 0.0 {
		t.Fatalf("이용 중 목록 %v", out)
	}
	if code, _ := ops("GET", "/admin/users?status=x", nil); code != 400 {
		t.Fatalf("틀린 상태 %d", code)
	}
	_, out = ops("GET", path, nil)
	u := out["user"].(map[string]any)
	if u["suspendedReason"] != "다른 사람 계정을 씀" || u["inquiryCount"] != 1.0 || u["plus"] != false {
		t.Fatalf("상세 %v", u)
	}
	at := u["suspendedAt"]
	// 다시 보내면 까닭만 바뀐다
	ops("POST", path+"/suspension", map[string]any{"suspended": true, "reason": "고친 까닭"})
	if _, out = ops("GET", path, nil); out["user"].(map[string]any)["suspendedAt"] != at || out["user"].(map[string]any)["suspendedReason"] != "고친 까닭" {
		t.Fatalf("까닭 고침 %v", out["user"])
	}
	// 정지된 계정은 운영자로 올리지 못한다
	if _, err := db.Exec(ctx, "INSERT INTO auth_identities(provider,subject,user_id) VALUES('google',$1,$2)", fmt.Sprintf("mod-%d", id), id); err != nil {
		t.Fatal(err)
	}
	if code, _ := ops("POST", path+"/role", map[string]string{"role": "admin"}); code != 409 {
		t.Fatalf("정지 중 운영자 %d", code)
	}
	// 풀면 그대로 이어지고 까닭도 비운다
	if code, _ := ops("POST", path+"/suspension", map[string]any{"suspended": false}); code != 200 {
		t.Fatalf("풀기 %d", code)
	}
	if code, _, _ := app("GET", "/sync/pull", token, nil); code != 200 {
		t.Fatalf("푼 뒤 %d", code)
	}
	if _, out = ops("GET", path, nil); out["user"].(map[string]any)["suspendedAt"] != nil || out["user"].(map[string]any)["suspendedReason"] != "" {
		t.Fatalf("푼 뒤 상세 %v", out["user"])
	}

	// 운영자는 정지도 삭제도 안 된다
	if code, _ := ops("POST", path+"/role", map[string]string{"role": "admin"}); code != 200 {
		t.Fatalf("운영자 올리기 %d", code)
	}
	if code, _ := ops("POST", path+"/suspension", stop); code != 409 {
		t.Fatalf("운영자 정지 %d", code)
	}
	if code, _ := ops("DELETE", path, nil); code != 409 {
		t.Fatalf("운영자 삭제 %d", code)
	}
	if code, _, _ := app("GET", "/sync/pull", token, nil); code != 200 {
		t.Fatalf("거절한 뒤에도 그대로여야 함 %d", code)
	}
	ops("POST", path+"/role", map[string]string{"role": "user"})

	// 삭제: 접근이 바로 막히고 계정이 지워진다. 이탈 통계에는 넣지 않는다
	var before, after, left int
	_ = db.QueryRow(ctx, "SELECT count(*) FROM churn_exits").Scan(&before)
	if code, _ := ops("DELETE", path, nil); code != 202 {
		t.Fatalf("삭제 %d", code)
	}
	if code, _, _ := app("GET", "/me", token, nil); code != 401 {
		t.Fatalf("삭제 뒤 %d", code)
	}
	if err := s.processDeletionJobs(ctx); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow(ctx, "SELECT (SELECT count(*) FROM churn_exits), (SELECT count(*) FROM users WHERE id=$1)", id).Scan(&after, &left); err != nil || after != before || left != 0 {
		t.Fatalf("이탈 %d → %d, 남은 계정 %d, %v", before, after, left, err)
	}
	// 정지된 사람도 스스로 탈퇴할 수 있다
	id2, token2 := join()
	ops("POST", fmt.Sprintf("/admin/users/%d/suspension", id2), stop)
	if code, _, _ := app("DELETE", "/me", token2, map[string]string{"confirmation": "DELETE"}); code != 202 {
		t.Fatalf("정지 중 탈퇴 %d", code)
	}

	// 누가 무엇을 했는지 남고, 까닭 글은 남지 않는다
	var rows int
	var leaked bool
	if err := db.QueryRow(ctx, "SELECT count(*) FILTER (WHERE actor='jeonghwan' AND ((method='DELETE' AND path=$1 AND status=202) OR (path=$1||'/suspension' AND detail IN ('suspended=true','suspended=false')))), COALESCE(bool_or(detail LIKE '%까닭%' OR detail LIKE '%다른 사람%'), false) FROM admin_audit WHERE path LIKE $1||'%'", path).Scan(&rows, &leaked); err != nil || rows != 4 || leaked {
		t.Fatalf("조작 기록 %d줄, 까닭 남음 %v, %v", rows, leaked, err)
	}
}
