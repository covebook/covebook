package server

import (
	"bytes"
	"log"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestAdminWho(t *testing.T) {
	req := func(token string) *http.Request {
		r := httptest.NewRequest("GET", "/admin/reports", nil)
		if token != "" {
			r.Header.Set("X-Admin-Token", token)
		}
		return r
	}
	// 아무 값도 없으면 빈 토큰을 포함해 누구도 운영자가 아니다
	t.Setenv("ADMIN_TOKEN", "")
	t.Setenv("ADMIN_TOKENS", "")
	for _, token := range []string{"", "x", ":"} {
		if _, ok := adminWho(req(token)); ok {
			t.Fatalf("no tokens configured but %q passed", token)
		}
	}
	t.Setenv("ADMIN_TOKEN", "old-secret")
	t.Setenv("ADMIN_TOKENS", " beomsu:b-secret , jeonghwan:j-secret,broken,:no-name,no-token:, dup:b-secret")
	for token, want := range map[string]string{
		"old-secret": "admin",
		"b-secret":   "beomsu", // 같은 토큰이 두 번 적혀 있으면 먼저 적힌 이름이다
		"j-secret":   "jeonghwan",
	} {
		if who, ok := adminWho(req(token)); !ok || who != want {
			t.Fatalf("%s: who=%q ok=%v", token, who, ok)
		}
	}
	for _, token := range []string{"", "broken", "no-name", "beomsu", "beomsu:b-secret", "b-secret ", "B-SECRET", "b-secre"} {
		if who, ok := adminWho(req(token)); ok {
			t.Fatalf("%q passed as %q", token, who)
		}
	}
	if !adminOK(req("j-secret")) || adminOK(req("nope")) {
		t.Fatalf("adminOK disagrees with adminWho")
	}
}

func TestAdminAudit(t *testing.T) {
	t.Setenv("ADMIN_TOKEN", "")
	t.Setenv("ADMIN_TOKENS", "beomsu:b-secret")
	var buf bytes.Buffer
	old := log.Writer()
	log.SetOutput(&buf)
	defer log.SetOutput(old)

	h := (&Server{}).adminAudit(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/missing") {
			w.WriteHeader(404)
			return
		}
		_, _ = w.Write([]byte("ok")) // WriteHeader 없이 쓰면 200이다
	}))
	call := func(method, path, token string) string {
		buf.Reset()
		r := httptest.NewRequest(method, path, strings.NewReader(`{"reply":"secret body"}`))
		if token != "" {
			r.Header.Set("X-Admin-Token", token)
		}
		h.ServeHTTP(httptest.NewRecorder(), r)
		return buf.String()
	}
	if got := call("POST", "/admin/inquiries/7/reply", "b-secret"); !strings.Contains(got, `admin action: who="beomsu" method=POST path="/admin/inquiries/7/reply" status=200`) {
		t.Fatalf("log %q", got)
	}
	if got := call("POST", "/admin/reports/9/missing", "b-secret"); !strings.Contains(got, "status=404") {
		t.Fatalf("log %q", got)
	}
	// 적지 않는 것: 읽기, 운영 경로가 아닌 요청, 토큰이 틀린 요청
	for _, c := range [][3]string{
		{"GET", "/admin/reports", "b-secret"},
		{"POST", "/me/inquiries", "b-secret"},
		{"POST", "/admin/inquiries/7/reply", "wrong"},
		{"POST", "/admin/inquiries/7/reply", ""},
	} {
		if got := call(c[0], c[1], c[2]); got != "" {
			t.Fatalf("%v logged %q", c, got)
		}
	}
	// 토큰과 본문은 로그에 없다
	if got := call("POST", "/admin/x", "b-secret"); strings.Contains(got, "b-secret") || strings.Contains(got, "secret body") {
		t.Fatalf("secret in log: %q", got)
	}
}
