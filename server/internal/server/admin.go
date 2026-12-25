package server

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"log"
	"net/http"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// 관리자 페이지(GET /admin)와 문의 답변 경로.
//   - 페이지는 누구에게나 같은 정적 HTML이다. 비밀은 들어 있지 않다. 자료는 로그인한 페이지가 X-Admin-Session을 붙여 /admin/... JSON 경로에서 받아 온다
//     (신고 /admin/reports, 결제 /admin/iap/..., 문의 /admin/inquiries). 세션이 없거나 틀리면 그 경로들은 없는 경로처럼 404다
//   - 세션 값은 쿠키가 아니라 요청 헤더로만 간다. 브라우저가 알아서 붙이는 값이 아니라서 다른 사이트가 운영자 브라우저를 시켜 요청을 보내도 세션이 실리지 않는다
//   - 운영자는 저마다 자기 계정으로 들어온다. 무언가를 바꾸는 요청은 누가 했는지와 함께 로그에 남는다(community.go의 adminAudit).
//     기록은 로그 한 줄과 DB(V29 admin_audit, admin_audit.go, 3년 보관)에 남는다

// adminCSP는 페이지에 든 <script>와 <style>의 해시만 허용하는 정책을 만든다. 페이지를 고치면 해시도 따라 바뀐다.
// 밖에서 스크립트·그림·글꼴을 불러올 수 없고(글꼴은 이 서버의 /admin/font/만), 요청은 같은 출처로만 가며, 다른 사이트가 이 페이지를 틀 안에 넣을 수 없다
// blob:은 페이지가 세션 헤더를 붙여 받아 온 그림과 영상(마케팅 검수의 초안 파일)을 보이는 데만 쓴다. 주소로는 세션을 실을 수 없어서다
func adminCSP(html []byte) string {
	src := func(tag string) string {
		open, end := []byte("<"+tag+">"), []byte("</"+tag+">")
		i := bytes.Index(html, open)
		if i < 0 {
			return "'none'"
		}
		body := html[i+len(open):]
		j := bytes.Index(body, end)
		if j < 0 {
			return "'none'"
		}
		sum := sha256.Sum256(body[:j])
		return "'sha256-" + base64.StdEncoding.EncodeToString(sum[:]) + "'"
	}
	return "default-src 'none'; script-src " + src("script") + "; style-src " + src("style") +
		"; font-src 'self'; connect-src 'self'; img-src 'self' blob:; media-src blob:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
}

func adminPage() http.HandlerFunc {
	b, err := site.ReadFile("site/admin.html")
	if err != nil {
		return http.NotFound
	}
	csp := adminCSP(b)
	return func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Content-Type", "text/html; charset=utf-8")
		h.Set("Content-Security-Policy", csp)
		h.Set("X-Frame-Options", "DENY")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Cache-Control", "no-store")
		h.Set("X-Robots-Tag", "noindex, nofollow")
		_, _ = w.Write(b)
	}
}

// adminInquiries는 문의를 준다. GET /admin/inquiries?status=open|answered (기본 open). 오래된 것부터 200건.
// 답장 받을 이메일은 내보내지 않는다(답은 앱 안에서 받는다, V23).
func (s *Server) adminInquiries(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	status := r.URL.Query().Get("status")
	if status == "" {
		status = "open"
	}
	if status != "open" && status != "answered" {
		return bad
	}
	order := "created_at"
	if status == "answered" {
		order = "replied_at DESC NULLS LAST"
	}
	rows, err := s.DB.Query(r.Context(), `SELECT id, user_id, category, body, COALESCE(app_version,''), COALESCE(platform,''), COALESCE(os_version,''),
			status, COALESCE(reply,''), created_at, replied_at, reply_read_at,
			(SELECT max(c.id) FROM support_cases c WHERE c.inquiry_id=inquiries.id AND c.user_id=inquiries.user_id)
		FROM inquiries WHERE status=$1 ORDER BY `+order+`, id LIMIT 200`, status)
	if err != nil {
		return err
	}
	type item struct {
		ID         int64      `json:"id"`
		User       int64      `json:"userId"`
		Category   string     `json:"category"`
		Body       string     `json:"body"`
		AppVersion string     `json:"appVersion"`
		Platform   string     `json:"platform"`
		OSVersion  string     `json:"osVersion"`
		Status     string     `json:"status"`
		Reply      string     `json:"reply"`
		CreatedAt  time.Time  `json:"createdAt"`
		RepliedAt  *time.Time `json:"repliedAt"`
		ReadAt     *time.Time `json:"replyReadAt"`
		Case       *int64     `json:"supportCaseId"` // 이 문의로 남긴 결제 문의 처리 기록(없으면 null)
	}
	items, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (item, error) {
		var o item
		err := row.Scan(&o.ID, &o.User, &o.Category, &o.Body, &o.AppVersion, &o.Platform, &o.OSVersion, &o.Status, &o.Reply, &o.CreatedAt, &o.RepliedAt, &o.ReadAt, &o.Case)
		return o, err
	})
	if err != nil {
		return err
	}
	if items == nil {
		items = []item{}
	}
	writeJSON(w, 200, map[string]any{"items": items})
	return nil
}

