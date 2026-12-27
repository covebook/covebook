package server

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/coreos/go-oidc/v3/oidc"
	"github.com/dj258255/iapkit/kit"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/yuntyu01/chaekjang-hankyeon/server/internal/llm"
)

type Server struct {
	DB                *pgxpool.Pool
	HTTP              *http.Client
	LLM               *llm.Gateway
	askAI             askModel      // AI로 책 목록 읽기(book_import.go). Google 키가 없으면 nil
	aiSwitch          aiSwitch      // 관리자가 켜고 끈 값(ai_switch.go)
	IAP               *iapkit.Kit   // 결제(github.com/dj258255/iapkit). 결제가 꺼져 있으면 경로가 없다
	reports           *storeReports // 두 스토어의 다운로드 보고서(store_downloads.go)
	versions          *versionBoard // 지금 나가 있는 서버 · 앱의 버전(live_versions.go)
	fcm               *pusher       // 푸시(push.go). 서비스 계정이 없으면 nil
	pushWake          chan struct{}
	alerts            *alerter      // 운영 경보를 디스코드로 보낸다(alert.go). 설정이 없으면 nil
	deviceLimit       deviceLimiter // 기기 계정 만들기의 속도 제한(device_limit.go)
	searchLimit       deviceLimiter // 책 검색의 속도 제한
	eraseLimit        deviceLimiter // 모르는 토큰으로 온 계정 삭제 요청의 속도 제한
	userLimit         deviceLimiter // 계정 하나의 요청 수(guard.go)
	syncSlots         slots
	fileSlots         slots
	pushed, uploaded  traffic
	ConfigError       error
	searchMu          sync.Mutex
	searchCache       map[string]searchEntry
	popularItems      []searchItem
	popularAt         time.Time
	popularMu         sync.Mutex // 인기 책을 새로 받는 동안 한 요청만 YES24를 부른다
	popularFailed     time.Time
	googleOnce        sync.Once
	googleVerifier    *oidc.IDTokenVerifier
	deletionMu        sync.RWMutex
	deletionRequestMu sync.Mutex
	deletionWorkMu    sync.Mutex
	deletions         map[string]deletionEntry
	deletionWake      chan struct{}
	blobs             sync.WaitGroup // 커밋 뒤 저장소에서 지우는 사진(files_gc.go)
}
type apiError struct {
	status        int
	code, message string
}

func (e apiError) Error() string { return e.message }

var bad = apiError{400, "bad_request", "요청 형식이 올바르지 않아요"}
var unauthorized = apiError{401, "unauthorized", "로그인이 필요해요"}
var notFound = apiError{404, "not_found", "찾을 수 없어요"}
var upstream = apiError{502, "upstream_error", "외부 서비스 응답이 없어요"}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	if w.Header().Get("Cache-Control") == "" {
		w.Header().Set("Cache-Control", "no-store") // 중간 서버나 브라우저가 남의 응답을 들고 있지 않게
	}
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
func fail(w http.ResponseWriter, err error) {
	var mf missingFilesError
	if errors.As(err, &mf) {
		writeJSON(w, 409, map[string]any{"error": map[string]any{"code": "missing_files", "message": mf.Error(), "files": mf.ids}})
		return
	}
	var ae apiError
	if !errors.As(err, &ae) {
		var pe *pgconn.PgError
		switch {
		case errors.As(err, &pe) && pe.Code == "23503":
			ae = apiError{409, "missing_reference", "참조하는 항목이 서버에 아직 없어요"}
		case errors.As(err, &pe) && (strings.HasPrefix(pe.Code, "23") || strings.HasPrefix(pe.Code, "22")):
			ae = bad
		case errors.Is(err, pgx.ErrNoRows):
			ae = notFound
		default:
			log.Printf("request failed: %v", err)
			ae = apiError{500, "internal_error", "서버 오류가 발생했어요"}
		}
	}
	writeJSON(w, ae.status, map[string]any{"error": map[string]string{"code": ae.code, "message": ae.message}})
}

type handler func(http.ResponseWriter, *http.Request) error

