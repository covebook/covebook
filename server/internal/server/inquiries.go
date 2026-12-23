package server

import (
	"context"
	"errors"
	"net/http"
	"net/mail"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// 앱 안 문의(내 정보 › 문의하기, 2026-11-30 사용자 'db에 누가 언제 어떻게 문의 내용, 하루 최대 3개 00시 기준').
// 한 사람이 한국 시간 하루에 inquiryDailyLimit개까지 보낸다. 한국은 일광 절약 시간이 없어 +9 고정 시간대로 센다
// (운영 이미지에 시간대 자료가 없어도 같게).
const inquiryDailyLimit = 3

var kst = time.FixedZone("KST", 9*60*60)

// 문의 종류(앱의 고르는 칸과 같은 이름)
var inquiryCategories = map[string]bool{"bug": true, "idea": true, "account": true, "payment": true, "other": true}

const (
	inquiryBodyMax  = 2000
	inquiryShortMax = 200
)

var inquiryLimit = apiError{429, "inquiry_limit", "문의는 하루 3개까지 보낼 수 있어요. 오늘 밤 12시가 지나면 다시 보낼 수 있어요."}

// inquiryDay는 t가 속한 한국 시간 하루의 시작(0시)과 다음 날 0시
func inquiryDay(t time.Time) (time.Time, time.Time) {
	k := t.In(kst)
	start := time.Date(k.Year(), k.Month(), k.Day(), 0, 0, 0, 0, kst)
	return start, start.AddDate(0, 0, 1)
}

type inquiryInput struct {
	Category   string `json:"category"`
	Body       string `json:"body"`
	ReplyEmail string `json:"replyEmail"`
	AppVersion string `json:"appVersion"`
	Platform   string `json:"platform"`
	OSVersion  string `json:"osVersion"`
}

// 빈 칸이면 NULL, 너무 길면 자른다(기기 정보는 참고용이라 거절하지 않는다)
func shortText(s string) any {
	s = strings.TrimSpace(s)
	if s == "" {
		return nil
	}
	if utf8.RuneCountInString(s) > inquiryShortMax {
		s = string([]rune(s)[:inquiryShortMax])
	}
	return s
}

// checkInquiry는 받은 문의를 다듬는다: 종류는 정한 것만, 본문은 비지 않고 2000자까지, 답장 이메일은 적었으면 주소 모양
func checkInquiry(in inquiryInput) (inquiryInput, error) {
	in.Category = strings.TrimSpace(in.Category)
	in.Body = strings.TrimSpace(in.Body)
	in.ReplyEmail = strings.TrimSpace(in.ReplyEmail)
	if !inquiryCategories[in.Category] || in.Body == "" || utf8.RuneCountInString(in.Body) > inquiryBodyMax {
		return in, bad
	}
	if in.ReplyEmail != "" {
		a, err := mail.ParseAddress(in.ReplyEmail)
		if err != nil || a.Address != in.ReplyEmail || len(in.ReplyEmail) > inquiryShortMax {
			return in, apiError{400, "bad_email", "답장 받을 이메일 주소를 확인해 주세요"}
		}
	}
	return in, nil
}

// 오늘(한국 시간) 보낸 문의 수
func inquiriesToday(ctx context.Context, q interface {
	QueryRow(context.Context, string, ...any) pgx.Row
}, user int64, now time.Time) (int, time.Time, error) {
	start, next := inquiryDay(now)
	var n int
	err := q.QueryRow(ctx, "SELECT count(*) FROM inquiries WHERE user_id=$1 AND created_at >= $2", user, start).Scan(&n)
	return n, next, err
}

// GET /inquiries/today: 오늘 보낸 수 · 하루 한도 · 다시 채워지는 때(앱이 남은 수를 보이고 단추를 끈다)
func (s *Server) inquiryToday(w http.ResponseWriter, r *http.Request) error {
	user, err := s.userAny(r)
	if err != nil {
		return err
	}
	n, next, err := inquiriesToday(r.Context(), s.DB, user, time.Now())
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"used": n, "limit": inquiryDailyLimit, "resetAt": next.UTC().Format(time.RFC3339)})
	return nil
}

