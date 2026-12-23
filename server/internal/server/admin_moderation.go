package server

import (
	"errors"
	"log"
	"net/http"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// 운영자가 회원에게 하는 일: 이용 정지 · 정지 풀기, 계정 삭제(2026-12-16).
//   - 정지하면 그 계정의 앱 요청을 403으로 거절한다(동기화, 사진, 로그인 연결). 앱은 아래 문구를 그대로 보여 준다.
//     정지 중에도 되는 것: 내 정보 보기, 문의하기, 회원탈퇴, 결제 확인 · 환불 같은 결제 경로(server.go userAny를 쓰는 곳).
//     막으면 이의를 낼 길과 자기 자료를 지울 길이 없어지고, 이미 낸 돈의 처리가 멈추기 때문이다
//   - 기기에 있는 기록은 정지로 지워지지 않는다. 앱은 서버 없이도 기기의 책장을 보여 준다
//   - 삭제는 앱의 회원탈퇴와 같은 길이다(deletion.go): 접근을 바로 막고, 사진까지 지우고, 카카오 · 애플 연결을 끊는다. 되돌릴 수 없다
//   - 운영자 등급인 계정은 정지도 삭제도 하지 않는다. 먼저 등급을 빼야 한다(실수로 운영자를 없애 들어올 사람이 없어지지 않게)
//   - 누가 했는지는 조작 기록에 남는다. 정지 까닭은 조작 기록에 적지 않는다(글에 개인정보가 섞일 수 있다)
const suspendReasonMax = 300

var (
	accountSuspended = apiError{403, "account_suspended", "이용이 정지된 계정이에요. 궁금한 점은 '내 정보 › 문의하기'로 알려 주세요."}
	adminIsOperator  = apiError{409, "admin_is_operator", "운영자 계정이에요. 먼저 '운영자' 화면에서 등급을 빼 주세요."}
)

// adminSuspension은 한 계정을 정지하거나 푼다. POST /admin/users/{id}/suspension {"suspended":true,"reason":"..."}
// 정지할 때는 까닭을 꼭 적는다(나중에 문의가 오면 왜 정지했는지 알아야 한다). 이미 정지한 계정에 다시 보내면 까닭만 바뀐다
func (s *Server) adminSuspension(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id < 1 {
		return bad
	}
	var in struct {
		Suspended *bool  `json:"suspended"`
		Reason    string `json:"reason"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 4<<10)
	if err = decode(r, &in); err != nil {
		return err
	}
	reason := strings.TrimSpace(in.Reason)
	if in.Suspended == nil || *in.Suspended && (reason == "" || utf8.RuneCountInString(reason) > suspendReasonMax) {
		return bad
	}
	// 등급은 같은 문장에서 본다: 확인과 정지 사이에 운영자가 된 계정이 정지되지 않게
	var tag interface{ RowsAffected() int64 }
	if *in.Suspended {
		tag, err = s.DB.Exec(r.Context(), "UPDATE users SET suspended_at=COALESCE(suspended_at, now()), suspended_reason=$2 WHERE id=$1 AND role<>'admin'", id, reason)
	} else {
		tag, err = s.DB.Exec(r.Context(), "UPDATE users SET suspended_at=NULL, suspended_reason=NULL WHERE id=$1", id)
	}
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return s.adminNotManageable(r, id)
	}
	auditDetail(r, "suspended="+strconv.FormatBool(*in.Suspended))
	writeJSON(w, 200, map[string]any{"userId": id, "suspended": *in.Suspended})
	return nil
}

// adminReviewer는 한 계정이 스토어 심사 계정인지 정한다. POST /admin/users/{id}/reviewer {reviewer}
// 자동으로 가린 것(admin_members.go isReviewer)보다 먼저다. 회원 수와 통계에서 빼는 데만 쓰고, 그 계정이 앱을 쓰는 데는 아무 영향이 없다
func (s *Server) adminReviewer(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id < 1 {
		return bad
	}
	var in struct {
		Reviewer *bool `json:"reviewer"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 4<<10)
	if err = decode(r, &in); err != nil {
		return err
	}
	if in.Reviewer == nil {
		return bad
	}
	tag, err := s.DB.Exec(r.Context(), "UPDATE users SET store_reviewer=$2 WHERE id=$1 AND role<>'admin'", id, *in.Reviewer)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return s.adminNotManageable(r, id)
	}
	auditDetail(r, "reviewer="+strconv.FormatBool(*in.Reviewer))
	writeJSON(w, 200, map[string]any{"userId": id, "reviewer": *in.Reviewer})
	return nil
}

// adminDeleteUser는 한 계정을 지운다. DELETE /admin/users/{id}
// 앱의 회원탈퇴와 같은 일을 한다. 이탈 통계(churn_exits)에는 넣지 않는다: 스스로 떠난 사람이 아니다
func (s *Server) adminDeleteUser(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id < 1 {
		return bad
	}
	err = s.requestDeletion(r.Context(), id, "", churnExit{via: churnViaAdmin})
	if errors.Is(err, pgx.ErrNoRows) {
		return notFound
	}
	if err != nil {
		return err
	}
	s.wakeDeletionWorker()
	log.Printf("admin account deletion requested: user=%d", id)
	writeJSON(w, 202, map[string]any{"userId": id, "deletion": "requested"})
	return nil
}

// adminNotManageable은 아무 줄도 바뀌지 않은 까닭을 가린다: 없는 번호거나 운영자 계정
func (s *Server) adminNotManageable(r *http.Request, id int64) error {
	var found bool
	if err := s.DB.QueryRow(r.Context(), "SELECT EXISTS(SELECT 1 FROM users WHERE id=$1)", id).Scan(&found); err != nil {
		return err
	}
	if !found {
		return notFound
	}
	return adminIsOperator
}