// 요청 하나가 쓸 수 있는 시간. 넘으면 요청의 ctx가 끝나 DB 호출과 바깥 호출이 멈추고 500이 나간다.
// 없으면 DB가 연결은 살아 있는데 답만 하지 않을 때(네트워크 장애, 2026-12-05 toxiproxy 시험) 요청이 끝없이 매달려 연결 풀을 다 잡는다.
// 결제 트랜잭션의 statement_timeout은 DB 서버가 지키는 기한이라 답이 돌아오지 못하는 경우에는 듣지 않는다.
// 본문이 큰 요청(사진 올리기, 큰 동기화)은 느린 통신망에서 받는 데만 오래 걸릴 수 있어 길게 준다
const (
	requestTime      = 60 * time.Second
	requestTimeLarge = 5 * time.Minute
	requestLargeBody = 1 << 20
)

func requestDeadline(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		limit := requestTime
		if r.ContentLength < 0 || r.ContentLength > requestLargeBody {
			limit = requestTimeLarge
		}
		ctx, cancel := context.WithTimeout(r.Context(), limit)
		defer cancel()
		// 본문을 아주 천천히 보내며 붙들고 있는 연결도 같은 때에 끊는다(ctx는 본문 읽기를 멈추지 못한다)
		_ = http.NewResponseController(w).SetReadDeadline(time.Now().Add(limit))
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

func wrap(h handler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if err := h(w, r); err != nil {
			fail(w, err)
		}
	}
}

// 본문 크기: 보통 요청은 1MB, 서재 올리기(sync.go push)만 16MB
const (
	bodyMax     = 1 << 20
	bodyMaxPush = 16 << 20
)

func decode(r *http.Request, v any) error { return decodeUpTo(r, v, bodyMax) }
func decodeUpTo(r *http.Request, v any, max int64) error {
	dec := json.NewDecoder(http.MaxBytesReader(nil, r.Body, max))
	if err := dec.Decode(v); err != nil {
		return bad
	}
	return nil
}
func hash(s string) string { v := sha256.Sum256([]byte(s)); return hex.EncodeToString(v[:]) }
func random(n int) (string, error) {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

// bearer는 Authorization 머리에서 로그인 토큰을 꺼낸다
func bearer(header string) (string, bool) {
	raw, ok := strings.CutPrefix(header, "Bearer ")
	token := strings.TrimSpace(raw)
	return token, ok && token != "" && len(token) <= 200
}

// auth는 로그인 토큰이 누구 것인지 준다. 로그아웃한 토큰과 한 해 동안 쓰지 않은 토큰은 받지 않는다. 정지된 계정이면 번호와 함께 accountSuspended를, 공급자 쪽에서
// 연결을 끊은 계정이면 relink_*(relink.go)를 준다. 받아 줄 곳은 userAny와 loginUser가 가린다
func (s *Server) auth(ctx context.Context, header string) (int64, error) {
	token, ok := bearer(header)
	if !ok {
		return 0, unauthorized
	}
	var user int64
	var created time.Time
	var stale, stopped bool
	var relink *string
	err := s.DB.QueryRow(ctx, "SELECT u.id,u.created_at,t.last_used_at < now()-interval '1 hour',u.suspended_at IS NOT NULL,u.relink FROM api_tokens t JOIN users u ON u.id=t.user_id WHERE t.token_hash=$1 AND t.revoked_at IS NULL AND t.last_used_at > now()-interval '1 year'", hash(token)).Scan(&user, &created, &stale, &stopped, &relink)
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, unauthorized
	}
	if err != nil {
		return 0, err
	}
	if s.deletionBlocked(user, created) {
		return 0, unauthorized
	}
	if err = s.userAllowed(user); err != nil {
		return 0, err
	}
	if stopped {
		return user, accountSuspended
	}
	if err = relinkError(relink); err != nil {
		return user, err
	}
	// 요청마다 쓰지 않게 마지막 사용 시각은 한 시간에 한 번만 고친다(그 사이 요청은 위의 읽기 한 번)
	if !stale {
		return user, nil
	}
	tag, err := s.DB.Exec(ctx, "UPDATE api_tokens SET last_used_at=now() WHERE token_hash=$1 AND revoked_at IS NULL", hash(token))
	if err == nil && tag.RowsAffected() == 0 {
		return 0, unauthorized
	}
	return user, err
}
func (s *Server) user(r *http.Request) (int64, error) {
	return s.auth(r.Context(), r.Header.Get("Authorization"))
}

