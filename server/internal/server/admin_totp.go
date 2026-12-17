package server

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base32"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	qrcode "github.com/skip2/go-qrcode"
	"log"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// 운영자 2단계 인증: 구글 로그인(등급 확인)을 지난 뒤 인증 앱의 6자리 코드를 받아야 세션을 준다.
//   - 구글은 로그인 결과에 "2단계 인증을 했는지"를 알려 주지 않는다(ID 토큰에 amr 값이 없다). 그래서 서버가 직접 받는다
//   - 코드는 TOTP(RFC 6238: HMAC-SHA1, 30초, 6자리)라 Google Authenticator · 1Password · 애플 암호 앱 어디서나 된다
//   - 처음 들어올 때 한 번 등록한다(비밀 키를 인증 앱에 넣고 코드로 확인). 기기를 잃으면 다른 운영자가 운영자 탭에서 초기화한다
//   - 비상용 이름 · 비밀번호 로그인은 이 단계를 거치지 않는다(구글도 인증 앱도 못 쓸 때 들어가는 길이라서)
const (
	adminPendingTTL   = 5 * time.Minute
	adminPendingTries = 5
	adminPendingMax   = 100
	totpPeriod        = 30
)

// 구글 로그인은 지났고 코드를 기다리는 상태
type adminPending struct {
	user  int64
	exp   time.Time
	tries int
}

var b32 = base32.StdEncoding.WithPadding(base32.NoPadding)

// totpAt은 그 30초 구간의 6자리 코드를 준다
func totpAt(secret []byte, step int64) string {
	var msg [8]byte
	binary.BigEndian.PutUint64(msg[:], uint64(step))
	mac := hmac.New(sha1.New, secret)
	mac.Write(msg[:])
	sum := mac.Sum(nil)
	off := sum[len(sum)-1] & 0x0f
	n := binary.BigEndian.Uint32(sum[off:off+4]) & 0x7fffffff
	return fmt.Sprintf("%06d", n%1000000)
}

// totpMatch는 코드가 맞는 구간 번호를 준다(시계 차이를 앞뒤 한 구간까지 봐준다). 이미 쓴 구간(after 이하)은 받지 않는다
func totpMatch(secret []byte, code string, now time.Time, after int64) (int64, bool) {
	if len(code) != 6 {
		return 0, false
	}
	cur := now.Unix() / totpPeriod
	var hit int64
	ok := false
	for _, step := range []int64{cur - 1, cur, cur + 1} {
		// 맞는 구간을 찾아도 끝까지 돈다(걸린 시간으로 알려 주지 않게)
		if subtle.ConstantTimeCompare([]byte(totpAt(secret, step)), []byte(code)) == 1 && step > after && !ok {
			hit, ok = step, true
		}
	}
	return hit, ok
}

// 비밀 키는 DB에 암호화해 둔다. 키: ADMIN_TOTP_KEY, 없으면 APPLE_TOKEN_ENCRYPTION_KEY에서 갈라 낸다. 둘 다 없으면 그대로 둔다(개발 환경)
func totpKey() []byte {
	base := os.Getenv("ADMIN_TOTP_KEY")
	if base == "" {
		base = os.Getenv("APPLE_TOKEN_ENCRYPTION_KEY")
	}
	if base == "" {
		return nil
	}
	sum := sha256.Sum256([]byte("admin-totp:" + base))
	return sum[:]
}

