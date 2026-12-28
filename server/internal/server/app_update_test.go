package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 받을 수 없는 버전은 저장도 되지 않고, 스토어에서 내려가면 앱에 주지도 않는다
func TestUpdateRuleReachable(t *testing.T) {
	r := updateRule{MinVersion: "0.2.4", RecommendVersion: "0.2.10", Message: "m"}
	for live, want := range map[string][2]string{
		"0.2.10": {"0.2.4", "0.2.10"},
		"0.2.9":  {"0.2.4", ""}, // 숫자로 견준다: 0.2.9는 0.2.10보다 옛것이다
		"0.2.3":  {"", ""},
		"":       {"", ""}, // 스토어를 읽지 못했다: 막지 않는다
		"새 판":    {"", ""},
	} {
		got := r.reachable(live)
		if got.MinVersion != want[0] || got.RecommendVersion != want[1] || (want == [2]string{} && got.Message != "") {
			t.Errorf("live %q: %+v", live, got)
		}
	}
}

func TestAppUpdateRules(t *testing.T) {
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
	if _, err = db.Exec(ctx, "DELETE FROM app_update_rules"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = db.Exec(ctx, "DELETE FROM app_update_rules") })
	store := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/lookup" {
			w.WriteHeader(503)
			return
		}
		_, _ = w.Write([]byte(`{"results":[{"version":"0.2.5"}]}`))
	}))
	defer store.Close()
	admin := adminTestSession(t, "ops")
	s := New(db)
	b := s.versions
	b.appleURL, b.playURL, b.hubURL = store.URL, store.URL, store.URL
	b.getenv = func(string) string { return "" }
	h := s.Handler()
	do := func(method, path, token, session string, body any) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, path, &buf)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if session != "" {
			req.Header.Set("X-Admin-Session", session)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	rule := func(min, rec string) map[string]any {
		return map[string]any{"minVersion": min, "recommendVersion": rec, "message": "동기화가 바뀌었어요."}
	}
	if code, _ := do("GET", "/admin/app-update", "", "", nil); code != 404 {
		t.Fatalf("no session %d", code)
	}
	if code, _ := do("POST", "/admin/app-update/ios", "", "", rule("0.2.4", "")); code != 404 {
		t.Fatalf("no session save %d", code)
	}
	for _, c := range []struct {
		platform, min, rec string
		code               int
	}{
		{"ios", "0.2.6", "", 400},      // 스토어에 없는 버전
		{"ios", "", "0.3.0", 400},      // 권유도 마찬가지
		{"ios", "0.2", "", 400},        // 모양
		{"ios", "0.2.5", "0.2.5", 400}, // 권유가 최소보다 높지 않다
		{"android", "0.2.4", "", 400},  // 공개된 버전을 모르는 스토어
		{"android", "", "", 204},       // 지우는 것은 언제나 된다
		{"web", "0.2.4", "", 404},
		{"ios", "0.2.4", "0.2.5", 204},
	} {
		if code, out := do("POST", "/admin/app-update/"+c.platform, "", admin, rule(c.min, c.rec)); code != c.code {
			t.Fatalf("%+v: %d %v", c, code, out)
		}
	}
	code, out := do("GET", "/app/version?platform=ios", "", "", nil)
	if code != 200 || out["version"] != "0.2.5" || out["minVersion"] != "0.2.4" || out["recommendVersion"] != "0.2.5" || out["message"] != "동기화가 바뀌었어요." {
		t.Fatalf("app %d %v", code, out)
	}
	if _, out = do("GET", "/app/version?platform=android", "", "", nil); out["minVersion"] != "" || out["message"] != "" {
		t.Fatalf("android %v", out)
	}

	// 기기 버전: 앱이 보낸 것만 적고, 옛 앱의 요청이 지우지 않는다
	_, dev := do("POST", "/auth/device", "", "", nil)
	tok := dev["token"].(string)
	for _, q := range []string{"&v=0.2.4", "", "&v=x"} {
		if code, _ = do("GET", "/popups/next?platform=ios"+q, tok, "", nil); code != 200 {
			t.Fatalf("next %d", code)
		}
	}
	var v string
	if err = db.QueryRow(ctx, "SELECT app_version FROM api_tokens WHERE token_hash=$1", hash(tok)).Scan(&v); err != nil || v != "0.2.4" {
		t.Fatalf("device version %q %v", v, err)
	}
	_, out = do("GET", "/admin/app-update", "", admin, nil)
	ios := out["items"].([]any)[0].(map[string]any)
	if ios["live"] != "0.2.5" || ios["rule"].(map[string]any)["updatedBy"] == "" {
		t.Fatalf("admin %v", ios)
	}
	found := false
	for _, d := range ios["devices"].([]any) {
		found = found || d.(map[string]any)["version"] == "0.2.4" && d.(map[string]any)["devices"].(float64) >= 1
	}
	if !found {
		t.Fatalf("devices %v", ios["devices"])
	}
}
