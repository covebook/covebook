package server

import (
	"context"
	"crypto/sha256"
	"log"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
)

// 운영자 조작 기록(V29 admin_audit): 누가, 언제, 무엇을(method, path, 상태 코드).
//   - 남기는 것: 세션 이름, 등급 세션이면 사용자 번호, 시각, method, path(쿼리 없이), 상태 코드, 짧은 설명(detail)
//   - 남기지 않는 것: 요청 본문, 토큰, 인증 코드, 비밀번호, IP. 처리방침에 없는 값이라 받지 않는다
//   - 로그인 성공 · 실패와 로그아웃도 남는다. 로그인 경로는 세션이 없어 미들웨어를 못 타므로 각 핸들러가 auditLogin으로 직접 적는다
//   - 3년 지난 줄은 지운다(adminAuditCleanup, 계정 삭제 작업이 도는 김에 한 시간에 한 번)
//   - DB에 못 써도 원래 요청은 막지 않는다(서버 로그에 남긴다). 기존 로그 한 줄도 그대로 둔다
const (
	auditKeepYears = 3
	auditListMax   = 500
	auditListDef   = 100
)

type auditEntry struct {
	Actor  string
	User   int64 // 0이면 없음
	Method string
	Path   string
	Status int
	Detail string
}

// auditNote는 핸들러가 기록에 덧붙이는 짧은 설명을 미들웨어에 전한다(예: 바뀐 등급)
type auditNote struct{ detail string }
type auditNoteKey struct{}

// auditDetail은 이 요청의 조작 기록에 설명을 붙인다. 비밀 값은 넣지 않는다
func auditDetail(r *http.Request, detail string) {
	if n, ok := r.Context().Value(auditNoteKey{}).(*auditNote); ok {
		n.detail = detail
	}
}

// adminSessionUser는 등급(구글) 로그인 세션의 사용자 번호를 준다. 이름 · 비밀번호 세션이나 없는 세션은 0
func adminSessionUser(session string) int64 {
	if session == "" {
		return 0
	}
	adminLogin.Lock()
	defer adminLogin.Unlock()
	return adminLogin.sessions[sha256.Sum256([]byte(session))].user
}

// auditWrite는 한 줄을 DB에 쓴다. 실패해도 호출한 쪽에는 알리지 않고 로그만 남긴다
func (s *Server) auditWrite(e auditEntry) {
	if s == nil || s.DB == nil {
		return
	}
	// 요청이 끊겨도 기록은 남도록 요청 컨텍스트를 쓰지 않는다
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	var user any
	if e.User > 0 {
		user = e.User
	}
	if _, err := s.DB.Exec(ctx, "INSERT INTO admin_audit(actor,user_id,method,path,status,detail) VALUES($1,$2,$3,$4,$5,$6)",
		clip(e.Actor, 64), user, clip(e.Method, 16), clip(e.Path, 200), e.Status, clip(e.Detail, 200)); err != nil {
		log.Printf("admin audit: db write failed: %v (who=%q method=%s path=%q status=%d)", err, e.Actor, e.Method, e.Path, e.Status)
	}
}

// auditLogin은 로그인 성공 · 실패를 적는다. method는 LOGIN, path는 어느 단계인지(/admin/login 등)
func (s *Server) auditLogin(actor string, user int64, path string, status int, detail string) {
	s.auditWrite(auditEntry{Actor: actor, User: user, Method: "LOGIN", Path: path, Status: status, Detail: detail})
}

func clip(v string, n int) string {
	if len(v) <= n {
		return v
	}
	// 글자 중간에서 자르지 않는다
	for n > 0 && v[n]&0xC0 == 0x80 {
		n--
	}
	return v[:n]
}

// auditedRead는 조회여도 기록을 남기는 경로다: 한 사람의 기록을 여는 조회(회원 상세, 한 사용자의 결제, 주문 번호로 찾기)와
// 이메일이 보이는 회원 목록(2026-12-23부터 가리지 않는다). 누가 개인정보를 열어 봤는지 남긴다. 다른 목록과 집계는 남기지 않는다(줄이 너무 많아진다)
func auditedRead(path string) bool {
	for _, prefix := range []string{"/admin/users/", "/admin/iap/users/"} {
		if rest, ok := strings.CutPrefix(path, prefix); ok && rest != "" && !strings.Contains(rest, "/") {
			return true
		}
	}
	return path == "/admin/users" || path == "/admin/iap/lookup"
}