// adminReply는 문의에 답을 적는다. POST /admin/inquiries/{id}/reply {"reply":"..."}
// 앱의 내 정보 › 문의하기에 '새 답변'으로 뜬다. 이미 답한 문의에 다시 보내면 답을 고치고 다시 '새 답변'이 된다.
func (s *Server) adminReply(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err := idParam(r, "id")
	if err != nil {
		return err
	}
	var in struct {
		Reply string `json:"reply"`
	}
	if err = decode(r, &in); err != nil {
		return err
	}
	reply := strings.TrimSpace(in.Reply)
	if reply == "" || utf8.RuneCountInString(reply) > inquiryBodyMax {
		return bad
	}
	var user int64
	var at time.Time
	err = s.DB.QueryRow(r.Context(), `UPDATE inquiries SET reply=$2, replied_at=now(), reply_read_at=NULL, status='answered' WHERE id=$1 RETURNING user_id, replied_at`, id, reply).Scan(&user, &at)
	if errors.Is(err, pgx.ErrNoRows) {
		return notFound
	}
	if err != nil {
		return err
	}
	// 누가 답했는지는 adminAudit가 남긴다. 여기서는 어느 사용자의 문의인지와 글자 수를 둔다(본문은 남기지 않는다)
	log.Printf("admin inquiry reply: inquiry=%d user=%d chars=%d", id, user, utf8.RuneCountInString(reply))
	if s.fcm != nil {
		// 푸시는 보조다: 적지 못해도 답은 저장됐다. 답의 내용은 잠금 화면에 보일 수 있어 넣지 않는다
		if err = s.pushToUser(r.Context(), "reply", fmt.Sprintf("%d:%d", id, at.UnixMilli()), user, "문의에 답변이 왔어요", "누르면 답변을 볼 수 있어요.", "inquiry"); err != nil {
			log.Printf("push reply: %v", err)
		}
		s.wakePush()
	}
	writeJSON(w, 200, map[string]any{"id": id, "status": "answered"})
	return nil
}

