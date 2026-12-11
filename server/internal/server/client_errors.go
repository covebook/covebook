package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// 앱 오류 기록(V31 client_errors): 앱이 잡은 오류를 모아 보낸다. 운영자는 같은 오류끼리 묶은 목록을 본다(GET /admin/errors).
//   - 담는 것: 사용자 번호, 오류 종류, 메시지, 스택(코드 위치 줄만), 앱 버전, OS, 그때의 화면 이름, 시각
//   - 메시지는 300자, 스택은 줄 모양이 맞는 것만 20줄까지 받는다. 앱이 실수로 긴 글을 실어 보내도 저장되지 않는다
//   - 30일 지난 줄은 지운다(clientErrorsCleanup). 계정을 지우면 같이 지워진다
//   - 처리방침 '오류 기록' 항목에 적혀 있다. 여기서 받는 것을 늘리면 그 글도 같이 고친다
const (
	clientErrorsPerRequest = 10
	clientErrorsPerDay     = 100 // 한 사람이 하루에 남길 수 있는 줄 수(같은 오류가 화면을 그릴 때마다 나도 표가 커지지 않게)
	clientErrorsKeepDays   = 30
	clientErrorMessageMax  = 300
	clientErrorStackLines  = 20
)

var (
	clientErrorKind = map[string]bool{"flutter": true, "dart": true, "platform": true}
	// 오류 종류: Dart 타입 이름(_TypeError, FormatException, PlatformException 등)
	clientErrorType = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_<>, .]{0,79}$`)
	// 스택 한 줄: "#3      Foo.bar (package:chaekjang/x.dart:12:5)". 값이 아니라 코드 위치만 든 줄
	clientErrorFrame   = regexp.MustCompile(`^#\d+\s+\S.{0,200}\((package|dart|file):[^)\s]{1,200}\)$`)
	clientErrorVersion = regexp.MustCompile(`^[0-9A-Za-z.+_-]{1,32}$`)
	clientErrorOS      = regexp.MustCompile(`^(android|ios) [0-9A-Za-z._-]{1,24}$`)
	clientErrorFrameNo = regexp.MustCompile(`^#\d+\s+`)
)

// clientErrorStack은 줄 모양이 맞는 스택 줄만 남기고, 지문(같은 오류를 묶는 값)에 쓸 줄을 고른다.
// 지문: 우리 앱 코드(package:chaekjang/, 결제 키트 package:iap_kit/)의 맨 위 3줄. 없으면 맨 위 3줄
func clientErrorStack(raw string) (stack string, key []string) {
	var lines, ours []string
	for _, l := range strings.Split(raw, "\n") {
		l = strings.TrimSpace(l)
		if len(lines) >= clientErrorStackLines {
			break
		}
		if !clientErrorFrame.MatchString(l) {
			continue
		}
		lines = append(lines, l)
		if strings.Contains(l, "(package:chaekjang/") || strings.Contains(l, "(package:iap_kit/") {
			ours = append(ours, clientErrorFrameNo.ReplaceAllString(l, ""))
		}
	}
	if len(ours) == 0 {
		for _, l := range lines {
			ours = append(ours, clientErrorFrameNo.ReplaceAllString(l, ""))
		}
	}
	if len(ours) > 3 {
		ours = ours[:3]
	}
	return strings.Join(lines, "\n"), ours
}

func clientErrorFingerprint(kind, typ string, key []string) string {
	sum := sha256.Sum256([]byte(kind + "\n" + typ + "\n" + strings.Join(key, "\n")))
	return hex.EncodeToString(sum[:8])
}

