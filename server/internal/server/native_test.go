package server

import (
	"bytes"
	"context"
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"encoding/xml"
	"fmt"
	"html"
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"os"
	"reflect"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 앱 안 로그인(SDK 토큰을 서버가 확인): 카카오 app_id, Google aud·azp, Apple nonce·코드 교환·번들 ID로 연결 끊기, 이메일 저장
func TestNativeLogin(t *testing.T) {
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
	t.Setenv("GOOGLE_CLIENT_ID", "555-web.apps.googleusercontent.com")
	t.Setenv("GOOGLE_CLIENT_SECRET", "secret")
	clientKey, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	der, _ := x509.MarshalPKCS8PrivateKey(clientKey)
	t.Setenv("APPLE_PRIVATE_KEY", string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})))
	t.Setenv("APPLE_CLIENT_ID", "web.services.id")
	t.Setenv("APPLE_TEAM_ID", "TEAM")
	t.Setenv("APPLE_KEY_ID", "KEY")
	t.Setenv("APPLE_TOKEN_ENCRYPTION_KEY", base64.StdEncoding.EncodeToString(make([]byte, 32)))

	key, _ := rsa.GenerateKey(rand.Reader, 2048)
	enc := base64.RawURLEncoding.EncodeToString
	jwks, _ := json.Marshal(map[string]any{"keys": []any{map[string]any{"kty": "RSA", "kid": "k", "use": "sig", "alg": "RS256", "n": enc(key.N.Bytes()), "e": enc(big.NewInt(int64(key.E)).Bytes())}}})
	sign := func(claims map[string]any) string {
		header, _ := json.Marshal(map[string]any{"alg": "RS256", "kid": "k", "typ": "JWT"})
		body, _ := json.Marshal(claims)
		payload := enc(header) + "." + enc(body)
		sum := sha256.Sum256([]byte(payload))
		sig, _ := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, sum[:])
		return payload + "." + enc(sig)
	}
	now := time.Now().Unix()
	stamp := fmt.Sprintf("%d", time.Now().UnixNano())
	kakaoID, kakaoApp := "1"+stamp[len(stamp)-11:], "1234" // 0으로 시작하면 JSON 숫자가 아니다
	appleSub := "apple-native-" + stamp
	appleServerToken := ""
	var revokeClient string
	s := New(db)
	s.HTTP = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		body, code := "", 200
		switch {
		case r.URL.Host == "kapi.kakao.com" && r.URL.Path == "/v1/user/access_token_info":
			body = `{"id":` + kakaoID + `,"expires_in":3600,"app_id":` + kakaoApp + `}`
		case r.URL.Host == "kapi.kakao.com" && r.URL.Path == "/v2/user/me":
			body = `{"id":` + kakaoID + `,"kakao_account":{"profile":{"nickname":"카카오 독자"},"email":"Reader@Kakao.test","is_email_valid":true,"is_email_verified":true}}`
		case r.URL.Host == "kapi.kakao.com" && r.URL.Path == "/v1/user/unlink":
			body = `{"id":` + kakaoID + `}`
		case r.URL.Host == "www.googleapis.com", r.URL.Path == "/auth/keys":
			body = string(jwks)
		case r.URL.Path == "/auth/token":
			_ = r.ParseForm()
			if r.Form.Get("client_id") != "app.covebook" || r.Form.Get("redirect_uri") != "" {
				code = 400
			}
			b, _ := json.Marshal(map[string]any{"refresh_token": "refresh-native", "access_token": "a", "token_type": "Bearer", "id_token": appleServerToken})
			body = string(b)
		case r.URL.Path == "/auth/revoke":
			_ = r.ParseForm()
			revokeClient = r.Form.Get("client_id")
		default:
			t.Fatalf("unexpected request %s", r.URL)
		}
		return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{"Content-Type": []string{"application/json"}}}, nil
	})}
	h := s.Handler()
	req := func(method, path, token string, body any) *httptest.ResponseRecorder {
		t.Helper()
		b, _ := json.Marshal(body)
		r := httptest.NewRequest(method, path, bytes.NewReader(b))
		if token != "" {
			r.Header.Set("Authorization", "Bearer "+token)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	parse := func(w *httptest.ResponseRecorder) map[string]any {
		var v map[string]any
		if e := json.Unmarshal(w.Body.Bytes(), &v); e != nil {
			t.Fatalf("response %s", w.Body)
		}
		return v
	}
	account := func() string {
		w := req("POST", "/auth/device", "", nil)
		if w.Code != 201 {
			t.Fatal(w.Body)
		}
		return parse(w)["token"].(string)
	}
	if p := parse(req("GET", "/auth/providers", "", nil)); p["native"] != true {
		t.Fatalf("providers must announce native login: %v", p)
	}

	// 카카오: 다른 앱의 토큰은 거절, 우리 앱 토큰은 연결 + 이메일
	first := account()
	if w := req("POST", "/auth/kakao/native", first, map[string]string{"accessToken": "t"}); w.Code != 426 {
		t.Fatalf("old client accepted %d", w.Code)
	}
	kakaoApp = "9999"
	if w := req("POST", "/auth/kakao/native", first, map[string]string{"accessToken": "t", "accountLifecycle": "1"}); w.Code != 401 {
		t.Fatalf("foreign app token accepted %d %s", w.Code, w.Body)
	}
	kakaoApp = "1234"
	w := req("POST", "/auth/kakao/native", first, map[string]string{"accessToken": "t", "accountLifecycle": "1"})
	if w.Code != 200 || parse(w)["switched"] != false || parse(w)["nickname"] != "카카오 독자" {
		t.Fatalf("kakao native %d %s", w.Code, w.Body)
	}
	first = parse(w)["token"].(string)

	// Google: aud는 웹 클라이언트, azp는 같은 프로젝트(555-)의 Android 클라이언트
	googleToken := func(azp string) string {
		return sign(map[string]any{"iss": "https://accounts.google.com", "sub": "g-" + stamp, "aud": "555-web.apps.googleusercontent.com", "azp": azp, "iat": now, "exp": now + 3600, "email": "reader@gmail.test", "email_verified": true, "name": "구글 독자"})
	}
	if w = req("POST", "/auth/google/native", first, map[string]string{"idToken": googleToken("777-other.apps.googleusercontent.com"), "accountLifecycle": "1"}); w.Code != 401 {
		t.Fatalf("other project azp accepted %d", w.Code)
	}
	if w = req("POST", "/auth/google/native", first, map[string]string{"idToken": "not-a-jwt", "accountLifecycle": "1"}); w.Code != 401 {
		t.Fatalf("garbage token accepted %d", w.Code)
	}
	w = req("POST", "/auth/google/native", first, map[string]string{"idToken": googleToken("555-android.apps.googleusercontent.com"), "accountLifecycle": "1"})
	if w.Code != 200 || parse(w)["switched"] != false {
		t.Fatalf("google native %d %s", w.Code, w.Body)
	}
	first = parse(w)["token"].(string)

	// Apple(iOS): 기기 토큰의 nonce가 맞아야 하고, 코드는 번들 ID 클라이언트로 교환한다
	appleToken := func(nonce string) string {
		return sign(map[string]any{"iss": "https://appleid.apple.com", "sub": appleSub, "aud": "app.covebook", "iat": now, "exp": now + 600, "nonce": nonce, "email": "abc@privaterelay.appleid.com", "email_verified": "true"})
	}
	appleServerToken = appleToken("")
	if w = req("POST", "/auth/apple/native", first, map[string]string{"idToken": appleToken("n1"), "authorizationCode": "c", "nonce": "n2", "accountLifecycle": "1"}); w.Code != 401 {
		t.Fatalf("wrong nonce accepted %d", w.Code)
	}
	w = req("POST", "/auth/apple/native", first, map[string]string{"idToken": appleToken("n1"), "authorizationCode": "c", "nonce": "n1", "name": "애플 독자", "accountLifecycle": "1"})
	if w.Code != 200 || parse(w)["switched"] != false || parse(w)["nickname"] != "애플 독자" {
		t.Fatalf("apple native %d %s", w.Code, w.Body)
	}
	first = parse(w)["token"].(string)

	me := parse(req("GET", "/me", first, nil))
	emails, _ := me["emails"].(map[string]any)
	if me["kakao"] != true || me["google"] != true || me["apple"] != true || emails["kakao"] != "reader@kakao.test" || emails["google"] != "reader@gmail.test" || emails["apple"] != "abc@privaterelay.appleid.com" {
		t.Fatalf("me %v", me)
	}

	// 다른 기기에서 같은 카카오로 로그인하면 그 계정으로 바뀐다
	second := account()
	w = req("POST", "/auth/kakao/native", second, map[string]string{"accessToken": "t", "accountLifecycle": "1"})
	if w.Code != 200 || parse(w)["switched"] != true {
		t.Fatalf("switch %d %s", w.Code, w.Body)
	}
	if w = req("GET", "/me", second, nil); w.Code != 401 {
		t.Fatalf("old device token still valid %d", w.Code)
	}

	// 회원탈퇴: 앱 안에서 받은 Apple 토큰은 번들 ID로 끊는다
	if w = req("DELETE", "/me", first, map[string]string{"confirmation": "DELETE"}); w.Code != 202 {
		t.Fatalf("delete %d %s", w.Code, w.Body)
	}
	if err = s.processDeletionJobs(ctx); err != nil {
		t.Fatal(err)
	}
	if revokeClient != "app.covebook" {
		t.Fatalf("apple revoke client %q", revokeClient)
	}
}

// 검색 설정: 사이트맵의 페이지는 모두 열리고, 두 소개 페이지는 운영 주소를 대표 주소로 가리키며, 공유 그림이 있다.
// 구조화 데이터의 질문과 답은 화면의 '자주 묻는 질문'과 같아야 한다. 개발 서버만 검색을 막는다
func TestSearchSettings(t *testing.T) {
	const base = "https://covebook.kodeploy.com"
	h := New(nil).Handler()
	get := func(path string) *httptest.ResponseRecorder {
		t.Helper()
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", path, nil))
		if w.Code != 200 {
			t.Fatalf("%s %d", path, w.Code)
		}
		return w
	}
	t.Setenv("APP_ENV", "")
	if !strings.Contains(get("/robots.txt").Body.String(), "Sitemap: "+base+"/sitemap.xml") {
		t.Fatal("robots.txt has no sitemap")
	}
	var urls struct {
		Loc []string `xml:"url>loc"`
	}
	if err := xml.Unmarshal(get("/sitemap.xml").Body.Bytes(), &urls); err != nil || len(urls.Loc) < 2 {
		t.Fatalf("sitemap %v %v", urls.Loc, err)
	}
	links := append([]string{}, urls.Loc...)
	for _, m := range regexp.MustCompile(`\]\((`+regexp.QuoteMeta(base)+`[^)]*)\)`).FindAllStringSubmatch(get("/llms.txt").Body.String(), -1) {
		links = append(links, m[1])
	}
	for _, u := range links {
		if get(strings.TrimPrefix(u, base)).Header().Get("X-Robots-Tag") != "" {
			t.Fatalf("%s is hidden from search", u)
		}
	}
	for _, path := range []string{"/", "/story"} {
		body := get(path).Body.String()
		if !strings.Contains(body, `<link rel="canonical" href="`+base+path+`">`) || !strings.Contains(body, `<meta property="og:url" content="`+base+path+`">`) {
			t.Fatalf("%s has no canonical address", path)
		}
		img := regexp.MustCompile(`property="og:image" content="` + base + `([^"]+)"`).FindStringSubmatch(body)
		if img == nil || !strings.HasPrefix(get(img[1]).Header().Get("Content-Type"), "image/") {
			t.Fatalf("%s share image %v", path, img)
		}
	}

	home := get("/").Body.String()
	ld := regexp.MustCompile(`(?s)<script type="application/ld\+json">(.*?)</script>`).FindStringSubmatch(home)
	if ld == nil {
		t.Fatal("no structured data")
	}
	var data struct {
		Graph []struct {
			Type       string `json:"@type"`
			MainEntity []struct {
				Name           string
				AcceptedAnswer struct{ Text string }
			}
		} `json:"@graph"`
	}
	if err := json.Unmarshal([]byte(ld[1]), &data); err != nil {
		t.Fatal(err)
	}
	var said, shown [][2]string
	for _, g := range data.Graph {
		for _, q := range g.MainEntity {
			said = append(said, [2]string{q.Name, q.AcceptedAnswer.Text})
		}
	}
	tags := regexp.MustCompile(`<[^>]+>`)
	for _, m := range regexp.MustCompile(`(?s)<details><summary>(.*?)</summary><p>(.*?)</p></details>`).FindAllStringSubmatch(home, -1) {
		shown = append(shown, [2]string{m[1], html.UnescapeString(tags.ReplaceAllString(m[2], ""))})
	}
	if len(shown) == 0 || !reflect.DeepEqual(said, shown) {
		t.Fatalf("structured FAQ differs from the page:\n%v\n%v", said, shown)
	}

	t.Setenv("APP_ENV", "dev")
	if get("/").Header().Get("X-Robots-Tag") != "noindex" {
		t.Fatal("dev server can be indexed")
	}
}

// 소개 홈페이지·개인정보 처리방침(Google 브랜딩 인증용)·계정 삭제 안내(Google Play 계정 삭제 링크)·이용약관(애플 3.1.2)은 DB 없이 열린다
func TestSitePages(t *testing.T) {
	h := New(nil).Handler()
	for path, want := range map[string]string{"/": "책장한켠", "/privacy": "개인정보 처리방침", "/delete-account": "앱에서 삭제하기", "/terms": "제1조 (목적)", "/icon.png": "\x89PNG"} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", path, nil))
		if w.Code != 200 || !strings.Contains(w.Body.String(), want) {
			t.Fatalf("%s %d", path, w.Code)
		}
	}
	// 홈페이지가 부르는 그림은 모두 있어야 하고, 그림이 아닌 파일은 이 경로로 나가지 않는다
	home := httptest.NewRecorder()
	h.ServeHTTP(home, httptest.NewRequest("GET", "/", nil))
	imgs := regexp.MustCompile(`/img/[a-z0-9.-]+`).FindAllString(home.Body.String(), -1)
	if len(imgs) == 0 {
		t.Fatalf("home has no images")
	}
	for _, path := range imgs {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", path, nil))
		if w.Code != 200 || !strings.HasPrefix(w.Header().Get("Content-Type"), "image/") {
			t.Fatalf("%s %d %s", path, w.Code, w.Header().Get("Content-Type"))
		}
	}
	// 스크롤 소개 페이지(/story)가 부르는 그림·영상·글꼴도 모두 있어야 한다
	story := httptest.NewRecorder()
	h.ServeHTTP(story, httptest.NewRequest("GET", "/story", nil))
	if story.Code != 200 || !strings.Contains(story.Body.String(), "나만의 책장") {
		t.Fatalf("/story %d", story.Code)
	}
	files := regexp.MustCompile(`/(?:img|media|admin/font)/[a-z0-9.-]+`).FindAllString(story.Body.String(), -1)
	if len(files) < 20 {
		t.Fatalf("story uses %d files", len(files))
	}
	for _, path := range files {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", path, nil))
		if w.Code != 200 {
			t.Fatalf("story %s %d", path, w.Code)
		}
	}
	for _, path := range []string{"/img/nope.png", "/img/index.html", "/img/..%2Findex.html"} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", path, nil))
		if w.Code == 200 {
			t.Fatalf("%s should not be served", path)
		}
	}
	// 시연 영상: 전체(200)와 구간(206, 아이폰 Safari가 요구한다). 홈페이지가 부르는 주소와 같아야 한다
	if !strings.Contains(home.Body.String(), `data-src="/media/shelf-demo.mp4"`) {
		t.Fatal("home does not use the demo video")
	}
	for _, c := range []struct {
		rng          string
		code, length int
	}{{"", 200, 0}, {"bytes=0-1", 206, 2}, {"bytes=100-199", 206, 100}} {
		r := httptest.NewRequest("GET", "/media/shelf-demo.mp4", nil)
		if c.rng != "" {
			r.Header.Set("Range", c.rng)
		}
		v := httptest.NewRecorder()
		h.ServeHTTP(v, r)
		if v.Code != c.code || v.Header().Get("Content-Type") != "video/mp4" || v.Header().Get("Accept-Ranges") != "bytes" || (c.length > 0 && v.Body.Len() != c.length) {
			t.Fatalf("demo video %q: %d %v %d bytes", c.rng, v.Code, v.Header(), v.Body.Len())
		}
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("GET", "/nope", nil))
	if w.Code != 404 {
		t.Fatalf("unknown path %d", w.Code)
	}
}
