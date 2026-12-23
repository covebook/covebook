package server

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/oauth2"
	"golang.org/x/oauth2/google"
	"golang.org/x/text/encoding/unicode"
	"golang.org/x/text/transform"
)

// 다운로드 수(2026-12-23 사용자 '관리자 페이지에서도 다운로드 수를 볼 수 있게'). 두 스토어의 보고서를 6시간마다 받아 store_downloads(V47)에 쌓고, 관리자 화면 '다운로드'가 읽는다.
//   - 애플: App Store Connect API의 판매 보고서(하루치 SALES SUMMARY, 압축한 탭 글). 하루는 미국 태평양 시간이고 다음 날 아침(태평양 8시쯤)에 나온다.
//     팀 키가 필요하다(역할은 '판매'면 된다). 결제에 쓰는 인앱 구입 키(IAP_APPLE_KEY_P8)로는 받을 수 없다
//   - 구글: Play Console이 달마다 Cloud Storage에 두는 설치 보고서(CSV, UTF-16). 며칠 늦게 채워진다.
//     결제에 쓰는 서비스 계정(IAP_GOOGLE_KEY_JSON)을 그대로 쓰되, Play Console에서 계정 권한 '앱 정보 보기'(전체)를 줘야 읽힌다
//   - 값(키 · 판매자 번호 · 보관함 이름)은 서버 환경에만 넣는다. 화면에는 빠진 이름만 보인다. 개발 서버에는 넣지 않아 '연결 전'으로 보인다
//   - 두 스토어의 셈이 다르다: 애플은 처음 받은 계정, 구글은 앱을 새로 깐 기기(비공개 테스트로 깐 기기도 들어간다)
const (
	envReportsApple       = "STORE_APPLE_KEY_P8"  // 팀 키(.p8) 내용. 그대로 또는 base64
	envReportsAppleID     = "STORE_APPLE_KEY_ID"  // 그 키의 ID
	envReportsAppleIssuer = "IAP_APPLE_ISSUER_ID" // 발급자 ID. 팀마다 하나라 결제에 넣은 값을 같이 쓴다
	envReportsVendor      = "STORE_APPLE_VENDOR"  // 판매자(공급업체) 번호
	envReportsGoogle      = "IAP_GOOGLE_KEY_JSON" // 결제와 같은 서비스 계정 키
	envReportsBucket      = "STORE_GOOGLE_BUCKET" // Play Console '보고서 다운로드'의 Cloud Storage 주소(pubsite_prod_…)

	appleAppID        = "6835054912" // 앱스토어 주소에 있는 앱 번호
	androidPackage    = "app.covebook"
	downloadsEvery    = 6 * time.Hour
	appleBackDays     = 60 // 처음 이을 때 거슬러 받는 날
	appleSettleDays   = 3  // 이만큼 지나도 보고서가 없으면 받은 사람이 없던 날로 본다
	googleBackMonths  = 3  // 이번 달부터 거슬러 받는 달
	storeReportMax    = 16 << 20
	appleReportsURL   = "https://api.appstoreconnect.apple.com"
	googleReportsURL  = "https://storage.googleapis.com"
	googleReportScope = "https://www.googleapis.com/auth/devstorage.read_only"
)

// 받지 못한 까닭. 화면은 이 글자를 사람 말로 바꿔 보인다. 스토어의 응답 글은 로그에도 남기지 않는다(번호가 들어 있을 수 있다)
const (
	storeKey        = "key"        // 키를 읽지 못했거나 스토어가 받지 않는다
	storePermission = "permission" // 키는 맞는데 보고서를 볼 권한이 없다
	storeReport     = "report"     // 보고서나 그 안의 칸을 찾지 못했다(보관함 이름 · 판매자 번호가 틀림, 모양이 바뀜)
	storeDown       = "down"       // 스토어가 답하지 않는다
)

type storeProblem struct {
	code string
	err  error
}

func (e storeProblem) Error() string { return e.code + ": " + e.err.Error() }

type storeDay struct {
	day       string // yyyy-mm-dd
	downloads int
	again     *int
}

// storeReports는 보고서를 받는 길이다. 시험은 주소와 환경을 바꿔 넣는다
type storeReports struct {
	http             *http.Client
	getenv           func(string) string
	now              func() time.Time
	appleURL, gcsURL string
	mu               sync.Mutex
	problem          map[string]string // 스토어 → 마지막으로 받지 못한 까닭(받았으면 빈 글자)
	synced           map[string]time.Time
}

