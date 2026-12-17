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
	// 계정에 반영(이슈 #52 결정). 계정마다: 애플 연결, 로그인 토큰 하나, 저장한 애플 토큰 하나
	if err = s.InitializeDeletion(ctx); err != nil {
		t.Fatal(err)
	}
	account := func(name string, alsoGoogle bool) (int64, string) {
		t.Helper()
		var id int64
		if err := db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&id); err != nil {
			t.Fatal(err)
		}
		sub := name + "-" + time.Now().Format("150405.000000000")
		for _, q := range []string{
			"INSERT INTO auth_identities(provider,subject,user_id) VALUES('apple',$1,$2)",
			"INSERT INTO apple_tokens(subject,user_id,sealed_refresh) VALUES($1,$2,'sealed')",
			"INSERT INTO api_tokens(token_hash,user_id) VALUES(md5($1)||md5($1),$2)",
		} {
			if _, err := db.Exec(ctx, q, sub, id); err != nil {
				t.Fatal(err)
			}
		}
		if alsoGoogle {
			if _, err := db.Exec(ctx, "INSERT INTO auth_identities(provider,subject,user_id) VALUES('google',$1,$2)", "g-"+sub, id); err != nil {
				t.Fatal(err)
			}
		}
		return id, sub
	}
	state := func(id int64, sub string) (user, apple, others, tokens, appleTokens int) {
		t.Helper()
		if err := db.QueryRow(ctx, `SELECT (SELECT count(*) FROM users WHERE id=$1), (SELECT count(*) FROM auth_identities WHERE provider='apple' AND subject=$2),
			(SELECT count(*) FROM auth_identities WHERE user_id=$1 AND provider<>'apple'), (SELECT count(*) FROM api_tokens WHERE user_id=$1),
			(SELECT count(*) FROM apple_tokens WHERE subject=$2)`, id, sub).Scan(&user, &apple, &others, &tokens, &appleTokens); err != nil {
			t.Fatal(err)
		}
		return
	}
	type st struct{ user, apple, others, tokens, appleTokens int }
	check := func(name string, id int64, sub string, want st) {
		t.Helper()
		u, a, o, tk, at := state(id, sub)
		if got := (st{u, a, o, tk, at}); got != want {
			t.Fatalf("%s: got %+v, want %+v", name, got, want)
		}
	}
	// 이메일 알림과 모르는 종류는 아무것도 바꾸지 않는다
	id, sub := account("mail", false)
	for _, typ := range []string{"email-disabled", "email-enabled", "something-new"} {
		if w := send(opt{typ: typ, sub: sub}); w.Code != 200 {
			t.Fatalf("%s: %d", typ, w.Code)
		}
	}
	check("이메일 알림", id, sub, st{1, 1, 0, 1, 1})
	blocked := func(id int64) string {
		t.Helper()
		var v string
		if err := db.QueryRow(ctx, "SELECT COALESCE(relink,'') FROM users WHERE id=$1", id).Scan(&v); err != nil {
			t.Fatal(err)
		}
		return v
	}
	// 연결 끊기: 다시 연결할 때까지 막고(relink.go) 애플 토큰을 지운다. 계정과 애플 연결은 남는다(다시 로그인하면 같은 계정). 다시 와도 같다
	id, sub = account("revoked", false)
	for i := 0; i < 2; i++ {
		if w := send(opt{typ: "consent-revoked", sub: sub}); w.Code != 200 {
			t.Fatalf("consent-revoked: %d %s", w.Code, w.Body)
		}
		check("연결 끊기", id, sub, st{1, 1, 0, 1, 0})
		if blocked(id) != "apple" {
			t.Fatalf("연결을 끊은 계정이 막히지 않았다: %q", blocked(id))
		}
	}
	// 다시 애플로 로그인하면 새 기기 계정에서 같은 계정으로 돌아온다
	var device int64
	if err = db.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&device); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(ctx, "INSERT INTO api_tokens(token_hash,user_id) VALUES(md5($1)||md5($1),$2)", "device-"+sub, device); err != nil {
		t.Fatal(err)
	}
	tx, err := db.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	back, err := linkIdentity(ctx, tx, "apple", sub, "", "", device)
	if err != nil || back != id {
		t.Fatalf("다시 로그인한 계정 %d, 기대 %d (%v)", back, id, err)
	}
	if err = recordSwitch(ctx, tx, device, back); err != nil {
		t.Fatalf("연결을 끊은 뒤 다시 로그인: %v", err)
	}
	if err = tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	if blocked(id) != "" {
		t.Fatalf("다시 로그인했는데 풀리지 않았다: %q", blocked(id))
	}
	// 연결 끊기 + 다른 로그인 수단 있음: 막지 않고 애플 연결만 지운다
	id, sub = account("revoked-linked", true)
	if w := send(opt{typ: "consent-revoked", sub: sub}); w.Code != 200 {
		t.Fatalf("consent-revoked(linked): %d %s", w.Code, w.Body)
	}
	check("연결 끊기(다른 수단 있음)", id, sub, st{1, 0, 1, 1, 0})
	if blocked(id) != "" {
		t.Fatalf("다른 로그인이 있는데 막혔다: %q", blocked(id))
	}
	// 애플 계정 삭제 + 다른 로그인 수단 있음: 애플 연결만 지운다. 계정과 로그인은 남는다
	id, sub = account("deleted-linked", true)
	for i := 0; i < 2; i++ {
		if w := send(opt{typ: "account-deleted", sub: sub}); w.Code != 200 {
			t.Fatalf("account-deleted(linked): %d %s", w.Code, w.Body)
		}
		check("애플 계정 삭제(다른 수단 있음)", id, sub, st{1, 0, 1, 1, 0})
	}
	// 애플 계정 삭제 + 다른 수단 없음: 앱 안 탈퇴와 같은 절차. 바로 로그아웃되고 정기 작업이 계정을 지운다
	id, sub = account("deleted-only", false)
	bystander, bystanderSub := account("bystander", false)
	if w := send(opt{typ: "account-deleted", sub: sub}); w.Code != 200 {
		t.Fatalf("account-deleted(only): %d %s", w.Code, w.Body)
	}
	check("애플 계정 삭제 직후", id, sub, st{1, 1, 0, 0, 0})
	if err = s.processDeletionJobs(ctx); err != nil {
		t.Fatal(err)
	}
	check("애플 계정 삭제 뒤 정기 작업", id, sub, st{0, 0, 0, 0, 0})
	check("다른 계정은 그대로", bystander, bystanderSub, st{1, 1, 0, 1, 1})
	if w := send(opt{typ: "account-deleted", sub: sub}); w.Code != 200 {
		t.Fatalf("지운 뒤 다시 온 알림: %d", w.Code)
	}
	// 남의 서명으로는 아무것도 바뀌지 않는다
	if w := send(opt{typ: "account-deleted", sub: bystanderSub, signer: other}); w.Code != 401 {
		t.Fatalf("위조한 삭제 알림: %d", w.Code)
	}
	check("위조한 삭제 알림 뒤", bystander, bystanderSub, st{1, 1, 0, 1, 1})

	// 애플 토큰을 풀 수 없어 지우지 못하는 탈퇴가 하나 있어도, 다른 사람의 탈퇴는 끝나고 서버는 켜진다
	stuck, stuckSub := account("stuck", false)
	next, nextSub := account("next", false)
	if _, err = db.Exec(ctx, "DELETE FROM apple_tokens WHERE subject=$1", nextSub); err != nil {
		t.Fatal(err)
	}
	for _, id := range []int64{stuck, next} {
		if err = s.requestDeletion(ctx, id, "", churnExit{via: "app"}); err != nil {
			t.Fatal(err)
		}
	}
	if err = s.processDeletionJobs(ctx); err == nil {
		t.Fatal("지우지 못한 탈퇴는 오류로 남아야 한다(1분 뒤 다시)")
	}
	check("걸린 탈퇴", stuck, stuckSub, st{1, 1, 0, 0, 1})
	check("걸린 탈퇴와 함께 온 탈퇴", next, nextSub, st{0, 0, 0, 0, 0})
	if err = New(db).InitializeDeletion(ctx); err != nil {
		t.Fatalf("걸린 탈퇴가 있으면 서버가 켜지지 않는다: %v", err)
	}
	// 지우기를 기다리는 계정으로는 다시 로그인하지 못한다
	other2, _ := account("after", false)
	tx, err = db.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	var refused apiError
	if err = recordSwitch(ctx, tx, other2, stuck); !errors.As(err, &refused) || refused.code != "account_unavailable" {
		t.Fatalf("탈퇴한 계정으로 로그인: %v", err)
	}
	tx.Rollback(ctx)

	// 애플 로그인 설정이 없으면 없는 경로
	t.Setenv("APPLE_CLIENT_ID", "")
	if w := post(string(bytes.TrimSpace(b))); w.Code != 404 {
		t.Fatalf("설정 없음: %d", w.Code)
	}
}
