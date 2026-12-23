package server

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
	"unicode/utf16"
)

const appleSalesHead = "Provider\tProvider Country\tSKU\tDeveloper\tTitle\tVersion\tProduct Type Identifier\tUnits\tDeveloper Proceeds\tBegin Date\tEnd Date\tCustomer Currency\tCountry Code\tCurrency of Proceeds\tApple Identifier\n"

func appleSalesRow(kind, units, app string) string {
	return "APPLE\tUS\tsku\tdev\ttitle\t0.2.2\t" + kind + "\t" + units + "\t0\t12/21/2026\t12/21/2026\tKRW\tKR\tKRW\t" + app + "\n"
}

func gzipped(text string) []byte {
	var b bytes.Buffer
	z := gzip.NewWriter(&b)
	_, _ = z.Write([]byte(text))
	_ = z.Close()
	return b.Bytes()
}

func utf16le(text string) []byte {
	b := []byte{0xff, 0xfe}
	for _, u := range utf16.Encode([]rune(text)) {
		b = append(b, byte(u), byte(u>>8))
	}
	return b
}

func TestParseStoreReports(t *testing.T) {
	// 처음 받음(1F · 1)과 다시 받음(3F)만 세고, 업데이트(7F) · 앱 안 구매(IAY) · 다른 앱은 세지 않는다
	text := appleSalesHead + appleSalesRow("1F", "2.00", appleAppID) + appleSalesRow("1", "1", appleAppID) + appleSalesRow("3F", "4", appleAppID) +
		appleSalesRow("7F", "9", appleAppID) + appleSalesRow("IAY", "5", "111") + appleSalesRow("1F", "7", "222")
	for _, body := range [][]byte{gzipped(text), []byte(text)} {
		if first, again, err := parseAppleSales(body); err != nil || first != 3 || again != 4 {
			t.Fatalf("apple %d %d %v", first, again, err)
		}
	}
	if _, _, err := parseAppleSales([]byte("Units\tOther\n1\t2\n")); err == nil {
		t.Fatal("changed columns must fail")
	}

	overview := "Date,Package Name,Daily Device Installs,Daily Device Uninstalls,Total User Installs,Daily User Installs,Install events\n" +
		"2026-12-20,app.covebook,2,0,5,1,3\n2026-12-21,app.covebook,3,1,8,2,3\n"
	days, err := parseGoogleInstalls(utf16le(overview))
	if err != nil || len(days) != 2 || days[0].day != "2026-12-20" || days[0].downloads != 2 || *days[0].again != 1 || days[1].downloads != 3 || *days[1].again != 0 {
		t.Fatalf("google overview %+v %v", days, err)
	}
	// 나라별 파일은 같은 날의 줄을 더하고, 다시 깐 수가 없는 모양이면 모른다고 둔다
	days, err = parseGoogleInstalls([]byte("Date,Package Name,Country,Daily Device Installs\n2026-12-21,app.covebook,KR,1\n2026-12-21,app.covebook,US,2\n"))
	if err != nil || len(days) != 1 || days[0].downloads != 3 || days[0].again != nil {
		t.Fatalf("google country %+v %v", days, err)
	}
	if _, err = parseGoogleInstalls([]byte("<html>")); err == nil {
		t.Fatal("not a report must fail")
	}
}

// fakeStores는 두 스토어의 보고서 서버 흉내다. 애플 표의 서명과 묻는 값, 구글의 범위를 확인한다
type fakeStores struct {
	*httptest.Server
	appleStatus, gcsStatus int
	asked                  map[string]int // 애플에 물은 날 → 번
}