func newStoreReports() *storeReports {
	return &storeReports{http: &http.Client{Timeout: 30 * time.Second}, getenv: os.Getenv, now: time.Now, appleURL: appleReportsURL, gcsURL: googleReportsURL,
		problem: map[string]string{}, synced: map[string]time.Time{}}
}

var storeEnvs = map[string][]string{
	"apple":  {envReportsApple, envReportsAppleID, envReportsVendor, envReportsAppleIssuer},
	"google": {envReportsBucket, envReportsGoogle},
}

// missing은 아직 넣지 않은 환경 변수 이름이다. 비어 있으면 이어진 것이다
func (d *storeReports) missing(store string) []string {
	out := []string{}
	for _, n := range storeEnvs[store] {
		if strings.TrimSpace(d.getenv(n)) == "" {
			out = append(out, n)
		}
	}
	return out
}

// secretText는 키를 그대로 넣었든 base64로 넣었든, 줄바꿈을 글자 \n으로 넣었든 원래 내용으로 돌려준다
func secretText(v, prefix string) []byte {
	v = strings.TrimSpace(v)
	if strings.HasPrefix(v, prefix) {
		return []byte(v)
	}
	if raw, err := base64.StdEncoding.DecodeString(v); err == nil && strings.HasPrefix(strings.TrimSpace(string(raw)), prefix) {
		return raw
	}
	return nil
}

