package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 카카오 설정에서 연결을 끊은 계정(relink.go): 기록은 두고 막았다가, 같은 카카오로 다시 로그인하면 풀린다
func TestKakaoRelink(t *testing.T) {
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
	t.Setenv("PUBLIC_BASE_URL", "https://api.example.test")
	t.Setenv("FILE_DIR", t.TempDir())
	t.Setenv("S3_BUCKET", "")
	t.Setenv("KAKAO_REST_KEY", "test")
	t.Setenv("KAKAO_ADMIN_KEY", "admin-test")
	t.Setenv("KAKAO_APP_ID", "1234")
	stamp := fmt.Sprintf("%d", time.Now().UnixNano())
	mine, other := "1"+stamp[len(stamp)-11:], "2"+stamp[len(stamp)-11:]
	kakaoID := mine
	s := New(db)
	s.HTTP = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		body := `{"id":` + kakaoID + `,"app_id":1234}`
		if r.URL.Path == "/v2/user/me" {
			body = `{"id":` + kakaoID + `,"kakao_account":{"profile":{"nickname":"독자"},"email":"reader@kakao.test","is_email_valid":true,"is_email_verified":true}}`
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{"Content-Type": []string{"application/json"}}}, nil
	})}
	h := s.Handler()
	req := func(method, path, token string, body any) (int, map[string]any) {
		t.Helper()
		b, _ := json.Marshal(body)
		r := httptest.NewRequest(method, path, bytes.NewReader(b))
		if token != "" {
			r.Header.Set("Authorization", "Bearer "+token)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		var v map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &v)
		return w.Code, v
	}
	device := func() string {
		_, v := req("POST", "/auth/device", "", nil)
		return v["token"].(string)
	}
	login := func(token, id string) (int, map[string]any) {
		kakaoID = id
		return req("POST", "/auth/kakao/native", token, map[string]string{"accessToken": "t", "accountLifecycle": "1"})
	}
	unlink := func(id, referrer string) {
		t.Helper()
		for range 2 { // 같은 알림이 다시 와도 같다
			r := httptest.NewRequest("GET", "/auth/kakao/unlink?app_id=1234&user_id="+id+"&referrer_type="+referrer, nil)
			r.Header.Set("Authorization", "KakaoAK admin-test")
			w := httptest.NewRecorder()
			h.ServeHTTP(w, r)
			if w.Code != 200 {
				t.Fatalf("unlink %d %s", w.Code, w.Body)
			}
		}
	}
	want := func(name string, code int, v map[string]any, wantCode int, wantError string) {
		t.Helper()
		e, _ := v["error"].(map[string]any)
		if got, _ := e["code"].(string); code != wantCode || got != wantError {
			t.Fatalf("%s: %d %v, want %d %s", name, code, v, wantCode, wantError)
		}
	}
	code, v := login(device(), mine)
	want("첫 로그인", code, v, 200, "")
	phone, user := v["token"].(string), v["userId"]
	_, v = login(device(), mine)
	tablet := v["token"].(string)

	unlink(mine, "UNLINK_FROM_APPS")
	for _, token := range []string{phone, tablet} {
		code, v = req("GET", "/sync/pull?since=0", token, nil)
		want("끊은 뒤 동기화", code, v, 401, "relink_kakao")
	}
	code, v = req("GET", "/me", phone, nil)
	want("끊은 뒤 내 정보", code, v, 200, "")
	if v["nickname"] != "" {
		t.Fatalf("nickname kept: %v", v)
	}
	if e, _ := v["emails"].(map[string]any); e["kakao"] != nil && e["kakao"] != "" {
		t.Fatalf("email kept: %v", v)
	}
	// 다른 카카오 계정으로는 풀리지 않고, 새 계정도 만들지 않는다
	code, v = login(phone, other)
	want("다른 계정으로 연결", code, v, 409, "relink_mismatch")
	var n int
	if err = db.QueryRow(ctx, "SELECT count(*) FROM auth_identities WHERE provider='kakao' AND subject=$1", other).Scan(&n); err != nil || n != 0 {
		t.Fatalf("wrong account linked: %d %v", n, err)
	}
	// 같은 카카오로 다시 로그인하면 같은 계정이고, 다른 기기도 함께 풀린다
	code, v = login(phone, mine)
	want("다시 연결", code, v, 200, "")
	if v["userId"] != user || v["switched"] != false {
		t.Fatalf("relinked to another account: %v", v)
	}
	code, v = req("GET", "/sync/pull?since=0", tablet, nil)
	want("다시 연결한 뒤 다른 기기", code, v, 200, "")
	// 로그아웃했거나 새로 설치한 폰에서 다시 로그인해도 풀린다
	unlink(mine, "UNLINK_FROM_APPS")
	code, v = login(device(), mine)
	want("새 폰에서 다시 연결", code, v, 200, "")
	if v["userId"] != user {
		t.Fatalf("new phone got another account: %v", v)
	}
	code, v = req("GET", "/sync/pull?since=0", tablet, nil)
	want("새 폰에서 푼 뒤 다른 기기", code, v, 200, "")
	// 카카오 계정 자체가 없어졌으면 다른 로그인으로 이 계정을 이어 쓴다
	unlink(mine, "ACCOUNT_DELETE")
	code, v = req("GET", "/sync/pull?since=0", tablet, nil)
	want("카카오 계정이 없어진 뒤", code, v, 401, "relink_any")
	code, v = login(tablet, other)
	want("다른 로그인으로 이어 쓰기", code, v, 200, "")
	if v["userId"] != user {
		t.Fatalf("account changed: %v", v)
	}
	// 다른 로그인이 남아 있으면 막지 않고 끊은 로그인만 지운다
	if _, err = db.Exec(ctx, "INSERT INTO auth_identities(provider,subject,user_id) VALUES('google',$1,$2)", "g-"+stamp, user); err != nil {
		t.Fatal(err)
	}
	unlink(other, "UNLINK_FROM_APPS")
	code, v = req("GET", "/sync/pull?since=0", tablet, nil)
	want("구글이 남은 계정", code, v, 200, "")
	// 막힌 동안에도 회원탈퇴는 된다
	code, v = login(device(), "3"+stamp[len(stamp)-11:])
	want("탈퇴할 계정", code, v, 200, "")
	leaving := v["token"].(string)
	unlink("3"+stamp[len(stamp)-11:], "")
	if err = s.InitializeDeletion(ctx); err != nil {
		t.Fatal(err)
	}
	if code, v = req("DELETE", "/me", leaving, map[string]string{"confirmation": "DELETE"}); code != 202 {
		t.Fatalf("leave while blocked: %d %v", code, v)
	}
}
