package server

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

// 결제 문의 기록(V30 support_cases, 이슈 #51): 문의를 언제 받고, 언제 받았다고 회신했고, 무엇을 했는지 적는 장부.
//   - 권한을 주거나 뺏지 않는다. 적기만 한다. 권한은 '스토어에 다시 묻기'(iapkit)만 바꾼다
//   - 이메일 · 전화 · 주문 번호를 적는 칸이 없다. 사용자 번호와 앱 문의 번호로만 잇는다
//   - 회원탈퇴로 계정이 지워지면 사용자 번호는 비워진다(ON DELETE SET NULL). 줄은 남는다
//   - 누가 적고 고쳤는지는 줄(created_by, updated_by)과 조작 기록(admin_audit) 양쪽에 남는다
//   - 닫은 뒤 3년이 지나면 지운다. 열려 있는 줄은 지우지 않는다(처리가 안 끝난 기록이라)

const (
	supportSummaryMax = 1000
	supportActionMax  = 2000
	supportKeepYears  = 3
)

var supportChannels = map[string]bool{"app": true, "email": true, "store": true, "other": true}
var supportKinds = map[string]bool{"withdrawal": true, "refund": true, "no_entitlement": true, "double_charge": true, "sub_state": true, "other": true}

type supportCase struct {
	ID         int64      `json:"id"`
	CreatedAt  time.Time  `json:"createdAt"`
	ReceivedAt time.Time  `json:"receivedAt"`
	Channel    string     `json:"channel"`
	Kind       string     `json:"kind"`
	User       *int64     `json:"userId"`
	Inquiry    *int64     `json:"inquiryId"`
	Summary    string     `json:"summary"`
	Action     string     `json:"action"`
	AckedAt    *time.Time `json:"ackedAt"`
	ClosedAt   *time.Time `json:"closedAt"`
	CreatedBy  string     `json:"createdBy"`
	UpdatedBy  string     `json:"updatedBy"`
}

const supportCols = `id, created_at, received_at, channel, kind, user_id, inquiry_id, summary, action, acked_at, closed_at, created_by, updated_by`

func scanSupport(row pgx.CollectableRow) (supportCase, error) {
	var o supportCase
	err := row.Scan(&o.ID, &o.CreatedAt, &o.ReceivedAt, &o.Channel, &o.Kind, &o.User, &o.Inquiry, &o.Summary, &o.Action, &o.AckedAt, &o.ClosedAt, &o.CreatedBy, &o.UpdatedBy)
	return o, err
}

// adminSupportList는 문의 기록을 준다. GET /admin/support?status=open|closed|all (기본 open) &userId= &kind=
// 열린 것은 받은 지 오래된 순(회신이 늦은 것이 위), 닫은 것은 최근에 닫은 순, all은 최근에 받은 순. 200건까지
// userId · kind는 찾기 조건이다(없으면 전체). 같은 사람이 전에 무엇을 물었는지 볼 때 쓴다
func (s *Server) adminSupportList(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	where, order := "closed_at IS NULL", "received_at, id"
	switch r.URL.Query().Get("status") {
	case "", "open":
	case "closed":
		where, order = "closed_at IS NOT NULL", "closed_at DESC, id DESC"
	case "all": // 찾을 때: 열린 것과 닫은 것을 함께, 최근에 받은 순
		where, order = "true", "received_at DESC, id DESC"
	default:
		return bad
	}
	// 찾기 조건(없으면 전체). 값은 쿼리 인자로만 넘긴다
	var userID *int64
	if v := r.URL.Query().Get("userId"); v != "" {
		n, err := strconv.ParseInt(v, 10, 64)
		if err != nil || n <= 0 {
			return bad
		}
		userID = &n
	}
	var kind *string
	if v := r.URL.Query().Get("kind"); v != "" {
		if !supportKinds[v] {
			return bad
		}
		kind = &v
	}
	rows, err := s.DB.Query(r.Context(), `SELECT `+supportCols+` FROM support_cases WHERE `+where+`
		AND ($1::bigint IS NULL OR user_id=$1) AND ($2::text IS NULL OR kind=$2) ORDER BY `+order+` LIMIT 200`, userID, kind)
	if err != nil {
		return err
	}
	items, err := pgx.CollectRows(rows, scanSupport)
	if err != nil {
		return err
	}
	if items == nil {
		items = []supportCase{}
	}
	writeJSON(w, 200, map[string]any{"items": items})
	return nil
}