// appleToken은 App Store Connect API에 낼 짧은 표(ES256 JWT)를 만든다
func (d *storeReports) appleToken() (string, error) {
	// 환경 변수 칸이 한 줄짜리면 붙여 넣을 때 줄바꿈이 사라진다. pem.Decode는 그런 키를 못 읽어서 머리와 꼬리 사이만 골라 읽는다
	_, body, begin := strings.Cut(strings.ReplaceAll(string(secretText(d.getenv(envReportsApple), "-----BEGIN")), `\n`, "\n"), "-----BEGIN PRIVATE KEY-----")
	body, _, end := strings.Cut(body, "-----END PRIVATE KEY-----")
	der, err := base64.StdEncoding.DecodeString(strings.Join(strings.Fields(body), ""))
	if !begin || !end || err != nil {
		return "", errors.New("not a .p8 key")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(der)
	if err != nil {
		return "", errors.New("unreadable .p8 key")
	}
	key, _ := parsed.(*ecdsa.PrivateKey)
	if key == nil || key.Curve != elliptic.P256() {
		return "", errors.New("not a P-256 key")
	}
	enc := func(v any) string { b, _ := json.Marshal(v); return base64.RawURLEncoding.EncodeToString(b) }
	now := d.now().Unix()
	raw := enc(map[string]any{"alg": "ES256", "kid": strings.TrimSpace(d.getenv(envReportsAppleID)), "typ": "JWT"}) + "." +
		enc(map[string]any{"iss": strings.TrimSpace(d.getenv(envReportsAppleIssuer)), "iat": now - 30, "exp": now + 900, "aud": "appstoreconnect-v1"})
	sum := sha256.Sum256([]byte(raw))
	r, s, err := ecdsa.Sign(rand.Reader, key, sum[:])
	if err != nil {
		return "", err
	}
	sig := make([]byte, 64)
	r.FillBytes(sig[:32])
	s.FillBytes(sig[32:])
	return raw + "." + base64.RawURLEncoding.EncodeToString(sig), nil
}

// 미국 태평양 시간. 애플 보고서의 하루다(시간대 자료는 iap.go가 넣은 time/tzdata)
var pacific = func() *time.Location {
	l, err := time.LoadLocation("America/Los_Angeles")
	if err != nil {
		return time.FixedZone("PST", -8*3600)
	}
	return l
}()

// appleFirst는 처음 받은 것, appleAgain은 다시 받은 것의 상품 종류다(App Store Connect 도움말 'Product type identifiers'). 7…은 업데이트, IA…는 앱 안 구매라 세지 않는다
var (
	appleFirst = map[string]bool{"1": true, "1F": true, "1T": true, "F1": true}
	appleAgain = map[string]bool{"3": true, "3F": true, "3T": true, "F3": true}
)

// appleDay는 하루치 보고서를 받는다. 아직 나오지 않은 날이면 nil이다
func (d *storeReports) appleDay(ctx context.Context, token string, day time.Time) (*storeDay, error) {
	date := day.Format("2006-01-02")
	q := url.Values{"filter[frequency]": {"DAILY"}, "filter[reportType]": {"SALES"}, "filter[reportSubType]": {"SUMMARY"},
		"filter[vendorNumber]": {strings.TrimSpace(d.getenv(envReportsVendor))}, "filter[reportDate]": {date}}
	req, err := http.NewRequestWithContext(ctx, "GET", d.appleURL+"/v1/salesReports?"+q.Encode(), nil)
	if err != nil {
		return nil, storeProblem{storeReport, errors.New("bad request")}
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Accept", "application/a-gzip, application/json")
	res, err := d.http.Do(req)
	if err != nil {
		return nil, storeProblem{storeDown, errors.New("apple request failed")}
	}
	defer res.Body.Close()
	body, err := io.ReadAll(io.LimitReader(res.Body, storeReportMax))
	if err != nil {
		return nil, storeProblem{storeDown, errors.New("apple response cut")}
	}
	switch res.StatusCode {
	case 200:
	case 401:
		return nil, storeProblem{storeKey, errors.New("apple status 401")}
	case 403:
		return nil, storeProblem{storePermission, errors.New("apple status 403")}
	case 404: // 받은 사람이 없는 날과 아직 나오지 않은 날이 모두 404다
		zero := 0
		if strings.Contains(strings.ToLower(string(body)), "no sales") || !day.After(d.pacificToday().AddDate(0, 0, -appleSettleDays)) {
			return &storeDay{day: date, again: &zero}, nil
		}
		return nil, nil
	case 400:
		return nil, storeProblem{storeReport, errors.New("apple status 400")}
	default:
		return nil, storeProblem{storeDown, fmt.Errorf("apple status %d", res.StatusCode)}
	}
	first, again, err := parseAppleSales(body)
	if err != nil {
		return nil, storeProblem{storeReport, err}
	}
	return &storeDay{day: date, downloads: first, again: &again}, nil
}

func parseAppleSales(body []byte) (first, again int, err error) {
	if bytes.HasPrefix(body, []byte{0x1f, 0x8b}) {
		zr, err := gzip.NewReader(bytes.NewReader(body))
		if err != nil {
			return 0, 0, errors.New("apple report is not gzip")
		}
		if body, err = io.ReadAll(io.LimitReader(zr, storeReportMax)); err != nil {
			return 0, 0, errors.New("apple report cut")
		}
	}
	rows := strings.Split(strings.ReplaceAll(string(body), "\r", ""), "\n")
	at := columns(strings.Split(rows[0], "\t"))
	kind, ok1 := at["product type identifier"]
	units, ok2 := at["units"]
	app, ok3 := at["apple identifier"]
	if !ok1 || !ok2 || !ok3 {
		return 0, 0, errors.New("apple report columns changed")
	}
	var f, a float64
	for _, line := range rows[1:] {
		c := strings.Split(line, "\t")
		if len(c) <= max(kind, units, app) || strings.TrimSpace(c[app]) != appleAppID {
			continue
		}
		n, err := strconv.ParseFloat(strings.TrimSpace(c[units]), 64)
		if err != nil {
			return 0, 0, errors.New("apple report units unreadable")
		}
		switch k := strings.TrimSpace(c[kind]); {
		case appleFirst[k]:
			f += n
		case appleAgain[k]:
			a += n
		}
	}
	return max(0, int(math.Round(f))), max(0, int(math.Round(a))), nil
}

// columns는 머리글(작은 글자) → 자리다
func columns(head []string) map[string]int {
	at := map[string]int{}
	for i, h := range head {
		at[strings.ToLower(strings.TrimSpace(h))] = i
	}
	return at
}

func (d *storeReports) pacificToday() time.Time {
	y, m, day := d.now().In(pacific).Date()
	return time.Date(y, m, day, 0, 0, 0, 0, time.UTC)
}

// syncApple은 아직 없는 날을 하루씩 받는다. have는 이미 있는 날(값이 0이 아니면 true)이고, 최근의 0인 날은 다시 물어본다. 받은 날마다 save를 부른다
func (d *storeReports) syncApple(ctx context.Context, have map[string]bool, save func([]storeDay) error) error {
	token, err := d.appleToken()
	if err != nil {
		return storeProblem{storeKey, err}
	}
	today := d.pacificToday()
	for n := appleBackDays; n >= 1; n-- {
		day := today.AddDate(0, 0, -n)
		if some, ok := have[day.Format("2006-01-02")]; ok && (some || n > appleSettleDays) {
			continue
		}
		got, err := d.appleDay(ctx, token, day)
		if err != nil {
			return err
		}
		if got == nil {
			continue
		}
		if err = save([]storeDay{*got}); err != nil {
			return err
		}
	}
	return nil
}

// syncGoogle은 이번 달과 앞 두 달의 설치 보고서를 받는다. 구글은 지난 날의 수도 며칠 뒤 고치므로 늘 다시 받는다
func (d *storeReports) syncGoogle(ctx context.Context, save func([]storeDay) error) error {
	cfg, err := google.JWTConfigFromJSON(secretText(d.getenv(envReportsGoogle), "{"), googleReportScope)
	if err != nil {
		return storeProblem{storeKey, errors.New("unreadable service account key")}
	}
	client := cfg.Client(context.WithValue(ctx, oauth2.HTTPClient, d.http))
	client.Timeout = d.http.Timeout
	bucket := strings.Trim(strings.TrimPrefix(strings.TrimSpace(d.getenv(envReportsBucket)), "gs://"), "/")
	bucket, _, _ = strings.Cut(bucket, "/") // 콘솔이 복사해 주는 주소는 뒤에 폴더가 붙어 있다
	base := d.gcsURL + "/storage/v1/b/" + url.PathEscape(bucket) + "/o"
	prefix := "stats/installs/installs_" + androidPackage + "_"
	raw, err := googleGet(ctx, client, base+"?"+url.Values{"prefix": {prefix}, "fields": {"items(name)"}, "maxResults": {"1000"}}.Encode())
	if err != nil {
		return err
	}
	var list struct {
		Items []struct{ Name string }
	}
	if json.Unmarshal(raw, &list) != nil {
		return storeProblem{storeReport, errors.New("google list unreadable")}
	}
	names := map[string]bool{}
	for _, it := range list.Items {
		names[it.Name] = true
	}
	y, m, _ := d.now().In(pacific).Date()
	found := false
	for n := googleBackMonths - 1; n >= 0; n-- {
		month := time.Date(y, m-time.Month(n), 1, 0, 0, 0, 0, time.UTC).Format("200601")
		// 전체 요약(overview)이 없으면 나라별 파일을 날마다 더한다
		name := prefix + month + "_overview.csv"
		if !names[name] {
			if name = prefix + month + "_country.csv"; !names[name] {
				continue
			}
		}
		if raw, err = googleGet(ctx, client, base+"/"+url.PathEscape(name)+"?alt=media"); err != nil {
			return err
		}
		days, err := parseGoogleInstalls(raw)
		if err != nil {
			return storeProblem{storeReport, err}
		}
		found = true
		if err = save(days); err != nil {
			return err
		}
	}
	if !found {
		return storeProblem{storeReport, errors.New("google has no install report yet")}
	}
	return nil
}

func googleGet(ctx context.Context, c *http.Client, u string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", u, nil)
	if err != nil {
		return nil, storeProblem{storeReport, errors.New("bad request")}
	}
	res, err := c.Do(req)
	if err != nil {
		var refused *oauth2.RetrieveError
		if errors.As(err, &refused) {
			return nil, storeProblem{storeKey, errors.New("google refused the service account key")}
		}
		return nil, storeProblem{storeDown, errors.New("google request failed")}
	}
	defer res.Body.Close()
	switch res.StatusCode {
	case 200:
	case 401:
		return nil, storeProblem{storeKey, errors.New("google status 401")}
	case 403:
		return nil, storeProblem{storePermission, errors.New("google status 403")}
	case 400, 404:
		return nil, storeProblem{storeReport, fmt.Errorf("google status %d", res.StatusCode)}
	default:
		return nil, storeProblem{storeDown, fmt.Errorf("google status %d", res.StatusCode)}
	}
	raw, err := io.ReadAll(io.LimitReader(res.Body, storeReportMax))
	if err != nil {
		return nil, storeProblem{storeDown, errors.New("google response cut")}
	}
	return raw, nil
}

// parseGoogleInstalls는 설치 보고서를 읽는다. 처음 깐 기기는 'Daily Device Installs', 다시 깐 것까지는 'Install events'(있을 때)다
func parseGoogleInstalls(raw []byte) ([]storeDay, error) {
	text, _, err := transform.Bytes(unicode.BOMOverride(unicode.UTF8.NewDecoder()), raw)
	if err != nil {
		return nil, errors.New("google report is not text")
	}
	r := csv.NewReader(bytes.NewReader(text))
	r.FieldsPerRecord = -1
	r.LazyQuotes = true
	rows, err := r.ReadAll()
	if err != nil || len(rows) == 0 {
		return nil, errors.New("google report unreadable")
	}
	at := columns(rows[0])
	date, ok1 := at["date"]
	installs, ok2 := at["daily device installs"]
	events, hasEvents := at["install events"]
	if !ok1 || !ok2 {
		return nil, errors.New("google report columns changed")
	}
	out := []storeDay{}
	index := map[string]int{}
	for _, c := range rows[1:] {
		if len(c) <= max(date, installs) {
			continue
		}
		day := strings.TrimSpace(c[date])
		if _, err := time.Parse("2006-01-02", day); err != nil {
			return nil, errors.New("google report date unreadable")
		}
		n, err := strconv.Atoi(strings.TrimSpace(c[installs]))
		if err != nil {
			return nil, errors.New("google report installs unreadable")
		}
		i, ok := index[day]
		if !ok {
			i = len(out)
			index[day] = i
			out = append(out, storeDay{day: day})
		}
		out[i].downloads += max(0, n)
		if hasEvents && len(c) > events {
			if all, err := strconv.Atoi(strings.TrimSpace(c[events])); err == nil {
				more := max(0, all-n)
				if out[i].again != nil {
					more += *out[i].again
				}
				out[i].again = &more
			}
		}
	}
	return out, nil
}

// StartDownloadsWorker는 켠 뒤 곧 한 번, 그 뒤 6시간마다 두 스토어의 보고서를 받는다. 값을 넣지 않은 스토어는 건너뛴다
func (s *Server) StartDownloadsWorker(ctx context.Context) {
	go func() {
		t := time.NewTimer(20 * time.Second)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
			}
			s.syncDownloads(ctx)
			t.Reset(downloadsEvery)
		}
	}()
}