func newFakeStores(t *testing.T, pub *ecdsa.PublicKey) *fakeStores {
	f := &fakeStores{asked: map[string]int{}}
	f.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/v1/salesReports":
			parts := strings.Split(strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer "), ".")
			sig, _ := base64.RawURLEncoding.DecodeString(parts[len(parts)-1])
			sum := sha256.Sum256([]byte(strings.Join(parts[:len(parts)-1], ".")))
			if len(sig) != 64 || !ecdsa.Verify(pub, sum[:], new(big.Int).SetBytes(sig[:32]), new(big.Int).SetBytes(sig[32:])) {
				w.WriteHeader(401)
				return
			}
			claims := map[string]any{}
			raw, _ := base64.RawURLEncoding.DecodeString(parts[1])
			_ = json.Unmarshal(raw, &claims)
			q := r.URL.Query()
			if claims["aud"] != "appstoreconnect-v1" || claims["iss"] != "issuer" || q.Get("filter[vendorNumber]") != "12345678" || q.Get("filter[frequency]") != "DAILY" || q.Get("filter[reportType]") != "SALES" || q.Get("filter[reportSubType]") != "SUMMARY" {
				t.Errorf("apple request %v %v", claims, q)
			}
			if f.appleStatus != 0 {
				w.WriteHeader(f.appleStatus)
				return
			}
			day := q.Get("filter[reportDate]")
			f.asked[day]++
			switch day {
			case "2026-12-21":
				_, _ = w.Write(gzipped(appleSalesHead + appleSalesRow("1F", "2", appleAppID)))
			case "2026-12-22": // 아직 나오지 않은 날
				w.WriteHeader(404)
				_, _ = w.Write([]byte(`{"errors":[{"status":"404","code":"NOT_FOUND","detail":"Report is not available yet."}]}`))
			default:
				w.WriteHeader(404)
				_, _ = w.Write([]byte(`{"errors":[{"status":"404","code":"NOT_FOUND","detail":"There were no sales for the date specified."}]}`))
			}
		case r.URL.Path == "/token":
			writeJSON(w, 200, map[string]any{"access_token": "at", "token_type": "Bearer", "expires_in": 3600})
		case r.Header.Get("Authorization") != "Bearer at":
			w.WriteHeader(401)
		case f.gcsStatus != 0:
			w.WriteHeader(f.gcsStatus)
		case r.URL.Path == "/storage/v1/b/pubsite_test/o":
			writeJSON(w, 200, map[string]any{"items": []map[string]string{{"name": "stats/installs/installs_app.covebook_202612_country.csv"}, {"name": "stats/installs/installs_app.covebook_202612_overview.csv"}, {"name": "stats/installs/installs_app.covebook_202611_country.csv"}}})
		case r.URL.Path == "/storage/v1/b/pubsite_test/o/stats/installs/installs_app.covebook_202612_overview.csv" && strings.Contains(r.URL.EscapedPath(), "%2F") && r.URL.Query().Get("alt") == "media":
			_, _ = w.Write(utf16le("Date,Package Name,Daily Device Installs,Install events\n2026-12-20,app.covebook,2,2\n2026-12-21,app.covebook,3,4\n"))
		case r.URL.Path == "/storage/v1/b/pubsite_test/o/stats/installs/installs_app.covebook_202611_country.csv":
			_, _ = w.Write(utf16le("Date,Package Name,Country,Daily Device Installs\n2026-11-30,app.covebook,KR,1\n"))
		default:
			t.Errorf("unexpected %s", r.URL)
			w.WriteHeader(404)
		}
	}))
	t.Cleanup(f.Close)
	return f
}

func testReports(t *testing.T) (*storeReports, *fakeStores, map[string]string) {
	t.Helper()
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	der, _ := x509.MarshalPKCS8PrivateKey(key)
	p8 := string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}))
	f := newFakeStores(t, &key.PublicKey)
	rk, _ := rsa.GenerateKey(rand.Reader, 2048)
	rder, _ := x509.MarshalPKCS8PrivateKey(rk)
	sa, _ := json.Marshal(map[string]string{"type": "service_account", "client_email": "s@test", "private_key_id": "k", "private_key": string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: rder})), "token_uri": f.URL + "/token"})
	env := map[string]string{envReportsApple: base64.StdEncoding.EncodeToString([]byte(p8)), envReportsAppleID: "KEYID", envReportsAppleIssuer: "issuer", envReportsVendor: "12345678",
		envReportsGoogle: string(sa), envReportsBucket: "gs://pubsite_test/stats/installs/"}
	d := newStoreReports()
	d.getenv = func(k string) string { return env[k] }
	d.now = func() time.Time { return time.Date(2026, 12, 23, 9, 0, 0, 0, pacific) }
	d.appleURL, d.gcsURL = f.URL, f.URL
	return d, f, env
}

func TestStoreReportsProblems(t *testing.T) {
	ctx := context.Background()
	d, f, env := testReports(t)
	none := func([]storeDay) error { return nil }
	code := func(err error) string {
		var p storeProblem
		if !errors.As(err, &p) {
			return ""
		}
		for _, secret := range []string{"12345678", "pubsite_test", "PRIVATE", f.URL} { // 까닭 글에 값이 섞이지 않는다(로그에 남는다)
			if strings.Contains(err.Error(), secret) {
				t.Errorf("leaks %s: %v", secret, err)
			}
		}
		return p.code
	}
	for status, want := range map[int]string{401: storeKey, 403: storePermission, 400: storeReport, 500: storeDown, 429: storeDown} {
		f.appleStatus, f.gcsStatus = status, status
		if got := code(d.syncApple(ctx, nil, none)); got != want {
			t.Errorf("apple %d %q", status, got)
		}
		if got := code(d.syncGoogle(ctx, none)); got != want {
			t.Errorf("google %d %q", status, got)
		}
	}
	env[envReportsApple], env[envReportsGoogle] = "nope", "{}"
	if code(d.syncApple(ctx, nil, none)) != storeKey || code(d.syncGoogle(ctx, none)) != storeKey {
		t.Error("broken keys")
	}
	env[envReportsApple], env[envReportsVendor] = "", " "
	if got := d.missing("apple"); len(got) != 2 || got[0] != envReportsApple || got[1] != envReportsVendor {
		t.Errorf("missing %v", got)
	}
}