// adminSupportCreate는 문의 한 건을 적는다. POST /admin/support
// {"channel","kind","summary", "receivedAt"(없으면 지금), "userId", "inquiryId", "acked"(받았다고 이미 회신했으면 true)}
// 받은 시각은 앞날일 수 없다(시계가 조금 다른 것은 5분까지 봐준다)
func (s *Server) adminSupportCreate(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	var in struct {
		Channel    string     `json:"channel"`
		Kind       string     `json:"kind"`
		Summary    string     `json:"summary"`
		ReceivedAt *time.Time `json:"receivedAt"`
		User       *int64     `json:"userId"`
		Inquiry    *int64     `json:"inquiryId"`
		Acked      bool       `json:"acked"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	summary := strings.TrimSpace(in.Summary)
	if !supportChannels[in.Channel] || !supportKinds[in.Kind] || summary == "" || utf8.RuneCountInString(summary) > supportSummaryMax {
		return bad
	}
	if (in.User != nil && *in.User <= 0) || (in.Inquiry != nil && *in.Inquiry <= 0) {
		return bad
	}
	now := time.Now()
	received := now
	if in.ReceivedAt != nil {
		received = *in.ReceivedAt
		if received.After(now.Add(5 * time.Minute)) {
			return bad
		}
	}
	// 회신 시각: 앱 문의에 답한 것이면 답한 시각을 쓴다(적은 시각이 더 늦다). 아니면 지금
	var acked *time.Time
	if in.Acked {
		acked = &now
	}
	var id int64
	err := s.DB.QueryRow(r.Context(), `INSERT INTO support_cases(received_at, channel, kind, user_id, inquiry_id, summary, acked_at, created_by)
		VALUES($1,$2,$3,$4,$5,$6,
			CASE WHEN $7::timestamptz IS NOT NULL THEN COALESCE((SELECT replied_at FROM inquiries WHERE id=$5 AND user_id=$4), $7) END,
			$8) RETURNING id`, received, in.Channel, in.Kind, in.User, in.Inquiry, summary, acked, who).Scan(&id)
	var pgErr *pgconn.PgError
	if errors.As(err, &pgErr) && pgErr.Code == "23503" { // 없는 사용자 번호
		return apiError{400, "unknown_reference", "그 번호의 사용자가 없어요"}
	}
	if err != nil {
		return err
	}
	auditDetail(r, fmt.Sprintf("case=%d kind=%s channel=%s", id, in.Kind, in.Channel))
	log.Printf("admin support case: id=%d kind=%s channel=%s", id, in.Kind, in.Channel)
	writeJSON(w, 201, map[string]any{"id": id})
	return nil
}

// adminSupportUpdate는 문의 기록 한 줄을 고친다. POST /admin/support/{id}
// 보낸 칸만 바뀐다: {"action": 한 일 전체 글, "acked": true(받았다고 회신함), "closed": true|false(끝냄 | 다시 엶)}
// 회신 시각은 처음 표시한 때로 남는다(다시 보내도 바뀌지 않고, 지울 수 없다). 기한을 지켰는지 보는 값이라서다
func (s *Server) adminSupportUpdate(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	id, err := idParam(r, "id")
	if err != nil {
		return err
	}
	var in struct {
		Action *string `json:"action"`
		Acked  *bool   `json:"acked"`
		Closed *bool   `json:"closed"`
	}
	if err = decode(r, &in); err != nil {
		return err
	}
	if in.Action == nil && in.Acked == nil && in.Closed == nil {
		return bad
	}
	if in.Acked != nil && !*in.Acked {
		return bad
	}
	var action *string
	if in.Action != nil {
		v := strings.TrimSpace(*in.Action)
		if utf8.RuneCountInString(v) > supportActionMax {
			return bad
		}
		action = &v
	}
	rows, err := s.DB.Query(r.Context(), `UPDATE support_cases SET
			action     = COALESCE($2, action),
			acked_at   = CASE WHEN $3::boolean IS TRUE THEN COALESCE(acked_at, now()) ELSE acked_at END,
			closed_at  = CASE WHEN $4::boolean IS TRUE THEN COALESCE(closed_at, now()) WHEN $4::boolean IS FALSE THEN NULL ELSE closed_at END,
			updated_by = $5
		WHERE id=$1 RETURNING `+supportCols, id, action, in.Acked, in.Closed, who)
	if err != nil {
		return err
	}
	item, err := pgx.CollectExactlyOneRow(rows, scanSupport)
	if errors.Is(err, pgx.ErrNoRows) {
		return notFound
	}
	if err != nil {
		return err
	}
	var did []string
	if in.Action != nil {
		did = append(did, "action")
	}
	if in.Acked != nil {
		did = append(did, "acked")
	}
	if in.Closed != nil {
		if *in.Closed {
			did = append(did, "closed")
		} else {
			did = append(did, "reopened")
		}
	}
	auditDetail(r, strings.Join(did, ","))
	writeJSON(w, 200, item)
	return nil
}

var supportCleaned struct {
	sync.Mutex
	at time.Time
}

// supportCleanup은 닫은 뒤 3년이 지난 문의 기록을 지운다(한 시간에 한 번만 실제로 지운다)
func (s *Server) supportCleanup(ctx context.Context) {
	supportCleaned.Lock()
	due := time.Since(supportCleaned.at) >= time.Hour
	if due {
		supportCleaned.at = time.Now()
	}
	supportCleaned.Unlock()
	if !due || s.DB == nil {
		return
	}
	if _, err := s.DB.Exec(ctx, "DELETE FROM support_cases WHERE closed_at < now() - make_interval(years => $1)", supportKeepYears); err != nil {
		log.Printf("support cases cleanup: %v", err)
	}
}