func (s *Server) syncDownloads(ctx context.Context) {
	d := s.reports
	for _, store := range []string{"apple", "google"} {
		if len(d.missing(store)) > 0 {
			continue
		}
		jobCtx, cancel := context.WithTimeout(ctx, 10*time.Minute)
		save := func(days []storeDay) error { return s.saveDownloads(jobCtx, store, days) }
		var err error
		if store == "google" {
			err = d.syncGoogle(jobCtx, save)
		} else {
			var have map[string]bool
			if have, err = s.haveDownloads(jobCtx, store); err == nil {
				err = d.syncApple(jobCtx, have, save)
			}
		}
		cancel()
		if ctx.Err() != nil {
			return
		}
		code := ""
		if err != nil {
			var p storeProblem
			if code = storeDown; errors.As(err, &p) {
				code = p.code
			}
		}
		d.mu.Lock()
		if code == "" {
			d.synced[store] = d.now()
		}
		// 같은 까닭은 한 번만 적는다(6시간마다 같은 줄이 쌓이지 않게)
		if err != nil && code != d.problem[store] {
			log.Printf("store_downloads %s failed: %v", store, err)
		}
		d.problem[store] = code
		d.mu.Unlock()
	}
}

func (s *Server) haveDownloads(ctx context.Context, store string) (map[string]bool, error) {
	rows, err := s.DB.Query(ctx, "SELECT to_char(day, 'YYYY-MM-DD'), downloads + COALESCE(again, 0) > 0 FROM store_downloads WHERE store=$1", store)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	have := map[string]bool{}
	for rows.Next() {
		var day string
		var some bool
		if err := rows.Scan(&day, &some); err != nil {
			return nil, err
		}
		have[day] = some
	}
	return have, rows.Err()
}

