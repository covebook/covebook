package server

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

// 디스코드 웹훅 주소만 받는다(잘못 넣은 값으로 엉뚱한 곳에 요청이 나가지 않게)
func TestAlertWebhookURL(t *testing.T) {
	for _, ok := range []string{
		"https://discord.com/api/webhooks/123/abc-DEF_1",
		" https://discordapp.com/api/webhooks/123/abc \n",
	} {
		if _, err := alertWebhookURL(ok); err != nil {
			t.Fatalf("%q should be accepted: %v", ok, err)
		}
	}
	for _, bad := range []string{
		"",
		"http://discord.com/api/webhooks/123/abc",
		"https://discord.com.evil.example/api/webhooks/123/abc",
		"https://evil.example/api/webhooks/123/abc",
		"https://user@discord.com/api/webhooks/123/abc",
		"https://discord.com:8443/api/webhooks/123/abc",
		"https://discord.com/api/webhooks/123",
		"https://discord.com/api/webhooks/123/abc/slack",
		"https://discord.com/api/webhooks/123/abc?wait=true",
		"https://discord.com/api/v10/channels/1/messages",
		"https://169.254.169.254/api/webhooks/1/a",
	} {
		if _, err := alertWebhookURL(bad); err == nil {
			t.Fatalf("%q should be rejected", bad)
		}
	}
	t.Setenv("ALERT_DISCORD_WEBHOOK", "")
	if newAlerterFromEnv() != nil {
		t.Fatal("no setting should mean no alerter")
	}
	t.Setenv("ALERT_DISCORD_WEBHOOK", "https://evil.example/api/webhooks/1/a")
	if newAlerterFromEnv() != nil {
		t.Fatal("a wrong address should turn alerts off")
	}
}

// 보낸 글의 모양, 같은 글 6시간 건너뛰기, 실패해도 주소가 오류 글에 없음
func TestAlerterSend(t *testing.T) {
	var mu sync.Mutex
	var got []map[string]any
	status := 204
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		var m map[string]any
		_ = json.Unmarshal(b, &m)
		mu.Lock()
		got = append(got, m)
		code := status
		mu.Unlock()
		w.WriteHeader(code)
	}))
	defer srv.Close()
	now := time.Date(2026, 12, 5, 0, 0, 0, 0, time.UTC)
	a := &alerter{url: srv.URL + "/api/webhooks/1/secret-token", client: srv.Client(), sent: map[string]time.Time{}, now: func() time.Time { return now }}
	count := func() int { a.wg.Wait(); mu.Lock(); defer mu.Unlock(); return len(got) }

	a.Send("google purchase unconfirmed for 49h @everyone")
	if count() != 1 {
		t.Fatalf("first send: %d", count())
	}
	if c, _ := got[0]["content"].(string); !strings.HasPrefix(c, alertPrefix) || !strings.Contains(c, "49h") {
		t.Fatalf("content %q", c)
	}
	if am, _ := got[0]["allowed_mentions"].(map[string]any); am == nil || len(am["parse"].([]any)) != 0 {
		t.Fatalf("mentions must be off: %v", got[0])
	}
	// 같은 글은 6시간 안에 다시 보내지 않고, 다른 글은 보낸다
	now = now.Add(alertRepeat - time.Minute)
	a.Send("google purchase unconfirmed for 49h @everyone")
	if count() != 1 {
		t.Fatalf("repeat within window was sent: %d", count())
	}
	a.Send("3 refunds gave up (refund manually)")
	if count() != 2 {
		t.Fatalf("different alert not sent: %d", count())
	}
	now = now.Add(2 * time.Minute)
	a.Send("google purchase unconfirmed for 49h @everyone")
	if count() != 3 {
		t.Fatalf("repeat after window not sent: %d", count())
	}
	// 긴 글은 자른다
	a.Send(strings.Repeat("가", 5000))
	if count() != 4 {
		t.Fatal("long alert not sent")
	}
	if c := got[3]["content"].(string); len([]rune(c)) > 2000 {
		t.Fatalf("content too long: %d", len([]rune(c)))
	}
	// 받는 쪽이 거절하거나 닿지 않아도 오류 글에 주소(토큰)가 없다
	mu.Lock()
	status = 404
	mu.Unlock()
	if err := a.post("x"); err == nil || strings.Contains(err.Error(), "secret-token") {
		t.Fatalf("rejected post: %v", err)
	}
	srv.Close()
	if err := a.post("x"); err == nil || strings.Contains(err.Error(), "secret-token") {
		t.Fatalf("unreachable post: %v", err)
	}
	// 설정이 없으면(nil) 아무 일도 없다
	var none *alerter
	none.Send("x")
}

// 시험 경로: 운영자만, 설정이 없으면 409
func TestAdminAlertTest(t *testing.T) {
	t.Setenv("ADMIN_TOKEN", "admin-secret")
	t.Setenv("ALERT_DISCORD_WEBHOOK", "")
	h := New(nil).Handler()
	call := func(admin bool) int {
		req := httptest.NewRequest("POST", "/admin/alert/test", nil)
		if admin {
			req.Header.Set("X-Admin-Token", "admin-secret")
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		return w.Code
	}
	if code := call(false); code != 404 {
		t.Fatalf("without admin: %d", code)
	}
	if code := call(true); code != 409 {
		t.Fatalf("no webhook configured: %d", code)
	}
}