func totpSeal(secret []byte) (string, error) {
	key := totpKey()
	if key == nil {
		return "p:" + b32.EncodeToString(secret), nil
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return "", err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return "", err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err = rand.Read(nonce); err != nil {
		return "", err
	}
	return "g:" + base64.RawStdEncoding.EncodeToString(gcm.Seal(nonce, nonce, secret, nil)), nil
}

func totpOpen(stored string) ([]byte, error) {
	kind, body, _ := strings.Cut(stored, ":")
	switch kind {
	case "p":
		return b32.DecodeString(body)
	case "g":
		key := totpKey()
		raw, err := base64.RawStdEncoding.DecodeString(body)
		if key == nil || err != nil {
			return nil, errors.New("totp_secret_unreadable")
		}
		block, err := aes.NewCipher(key)
		if err != nil {
			return nil, err
		}
		gcm, err := cipher.NewGCM(block)
		if err != nil || len(raw) < gcm.NonceSize() {
			return nil, errors.New("totp_secret_unreadable")
		}
		return gcm.Open(nil, raw[:gcm.NonceSize()], raw[gcm.NonceSize():], nil)
	}
	return nil, errors.New("totp_secret_unreadable")
}

// adminNewPending은 코드를 기다리는 표를 만든다(구글 로그인과 등급 확인을 지난 요청만 여기에 온다)
func adminNewPending(user int64, now time.Time) (string, error) {
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	ticket := hex.EncodeToString(raw)
	adminLogin.Lock()
	defer adminLogin.Unlock()
	for k, v := range adminLogin.pending {
		if now.After(v.exp) || v.user == user { // 한 사람은 하나만 기다린다
			delete(adminLogin.pending, k)
		}
	}
	if len(adminLogin.pending) >= adminPendingMax {
		adminLogin.pending = map[string]adminPending{}
	}
	adminLogin.pending[hash(ticket)] = adminPending{user: user, exp: now.Add(adminPendingTTL)}
	return ticket, nil
}

// adminPendingUser는 표의 주인을 준다. spend면 시도 한 번을 쓴다(다 쓰면 표를 버린다)
func adminPendingUser(ticket string, spend bool) (int64, bool) {
	if len(ticket) != 64 {
		return 0, false
	}
	key := hash(ticket)
	adminLogin.Lock()
	defer adminLogin.Unlock()
	p, ok := adminLogin.pending[key]
	if !ok || time.Now().After(p.exp) {
		delete(adminLogin.pending, key)
		return 0, false
	}
	if spend {
		p.tries++
		if p.tries > adminPendingTries {
			delete(adminLogin.pending, key)
			return 0, false
		}
		adminLogin.pending[key] = p
	}
	return p.user, true
}

// 한 사람이 15분(adminFailWindow) 안에 틀릴 수 있는 코드 수
const adminTOTPFailLimit = 10

func totpFailKey(user int64) string { return "t\n" + strconv.FormatInt(user, 10) }

func adminTOTPAllowed(user int64, now time.Time) bool {
	adminLogin.Lock()
	defer adminLogin.Unlock()
	f := adminLogin.fails[totpFailKey(user)]
	return f.n < adminTOTPFailLimit || now.Sub(f.first) >= adminFailWindow
}

func adminTOTPFailed(user int64, now time.Time) {
	adminLogin.Lock()
	defer adminLogin.Unlock()
	f := adminLogin.fails[totpFailKey(user)]
	if f.n == 0 || now.Sub(f.first) >= adminFailWindow {
		f = adminFails{first: now}
	}
	f.n++
	adminLogin.fails[totpFailKey(user)] = f
}

var totpAgain = apiError{401, "admin_login_again", "시간이 지났거나 여러 번 틀렸어요. Google 로그인부터 다시 해 주세요."}

// adminTOTPSetup은 처음 등록할 비밀 키를 준다. POST /admin/login/totp/setup {"pending":"..."}
// 등록을 끝낸 계정에는 다시 주지 않는다(구글 계정만 빼앗은 사람이 인증 앱을 바꿔치지 못하게). 바꾸려면 다른 운영자가 초기화한다
func (s *Server) adminTOTPSetup(w http.ResponseWriter, r *http.Request) error {
	w.Header().Set("Cache-Control", "no-store")
	var in struct {
		Pending string `json:"pending"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&in); err != nil {
		return bad
	}
	user, ok := adminPendingUser(in.Pending, false)
	if !ok {
		return totpAgain
	}
	secret := make([]byte, 20)
	if _, err := rand.Read(secret); err != nil {
		return err
	}
	sealed, err := totpSeal(secret)
	if err != nil {
		return err
	}
	tag, err := s.DB.Exec(r.Context(), `INSERT INTO admin_totp(user_id,secret) VALUES($1,$2)
		ON CONFLICT (user_id) DO UPDATE SET secret=EXCLUDED.secret, last_step=0, created_at=now() WHERE admin_totp.confirmed_at IS NULL`, user, sealed)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return apiError{409, "admin_totp_exists", "이미 인증 앱을 등록한 계정이에요. 코드를 넣어 주세요."}
	}
	key := b32.EncodeToString(secret)
	label := "책장한켠 관리자:user" + strconv.FormatInt(user, 10)
	uri := "otpauth://totp/" + url.PathEscape(label) + "?secret=" + key + "&issuer=" + url.QueryEscape("책장한켠 관리자")
	log.Printf("admin login: who=%q totp setup started", "user:"+strconv.FormatInt(user, 10))
	// QR은 서버가 만든다: 관리자 페이지는 바깥 스크립트를 못 쓴다(CSP). 무늬는 줄마다 0·1 글자로 보낸다
	writeJSON(w, 200, map[string]any{"secret": key, "uri": uri, "qr": qrRows(uri)})
	return nil
}

// adminTOTPLogin은 코드를 확인하고 세션을 준다. POST /admin/login/totp {"pending":"...","code":"123456"}
func (s *Server) adminTOTPLogin(w http.ResponseWriter, r *http.Request) error {
	w.Header().Set("Cache-Control", "no-store")
	var in struct {
		Pending string `json:"pending"`
		Code    string `json:"code"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&in); err != nil {
		return bad
	}
	user, ok := adminPendingUser(in.Pending, true)
	if !ok {
		return totpAgain
	}
	name := "user:" + strconv.FormatInt(user, 10)
	// 구글 로그인을 되풀이해 새 표를 받으며 코드를 계속 맞혀 보지 못하게, 표가 바뀌어도 사람마다 센다
	if !adminTOTPAllowed(user, time.Now()) {
		log.Printf("admin login: who=%q ok=false (totp limited)", name)
		return adminLoginBusy
	}
	tx, err := s.DB.Begin(r.Context())
	if err != nil {
		return err
	}
	defer tx.Rollback(r.Context())
	var sealed, role string
	var last int64
	// 줄을 잠근다: 같은 코드를 동시에 두 번 내도 한 번만 통한다
	err = tx.QueryRow(r.Context(), "SELECT t.secret, t.last_step, u.role FROM admin_totp t JOIN users u ON u.id=t.user_id WHERE t.user_id=$1 FOR UPDATE OF t", user).Scan(&sealed, &last, &role)
	if errors.Is(err, pgx.ErrNoRows) {
		return apiError{409, "admin_totp_missing", "인증 앱을 먼저 등록해 주세요."}
	}
	if err != nil {
		return err
	}
	if role != "admin" {
		return totpAgain
	}
	secret, err := totpOpen(sealed)
	if err != nil {
		log.Printf("admin login: who=%q totp secret unreadable", name)
		return apiError{500, "admin_totp_unreadable", "인증 앱 정보를 읽지 못했어요. 다른 운영자에게 초기화를 부탁하세요."}
	}
	step, ok := totpMatch(secret, strings.TrimSpace(in.Code), time.Now(), last)
	if !ok {
		adminTOTPFailed(user, time.Now())
		log.Printf("admin login: who=%q ok=false (totp)", name)
		s.auditLogin(name, user, "/admin/login/totp", http.StatusUnauthorized, "totp: wrong code")
		return apiError{401, "admin_totp_wrong", "코드가 맞지 않아요. 인증 앱의 지금 코드를 넣어 주세요."}
	}
	if _, err = tx.Exec(r.Context(), "UPDATE admin_totp SET last_step=$2, confirmed_at=COALESCE(confirmed_at, now()) WHERE user_id=$1", user, step); err != nil {
		return err
	}
	if err = tx.Commit(r.Context()); err != nil {
		return err
	}
	adminLogin.Lock()
	delete(adminLogin.pending, hash(in.Pending))
	delete(adminLogin.fails, totpFailKey(user))
	adminLogin.Unlock()
	session, err := adminNewSession(name, user, time.Now())
	if err != nil {
		return err
	}
	log.Printf("admin login: who=%q ok=true (google+totp)", name)
	s.auditLogin(name, user, "/admin/login/totp", 200, "google+totp")
	writeJSON(w, 200, map[string]any{"session": session, "name": name, "expiresInSec": int(adminSessionTTL.Seconds())})
	return nil
}

// adminTOTPReset은 한 운영자의 인증 앱 등록을 지운다(기기를 잃었을 때). POST /admin/users/{id}/totp/reset
// 그 사람은 다음 로그인 때 다시 등록한다. 그 사람의 세션도 끝낸다
func (s *Server) adminTOTPReset(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		return bad
	}
	tag, err := s.DB.Exec(r.Context(), "DELETE FROM admin_totp WHERE user_id=$1", id)
	if err != nil {
		return err
	}
	adminDropUserSessions(id)
	auditDetail(r, "reset="+strconv.FormatBool(tag.RowsAffected() > 0))
	writeJSON(w, 200, map[string]any{"userId": id, "reset": tag.RowsAffected() > 0})
	return nil
}

// qrRows는 글을 QR 무늬로 바꾼다. 한 줄이 한 글자열이고 1이 검은 칸이다(둘레 여백 포함).
// 만들지 못하면 nil을 준다. 화면은 그때 키 글자만 보여 준다.
func qrRows(text string) []string {
	q, err := qrcode.New(text, qrcode.Medium)
	if err != nil {
		return nil
	}
	bits := q.Bitmap()
	rows := make([]string, len(bits))
	for i, line := range bits {
		b := make([]byte, len(line))
		for j, on := range line {
			b[j] = '0'
			if on {
				b[j] = '1'
			}
		}
		rows[i] = string(b)
	}
	return rows
}
