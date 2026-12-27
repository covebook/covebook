package server

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// 마케팅 검수 경로: 운영자 세션이 없으면 없는 경로, 설정이 없으면 503, 있으면 데몬에 토큰을 붙여 넘기고 결정한 사람은 세션의 이름으로 채운다
func TestAdminMarketing(t *testing.T) {
	var gotAuth, gotPath string
	var gotBody map[string]string
	var gotJob map[string]any
	daemon := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuth, gotPath = r.Header.Get("Authorization"), r.URL.RequestURI()
		switch {
		case r.URL.Path == "/api/drafts":
			_, _ = io.WriteString(w, `{"app":"시험","drafts":[{"id":3,"title":"글"}]}`)
		case r.URL.Path == "/api/drafts/3/files/0":
			w.Header().Set("Content-Type", "image/jpeg")
			_, _ = io.WriteString(w, "jpeg")
		case r.URL.Path == "/api/drafts/3/files/1":
			w.Header().Set("Content-Type", "text/html")
			_, _ = io.WriteString(w, "<script>")
		case r.URL.Path == "/api/drafts/3/decision":
			gotBody = map[string]string{}
			_ = json.NewDecoder(r.Body).Decode(&gotBody)
			_, _ = io.WriteString(w, `{"result":"승인했습니다"}`)
		case r.URL.Path == "/api/drafts/3/schedule", r.URL.Path == "/api/drafts/3/done", r.URL.Path == "/api/drafts/3/metrics":
			gotJob = map[string]any{}
			_ = json.NewDecoder(r.Body).Decode(&gotJob)
			_, _ = io.WriteString(w, `{"result":"했습니다"}`)
		case r.URL.Path == "/api/clips":
			_, _ = io.WriteString(w, `{"specs":[],"requests":1}`)
		case r.URL.Path == "/api/clips/requests":
			gotBody = map[string]string{}
			_ = json.NewDecoder(r.Body).Decode(&gotBody)
			w.WriteHeader(202)
			_, _ = io.WriteString(w, `{"result":"받았습니다"}`)
		case r.URL.Path == "/api/drafts/4/decision":
			w.WriteHeader(409)
			_, _ = io.WriteString(w, `{"error":"새 판본이 올라왔습니다"}`)
		default:
			w.WriteHeader(404)
			_, _ = io.WriteString(w, `{"error":"없습니다"}`)
		}
	}))
	defer daemon.Close()

	session, err := adminNewSession("ops-marketing", 0, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	h := (&Server{}).Handler()
	call := func(method, path, body, sess string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		if body != "" {
			req.Header.Set("Content-Type", "application/json")
		}
		if sess != "" {
			req.Header.Set("X-Admin-Session", sess)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		return w
	}

	// 설정이 없으면 운영자에게는 503, 세션이 없으면 그것도 알려 주지 않는다(404)
	t.Setenv("MARKETING_URL", "")
	t.Setenv("MARKETING_TOKEN", "")
	if w := call("GET", "/admin/marketing/drafts", "", session); w.Code != 503 || !strings.Contains(w.Body.String(), "marketing_off") {
		t.Fatalf("off: %d %s", w.Code, w.Body)
	}
	if w := call("GET", "/admin/marketing/drafts", "", ""); w.Code != 404 {
		t.Fatalf("no session: %d", w.Code)
	}

	t.Setenv("MARKETING_URL", daemon.URL+"/")
	t.Setenv("MARKETING_TOKEN", "daemon-token")
	for _, p := range []string{"/admin/marketing/drafts", "/admin/marketing/drafts/3/files/0"} {
		if w := call("GET", p, "", "wrong"); w.Code != 404 {
			t.Fatalf("%s wrong session: %d", p, w.Code)
		}
	}
	if w := call("POST", "/admin/marketing/drafts/3/decision", `{"action":"approve"}`, ""); w.Code != 404 || gotBody != nil {
		t.Fatalf("decision without session: %d %v", w.Code, gotBody)
	}

	// 목록: 토큰을 붙여 넘기고 응답을 그대로 준다. 모르는 상태는 데몬까지 가지 않는다
	w := call("GET", "/admin/marketing/drafts?status=approved", "", session)
	if w.Code != 200 || !strings.Contains(w.Body.String(), `"drafts"`) || gotAuth != "Bearer daemon-token" || gotPath != "/api/drafts?status=approved" {
		t.Fatalf("list: %d %s auth=%q path=%q", w.Code, w.Body, gotAuth, gotPath)
	}
	if strings.Contains(w.Body.String(), "daemon-token") {
		t.Fatal("token leaked")
	}
	if w := call("GET", "/admin/marketing/drafts?status=x%26a=b", "", session); w.Code != 400 {
		t.Fatalf("bad status: %d", w.Code)
	}

	// 파일: 그림은 주고, 스크립트를 품을 수 있는 형식은 주지 않는다. 번호가 아닌 값은 데몬 주소에 끼어들지 못한다
	if w := call("GET", "/admin/marketing/drafts/3/files/0", "", session); w.Code != 200 || w.Body.String() != "jpeg" || w.Header().Get("Content-Type") != "image/jpeg" {
		t.Fatalf("file: %d %q", w.Code, w.Body)
	}
	if w := call("GET", "/admin/marketing/drafts/3/files/1", "", session); w.Code != 502 {
		t.Fatalf("html file: %d", w.Code)
	}
	if w := call("GET", "/admin/marketing/drafts/3/files/9", "", session); w.Code != 410 {
		t.Fatalf("missing file: %d", w.Code)
	}
	if w := call("GET", "/admin/marketing/drafts/x/files/0", "", session); w.Code != 400 {
		t.Fatalf("bad id: %d", w.Code)
	}

	// 결정: 본문에 다른 이름을 적어도 세션의 이름으로 남는다. 사유 없는 수정요청 · 반려는 받지 않는다
	w = call("POST", "/admin/marketing/drafts/3/decision", `{"action":"approve","by":"someone-else"}`, session)
	if w.Code != 200 || gotBody["by"] != "ops-marketing" || gotBody["action"] != "approve" {
		t.Fatalf("approve: %d %s %v", w.Code, w.Body, gotBody)
	}
	for _, body := range []string{`{"action":"reject"}`, `{"action":"request_changes","reason":"  "}`, `{"action":"publish"}`} {
		gotBody = nil
		if w := call("POST", "/admin/marketing/drafts/3/decision", body, session); w.Code != 400 || gotBody != nil {
			t.Fatalf("%s: %d %v", body, w.Code, gotBody)
		}
	}
	// 데몬이 거절하면 그 말을 이 서버의 오류 모양으로 준다
	w = call("POST", "/admin/marketing/drafts/4/decision", `{"action":"reject","reason":"안 맞음"}`, session)
	if w.Code != 409 || !strings.Contains(w.Body.String(), "marketing_refused") || !strings.Contains(w.Body.String(), "새 판본") {
		t.Fatalf("refused: %d %s", w.Code, w.Body)
	}

	// 예약 시각 · 게시 완료 · 성과: 틀린 값과 세션 없는 요청은 데몬까지 가지 않고, 한 사람은 세션의 이름으로 남는다
	for _, c := range []struct {
		path, body, sess string
		want             int
	}{
		{"schedule", `{"at":"2027-01-05 12:30"}`, "", 404}, {"schedule", `{"at":"내일"}`, session, 400},
		{"done", `{"url":"https://a.b/c"}`, "", 404}, {"done", `{"url":"javascript:alert(1)"}`, session, 400},
		{"metrics", `{"views":1}`, "", 404}, {"metrics", `{"views":-1}`, session, 400},
	} {
		if w := call("POST", "/admin/marketing/drafts/3/"+c.path, c.body, c.sess); w.Code != c.want || gotJob != nil {
			t.Fatalf("%s %s: %d want %d %v", c.path, c.body, w.Code, c.want, gotJob)
		}
	}
	for path, body := range map[string]string{"schedule": `{"at":"2027-01-05 12:30"}`, "done": `{"url":"https://a.b/c"}`, "metrics": `{"views":1200,"saves":35,"installs":4}`} {
		gotJob = nil
		if w := call("POST", "/admin/marketing/drafts/3/"+path, body, session); w.Code != 200 || gotJob["by"] != "ops-marketing" {
			t.Fatalf("%s: %d %s %v", path, w.Code, w.Body, gotJob)
		}
	}
	// 개발 서버의 운영자는 운영 서버의 같은 번호와 섞이지 않는다
	t.Setenv("APP_ENV", "dev")
	if w := call("POST", "/admin/marketing/drafts/3/decision", `{"action":"approve"}`, session); w.Code != 200 || gotBody["by"] != "dev:ops-marketing" {
		t.Fatalf("dev by: %d %v", w.Code, gotBody)
	}
	t.Setenv("APP_ENV", "")

	// 쇼츠 요청: 세션이 있어야 하고, 요청한 사람은 세션의 이름으로 남는다
	if w := call("GET", "/admin/marketing/clips", "", session); w.Code != 200 || !strings.Contains(w.Body.String(), `"requests":1`) {
		t.Fatalf("clips: %d %s", w.Code, w.Body)
	}
	gotBody = nil
	for _, c := range []struct {
		body, sess string
		want       int
	}{{`{"about":"비"}`, "", 404}, {`{"about":" "}`, session, 400}, {`{"about":"` + strings.Repeat("가", 501) + `"}`, session, 400}} {
		if w := call("POST", "/admin/marketing/clips/requests", c.body, c.sess); w.Code != c.want || gotBody != nil {
			t.Fatalf("clip request: %d want %d %v", w.Code, c.want, gotBody)
		}
	}
	if w := call("POST", "/admin/marketing/clips/requests", `{"about":" 비 오는 날 ","by":"someone-else"}`, session); w.Code != 200 || gotBody["by"] != "ops-marketing" || gotBody["about"] != "비 오는 날" {
		t.Fatalf("clip request: %d %s %v", w.Code, w.Body, gotBody)
	}

	// 데몬이 꺼져 있으면 502
	daemon.Close()
	if w := call("GET", "/admin/marketing/drafts", "", session); w.Code != 502 {
		t.Fatalf("down: %d", w.Code)
	}
}