// adminOverview는 이용 현황을 준다. GET /admin/overview
// 새로 모으는 것은 없다. 이미 있는 테이블을 센 숫자뿐이고 개인을 가리키는 값은 내보내지 않는다.
// - 활성 사용자: 로그인 토큰을 마지막으로 쓴 시각(api_tokens.last_used_at, 한 시간에 한 번 갱신)으로 센다
// - 날짜는 한국 시간으로 자른다. 지운 기록(deleted_at)은 세지 않는다
func (s *Server) adminOverview(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	ctx := r.Context()
	var o struct {
		Users      int64 `json:"users"`
		Reviewers  int64 `json:"reviewers"` // 회원 수에서 뺀 스토어 심사 계정
		New1       int64 `json:"newToday"`
		New7       int64 `json:"new7d"`
		New30      int64 `json:"new30d"`
		Active1    int64 `json:"active1d"`
		Active7    int64 `json:"active7d"`
		Active30   int64 `json:"active30d"`
		Books      int64 `json:"books"`
		Sessions   int64 `json:"sessions"`
		Bookmarks  int64 `json:"bookmarks"`
		Essays     int64 `json:"essays"`
		ReadMin7   int64 `json:"readMinutes7d"`
		OpenAsks   int64 `json:"openInquiries"`
		WithBooks  int64 `json:"usersWithBooks"`
		WithReads7 int64 `json:"usersReading7d"`
	}
	const today = "date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul'"
	err := s.DB.QueryRow(ctx, `SELECT
		(SELECT count(*) FROM users u WHERE `+isMember+`),
		(SELECT count(*) FROM users u WHERE `+isSignedUp+` AND `+isReviewer+`),
		(SELECT count(*) FROM users u WHERE created_at >= `+today+` AND `+isMember+`),
		(SELECT count(*) FROM users u WHERE created_at >= now()-interval '7 days' AND `+isMember+`),
		(SELECT count(*) FROM users u WHERE created_at >= now()-interval '30 days' AND `+isMember+`),
		(SELECT count(DISTINCT t.user_id) FROM api_tokens t JOIN users u ON u.id=t.user_id WHERE t.last_used_at >= now()-interval '1 day' AND `+isMember+`),
		(SELECT count(DISTINCT t.user_id) FROM api_tokens t JOIN users u ON u.id=t.user_id WHERE t.last_used_at >= now()-interval '7 days' AND `+isMember+`),
		(SELECT count(DISTINCT t.user_id) FROM api_tokens t JOIN users u ON u.id=t.user_id WHERE t.last_used_at >= now()-interval '30 days' AND `+isMember+`),
		(SELECT count(*) FROM my_books WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+`),
		(SELECT count(*) FROM sessions WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+`),
		(SELECT count(*) FROM bookmarks WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+`),
		(SELECT count(*) FROM essays WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+`),
		(SELECT floor(COALESCE(sum(duration_ms),0)/60000)::bigint FROM sessions WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+` AND started_at >= now()-interval '7 days'),
		(SELECT count(*) FROM inquiries WHERE status='open'),
		(SELECT count(DISTINCT user_id) FROM my_books WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+`),
		(SELECT count(DISTINCT user_id) FROM sessions WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+` AND started_at >= now()-interval '7 days')`).
		Scan(&o.Users, &o.Reviewers, &o.New1, &o.New7, &o.New30, &o.Active1, &o.Active7, &o.Active30, &o.Books, &o.Sessions, &o.Bookmarks, &o.Essays, &o.ReadMin7, &o.OpenAsks, &o.WithBooks, &o.WithReads7)
	if err != nil {
		return err
	}
	// 날마다 새로 생긴 수(한국 날짜). 없는 날은 0으로 채운다. days=N(기본 14, 3650까지) 또는 days=all(첫 가입일부터)
	span := 14
	if v := r.URL.Query().Get("days"); v == "all" {
		if err := s.DB.QueryRow(ctx, `SELECT LEAST(3650, GREATEST(1, (now() AT TIME ZONE 'Asia/Seoul')::date
			- COALESCE((SELECT (min(created_at) AT TIME ZONE 'Asia/Seoul')::date FROM users), (now() AT TIME ZONE 'Asia/Seoul')::date) + 1))`).Scan(&span); err != nil {
			return err
		}
	} else if v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > 3650 {
			return bad
		}
		span = n
	}
	// 날마다 테이블을 다시 훑지 않게, 테이블마다 한 번씩 날짜로 묶어 붙인다
	const kst = "AT TIME ZONE 'Asia/Seoul')::date"
	rows, err := s.DB.Query(ctx, `WITH days AS (
			SELECT generate_series((now() AT TIME ZONE 'Asia/Seoul')::date - ($1::int - 1), (now() AT TIME ZONE 'Asia/Seoul')::date, interval '1 day')::date AS d),
		u AS (SELECT (created_at `+kst+` AS d, count(*) AS n FROM users u WHERE `+isMember+` GROUP BY 1),
		b AS (SELECT (created_at `+kst+` AS d, count(*) AS n FROM my_books WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+` GROUP BY 1),
		x AS (SELECT (started_at `+kst+` AS d, count(*) AS n, count(DISTINCT user_id) AS readers FROM sessions WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+` GROUP BY 1),
		m AS (SELECT (created_at `+kst+` AS d, count(*) AS n FROM bookmarks WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+` GROUP BY 1),
		e AS (SELECT (created_at `+kst+` AS d, count(*) AS n FROM essays WHERE deleted_at IS NULL AND user_id NOT IN `+reviewerIDs+` GROUP BY 1)
		SELECT to_char(days.d, 'YYYY-MM-DD'), COALESCE(u.n,0), COALESCE(b.n,0), COALESCE(x.n,0), COALESCE(x.readers,0), COALESCE(m.n,0), COALESCE(e.n,0)
		FROM days LEFT JOIN u ON u.d=days.d LEFT JOIN b ON b.d=days.d LEFT JOIN x ON x.d=days.d LEFT JOIN m ON m.d=days.d LEFT JOIN e ON e.d=days.d
		ORDER BY days.d DESC`, span)
	if err != nil {
		return err
	}
	type day struct {
		Date      string `json:"date"`
		Signups   int64  `json:"signups"`
		Books     int64  `json:"books"`
		Sessions  int64  `json:"sessions"`
		Readers   int64  `json:"readers"`
		Bookmarks int64  `json:"bookmarks"`
		Essays    int64  `json:"essays"`
	}
	days, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (day, error) {
		var d day
		err := row.Scan(&d.Date, &d.Signups, &d.Books, &d.Sessions, &d.Readers, &d.Bookmarks, &d.Essays)
		return d, err
	})
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"totals": o, "days": days, "span": span})
	return nil
}