// cut은 글자를 깨지 않고 n바이트 안으로 자른다
func cut(s string, n int) string {
	if len(s) <= n {
		return s
	}
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

// clientErrors는 앱이 모아 둔 오류를 받는다.
// POST /errors {"app":"0.2.0+1","os":"android 14","errors":[{"kind":"flutter","type":"StateError","message":"…","stack":"#0 …","screen":"/book","agoSec":3}]}
func (s *Server) clientErrors(w http.ResponseWriter, r *http.Request) error {
	user, err := s.user(r)
	if err != nil {
		return err
	}
	var in struct {
		App    string `json:"app"`
		OS     string `json:"os"`
		Errors []struct {
			Kind    string `json:"kind"`
			Type    string `json:"type"`
			Message string `json:"message"`
			Stack   string `json:"stack"`
			Screen  string `json:"screen"`
			AgoSec  int64  `json:"agoSec"`
		} `json:"errors"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
	if err = decode(r, &in); err != nil {
		return err
	}
	if len(in.Errors) > clientErrorsPerRequest {
		return bad
	}
	if !clientErrorVersion.MatchString(in.App) {
		in.App = ""
	}
	if !clientErrorOS.MatchString(in.OS) {
		in.OS = ""
	}
	var fps, kinds, types, msgs, stacks, screens []string
	var agos []int64
	for _, e := range in.Errors {
		// 모르는 모양은 조용히 버린다(새 앱이 보낸 것 때문에 묶음 전체를 잃지 않게)
		if !clientErrorKind[e.Kind] || !clientErrorType.MatchString(e.Type) || e.AgoSec < 0 || e.AgoSec > 7*24*60*60 {
			continue
		}
		stack, key := clientErrorStack(e.Stack)
		if !eventName.MatchString(e.Screen) {
			e.Screen = ""
		}
		fps = append(fps, clientErrorFingerprint(e.Kind, e.Type, key))
		kinds = append(kinds, e.Kind)
		types = append(types, e.Type)
		msgs = append(msgs, cut(strings.ToValidUTF8(strings.TrimSpace(e.Message), ""), clientErrorMessageMax))
		stacks = append(stacks, stack)
		screens = append(screens, e.Screen)
		agos = append(agos, e.AgoSec)
	}
	saved := int64(0)
	if len(fps) > 0 {
		// 하루 상한을 넘으면 남는 자리만큼만 넣는다. 상한은 서버가 받은 시각(received_at)으로 센다: 앱이 말한 시각(at)으로 세면
		// agoSec을 하루보다 크게 보내 상한을 피할 수 있다. 세고 넣는 사이에 같은 사람의 다른 요청이 끼지 않게 사람마다 잠근다
		tx, err := s.DB.Begin(r.Context())
		if err != nil {
			return err
		}
		defer tx.Rollback(r.Context())
		if _, err = tx.Exec(r.Context(), "SELECT pg_advisory_xact_lock(hashtextextended('client_errors:' || ($1::bigint)::text, 0))", user); err != nil {
			return err
		}
		tag, err := tx.Exec(r.Context(), `INSERT INTO client_errors(user_id,at,fingerprint,kind,type,message,stack,app_version,os,screen)
			SELECT $1, now() - make_interval(secs => a), f, k, t, m, st, $9, $10, sc
			FROM unnest($2::text[], $3::text[], $4::text[], $5::text[], $6::text[], $7::text[], $8::bigint[]) WITH ORDINALITY AS x(f, k, t, m, st, sc, a, i)
			WHERE i <= $11 - (SELECT count(*) FROM client_errors WHERE user_id=$1 AND received_at > now() - interval '1 day')`,
			user, fps, kinds, types, msgs, stacks, screens, agos, in.App, in.OS, clientErrorsPerDay)
		if err != nil {
			return err
		}
		if err = tx.Commit(r.Context()); err != nil {
			return err
		}
		saved = tag.RowsAffected()
	}
	writeJSON(w, 200, map[string]int64{"saved": saved})
	return nil
}

var clientErrorsCleaned struct {
	sync.Mutex
	at time.Time
}

// clientErrorsCleanup은 오래된 오류 기록을 지운다(한 시간에 한 번만 실제로 지운다)
func (s *Server) clientErrorsCleanup(ctx context.Context) {
	clientErrorsCleaned.Lock()
	due := time.Since(clientErrorsCleaned.at) >= time.Hour
	if due {
		clientErrorsCleaned.at = time.Now()
	}
	clientErrorsCleaned.Unlock()
	if !due || s.DB == nil {
		return
	}
	_, _ = s.DB.Exec(ctx, "DELETE FROM client_errors WHERE received_at < now() - make_interval(days => $1)", clientErrorsKeepDays)
}

// adminClientErrors는 같은 오류끼리 묶은 목록과 날짜별 수를 준다. GET /admin/errors?days=7 (1~30)
// 묶음마다 운영자가 적은 상태(미해결 · 해결함 · 무시)와 메모, 해결 뒤 더 새 판에서 다시 나타났는지(admin_errors.go)를 붙인다.
// 오류 없는 사용자 비율: 기간에 앱을 쓴 사람(화면 기록이나 오류 기록이 있는 사람) 가운데 오류 기록이 없는 사람의 비율.
// 앱이 잡은 오류는 앱이 죽은 것만이 아니라서(치명 여부 칸이 없다) Crashlytics의 crash-free users보다 낮게 나온다.
// 앱 판별로는 오류를 겪은 사람 수만 준다. 화면 기록에 앱 판이 없어 판별 분모(그 판을 쓴 사람)를 모른다.
func (s *Server) adminClientErrors(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	days, err := intParam(r, "days", 7, 1, clientErrorsKeepDays)
	if err != nil {
		return err
	}
	ctx := r.Context()
	type group struct {
		Fingerprint string    `json:"fingerprint"`
		Kind        string    `json:"kind"`
		Type        string    `json:"type"`
		Message     string    `json:"message"` // 가장 최근 것
		Stack       string    `json:"stack"`   // 가장 최근 것
		Count       int64     `json:"count"`
		Users       int64     `json:"users"`
		Count24h    int64     `json:"count24h"`
		Users24h    int64     `json:"users24h"`
		First       time.Time `json:"first"` // 보관 기간(30일) 안에서 처음 본 때. 조회 기간보다 앞일 수 있다
		Last        time.Time `json:"last"`
		Versions    []string  `json:"versions"`
		OS          []string  `json:"os"`
		Screens     []string  `json:"screens"`
		New         bool      `json:"new"` // 조회 기간 안에 처음 나타났다
		State       errState  `json:"state"`
	}
	rows, err := s.DB.Query(ctx, `
		WITH w AS (SELECT * FROM client_errors WHERE at > now() - make_interval(days => $1)),
		g AS (SELECT fingerprint, count(*) AS n, count(DISTINCT user_id) AS users, max(at) AS last,
				count(*) FILTER (WHERE at > now() - interval '24 hours') AS n24, count(DISTINCT user_id) FILTER (WHERE at > now() - interval '24 hours') AS u24,
				coalesce(array_agg(DISTINCT app_version) FILTER (WHERE app_version <> ''), '{}') AS versions,
				coalesce(array_agg(DISTINCT os) FILTER (WHERE os <> ''), '{}') AS oses,
				coalesce(array_agg(DISTINCT screen) FILTER (WHERE screen <> ''), '{}') AS screens
			FROM w GROUP BY fingerprint)
		SELECT g.fingerprint, l.kind, l.type, l.message, l.stack, g.n, g.users, g.n24, g.u24, f.first, g.last, g.versions, g.oses, g.screens,
			f.first > now() - make_interval(days => $1)
		FROM g
		JOIN LATERAL (SELECT kind, type, message, stack FROM w WHERE w.fingerprint = g.fingerprint ORDER BY at DESC, id DESC LIMIT 1) l ON true
		JOIN LATERAL (SELECT min(at) AS first FROM client_errors c WHERE c.fingerprint = g.fingerprint) f ON true
		ORDER BY g.users DESC, g.n DESC, g.last DESC LIMIT 100`, days)
	if err != nil {
		return err
	}
	groups, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (group, error) {
		var g group
		err := row.Scan(&g.Fingerprint, &g.Kind, &g.Type, &g.Message, &g.Stack, &g.Count, &g.Users, &g.Count24h, &g.Users24h, &g.First, &g.Last, &g.Versions, &g.OS, &g.Screens, &g.New)
		return g, err
	})
	if err != nil {
		return err
	}
	if groups == nil {
		groups = []group{}
	}
	fps := make([]string, len(groups))
	for i, g := range groups {
		fps[i] = g.Fingerprint
	}
	states, err := s.errorStates(ctx, fps)
	if err != nil {
		return err
	}
	var regressed, resolved, ignored int64
	for i := range groups {
		if st, ok := states[groups[i].Fingerprint]; ok {
			groups[i].State = *st
		} else {
			groups[i].State = errState{Status: "open"}
		}
		switch {
		case groups[i].State.Regressed:
			regressed++
		case groups[i].State.Status == "resolved":
			resolved++
		case groups[i].State.Status == "ignored":
			ignored++
		}
	}
	type day struct {
		Day    string `json:"date"`
		Count  int64  `json:"count"`
		Users  int64  `json:"users"`
		Active int64  `json:"activeUsers"` // 그날 앱을 쓴 사람(화면 기록이나 오류 기록이 있는 사람)
	}
	// 날짜는 한국 시간으로 끊는다(운영자가 보는 날짜). 테이블마다 한 번씩 날짜로 묶어 붙인다
	dayStart := kstMidnight(time.Now()).AddDate(0, 0, -(days - 1))
	rows, err = s.DB.Query(ctx, `
		WITH ce AS (SELECT (at AT TIME ZONE 'Asia/Seoul')::date AS d, count(*) AS n, count(DISTINCT user_id) AS u FROM client_errors WHERE at >= $1 GROUP BY 1),
		ac AS (SELECT d, count(*) AS u FROM (SELECT user_id, (at AT TIME ZONE 'Asia/Seoul')::date AS d FROM events WHERE at >= $1
			UNION SELECT user_id, (at AT TIME ZONE 'Asia/Seoul')::date FROM client_errors WHERE at >= $1) x GROUP BY 1)
		SELECT to_char(days.d, 'YYYY-MM-DD'), COALESCE(ce.n, 0), COALESCE(ce.u, 0), COALESCE(ac.u, 0)
		FROM generate_series($2::date, $3::date, interval '1 day') AS days(d)
		LEFT JOIN ce ON ce.d = days.d::date LEFT JOIN ac ON ac.d = days.d::date
		ORDER BY days.d`, dayStart, dayStart.Format("2006-01-02"), kstMidnight(time.Now()).Format("2006-01-02"))
	if err != nil {
		return err
	}
	daily, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (day, error) {
		var o day
		err := row.Scan(&o.Day, &o.Count, &o.Users, &o.Active)
		return o, err
	})
	if err != nil {
		return err
	}
	// 기간 묶음과 바로 앞의 같은 길이 기간(앞 기간이 30일 보관 밖에 걸치면 prevPartial)
	type win struct {
		Total   int64    `json:"total"`
		Users   int64    `json:"users"`       // 오류를 겪은 사람
		Active  int64    `json:"activeUsers"` // 앱을 쓴 사람(화면 기록이나 오류 기록)
		Screens int64    `json:"screenUsers"` // 화면 기록이 있는 사람(예전 분모)
		ErrFree *float64 `json:"errorFree"`   // 1 - users ÷ activeUsers
	}
	period := func(from, to int) (win, error) {
		var o win
		err := s.DB.QueryRow(ctx, `SELECT
				(SELECT count(*) FROM client_errors WHERE at > now() - make_interval(days => $1) AND at <= now() - make_interval(days => $2)),
				(SELECT count(DISTINCT user_id) FROM client_errors WHERE at > now() - make_interval(days => $1) AND at <= now() - make_interval(days => $2)),
				(SELECT count(*) FROM (SELECT user_id FROM events WHERE at > now() - make_interval(days => $1) AND at <= now() - make_interval(days => $2)
					UNION SELECT user_id FROM client_errors WHERE at > now() - make_interval(days => $1) AND at <= now() - make_interval(days => $2)) x),
				(SELECT count(DISTINCT user_id) FROM events WHERE at > now() - make_interval(days => $1) AND at <= now() - make_interval(days => $2))`, from, to).
			Scan(&o.Total, &o.Users, &o.Active, &o.Screens)
		if o.Active > 0 {
			v := 1 - float64(o.Users)/float64(o.Active)
			o.ErrFree = &v
		}
		return o, err
	}
	cur, err := period(days, 0)
	if err != nil {
		return err
	}
	prev, err := period(2*days, days)
	if err != nil {
		return err
	}
	// 앱 판별: 겪은 사람, 건수, 묶음 수, 이 기간에 처음 나타난 묶음 수(그 묶음의 첫 기록이 이 판)
	type ver struct {
		Version   string `json:"version"`
		Count     int64  `json:"count"`
		Users     int64  `json:"users"`
		Groups    int64  `json:"groups"`
		NewGroups int64  `json:"newGroups"`
	}
	rows, err = s.DB.Query(ctx, `
		WITH fv AS (SELECT DISTINCT ON (fingerprint) fingerprint, app_version, at FROM client_errors ORDER BY fingerprint, at, id),
		nv AS (SELECT app_version, count(*) AS n FROM fv WHERE at > now() - make_interval(days => $1) GROUP BY 1)
		SELECT c.app_version, count(*), count(DISTINCT c.user_id), count(DISTINCT c.fingerprint), COALESCE(max(nv.n), 0)
		FROM client_errors c LEFT JOIN nv ON nv.app_version = c.app_version
		WHERE c.at > now() - make_interval(days => $1) GROUP BY 1`, days)
	if err != nil {
		return err
	}
	versions, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (ver, error) {
		var o ver
		err := row.Scan(&o.Version, &o.Count, &o.Users, &o.Groups, &o.NewGroups)
		return o, err
	})
	if err != nil {
		return err
	}
	if versions == nil {
		versions = []ver{}
	}
	sort.Slice(versions, func(i, j int) bool { return compareVersion(versions[i].Version, versions[j].Version) > 0 })
	// total · users · activeUsers · kinds는 전부터 있던 이름이다(지금 볼 것, 메뉴 숫자가 쓴다)
	writeJSON(w, 200, map[string]any{"days": days, "total": cur.Total, "users": cur.Users, "activeUsers": cur.Active, "kinds": len(groups),
		"period": cur, "prev": prev, "prevPartial": 2*days > clientErrorsKeepDays, "retentionDays": clientErrorsKeepDays,
		"counts": map[string]int64{"regressed": regressed, "resolved": resolved, "ignored": ignored},
		"daily":  daily, "groups": groups, "versions": versions})
	return nil
}

// adminClientErrorDetail은 묶인 오류 하나를 자세히 준다. GET /admin/errors/{fingerprint}?days=N
// 버전 · OS · 화면별 건수와 사람 수, 처음 나타난 버전, 최근 발생 30건(시각 · 버전 · OS · 화면 · 사용자 번호 · 메시지).
func (s *Server) adminClientErrorDetail(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	fp := r.PathValue("fingerprint")
	if fp == "" || len(fp) > 128 {
		return bad
	}
	days := 7
	if v := r.URL.Query().Get("days"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > clientErrorsKeepDays {
			return bad
		}
		days = n
	}
	ctx := r.Context()
	type part struct {
		Name  string `json:"name"`
		Count int64  `json:"count"`
		Users int64  `json:"users"`
	}
	// 칸 이름은 아래 세 가지뿐이다(요청에서 받지 않는다)
	split := func(col string) ([]part, error) {
		rows, err := s.DB.Query(ctx, `SELECT `+col+`, count(*), count(DISTINCT user_id) FROM client_errors
			WHERE fingerprint=$1 AND at > now() - make_interval(days => $2) GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 30`, fp, days)
		if err != nil {
			return nil, err
		}
		out, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (part, error) {
			var o part
			err := row.Scan(&o.Name, &o.Count, &o.Users)
			return o, err
		})
		if out == nil {
			out = []part{}
		}
		return out, err
	}
	versions, err := split("app_version")
	if err != nil {
		return err
	}
	oses, err := split("os")
	if err != nil {
		return err
	}
	screens, err := split("screen")
	if err != nil {
		return err
	}
	type hit struct {
		At      time.Time `json:"at"`
		Version string    `json:"appVersion"`
		OS      string    `json:"os"`
		Screen  string    `json:"screen"`
		User    int64     `json:"userId"`
		Message string    `json:"message"`
	}
	rows, err := s.DB.Query(ctx, `SELECT at, app_version, os, screen, user_id, message FROM client_errors
		WHERE fingerprint=$1 AND at > now() - make_interval(days => $2) ORDER BY at DESC, id DESC LIMIT 30`, fp, days)
	if err != nil {
		return err
	}
	recent, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (hit, error) {
		var o hit
		err := row.Scan(&o.At, &o.Version, &o.OS, &o.Screen, &o.User, &o.Message)
		return o, err
	})
	if err != nil {
		return err
	}
	if len(recent) == 0 {
		return notFound
	}
	// 처음 나타난 버전: 보관 기간 안에서 가장 이른 줄의 버전
	var first string
	if err := s.DB.QueryRow(ctx, `SELECT app_version FROM client_errors WHERE fingerprint=$1 ORDER BY at, id LIMIT 1`, fp).Scan(&first); err != nil {
		return err
	}
	states, err := s.errorStates(ctx, []string{fp})
	if err != nil {
		return err
	}
	state := errState{Status: "open"}
	if st := states[fp]; st != nil {
		state = *st
	}
	writeJSON(w, 200, map[string]any{"days": days, "firstVersion": first, "versions": versions, "os": oses, "screens": screens, "recent": recent, "state": state})
	return nil
}
