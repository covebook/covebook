package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestCommitTitle(t *testing.T) {
	for in, want := range map[string]string{
		"배포 문서 고침\n\n긴 설명": "배포 문서 고침",
		"Merge pull request #106 from covebook/dev\n\n관리자 이메일 보기\n\n설명": "관리자 이메일 보기",
		"Merge pull request #1 from a/b": "Merge pull request #1 from a/b", "": "",
	} {
		if got := commitTitle(in); got != want {
			t.Errorf("%q → %q", in, got)
		}
	}
}

func TestParsePlayReleases(t *testing.T) {
	rel := func(name, state, code string) string {
		return `{"releaseName":"` + name + `","track":"production","releaseLifecycleState":"RELEASE_LIFECYCLE_STATE_` + state + `","activeArtifacts":[{"versionCode":` + code + `}]}`
	}
	list := func(r ...string) []byte { return []byte(`{"releases":[` + strings.Join(r, ",") + `]}`) }
	v, err := parsePlayReleases(list(rel("0.2.2 (1036000, 운영 서버)", "PUBLISHED", "1036000"), rel("0.2.3 (1038777, 운영 서버)", "PUBLISHED", "1038777"), rel("0.2.4 (1040000)", "IN_REVIEW", "1040000"), rel("0.2.5", "DRAFT", "1050000")))
	if err != nil || v.Version != "0.2.3" || v.Build != "1038777" || v.Next == nil || *v.Next != (nextVersion{"0.2.4", "1040000", "review"}) {
		t.Fatalf("%+v %+v %v", v, v.Next, err)
	}
	// 공개된 판보다 옛 판이 거절된 채 남아 있는 것은 다음 판이 아니다
	v, err = parsePlayReleases(list(rel("0.2.1", "NOT_APPROVED", "1030000"), rel("겨울 판", "PUBLISHED", "1038777")))
	if err != nil || v.Version != "겨울 판" || v.Next != nil {
		t.Fatalf("%+v %v", v, err)
	}
	for _, bad := range []string{`{}`, `<html>`, string(list(rel("0.2.5", "DRAFT", "1")))} {
		if _, err = parsePlayReleases([]byte(bad)); err == nil {
			t.Errorf("%s must fail", bad)
		}
	}
}

func TestAdminVersions(t *testing.T) {
	db, _ := auditTestDB(t)
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	sess := adminTestSession(t, "ops")
	_, _, env := testReports(t) // 구글 서비스 계정과 토큰 주소를 빌려 쓴다
	fail, asked, branch := 0, 0, ""
	f := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked++
		if fail != 0 {
			w.WriteHeader(fail)
			return
		}
		switch {
		case r.URL.Path == "/lookup" && r.URL.Query().Get("id") == appleAppID:
			_, _ = w.Write([]byte(`{"resultCount":1,"results":[{"version":"0.2.3","currentVersionReleaseDate":"2026-12-23T21:26:15Z"}]}`))
		case strings.HasSuffix(r.URL.Path, "/actions/workflows/kodeploy-server.yml/runs"):
			branch = r.URL.Query().Get("branch")
			_, _ = w.Write([]byte(`{"workflow_runs":[{"event":"pull_request","head_sha":"ffffffffff","updated_at":"2026-12-24T01:00:00Z","head_commit":{"message":"시험만"}},
				{"event":"push","head_sha":"8e56d500aa","updated_at":"2026-12-23T17:53:35Z","head_commit":{"message":"Merge pull request #106 from covebook/dev\n\n관리자 이메일"}}]}`))
		case strings.HasSuffix(r.URL.Path, "/applications/app.covebook/tracks/production/releases"):
			if !strings.HasPrefix(r.Header.Get("Authorization"), "Bearer ") {
				w.WriteHeader(401)
				return
			}
			_, _ = w.Write([]byte(`{"releases":[{"releaseName":"0.2.3 (1038777)","releaseLifecycleState":"RELEASE_LIFECYCLE_STATE_PUBLISHED","activeArtifacts":[{"versionCode":1038777}]}]}`))
		default:
			w.WriteHeader(404)
		}
	}))
	defer f.Close()
	s := New(db)
	now := time.Date(2026, 12, 24, 12, 0, 0, 0, time.UTC)
	b := s.versions
	b.appleURL, b.playURL, b.hubURL = f.URL, f.URL, f.URL
	b.getenv = func(k string) string { return env[k] }
	b.now = func() time.Time { return now }
	h := s.Handler()
	type answer struct {
		Dev                   bool
		Schema                int64 `json:"schemaVersion"`
		Server, Apple, Google liveVersion
	}
	call := func(admin bool) (int, answer) {
		req := httptest.NewRequest("GET", "/admin/versions", nil)
		if admin {
			req.Header.Set("X-Admin-Session", sess)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		var out answer
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	if code, _ := call(false); code != 404 || asked != 0 {
		t.Fatalf("without login %d %d", code, asked)
	}
	code, out := call(true)
	if code != 200 || out.Schema < 47 || branch != "main" || out.Server.Version != "8e56d500" || out.Server.Note != "관리자 이메일" || out.Server.At == nil ||
		out.Apple.Version != "0.2.3" || out.Apple.At == nil || out.Google.Version != "0.2.3" || out.Google.Build != "1038777" || out.Google.Problem != "" {
		t.Fatalf("%d branch %s %+v", code, branch, out)
	}
	// 10분 안에는 다시 묻지 않고, 지난 뒤 스토어가 막히면 전에 읽은 값에 까닭만 붙인다
	n := asked
	now = now.Add(versionsKeep - time.Second)
	if call(true); asked != n {
		t.Fatal("must keep for a while")
	}
	now, fail = now.Add(time.Second), 503
	if _, out = call(true); asked <= n || out.Apple.Version != "0.2.3" || out.Apple.Problem != storeDown || out.Server.Problem != storeDown || out.Google.Problem != storeDown {
		t.Fatalf("blocked %+v", out)
	}
	// 개발 서버는 dev의 배포를 보고, 구글 계정이 없으면 연결 전이다
	t.Setenv("APP_ENV", "dev")
	env[envReportsGoogle] = ""
	now, fail = now.Add(versionsKeep), 0
	if _, out = call(true); !out.Dev || branch != "dev" || out.Google.Problem != storeOff || out.Apple.Problem != "" {
		t.Fatalf("dev %s %+v", branch, out)
	}
}
