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

// 운영 화면의 회원 조회와 서버 상태. 읽기만 한다(정지 · 삭제는 admin_moderation.go, AI 켜고 끄기는 ai_switch.go).
//   - GET /admin/users        회원 목록(찾기, 상태 · 등급 · 로그인 수단 조건, 다음 쪽)
//   - GET /admin/users/{id}   한 사람(상태 · 가입 · 마지막 이용 · 로그인 수단 · 기록 수 · 문의 · 결제 문의 기록 · 최근 오류)
// 남긴 글과 사진, 어떤 책을 읽었는지는 내보내지 않는다. 수와 크기만 센다.
//   - GET /admin/system       서버 상태(버전, DB 크기와 테이블별 줄 수, 마이그레이션, 켜진 기능, 보관 기간)
// 이메일은 전체를 내보내고, 화면이 가려 두었다가 눈 표시를 누르면 보인다(2026-12-23 사용자 '이메일 항목 우측에 눈 표시, 누르면 열 전부 보이게'). 목록과 상세를
// 누가 언제 열었는지 조작 기록에 남긴다(auditedRead). 처리방침 site/privacy.html의 이메일 쓰임: 문의에 답하고 본인인지 확인하고 이용 안내를 보낼 때.
// 이메일로 찾을 때는 주소 전체가 맞아야 한다
// 결제 기록은 여기 없다. 화면이 /admin/iap/users/{id}를 따로 부른다.

var adminServerStart = time.Now()

const adminUsersPage = 100

type adminUserRow struct {
	ID        int64     `json:"id"`
	Nickname  string    `json:"nickname"`
	Role      string    `json:"role"`
	CreatedAt time.Time `json:"createdAt"`
	LastSeen  time.Time `json:"lastSeenAt"`
	Logins    []string  `json:"logins"`
	// 로그인한 기기의 종류(ios · android). 앱이 홈을 열 때 적는다(V44). 그 전 로그인만 있으면 빈 목록(모름)
	Platforms []string `json:"platforms"`
	// 먼저 연결한 로그인의 이메일
	Email       string     `json:"email"`
	SuspendedAt *time.Time `json:"suspendedAt"`
	// 스토어 심사 계정(isReviewer). 회원 수와 통계에서 뺀다
	Reviewer bool `json:"reviewer"`
	// 운영자가 붙인 메모(adminMemo). 운영자만 본다
	Memo string `json:"memo"`
	// 유효한 스토어 구독이 있는지. 운영자 지급은 PlusGrant(둘 다일 수 있다)
	Plus bool `json:"plus"`
	// 그 구독이 시험 결제(샌드박스)뿐인지. 돈이 나가지 않은 구독이다
	PlusSandbox bool  `json:"plusSandbox"`
	PlusGrant   bool  `json:"plusGrant"`
	Books       int64 `json:"books"`
	Sessions    int64 `json:"sessions"`
	ReadMinutes int64 `json:"readMinutes"`
	Bookmarks   int64 `json:"bookmarks"`
	Essays      int64 `json:"essays"`
}

// 마지막 이용: 화면을 연 시각과 로그인 토큰을 쓴 시각 중 늦은 쪽(admin_churn.go와 같은 기준. 화면 기록을 안 보내는 옛 앱도 쓰고 있으면 온 것이다)
// 로그인하기 전에 만든 기기 계정이 기존 계정으로 합쳐진 것(account_predecessors)은 뺀다. 새 폰 · 재설치 · 로그아웃 뒤 로그인할 때마다 한 줄씩 남는다
const notMerged = "NOT EXISTS (SELECT 1 FROM account_predecessors ap WHERE ap.source_id = u.id)"

