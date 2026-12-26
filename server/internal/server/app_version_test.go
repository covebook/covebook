package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

// 앱의 업데이트 안내: 스토어를 기다리지 않고 가진 값을 주고, 오래됐으면 뒤에서 한 번만 다시 읽는다
func TestAppVersion(t *testing.T) {
	version := make(chan string, 1)
	f := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/lookup" {
			w.WriteHeader(503)
			return
		}
		_, _ = w.Write([]byte(`{"results":[{"version":"` + <-version + `"}]}`)) // 시험이 넣어 줄 때까지 답하지 않는다
	}))
	defer f.Close()
	s := &Server{versions: newVersionBoard()}
	b := s.versions
	b.appleURL, b.playURL, b.hubURL = f.URL, f.URL, f.URL
	b.getenv = func(string) string { return "" }
	base := time.Now()
	b.now = func() time.Time { return base }
	ask := func(platform string) (int, string) {
		w := httptest.NewRecorder()
		wrap(s.appVersion)(w, httptest.NewRequest("GET", "/app/version?platform="+platform, nil))
		var out struct{ Version string }
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out.Version
	}
	settle := func() {
		for end := time.Now().Add(5 * time.Second); b.reading.Load(); time.Sleep(time.Millisecond) {
			if time.Now().After(end) {
				t.Fatal("still reading")
			}
		}
	}
	if code, _ := ask("web"); code != 400 {
		t.Fatalf("unknown platform %d", code)
	}
	// 처음: 스토어가 답하지 않아도 바로 빈 값
	for range 3 {
		if code, v := ask("ios"); code != 200 || v != "" {
			t.Fatalf("first %d %q", code, v)
		}
	}
	version <- "0.2.5"
	settle()
	if _, v := ask("ios"); v != "0.2.5" {
		t.Fatalf("read %q", v)
	}
	// 구글 계정이 없는 서버: 안드로이드는 모른다
	if code, v := ask("android"); code != 200 || v != "" {
		t.Fatalf("android %d %q", code, v)
	}
	// 10분 뒤: 묻는 사람은 옛 값을 바로 받고, 다음 사람이 새 값을 본다
	base2 := base.Add(versionsKeep)
	b.now = func() time.Time { return base2 }
	if _, v := ask("ios"); v != "0.2.5" {
		t.Fatalf("stale %q", v)
	}
	version <- "0.2.6"
	settle()
	if _, v := ask("ios"); v != "0.2.6" {
		t.Fatalf("again %q", v)
	}
}