// userAny는 정지된 계정과 연결이 끊긴 계정도 받는다. 그때도 막지 않는 곳에서만 쓴다: 내 정보, 문의, 회원탈퇴, 결제(admin_moderation.go)
func (s *Server) userAny(r *http.Request) (int64, error) {
	user, err := s.user(r)
	if errors.Is(err, accountSuspended) || needsRelink(err) {
		return user, nil
	}
	return user, err
}
func issueToken(ctx context.Context, tx pgx.Tx, user int64) (string, error) {
	v, err := random(32)
	if err != nil {
		return "", err
	}
	token := "ck_" + v
	_, err = tx.Exec(ctx, "INSERT INTO api_tokens (token_hash,user_id) VALUES ($1,$2)", hash(token), user)
	return token, err
}
func (s *Server) device(w http.ResponseWriter, r *http.Request) error {
	if err := s.deviceAllowed(w, r); err != nil {
		return err
	}
	ctx := r.Context()
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	var user int64
	if err = tx.QueryRow(ctx, "INSERT INTO users DEFAULT VALUES RETURNING id").Scan(&user); err != nil {
		return err
	}
	token, err := issueToken(ctx, tx, user)
	if err != nil {
		return err
	}
	if err = tx.Commit(ctx); err != nil {
		return err
	}
	writeJSON(w, 201, map[string]any{"userId": user, "token": token})
	return nil
}
func (s *Server) me(w http.ResponseWriter, r *http.Request) error {
	user, err := s.userAny(r)
	if err != nil {
		return err
	}
	var kakao, google, apple bool
	var nick string
	err = s.DB.QueryRow(r.Context(), "SELECT EXISTS (SELECT 1 FROM auth_identities WHERE provider='kakao' AND user_id=$1), EXISTS (SELECT 1 FROM auth_identities WHERE provider='google' AND user_id=$1), EXISTS (SELECT 1 FROM auth_identities WHERE provider='apple' AND user_id=$1), COALESCE(nickname,'') FROM users WHERE id=$1", user).Scan(&kakao, &google, &apple, &nick)
	if err != nil {
		return err
	}
	// 로그인마다 확인된 이메일(계정 화면에서 어느 계정인지 보여 준다)
	emails := map[string]string{}
	rows, err := s.DB.Query(r.Context(), "SELECT provider,email FROM auth_identities WHERE user_id=$1 AND email IS NOT NULL ORDER BY created_at", user)
	if err != nil {
		return err
	}
	for rows.Next() {
		var p, e string
		if err = rows.Scan(&p, &e); err != nil {
			rows.Close()
			return err
		}
		emails[p] = e
	}
	rows.Close()
	if err = rows.Err(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"userId": user, "kakao": kakao, "google": google, "apple": apple, "nickname": nick, "emails": emails})
	return nil
}
func (s *Server) Handler() http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("GET /healthz", wrap(s.health))
	m.HandleFunc("GET /{$}", page("index.html", "text/html; charset=utf-8"))
	m.HandleFunc("GET /privacy", page("privacy.html", "text/html; charset=utf-8"))
	m.HandleFunc("GET /delete-account", page("delete-account.html", "text/html; charset=utf-8"))
	m.HandleFunc("GET /terms", terms)
	m.HandleFunc("GET /icon.png", page("icon.png", "image/png"))
	m.HandleFunc("GET /robots.txt", page("robots.txt", "text/plain; charset=utf-8"))
	m.HandleFunc("GET /sitemap.xml", page("sitemap.xml", "application/xml; charset=utf-8"))
	m.HandleFunc("GET /llms.txt", page("llms.txt", "text/plain; charset=utf-8"))
	m.HandleFunc("GET /img/{name}", siteImage)
	m.HandleFunc("GET /media/shelf-demo.mp4", siteMedia("shelf-demo.mp4"))
	// 스크롤로 보여 주는 소개 페이지
	m.HandleFunc("GET /story", page("story.html", "text/html; charset=utf-8"))
	m.HandleFunc("GET /media/story-shelf.mp4", siteMedia("story-shelf.mp4"))
	m.HandleFunc("GET /media/story-rain.mp4", siteMedia("story-rain.mp4"))
	// API 문서(docs.go): Swagger UI와 OpenAPI 명세
	m.HandleFunc("GET /docs", docsPage("docs.html", "text/html; charset=utf-8"))
	m.HandleFunc("GET /docs.js", docsPage("docs.js", "text/javascript; charset=utf-8"))
	m.HandleFunc("GET /openapi.yaml", docsPage("openapi.yaml", "application/yaml; charset=utf-8"))
	m.HandleFunc("GET /admin", adminPage())
	m.HandleFunc("GET /admin/font/{name}", adminFont)
	m.HandleFunc("POST /admin/login", wrap(s.adminLoginHandler))
	m.HandleFunc("GET /admin/login/methods", wrap(s.adminLoginMethods))
	m.HandleFunc("POST /admin/logout", wrap(s.adminLogoutHandler))
	m.HandleFunc("GET /admin/login/google", wrap(s.adminGoogleStart))
	m.HandleFunc("GET /admin/login/kakao", wrap(s.adminKakaoStart))
	m.HandleFunc("GET /admin/roles", wrap(s.adminRoles))
	m.HandleFunc("GET /admin/events", wrap(s.adminEvents))
	m.HandleFunc("GET /admin/usage", wrap(s.adminUsage))
	m.HandleFunc("GET /admin/audit", wrap(s.adminAuditList))
	m.HandleFunc("POST /admin/alert/test", wrap(s.adminAlertTest))
	m.HandleFunc("GET /app/version", wrap(s.appVersion))
	m.HandleFunc("PUT /push/device", wrap(s.pushDevice))
	m.HandleFunc("DELETE /push/device", wrap(s.pushDeviceDelete))
	m.HandleFunc("POST /push/opened", wrap(s.pushOpened))
	m.HandleFunc("GET /admin/push", wrap(s.adminPush))
	m.HandleFunc("GET /admin/push/audience", wrap(s.adminPushAudience))
	m.HandleFunc("POST /admin/push", wrap(s.adminPushCreate))
	m.HandleFunc("POST /admin/push/{id}/cancel", wrap(s.adminPushCancel))
	m.HandleFunc("POST /admin/push-schedules", wrap(s.adminPushScheduleSave))
	m.HandleFunc("POST /admin/push-schedules/{id}", wrap(s.adminPushScheduleSave))
	m.HandleFunc("POST /admin/push-schedules/{id}/enabled", wrap(s.adminPushScheduleEnabled))
	m.HandleFunc("DELETE /admin/push-schedules/{id}", wrap(s.adminPushScheduleDelete))
	m.HandleFunc("POST /events", wrap(s.events))
	m.HandleFunc("POST /errors", wrap(s.clientErrors))
	m.HandleFunc("GET /admin/errors", wrap(s.adminClientErrors))
	m.HandleFunc("GET /admin/errors/{fingerprint}", wrap(s.adminClientErrorDetail))
	m.HandleFunc("POST /admin/errors/{fingerprint}/status", wrap(s.adminClientErrorStatus))
	m.HandleFunc("GET /admin/active", wrap(s.adminActive))
	m.HandleFunc("GET /admin/retention", wrap(s.adminRetention))
	m.HandleFunc("GET /admin/funnel", wrap(s.adminFunnel))
	m.HandleFunc("GET /admin/churn", wrap(s.adminChurn))
	m.HandleFunc("GET /admin/downloads", wrap(s.adminDownloads))
	m.HandleFunc("GET /admin/paymetrics", wrap(s.adminPayMetrics))
	m.HandleFunc("POST /admin/login/totp", wrap(s.adminTOTPLogin))
	m.HandleFunc("POST /admin/login/totp/setup", wrap(s.adminTOTPSetup))
	m.HandleFunc("POST /admin/users/{id}/totp/reset", wrap(s.adminTOTPReset))
	m.HandleFunc("POST /admin/users/{id}/role", wrap(s.adminSetRole))
	m.HandleFunc("GET /admin/users", wrap(s.adminUsers))
	m.HandleFunc("GET /admin/users/{id}", wrap(s.adminUserDetail))
	m.HandleFunc("DELETE /admin/users/{id}", wrap(s.adminDeleteUser))
	m.HandleFunc("POST /admin/users/{id}/suspension", wrap(s.adminSuspension))
	m.HandleFunc("POST /admin/users/{id}/reviewer", wrap(s.adminReviewer))
	m.HandleFunc("POST /admin/users/{id}/memo", wrap(s.adminMemo))
	m.HandleFunc("GET /admin/system", wrap(s.adminSystem))
	m.HandleFunc("GET /admin/versions", wrap(s.adminVersions))
	m.HandleFunc("GET /admin/app-update", wrap(s.adminAppUpdate))
	m.HandleFunc("POST /admin/app-update/{platform}", wrap(s.adminAppUpdateSave))
	m.HandleFunc("POST /admin/ai", wrap(s.adminAI))
	m.HandleFunc("GET /admin/overview", wrap(s.adminOverview))
	m.HandleFunc("GET /admin/inquiries", wrap(s.adminInquiries))
	m.HandleFunc("POST /admin/inquiries/{id}/reply", wrap(s.adminReply))
	m.HandleFunc("GET /admin/support", wrap(s.adminSupportList))
	m.HandleFunc("POST /admin/support", wrap(s.adminSupportCreate))
	m.HandleFunc("POST /admin/support/{id}", wrap(s.adminSupportUpdate))
	m.HandleFunc("GET /popups", wrap(s.popupInbox))
	m.HandleFunc("GET /popups/next", wrap(s.popupNext))
	m.HandleFunc("POST /popups/{id}/events", wrap(s.popupEvent))
	m.HandleFunc("GET /popups/images/{id}", wrap(s.popupImage))
	m.HandleFunc("GET /admin/marketing/drafts", wrap(s.adminMarketingDrafts))
	m.HandleFunc("GET /admin/marketing/drafts/{id}/files/{n}", wrap(s.adminMarketingFile))
	m.HandleFunc("POST /admin/marketing/drafts/{id}/decision", wrap(s.adminMarketingDecide))
	m.HandleFunc("POST /admin/marketing/drafts/{id}/schedule", wrap(s.adminMarketingSchedule))
	m.HandleFunc("POST /admin/marketing/drafts/{id}/done", wrap(s.adminMarketingDone))
	m.HandleFunc("POST /admin/marketing/drafts/{id}/metrics", wrap(s.adminMarketingMetrics))
	m.HandleFunc("GET /admin/marketing/clips", wrap(s.adminMarketingClips))
	m.HandleFunc("POST /admin/marketing/clips/requests", wrap(s.adminMarketingClipRequest))
	m.HandleFunc("GET /admin/popups", wrap(s.adminPopups))
	m.HandleFunc("POST /admin/popups", wrap(s.adminPopupCreate))
	m.HandleFunc("POST /admin/popups/images", wrap(s.adminPopupImage))
	m.HandleFunc("POST /admin/popups/{id}", wrap(s.adminPopupUpdate))
	m.HandleFunc("POST /admin/popups/{id}/enabled", wrap(s.adminPopupEnabled))
	m.HandleFunc("DELETE /admin/popups/{id}", wrap(s.adminPopupDelete))
	m.HandleFunc("POST /auth/device", wrap(s.device))
	m.HandleFunc("GET /auth/providers", wrap(s.providers))
	m.HandleFunc("POST /auth/google/start", wrap(s.googleStart))
	m.HandleFunc("GET /auth/google/callback", wrap(s.googleCallback))
	m.HandleFunc("POST /auth/google/claim", wrap(s.googleClaim))
	m.HandleFunc("POST /auth/apple/start", wrap(s.appleStart))
	m.HandleFunc("POST /auth/apple/callback", wrap(s.appleCallback))
	m.HandleFunc("POST /auth/apple/claim", wrap(s.appleClaim))
	m.HandleFunc("POST /auth/apple/notifications", wrap(s.appleNotification))
	m.HandleFunc("POST /auth/{provider}/native", wrap(s.nativeLogin))
	m.HandleFunc("POST /auth/logout", wrap(s.logout))
	m.HandleFunc("GET /me", wrap(s.me))
	m.HandleFunc("DELETE /me", wrap(s.deleteAccount))
	m.HandleFunc("GET /auth/kakao/unlink", wrap(s.kakaoUnlink))
	m.HandleFunc("POST /auth/kakao/unlink", wrap(s.kakaoUnlink))
	m.HandleFunc("POST /sync/push", wrap(s.push))
	m.HandleFunc("GET /sync/pull", wrap(s.pull))
	m.HandleFunc("PUT /files/{id}", wrap(s.putFile))
	m.HandleFunc("GET /files/{id}", wrap(s.getFile))
	m.HandleFunc("GET /books/search", wrap(s.search))
	m.HandleFunc("GET /books/popular", wrap(s.popular))
	m.HandleFunc("GET /books/{isbn}", wrap(s.book))
	m.HandleFunc("POST /books/import", wrap(s.bookImport(s.askAI)))
	m.HandleFunc("GET /inquiries/today", wrap(s.inquiryToday))
	m.HandleFunc("POST /inquiries", wrap(s.postInquiry))
	m.HandleFunc("GET /inquiries", wrap(s.myInquiries))
	m.HandleFunc("POST /inquiries/read", wrap(s.readInquiryReplies))
	m.HandleFunc("POST /auth/kakao/start", wrap(s.kakaoStart))
	m.HandleFunc("GET /auth/kakao/callback", wrap(s.kakaoCallback))
	m.HandleFunc("POST /auth/kakao/claim", wrap(s.kakaoClaim))
	s.routeCommunity(m)
	s.IAP.Routes(m)
	return secure(requestDeadline(s.adminAudit(m)))
}
func (s *Server) health(w http.ResponseWriter, r *http.Request) error {
	// llmKeys: AI로 책 목록 읽기를 쓸 수 있다(0이면 앱이 단추를 보이지 않는다. 키가 없거나 관리자가 껐다, ai_switch.go)
	// community: 커뮤니티를 열어 두었다(앱은 이것으로 커뮤니티 화면을 켠다. 닫혀 있거나 예전 서버면 없음)
	// dev: 개발 서버다(env.go). 앱을 만드는 워크플로가 개발용 앱과 운영 앱이 서로 다른 서버를 보게 되지 않았는지 이것으로 확인한다
	writeJSON(w, 200, map[string]any{"ok": true, "books": bookSource(), "llmKeys": s.aiKeys(r.Context()), "community": communityEnabled(), "iap": s.IAP.Enabled(), "dev": devServer()})
	return nil
}
func New(db *pgxpool.Pool) *Server {
	gateway, err := llm.New(os.Getenv("LLM_KEYS"), os.Getenv("GEMINI_MODEL"), os.Getenv("OPENAI_MODEL"), nil)
	s := &Server{DB: db, HTTP: &http.Client{Timeout: 8 * time.Second}, LLM: gateway, ConfigError: err, searchCache: make(map[string]searchEntry), deletions: make(map[string]deletionEntry), deletionWake: make(chan struct{}, 1), pushWake: make(chan struct{}, 1), searchLimit: deviceLimiter{rule: searchRule}, eraseLimit: deviceLimiter{rule: eraseRule}, userLimit: deviceLimiter{rule: userRule}, syncSlots: slots{max: syncSlots}, fileSlots: slots{max: fileSlots}}
	s.alerts = newAlerterFromEnv()
	s.fcm = newPusher(os.Getenv(envFCM))
	s.reports = newStoreReports()
	s.versions = newVersionBoard()
	s.askAI = geminiFromEnv()
	kit, accErr := s.newIAPKit()
	s.IAP = kit
	s.ConfigError = errors.Join(s.ConfigError, accErr) // 회계 설정이 틀리면 켜지 않는다(iap.go accountingFromEnv)
	if db != nil {
		// 등급으로 들어온 운영자 세션이 등급을 다시 확인하는 길(admin_login.go)
		adminRoleOK = func(user int64) (bool, error) {
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			var admin bool
			err := db.QueryRow(ctx, "SELECT EXISTS(SELECT 1 FROM users WHERE id=$1 AND role='admin')", user).Scan(&admin)
			return admin, err
		}
	}
	return s
}