// 회원으로 세는 줄: 로그인을 마친 사람. 앱이 로그인 창을 열기 전에 만든 빈 기기 계정은 창을 닫으면 그대로 남는데, 가입한 것이 아니다
// (2026-12-17 사용자 '로그인 창을 그냥 닫으면 회원가입이 안 된 걸로 봐야 되는 거 아닌가'). 회원 목록 · 가입자 수 · 첫 책과 재방문 비율이 모두 이 조건을 쓴다.
// 로그인이 끊겼어도(카카오 · 애플에서 연결을 끊음) 책이 있으면 쓰던 회원이고, 운영자와 정지한 계정도 늘 센다
const isSignedUp = notMerged + ` AND (EXISTS (SELECT 1 FROM auth_identities ai WHERE ai.user_id = u.id)
	OR u.role <> 'user' OR u.suspended_at IS NOT NULL OR u.relink IS NOT NULL OR EXISTS (SELECT 1 FROM my_books mb WHERE mb.user_id = u.id))`

// 스토어 심사 계정(2026-12-23 사용자 '걸러서 진짜만 보게'). 앱을 낼 때마다 구글이 새 계정으로 들어와 몇 분 쓰고 다시 오지 않는다.
// 주소가 '영문이름.숫자다섯자리@gmail.com'이거나 구글 시험실 주소이고, 가입한 지 하루가 지나서는 쓰지 않은 계정이다(다시 쓰면 진짜 회원으로 센다).
// 애플 심사는 주소로 가릴 수 없다. 운영자가 정한 값(users.store_reviewer, V48)이 있으면 그것을 따른다
const isReviewer = `(u.role = 'user' AND COALESCE(u.store_reviewer, EXISTS (SELECT 1 FROM auth_identities ri WHERE ri.user_id = u.id AND ri.provider = 'google'
	AND (lower(ri.email) ~ '^[a-z]+[.][0-9]{5}@gmail[.]com$' OR lower(ri.email) LIKE '%@cloudtestlabaccounts.com')) AND ` + memberSeenSQL + ` < u.created_at + interval '1 day'))`

// 화면 기록 · 책 · 독서 기록을 셀 때 뺄 심사 계정의 번호: user_id NOT IN + reviewerIDs
const reviewerIDs = `(SELECT u.id FROM users u WHERE ` + isReviewer + `)`

// 회원 수와 통계에 세는 사람: 가입을 마쳤고 심사 계정이 아닌 사람
const isMember = isSignedUp + " AND NOT " + isReviewer

const memberSeenSQL = "GREATEST(u.last_seen_at, (SELECT max(t.last_used_at) FROM api_tokens t WHERE t.user_id=u.id))"

// memberColsSQL은 목록과 상세가 함께 쓰는 칸이다(memberScan이 같은 순서로 읽는다)
func memberColsSQL(hasIAP bool) string {
	plus, sandbox, grant := "false", "false", "false"
	if hasIAP {
		plus, sandbox, grant = plusSubSQL, plusSandboxSQL, plusGrantSQL
	}
	return `u.id, COALESCE(u.nickname,''), u.role, u.created_at, ` + memberSeenSQL + `,
			COALESCE((SELECT array_agg(DISTINCT i.provider ORDER BY i.provider) FROM auth_identities i WHERE i.user_id=u.id), '{}'),
			COALESCE((SELECT array_agg(DISTINCT t.platform ORDER BY t.platform) FROM api_tokens t WHERE t.user_id=u.id AND t.platform IS NOT NULL), '{}'),
			COALESCE((SELECT i.email FROM auth_identities i WHERE i.user_id=u.id AND i.email IS NOT NULL ORDER BY i.created_at LIMIT 1), ''),
			u.suspended_at, COALESCE(` + isReviewer + `, false), COALESCE(u.admin_memo,''), ` + plus + `, ` + sandbox + `, ` + grant + `,
			(SELECT count(*) FROM my_books b WHERE b.user_id=u.id AND b.deleted_at IS NULL),
			(SELECT count(*) FROM sessions x WHERE x.user_id=u.id AND x.deleted_at IS NULL),
			(SELECT floor(COALESCE(sum(x.duration_ms),0)/60000)::bigint FROM sessions x WHERE x.user_id=u.id AND x.deleted_at IS NULL),
			(SELECT count(*) FROM bookmarks m WHERE m.user_id=u.id AND m.deleted_at IS NULL),
			(SELECT count(*) FROM essays e WHERE e.user_id=u.id AND e.deleted_at IS NULL)`
}

