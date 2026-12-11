package server

import (
	"net/http"
	"os"
	"runtime"
	"runtime/debug"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// 운영 화면의 회원 조회와 서버 상태. 읽기만 한다.
//   - GET /admin/users        회원 목록(찾기, 등급 · 로그인 수단 조건, 다음 쪽)
//   - GET /admin/users/{id}   한 사람(가입 · 마지막 이용 · 로그인 수단 · 기록 수 · 문의 · 결제 문의 기록 · 최근 오류)
//   - GET /admin/system       서버 상태(버전, DB 크기와 테이블별 줄 수, 마이그레이션, 켜진 기능, 보관 기간)
// 이메일은 가린 모양(a***@example.com)으로만 나간다. 찾을 때는 전체 주소가 정확히 맞아야 한다(목록을 훑어 주소를 모을 수 없게).
// 결제 기록은 여기 없다. 화면이 /admin/iap/users/{id}를 따로 부른다.

var adminServerStart = time.Now()

const adminUsersPage = 100

// maskEmail은 이메일의 앞 글자 하나와 도메인만 남긴다
func maskEmail(v string) string {
	at := strings.LastIndex(v, "@")
	if at < 1 {
		return ""
	}
	first := []rune(v[:at])[0]
	return string(first) + "***" + v[at:]
}

type adminUserRow struct {
	ID        int64     `json:"id"`
	Nickname  string    `json:"nickname"`
	Role      string    `json:"role"`
	CreatedAt time.Time `json:"createdAt"`
	LastSeen  time.Time `json:"lastSeenAt"`
	Logins    []string  `json:"logins"`
	Books     int64     `json:"books"`
	Sessions  int64     `json:"sessions"`
}

// adminUsers는 회원 목록이다. GET /admin/users?[q=&role=&login=&sort=&before=&limit=]
//
//	q: 숫자면 사용자 번호, @가 있으면 이메일(정확히 일치), 그 밖에는 닉네임에 든 글자
//	role: user | admin. login: google | kakao | apple | device(연결한 로그인이 없는 기기 계정)
//	sort: new(가입 늦은 순, 기본) | seen(마지막 이용이 늦은 순). 쪽 넘김(before)은 new에서만 된다
func (s *Server) adminUsers(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	q := r.URL.Query()
	where, args := []string{"true"}, []any{}
	add := func(cond string, v any) {
		args = append(args, v)
		where = append(where, strings.ReplaceAll(cond, "?", "$"+strconv.Itoa(len(args))))
	}
	if find := strings.TrimSpace(q.Get("q")); find != "" {
		if len(find) > 200 {
			return bad
		}
		if n, err := strconv.ParseInt(find, 10, 64); err == nil {
			add("u.id = ?", n)
		} else if strings.Contains(find, "@") {
			add("EXISTS(SELECT 1 FROM auth_identities i WHERE i.user_id=u.id AND lower(i.email)=lower(?))", find)
		} else {
			add("u.nickname ILIKE '%' || ? || '%'", strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`).Replace(find))
		}
	}
	switch v := q.Get("role"); v {
	case "":
	case "user", "admin":
		add("u.role = ?", v)
	default:
		return bad
	}
	switch v := q.Get("login"); v {
	case "":
	case "google", "kakao", "apple":
		add("EXISTS(SELECT 1 FROM auth_identities i WHERE i.user_id=u.id AND i.provider=?)", v)
	case "device":
		where = append(where, "NOT EXISTS(SELECT 1 FROM auth_identities i WHERE i.user_id=u.id)")
	default:
		return bad
	}
	limit := adminUsersPage
	if v := q.Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > 500 {
			return bad
		}
		limit = n
	}
	ctx := r.Context()
	var total int64
	if err := s.DB.QueryRow(ctx, "SELECT count(*) FROM users u WHERE "+strings.Join(where, " AND "), args...).Scan(&total); err != nil {
		return err
	}
	order := "u.id DESC"
	switch q.Get("sort") {
	case "", "new":
		if v := q.Get("before"); v != "" {
			n, err := strconv.ParseInt(v, 10, 64)
			if err != nil || n < 1 {
				return bad
			}
			add("u.id < ?", n)
		}
	case "seen":
		order = "u.last_seen_at DESC, u.id DESC"
	default:
		return bad
	}
	args = append(args, limit+1)
	rows, err := s.DB.Query(ctx, `SELECT u.id, COALESCE(u.nickname,''), u.role, u.created_at, u.last_seen_at,
			COALESCE((SELECT array_agg(DISTINCT i.provider ORDER BY i.provider) FROM auth_identities i WHERE i.user_id=u.id), '{}'),
			(SELECT count(*) FROM my_books b WHERE b.user_id=u.id AND b.deleted_at IS NULL),
			(SELECT count(*) FROM sessions x WHERE x.user_id=u.id AND x.deleted_at IS NULL)
		FROM users u WHERE `+strings.Join(where, " AND ")+` ORDER BY `+order+` LIMIT $`+strconv.Itoa(len(args)), args...)
	if err != nil {
		return err
	}
	items, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (adminUserRow, error) {
		var o adminUserRow
		err := row.Scan(&o.ID, &o.Nickname, &o.Role, &o.CreatedAt, &o.LastSeen, &o.Logins, &o.Books, &o.Sessions)
		return o, err
	})
	if err != nil {
		return err
	}
	if items == nil {
		items = []adminUserRow{}
	}
	var next any
	if len(items) > limit {
		items = items[:limit]
		if order == "u.id DESC" {
			next = items[limit-1].ID
		}
	}
	writeJSON(w, 200, map[string]any{"items": items, "total": total, "next": next})
	return nil
}

// adminUserDetail은 한 사람의 요약이다. GET /admin/users/{id}
func (s *Server) adminUserDetail(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id < 1 {
		return bad
	}
	ctx := r.Context()
	var u struct {
		adminUserRow
		Bookmarks   int64      `json:"bookmarks"`
		Essays      int64      `json:"essays"`
		ReadMinutes int64      `json:"readMinutes"`
		LastRead    *time.Time `json:"lastReadAt"`
		Tokens      int64      `json:"devices"`
		LastToken   *time.Time `json:"lastTokenUsedAt"`
		Events30    int64      `json:"screenViews30d"`
		ActiveDays  int64      `json:"activeDays30d"`
	}
	err = s.DB.QueryRow(ctx, `SELECT u.id, COALESCE(u.nickname,''), u.role, u.created_at, u.last_seen_at,
			(SELECT count(*) FROM my_books WHERE user_id=u.id AND deleted_at IS NULL),
			(SELECT count(*) FROM sessions WHERE user_id=u.id AND deleted_at IS NULL),
			(SELECT count(*) FROM bookmarks WHERE user_id=u.id AND deleted_at IS NULL),
			(SELECT count(*) FROM essays WHERE user_id=u.id AND deleted_at IS NULL),
			(SELECT floor(COALESCE(sum(duration_ms),0)/60000)::bigint FROM sessions WHERE user_id=u.id AND deleted_at IS NULL),
			(SELECT max(started_at) FROM sessions WHERE user_id=u.id AND deleted_at IS NULL),
			(SELECT count(*) FROM api_tokens WHERE user_id=u.id),
			(SELECT max(last_used_at) FROM api_tokens WHERE user_id=u.id),
			(SELECT count(*) FROM events WHERE user_id=u.id AND at > now()-interval '30 days'),
			(SELECT count(DISTINCT (at AT TIME ZONE 'Asia/Seoul')::date) FROM events WHERE user_id=u.id AND at > now()-interval '30 days')
		FROM users u WHERE u.id=$1`, id).
		Scan(&u.ID, &u.Nickname, &u.Role, &u.CreatedAt, &u.LastSeen, &u.Books, &u.Sessions, &u.Bookmarks, &u.Essays, &u.ReadMinutes, &u.LastRead, &u.Tokens, &u.LastToken, &u.Events30, &u.ActiveDays)
	if err == pgx.ErrNoRows {
		return notFound
	}
	if err != nil {
		return err
	}
	type login struct {
		Provider string    `json:"provider"`
		Email    string    `json:"email"`
		At       time.Time `json:"createdAt"`
	}
	rows, err := s.DB.Query(ctx, "SELECT provider, COALESCE(email,''), created_at FROM auth_identities WHERE user_id=$1 ORDER BY created_at", id)
	if err != nil {
		return err
	}
	logins, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (login, error) {
		var o login
		err := row.Scan(&o.Provider, &o.Email, &o.At)
		o.Email = maskEmail(o.Email)
		return o, err
	})
	if err != nil {
		return err
	}
	u.Logins = []string{}
	for _, l := range logins {
		u.Logins = append(u.Logins, l.Provider)
	}
	list := func(sql string) ([]map[string]any, error) {
		rows, err := s.DB.Query(ctx, sql, id)
		if err != nil {
			return nil, err
		}
		out, err := pgx.CollectRows(rows, pgx.RowToMap)
		if out == nil {
			out = []map[string]any{}
		}
		return out, err
	}
	inquiries, err := list(`SELECT id, category, left(body, 200) AS body, status, app_version AS "appVersion", platform, os_version AS "osVersion",
			created_at AS "createdAt", replied_at AS "repliedAt" FROM inquiries WHERE user_id=$1 ORDER BY id DESC LIMIT 30`)
	if err != nil {
		return err
	}
	cases, err := list(`SELECT id, kind, channel, left(summary, 200) AS summary, received_at AS "receivedAt", acked_at AS "ackedAt", closed_at AS "closedAt"
		FROM support_cases WHERE user_id=$1 ORDER BY id DESC LIMIT 30`)
	if err != nil {
		return err
	}
	errs, err := list(`SELECT fingerprint, max(type) AS type, (array_agg(message ORDER BY at DESC))[1] AS message, count(*) AS count, max(at) AS last,
			(array_agg(app_version ORDER BY at DESC))[1] AS "appVersion", (array_agg(os ORDER BY at DESC))[1] AS os
		FROM client_errors WHERE user_id=$1 GROUP BY fingerprint ORDER BY max(at) DESC LIMIT 20`)
	if err != nil {
		return err
	}
	screens, err := list(`SELECT name, count(*) AS views, max(at) AS last FROM events WHERE user_id=$1 AND at > now()-interval '30 days' GROUP BY 1 ORDER BY 2 DESC LIMIT 12`)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"user": u, "logins": logins, "inquiries": inquiries, "supportCases": cases, "errors": errs, "screens": screens})
	return nil
}

// adminSystem은 서버 상태다. GET /admin/system
// 줄 수는 PostgreSQL 통계의 어림값이다(정확한 수가 아니다). 큰 테이블을 세지 않으려고 통계를 읽는다
func (s *Server) adminSystem(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	ctx := r.Context()
	out := map[string]any{
		"now": time.Now(), "startedAt": adminServerStart, "go": runtime.Version(), "goroutines": runtime.NumGoroutine(),
		"features": map[string]any{"iap": s.IAP.Enabled(), "community": communityEnabled(), "books": bookSource(), "llmKeys": s.LLM.Available(),
			"salesPaused": strings.TrimSpace(os.Getenv("IAP_SALES_PAUSED")) != "", "alerts": s.alerts != nil},
		"retention": map[string]any{"clientErrorsDays": clientErrorsKeepDays, "eventsDays": eventsKeepDays},
	}
	if info, ok := debug.ReadBuildInfo(); ok {
		build := map[string]string{}
		for _, kv := range info.Settings {
			if kv.Key == "vcs.revision" || kv.Key == "vcs.time" || kv.Key == "vcs.modified" {
				build[kv.Key] = kv.Value
			}
		}
		for _, d := range info.Deps {
			if d.Path == "github.com/dj258255/iapkit" {
				build["iapkit"] = d.Version
			}
		}
		out["build"] = build
	}
	var db struct {
		Version  string `json:"version"`
		Size     int64  `json:"sizeBytes"`
		Conns    int64  `json:"connections"`
		MaxConns int64  `json:"maxConnections"`
		Schema   int64  `json:"schemaVersion"`
		Kit      int64  `json:"iapkitSchemaVersion"`
	}
	if err := s.DB.QueryRow(ctx, `SELECT current_setting('server_version'), pg_database_size(current_database()),
			(SELECT count(*) FROM pg_stat_activity WHERE datname=current_database()), current_setting('max_connections')::bigint,
			(SELECT COALESCE(max(version),0) FROM go_schema_history)`).Scan(&db.Version, &db.Size, &db.Conns, &db.MaxConns, &db.Schema); err != nil {
		return err
	}
	// 결제 키트의 마이그레이션 기록은 키트가 만든다. 아직 없으면 0으로 둔다
	_ = s.DB.QueryRow(ctx, "SELECT COALESCE(max(version),0) FROM iapkit_schema_history").Scan(&db.Kit)
	out["db"] = db
	pool := s.DB.Stat()
	out["pool"] = map[string]any{"max": pool.MaxConns(), "inUse": pool.AcquiredConns(), "idle": pool.IdleConns()}
	rows, err := s.DB.Query(ctx, `SELECT c.relname, GREATEST(c.reltuples, 0)::bigint, pg_total_relation_size(c.oid)
		FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
		WHERE c.relkind='r' AND n.nspname = ANY(current_schemas(false)) ORDER BY 3 DESC LIMIT 80`)
	if err != nil {
		return err
	}
	type table struct {
		Name string `json:"name"`
		Rows int64  `json:"rows"`
		Size int64  `json:"sizeBytes"`
	}
	tables, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (table, error) {
		var t table
		err := row.Scan(&t.Name, &t.Rows, &t.Size)
		return t, err
	})
	if err != nil {
		return err
	}
	out["tables"] = tables
	writeJSON(w, 200, out)
	return nil
}
