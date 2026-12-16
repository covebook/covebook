package server

import (
	"bytes"
	"log"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// 운영자는 로그인한 세션으로만 들어온다. 전에 쓰던 토큰(환경 변수 · X-Admin-Token)은 값이 맞아도 받지 않는다
func TestAdminWho(t *testing.T) {
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	t.Setenv("ADMIN_TOKEN", "old-secret")
	t.Setenv("ADMIN_TOKENS", "beomsu:b-secret")
	req := func(header, value string) *http.Request {
		r := httptest.NewRequest("GET", "/admin/reports", nil)
		if value != "" {
			r.Header.Set(header, value)
		}
		return r
	}
	for _, v := range []string{"", "old-secret", "b-secret", "beomsu:b-secret"} {
		for _, h := range []string{"X-Admin-Token", "X-Admin-Session"} {
			if who, ok := adminWho(req(h, v)); ok {
				t.Fatalf("%s %q passed as %q", h, v, who)
			}
		}
	}
	session := adminTestSession(t, "beomsu")
	if who, ok := adminWho(req("X-Admin-Session", session)); !ok || who != "beomsu" {
		t.Fatalf("session: who=%q ok=%v", who, ok)
	}
	if adminOK(req("X-Admin-Token", session)) || !adminOK(req("X-Admin-Session", session)) {
		t.Fatal("adminOK disagrees with adminWho")
	}
}

func TestAdminAudit(t *testing.T) {
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	sess := adminTestSession(t, "beomsu")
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
	call := func(method, path, session string) string {
		buf.Reset()
		r := httptest.NewRequest(method, path, strings.NewReader(`{"reply":"secret body"}`))
		if session != "" {
			r.Header.Set("X-Admin-Session", session)
		}
		h.ServeHTTP(httptest.NewRecorder(), r)
		return buf.String()
	}
	if got := call("POST", "/admin/inquiries/7/reply", sess); !strings.Contains(got, `admin action: who="beomsu" method=POST path="/admin/inquiries/7/reply" status=200`) {
		t.Fatalf("log %q", got)
	}
	if got := call("POST", "/admin/reports/9/missing", sess); !strings.Contains(got, "status=404") {
		t.Fatalf("log %q", got)
	}
	// 적지 않는 것: 읽기, 운영 경로가 아닌 요청, 세션이 틀린 요청
	for _, c := range [][3]string{
		{"GET", "/admin/reports", sess},
		{"POST", "/me/inquiries", sess},
		{"POST", "/admin/inquiries/7/reply", "wrong"},
		{"POST", "/admin/inquiries/7/reply", ""},
	} {
		if got := call(c[0], c[1], c[2]); got != "" {
			t.Fatalf("%v logged %q", c, got)
		}
	}
	// 세션 값과 본문은 로그에 없다
	if got := call("POST", "/admin/x", sess); strings.Contains(got, sess) || strings.Contains(got, "secret body") {
		t.Fatalf("secret in log: %q", got)
	}
}