// POST /inquiries: 문의 하나를 남긴다. 같은 사람의 문의는 사용자 행을 잠가 차례로 세어(동시에 눌러도) 하루 3개를 넘지 않는다
func (s *Server) postInquiry(w http.ResponseWriter, r *http.Request) error {
	user, err := s.userAny(r)
	if err != nil {
		return err
	}
	var in inquiryInput
	if err = decode(r, &in); err != nil {
		return err
	}
	if in, err = checkInquiry(in); err != nil {
		return err
	}
	ctx := r.Context()
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	var locked int64
	if err = tx.QueryRow(ctx, "SELECT id FROM users WHERE id=$1 FOR UPDATE", user).Scan(&locked); err != nil {
		return err
	}
	n, next, err := inquiriesToday(ctx, tx, user, time.Now())
	if err != nil {
		return err
	}
	var id int64
	var at time.Time
	// 보냈는데 응답만 끊겨 다시 보낸 같은 글: 새로 남기지 않고 받은 것으로 답한다(하루 한도도 한 번만 쓴다)
	err = tx.QueryRow(ctx, "SELECT id,created_at FROM inquiries WHERE user_id=$1 AND category=$2 AND body=$3 AND created_at > now()-interval '10 minutes' ORDER BY id DESC LIMIT 1", user, in.Category, in.Body).Scan(&id, &at)
	if err == nil {
		writeJSON(w, 201, map[string]any{"id": id, "createdAt": at.UTC().Format(time.RFC3339), "used": n, "limit": inquiryDailyLimit, "resetAt": next.UTC().Format(time.RFC3339)})
		return nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	if n >= inquiryDailyLimit {
		return inquiryLimit
	}
	err = tx.QueryRow(ctx, "INSERT INTO inquiries (user_id,category,body,reply_email,app_version,platform,os_version) VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id,created_at",
		user, in.Category, in.Body, shortText(in.ReplyEmail), shortText(in.AppVersion), shortText(in.Platform), shortText(in.OSVersion)).Scan(&id, &at)
	if err != nil {
		return err
	}
	if err = tx.Commit(ctx); err != nil {
		return err
	}
	writeJSON(w, 201, map[string]any{"id": id, "createdAt": at.UTC().Format(time.RFC3339), "used": n + 1, "limit": inquiryDailyLimit, "resetAt": next.UTC().Format(time.RFC3339)})
	return nil
}

// GET /inquiries: 내 문의(최근 50개)와 답, 아직 안 읽은 답 수(앱 내 정보 '새 답변 N' · 문의하기 '내 문의')
func (s *Server) myInquiries(w http.ResponseWriter, r *http.Request) error {
	user, err := s.userAny(r)
	if err != nil {
		return err
	}
	rows, err := s.DB.Query(r.Context(), "SELECT id,category,body,status,reply,created_at,replied_at,(replied_at IS NOT NULL AND reply_read_at IS NULL) FROM inquiries WHERE user_id=$1 ORDER BY created_at DESC LIMIT 50", user)
	if err != nil {
		return err
	}
	defer rows.Close()
	items := []map[string]any{}
	unread := 0
	for rows.Next() {
		var id int64
		var category, body, status string
		var reply *string
		var created time.Time
		var replied *time.Time
		var fresh bool
		if err = rows.Scan(&id, &category, &body, &status, &reply, &created, &replied, &fresh); err != nil {
			return err
		}
		item := map[string]any{"id": id, "category": category, "body": body, "status": status, "createdAt": created.UTC().Format(time.RFC3339), "unread": fresh}
		if reply != nil && replied != nil {
			item["reply"] = *reply
			item["repliedAt"] = replied.UTC().Format(time.RFC3339)
		}
		if fresh {
			unread++
		}
		items = append(items, item)
	}
	if err = rows.Err(); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"items": items, "unread": unread})
	return nil
}

// POST /inquiries/read: 받은 답을 모두 읽음으로(문의하기 화면을 열면)
func (s *Server) readInquiryReplies(w http.ResponseWriter, r *http.Request) error {
	user, err := s.userAny(r)
	if err != nil {
		return err
	}
	if _, err = s.DB.Exec(r.Context(), "UPDATE inquiries SET reply_read_at=now() WHERE user_id=$1 AND replied_at IS NOT NULL AND reply_read_at IS NULL", user); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"ok": true})
	return nil
}