// 한 줄짜리 입력 칸에 붙여 줄바꿈이 사라진 키도 읽는다
func TestAppleKeyPasteForms(t *testing.T) {
	d, _, env := testReports(t)
	raw, err := base64.StdEncoding.DecodeString(env[envReportsApple])
	if err != nil {
		t.Fatal(err)
	}
	p8 := string(raw)
	for name, v := range map[string]string{
		"그대로": p8, "윈도우 줄바꿈": strings.ReplaceAll(p8, "\n", "\r\n"), "줄바꿈 없음": strings.ReplaceAll(p8, "\n", ""),
		"줄바꿈이 빈칸": strings.ReplaceAll(p8, "\n", " "), "줄바꿈이 글자": strings.ReplaceAll(p8, "\n", `\n`), "base64": env[envReportsApple],
	} {
		env[envReportsApple] = v
		if _, err := d.appleToken(); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
	env[envReportsApple] = strings.ReplaceAll(p8, "-----END PRIVATE KEY-----", "")
	if _, err := d.appleToken(); err == nil {
		t.Error("꼬리가 잘린 키를 받았다")
	}
}

func TestAdminDownloads(t *testing.T) {
	db, ctx := auditTestDB(t)
	resetAdminLogin()
	t.Cleanup(resetAdminLogin)
	sess := adminTestSession(t, "ops")
	if _, err := db.Exec(ctx, "DELETE FROM store_downloads"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = db.Exec(context.Background(), "DELETE FROM store_downloads") })
	s := New(db)
	d, f, env := testReports(t)
	s.reports = d
	h := s.Handler()
	call := func(q string, admin bool) (int, map[string]any) {
		req := httptest.NewRequest("GET", "/admin/downloads"+q, nil)
		if admin {
			req.Header.Set("X-Admin-Session", sess)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	store := func(out map[string]any, i int) map[string]any { return out["stores"].([]any)[i].(map[string]any) }
	if code, _ := call("", false); code != 404 {
		t.Fatalf("without login %d", code)
	}
	for _, q := range []string{"?days=6", "?days=366", "?days=x"} {
		if code, _ := call(q, true); code != 400 {
			t.Fatalf("%s %d", q, code)
		}
	}
	// 값을 넣지 않은 스토어는 부르지 않고 빠진 이름을 준다
	bucket := env[envReportsBucket]
	env[envReportsBucket] = ""
	f.appleStatus = 403
	s.syncDownloads(ctx)
	code, out := call("", true)
	if code != 200 || len(out["days"].([]any)) != 30 || store(out, 0)["problem"] != storePermission || store(out, 0)["until"] != nil || store(out, 1)["connected"] != false || store(out, 1)["missing"].([]any)[0] != envReportsBucket {
		t.Fatalf("not connected %d %v", code, out["stores"])
	}
	// 받으면 쌓인다. 보고서가 없는 날은 0, 아직 나오지 않은 어제는 비워 둔다
	env[envReportsBucket], f.appleStatus = bucket, 0
	s.syncDownloads(ctx)
	_, out = call("?days=all", true)
	a, g := store(out, 0), store(out, 1)
	if a["problem"] != "" || a["total"].(float64) != 2 || a["until"] != "2026-12-21" || a["since"] != "2026-10-24" || a["syncedAt"] == nil {
		t.Fatalf("apple %v", a)
	}
	if g["problem"] != "" || g["total"].(float64) != 6 || g["again"].(float64) != 1 || g["since"] != "2026-11-30" || g["until"] != "2026-12-21" {
		t.Fatalf("google %v", g)
	}
	found := 0
	for _, x := range out["days"].([]any) {
		r := x.(map[string]any)
		switch r["date"] {
		case "2026-12-21":
			if r["apple"].(float64) != 2 || r["google"].(float64) != 3 || r["googleAgain"].(float64) != 1 {
				t.Fatalf("day %v", r)
			}
			found++
		case "2026-12-22":
			if r["apple"] != nil || r["google"] != nil {
				t.Fatalf("not yet %v", r)
			}
			found++
		}
	}
	if out["from"] != "2026-10-24" || found != 2 {
		t.Fatalf("days from %v found %d", out["from"], found)
	}
	// 다시 받을 때는 없는 날과 최근의 0인 날만 묻는다. 값은 겹쳐 쌓이지 않는다
	f.asked = map[string]int{}
	s.syncDownloads(ctx)
	if len(f.asked) != 2 || f.asked["2026-12-22"] != 1 || f.asked["2026-12-20"] != 1 {
		t.Fatalf("asked again %v", f.asked)
	}
	if _, out = call("?days=all", true); store(out, 0)["total"].(float64) != 2 || store(out, 1)["total"].(float64) != 6 {
		t.Fatalf("doubled %v", out["stores"])
	}
}