// adminAudit는 운영자가 무언가를 바꾸는 요청(/admin/ 아래의 GET이 아닌 요청)을 한곳에서 기록한다: 누가, 무엇을, 결과.
// 경로마다 따로 적지 않는 이유: 새 운영자 경로를 만들 때 기록을 빠뜨릴 수 없게 하려는 것이다.
// 세션이 없거나 틀린 요청은 적지 않는다(없는 경로처럼 답하는 요청이라 누구인지도 모른다). 본문은 적지 않는다(문의 답변, 사용자 글)
func (s *Server) adminAudit(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if (r.Method == http.MethodGet && !auditedRead(r.URL.Path)) || !strings.HasPrefix(r.URL.Path, "/admin/") {
			next.ServeHTTP(w, r)
			return
		}
		who, ok := adminWho(r)
		if !ok {
			next.ServeHTTP(w, r)
			return
		}
		user := adminSessionUser(r.Header.Get("X-Admin-Session")) // 로그아웃처럼 세션이 지워지는 요청이라 미리 본다
		note := &auditNote{}
		r = r.WithContext(context.WithValue(r.Context(), auditNoteKey{}, note))
		rec := &statusWriter{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r)
		if note.detail == "" {
			note.detail = auditKitDetail(r)
		}
		log.Printf("admin action: who=%q method=%s path=%q status=%d", who, r.Method, r.URL.Path, rec.status)
		s.auditWrite(auditEntry{Actor: who, User: user, Method: r.Method, Path: r.URL.Path, Status: rec.status, Detail: note.detail})
	})
}

var (
	auditReconKind   = regexp.MustCompile(`^[a-z_]{1,32}$`)
	auditReconPeriod = regexp.MustCompile(`^\d{4}-\d{2}$`)
)

// auditKitDetail은 결제 키트 경로의 설명을 만든다. 키트 핸들러는 auditDetail을 부를 수 없어 여기서 쿼리를 본다.
// 정산 보고서 올리기(POST /admin/iap/recon/reports)만: 종류와 달. 정해진 모양의 값만 옮기고 파일 이름과 파일 본문은 넣지 않는다
// (본문은 원래 읽지 않는다. 올린 파일은 키트가 따로 보관한다)
func auditKitDetail(r *http.Request) string {
	if r.Method != http.MethodPost || r.URL.Path != "/admin/iap/recon/reports" {
		return ""
	}
	q := r.URL.Query()
	kind, period := q.Get("kind"), q.Get("period")
	if !auditReconKind.MatchString(kind) || !auditReconPeriod.MatchString(period) {
		return ""
	}
	return "kind=" + kind + " period=" + period
}

var auditCleaned struct {
	sync.Mutex
	at time.Time
}

// adminAuditCleanup은 3년 지난 줄을 지운다(한 시간에 한 번만 실제로 지운다)
func (s *Server) adminAuditCleanup(ctx context.Context) {
	auditCleaned.Lock()
	due := time.Since(auditCleaned.at) >= time.Hour
	if due {
		auditCleaned.at = time.Now()
	}
	auditCleaned.Unlock()
	if !due || s.DB == nil {
		return
	}
	if _, err := s.DB.Exec(ctx, "DELETE FROM admin_audit WHERE at < now() - make_interval(years => $1)", auditKeepYears); err != nil {
		log.Printf("admin audit: cleanup failed: %v", err)
	}
}

// adminAuditList는 최근 조작 기록을 최신순으로 준다. GET /admin/audit?limit=100 (1~500)
func (s *Server) adminAuditList(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	limit := auditListDef
	if v := r.URL.Query().Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > auditListMax {
			return bad
		}
		limit = n
	}
	// before: 이 번호보다 앞선(오래된) 줄부터. 3년치를 쪽으로 넘겨 본다. from · to: 시각 범위(RFC 3339)
	where, args := "true", []any{}
	q := r.URL.Query()
	if v := q.Get("before"); v != "" {
		n, err := strconv.ParseInt(v, 10, 64)
		if err != nil || n < 1 {
			return bad
		}
		args = append(args, n)
		where += " AND id < $" + strconv.Itoa(len(args))
	}
	for _, p := range [][2]string{{"from", ">="}, {"to", "<"}} {
		if v := q.Get(p[0]); v != "" {
			t, err := time.Parse(time.RFC3339, v)
			if err != nil {
				return bad
			}
			args = append(args, t)
			where += " AND at " + p[1] + " $" + strconv.Itoa(len(args))
		}
	}
	args = append(args, limit)
	rows, err := s.DB.Query(r.Context(), "SELECT id, at, actor, COALESCE(user_id,0), method, path, status, detail FROM admin_audit WHERE "+where+" ORDER BY id DESC LIMIT $"+strconv.Itoa(len(args)), args...)
	if err != nil {
		return err
	}
	type item struct {
		ID     int64     `json:"id"`
		At     time.Time `json:"at"`
		Actor  string    `json:"actor"`
		User   int64     `json:"userId"`
		Method string    `json:"method"`
		Path   string    `json:"path"`
		Status int       `json:"status"`
		Detail string    `json:"detail"`
	}
	items, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (item, error) {
		var o item
		err := row.Scan(&o.ID, &o.At, &o.Actor, &o.User, &o.Method, &o.Path, &o.Status, &o.Detail)
		return o, err
	})
	if err != nil {
		return err
	}
	if items == nil {
		items = []item{}
	}
	writeJSON(w, 200, map[string]any{"limit": limit, "items": items})
	return nil
}
