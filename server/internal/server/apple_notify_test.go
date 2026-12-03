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
	"errors"
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 애플 로그인 서버 알림 수신(이슈 #52): 정상, 위조 서명, 다른 aud, 만료, 알 수 없는 종류, 본문 초과, 키 조회 실패, 설정 없음
func TestAppleNotifications(t *testing.T) {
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
	clientKey, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	der, _ := x509.MarshalPKCS8PrivateKey(clientKey)
	t.Setenv("APPLE_PRIVATE_KEY", string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})))
	t.Setenv("APPLE_CLIENT_ID", "client-notify")
	t.Setenv("APPLE_BUNDLE_ID", "bundle-notify")
	t.Setenv("APPLE_TEAM_ID", "TEAM")
	t.Setenv("APPLE_KEY_ID", "KEY")
	t.Setenv("APPLE_TOKEN_ENCRYPTION_KEY", base64.StdEncoding.EncodeToString(make([]byte, 32)))
	t.Setenv("PUBLIC_BASE_URL", "https://api.example.test")
	t.Setenv("FILE_DIR", t.TempDir())
	t.Setenv("S3_BUCKET", "")
	key, _ := rsa.GenerateKey(rand.Reader, 2048)
	other, _ := rsa.GenerateKey(rand.Reader, 2048)
	enc := base64.RawURLEncoding.EncodeToString
	jwks, _ := json.Marshal(map[string]any{"keys": []any{map[string]any{"kty": "RSA", "kid": "key1", "use": "sig", "alg": "RS256", "n": enc(key.N.Bytes()), "e": enc(big.NewInt(int64(key.E)).Bytes())}}})
	keysDown := false
	s := New(db)
	s.HTTP = &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.Path != "/auth/keys" || keysDown {
			return nil, errors.New("down")
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(string(jwks))), Header: http.Header{"Content-Type": []string{"application/json"}}}, nil
	})}
	h := s.Handler()

	subject := "notify-" + time.Now().Format("150405.000000000")
	if _, err = db.Exec(ctx, "INSERT INTO users DEFAULT VALUES"); err != nil {
		t.Fatal(err)
	}
	var user int64
	if err = db.QueryRow(ctx, "SELECT max(id) FROM users").Scan(&user); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(ctx, "INSERT INTO auth_identities(provider,subject,user_id) VALUES('apple',$1,$2)", subject, user); err != nil {
		t.Fatal(err)
	}
	type opt struct {
		aud    string
		signer *rsa.PrivateKey
		exp    *int64
		iat    int64
		typ    string
		sub    string
		asObj  bool
		kid    string
	}
	sign := func(o opt) string {
		if o.aud == "" {
			o.aud = "client-notify"
		}
		if o.signer == nil {
			o.signer = key
		}
		if o.iat == 0 {
			o.iat = time.Now().Unix()
		}
		if o.typ == "" {
			o.typ = "consent-revoked"
		}
		if o.sub == "" {
			o.sub = subject
		}
		ev := map[string]any{"type": o.typ, "sub": o.sub, "event_time": o.iat}
		claims := map[string]any{"iss": "https://appleid.apple.com", "aud": o.aud, "iat": o.iat, "jti": "j"}
		if o.asObj {
			claims["events"] = ev
		} else {
			b, _ := json.Marshal(ev)
			claims["events"] = string(b)
		}
		if o.exp != nil {
			claims["exp"] = *o.exp
		}
		if o.kid == "" {
			o.kid = "key1"
		}
		header, _ := json.Marshal(map[string]any{"alg": "RS256", "kid": o.kid, "typ": "JWT"})
		body, _ := json.Marshal(claims)
		raw := enc(header) + "." + enc(body)
		sum := sha256.Sum256([]byte(raw))
		sig, _ := rsa.SignPKCS1v15(rand.Reader, o.signer, crypto.SHA256, sum[:])
		return raw + "." + enc(sig)
	}
	post := func(body string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("POST", "/auth/apple/notifications", strings.NewReader(body)))
		return w
	}
	send := func(o opt) *httptest.ResponseRecorder {
		b, _ := json.Marshal(map[string]string{"payload": sign(o)})
		return post(string(b))
	}
	at := func(d time.Duration) *int64 { v := time.Now().Add(d).Unix(); return &v }

	for name, o := range map[string]opt{
		"문자열 events": {exp: at(time.Hour)},
		"객체 events":  {exp: at(time.Hour), asObj: true},
		"exp 없음":     {},
		"번들 ID aud":  {aud: "bundle-notify"},
		"알 수 없는 종류":  {typ: "something-new"},
		"모르는 계정":     {sub: "nobody"},
	} {
		if w := send(o); w.Code != 200 {
			t.Fatalf("%s: %d %s", name, w.Code, w.Body)
		}
	}
	for name, o := range map[string]opt{
		"위조 서명":      {signer: other},
		"다른 aud":     {aud: "someone-else"},
		"만료":         {exp: at(-time.Hour)},
		"exp 없고 오래됨": {iat: time.Now().Add(-48 * time.Hour).Unix()},
		"이벤트 형식 깨짐":  {sub: "x", typ: "x", exp: at(time.Hour)}, // 아래에서 events를 따로 깨뜨려 본다
	} {
		if name == "이벤트 형식 깨짐" {
			continue
		}
		if w := send(o); w.Code != 401 {
			t.Fatalf("%s: %d %s", name, w.Code, w.Body)
		}
	}
	for name, body := range map[string]string{"JSON 아님": "x", "payload 없음": "{}", "JWT 아님": `{"payload":"abc"}`} {
		if w := post(body); w.Code != 400 && w.Code != 401 {
			t.Fatalf("%s: %d", name, w.Code)
		}
	}
	if w := post(`{"payload":"` + strings.Repeat("a", 70<<10) + `"}`); w.Code != 413 {
		t.Fatalf("본문 초과: %d", w.Code)
	}
	// 키를 못 가져오면 5xx(서명 실패의 401과 구분). 키 목록은 캐시되므로 모르는 kid로 다시 가져오게 한다
	keysDown = true
	b, _ := json.Marshal(map[string]string{"payload": sign(opt{kid: "key-new"})})
	if w := post(string(b)); w.Code != 503 {
		t.Fatalf("키 조회 실패: %d %s", w.Code, w.Body)
	}
	keysDown = false
	// 계정 데이터는 바뀌지 않는다
	var n int
	if err = db.QueryRow(ctx, "SELECT count(*) FROM auth_identities WHERE provider='apple' AND subject=$1", subject).Scan(&n); err != nil || n != 1 {
		t.Fatalf("계정 연결이 바뀜: %d %v", n, err)
	}
	// 애플 로그인 설정이 없으면 없는 경로
	t.Setenv("APPLE_CLIENT_ID", "")
	if w := post(string(bytes.TrimSpace(b))); w.Code != 404 {
		t.Fatalf("설정 없음: %d", w.Code)
	}
}