func memberScan(o *adminUserRow) []any {
	return []any{&o.ID, &o.Nickname, &o.Role, &o.CreatedAt, &o.LastSeen, &o.Logins, &o.Platforms, &o.Email, &o.SuspendedAt, &o.Reviewer, &o.Memo, &o.Plus, &o.PlusSandbox, &o.PlusGrant, &o.Books, &o.Sessions, &o.ReadMinutes, &o.Bookmarks, &o.Essays}
}

// adminUsers는 회원 목록이다. GET /admin/users?[q=&status=&role=&login=&sort=&before=&limit=]
//
//	q: 숫자면 사용자 번호, @가 있으면 이메일(정확히 일치), 그 밖에는 닉네임에 든 글자
//	status: active | suspended(이용 정지). role: user | admin. login: google | kakao | apple | device(로그인을 마치지 않은 빈 계정 포함, 연결한 로그인이 없는 계정)
//	platform: ios | android(그 기기로 로그인한 적이 있음) | unknown(기기를 아직 모름: V44 전에 만든 로그인만 있고 그 뒤로 앱을 열지 않음)
//	review: 없으면 심사 계정을 뺀다(찾을 때는 빼지 않는다) | only(심사 계정만) | all
//	login=device와 번호로 찾을 때를 빼면 가입을 마친 사람(isSignedUp)만 나온다
//	sort: new(가입 늦은 순, 기본) | seen(마지막 이용이 늦은 순). 쪽 넘김(before)은 new에서만 된다
func (s *Server) adminUsers(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	q := r.URL.Query()
	where, args := []string{"true"}, []any{}
	members := true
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
			members = false
		} else if strings.Contains(find, "@") {
			add("EXISTS(SELECT 1 FROM auth_identities i WHERE i.user_id=u.id AND lower(i.email)=lower(?))", find)
		} else {
			// 닉네임이나 운영자 메모에 든 글자
			add("(u.nickname ILIKE '%' || ? || '%' OR u.admin_memo ILIKE '%' || ? || '%')", strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`).Replace(find))
		}
	}
	switch q.Get("status") {
	case "":
	case "active":
		where = append(where, "u.suspended_at IS NULL")
	case "suspended":
		where = append(where, "u.suspended_at IS NOT NULL")
	default:
		return bad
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
		where = append(where, "NOT EXISTS(SELECT 1 FROM auth_identities i WHERE i.user_id=u.id)", notMerged)
		members = false
	default:
		return bad
	}
	switch v := q.Get("platform"); v {
	case "":
	case "ios", "android":
		add("EXISTS(SELECT 1 FROM api_tokens t WHERE t.user_id=u.id AND t.platform=?)", v)
	case "unknown":
		where = append(where, "NOT EXISTS(SELECT 1 FROM api_tokens t WHERE t.user_id=u.id AND t.platform IS NOT NULL)")
	default:
		return bad
	}
	if members {
		where = append(where, isSignedUp)
	}
	switch q.Get("review") {
	case "":
		if strings.TrimSpace(q.Get("q")) == "" {
			where = append(where, "NOT "+isReviewer)
		}
	case "only":
		where = append(where, isReviewer)
	case "all":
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
	var total, reviewers int64
	if err := s.DB.QueryRow(ctx, "SELECT count(*), (SELECT count(*) FROM users u WHERE "+isSignedUp+" AND "+isReviewer+") FROM users u WHERE "+strings.Join(where, " AND "), args...).Scan(&total, &reviewers); err != nil {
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
		order = memberSeenSQL + " DESC, u.id DESC"
	default:
		return bad
	}
	args = append(args, limit+1)
	hasIAP, err := hasIAPTable(ctx, s.DB)
	if err != nil {
		return err
	}
	rows, err := s.DB.Query(ctx, `SELECT `+memberColsSQL(hasIAP)+`
		FROM users u WHERE `+strings.Join(where, " AND ")+` ORDER BY `+order+` LIMIT $`+strconv.Itoa(len(args)), args...)
	if err != nil {
		return err
	}
	items, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (adminUserRow, error) {
		var o adminUserRow
		err := row.Scan(memberScan(&o)...)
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
	writeJSON(w, 200, map[string]any{"items": items, "total": total, "reviewers": reviewers, "next": next})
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
		SuspendedReason string `json:"suspendedReason"`
		// 메모를 마지막으로 고친 때와 사람
		MemoAt *time.Time `json:"memoAt"`
		MemoBy string     `json:"memoBy"`
		// 책의 읽기 상태별 수
		Want    int64 `json:"booksWant"`
		Reading int64 `json:"booksReading"`
		Read    int64 `json:"booksRead"`
		Paused  int64 `json:"booksPaused"`
		// 책장은 해마다 하나. 지난해 책장의 수다(올해 책장은 세지 않는다)
		Bookcases  int64      `json:"pastBookcases"`
		Photos     int64      `json:"photos"`
		PhotoBytes int64      `json:"photoBytes"`
		Inquiries  int64      `json:"inquiryCount"`
		LastScreen string     `json:"lastScreen"`
		LastRead   *time.Time `json:"lastReadAt"`
		Tokens     int64      `json:"devices"`
		// 지금 로그인해 있는 기기 중 아이폰 · 안드로이드 수. 나머지는 기기를 아직 모름(V44 전 로그인)
		TokensIOS     int64      `json:"devicesIos"`
		TokensAndroid int64      `json:"devicesAndroid"`
		LastToken     *time.Time `json:"lastTokenUsedAt"`
		Events30      int64      `json:"screenViews30d"`
		ActiveDays    int64      `json:"activeDays30d"`
	}
	hasIAP, err := hasIAPTable(ctx, s.DB)
	if err != nil {
		return err
	}
	err = s.DB.QueryRow(ctx, `SELECT `+memberColsSQL(hasIAP)+`, COALESCE(u.suspended_reason,''), u.admin_memo_at, COALESCE(u.admin_memo_by,''),
			(SELECT count(*) FROM my_books WHERE user_id=u.id AND deleted_at IS NULL AND status='want'),
			(SELECT count(*) FROM my_books WHERE user_id=u.id AND deleted_at IS NULL AND status='reading'),
			(SELECT count(*) FROM my_books WHERE user_id=u.id AND deleted_at IS NULL AND status='read'),
			(SELECT count(*) FROM my_books WHERE user_id=u.id AND deleted_at IS NULL AND status='paused'),
			(SELECT count(*) FROM bookcases WHERE user_id=u.id),
			(SELECT count(*) FROM files WHERE user_id=u.id),
			(SELECT COALESCE(sum(size_bytes),0)::bigint FROM files WHERE user_id=u.id),
			(SELECT count(*) FROM inquiries WHERE user_id=u.id),
			COALESCE(u.last_screen,''),
			(SELECT max(started_at) FROM sessions WHERE user_id=u.id AND deleted_at IS NULL),
			(SELECT count(*) FROM api_tokens WHERE user_id=u.id AND revoked_at IS NULL),
			(SELECT count(*) FROM api_tokens WHERE user_id=u.id AND revoked_at IS NULL AND platform='ios'),
			(SELECT count(*) FROM api_tokens WHERE user_id=u.id AND revoked_at IS NULL AND platform='android'),
			(SELECT max(last_used_at) FROM api_tokens WHERE user_id=u.id),
			(SELECT count(*) FROM events WHERE user_id=u.id AND at > now()-interval '30 days'),
			(SELECT count(DISTINCT (at AT TIME ZONE 'Asia/Seoul')::date) FROM events WHERE user_id=u.id AND at > now()-interval '30 days')
		FROM users u WHERE u.id=$1`, id).
		Scan(append(memberScan(&u.adminUserRow), &u.SuspendedReason, &u.MemoAt, &u.MemoBy, &u.Want, &u.Reading, &u.Read, &u.Paused, &u.Bookcases, &u.Photos, &u.PhotoBytes, &u.Inquiries, &u.LastScreen,
			&u.LastRead, &u.Tokens, &u.TokensIOS, &u.TokensAndroid, &u.LastToken, &u.Events30, &u.ActiveDays)...)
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
		return o, err
	})
	if err != nil {
		return err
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
	if out["ai"], err = s.aiState(ctx); err != nil {
		return err
	}
	writeJSON(w, 200, out)
	return nil
}