func (s *Server) saveDownloads(ctx context.Context, store string, days []storeDay) error {
	for _, d := range days {
		if _, err := s.DB.Exec(ctx, `INSERT INTO store_downloads(store, day, downloads, again) VALUES($1, $2::date, $3, $4)
			ON CONFLICT (store, day) DO UPDATE SET downloads=EXCLUDED.downloads, again=EXCLUDED.again, fetched_at=now()`, store, d.day, d.downloads, d.again); err != nil {
			return err
		}
	}
	return nil
}

type storeState struct {
	Store     string     `json:"store"`
	Connected bool       `json:"connected"`
	Missing   []string   `json:"missing"`  // 아직 넣지 않은 환경 변수 이름
	Problem   string     `json:"problem"`  // 마지막으로 받지 못한 까닭(key, permission, report, down). 받았으면 빈 글자
	SyncedAt  *time.Time `json:"syncedAt"` // 서버를 켠 뒤 마지막으로 받은 때
	Since     *string    `json:"since"`    // 가지고 있는 첫날과 마지막 날(기간과 상관없이)
	Until     *string    `json:"until"`
	Total     int64      `json:"total"` // 가지고 있는 날을 모두 더한 수
	Again     int64      `json:"again"`
}

// adminDownloads는 두 스토어에서 날마다 앱을 받은 수를 준다. GET /admin/downloads?days=30 (7~365, all은 가진 날 전부)
func (s *Server) adminDownloads(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	ctx := r.Context()
	days := 0
	if r.URL.Query().Get("days") != "all" {
		var err error
		if days, err = intParam(r, "days", 30, 7, 365); err != nil {
			return err
		}
	}
	stores := []storeState{}
	first := ""
	for _, name := range []string{"apple", "google"} {
		st := storeState{Store: name, Missing: s.reports.missing(name)}
		st.Connected = len(st.Missing) == 0
		s.reports.mu.Lock()
		st.Problem = s.reports.problem[name]
		if at, ok := s.reports.synced[name]; ok {
			st.SyncedAt = &at
		}
		s.reports.mu.Unlock()
		if err := s.DB.QueryRow(ctx, "SELECT to_char(min(day), 'YYYY-MM-DD'), to_char(max(day), 'YYYY-MM-DD'), COALESCE(sum(downloads), 0), COALESCE(sum(again), 0) FROM store_downloads WHERE store=$1", name).
			Scan(&st.Since, &st.Until, &st.Total, &st.Again); err != nil {
			return err
		}
		if st.Since != nil && (first == "" || *st.Since < first) {
			first = *st.Since
		}
		stores = append(stores, st)
	}
	today := kstMidnight(time.Now())
	from := today.AddDate(0, 0, -29).Format("2006-01-02")
	if days > 0 {
		from = today.AddDate(0, 0, 1-days).Format("2006-01-02")
	} else if first != "" {
		from = first
	}
	// 받은 값이 없는 날도 빈 줄로 준다: 0명과 '아직 안 나옴'을 화면이 나눠 보이게
	rows, err := s.DB.Query(ctx, `SELECT to_char(g.d, 'YYYY-MM-DD'), a.downloads, a.again, p.downloads, p.again
		FROM generate_series($1::date, $2::date, interval '1 day') g(d)
		LEFT JOIN store_downloads a ON a.store='apple' AND a.day=g.d::date
		LEFT JOIN store_downloads p ON p.store='google' AND p.day=g.d::date ORDER BY 1`, from, today.Format("2006-01-02"))
	if err != nil {
		return err
	}
	defer rows.Close()
	type dayRow struct {
		Date        string `json:"date"`
		Apple       *int   `json:"apple"`
		AppleAgain  *int   `json:"appleAgain"`
		Google      *int   `json:"google"`
		GoogleAgain *int   `json:"googleAgain"`
	}
	list := []dayRow{}
	for rows.Next() {
		var d dayRow
		if err := rows.Scan(&d.Date, &d.Apple, &d.AppleAgain, &d.Google, &d.GoogleAgain); err != nil {
			return err
		}
		list = append(list, d)
	}
	if err := rows.Err(); err != nil {
		return err
	}
	var signups int64
	if err := s.DB.QueryRow(ctx, "SELECT count(*) FROM users u WHERE (created_at AT TIME ZONE 'Asia/Seoul')::date >= $1::date AND "+isMember, from).Scan(&signups); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"from": from, "days": list, "stores": stores, "signups": signups})
	return nil
}
