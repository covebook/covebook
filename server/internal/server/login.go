package server

import (
	"context"
	"errors"
	"net/http"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
)

// 로그인을 끝내는 곳. 앱 안 로그인(native.go)과 브라우저 로그인의 claim(google.go · apple.go · kakao.go)이 함께 쓴다.
//
// 브라우저 로그인은 callback에서 계정을 바꾸지 않는다. 공급자에게 확인한 신원을 한 번 쓰는 표에 적어 두고, 로그인을 시작한 앱이
// 자기 토큰과 함께 표를 낼 때(claim) 비로소 계정에 붙인다. callback은 누구의 브라우저에서든 열릴 수 있어, 거기서 붙이면 남이 시작한
// 로그인 주소를 받아 누른 사람의 카카오 · 구글 · 애플이 그 남의 계정에 붙는다(2026-12-18 보안 점검).

type loginIdentity struct {
	provider, subject, email, nickname string
	sealed                             string  // 애플 갱신 토큰(암호화한 값)
	clientID                           *string // 애플 앱 안 로그인의 번들 ID. 브라우저 로그인은 없음
}

// loginFits는 표를 만들기 전에 이 신원으로 이어 갈 수 있는지 본다(연결이 끊긴 계정은 끊은 그 계정으로만). 아무것도 바꾸지 않는다
func (s *Server) loginFits(ctx context.Context, source int64, id loginIdentity) error {
	tx, err := s.DB.BeginTx(ctx, pgx.TxOptions{AccessMode: pgx.ReadOnly})
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	return checkRelink(ctx, tx, source, id.provider, id.subject)
}

// finishLogin은 신원을 계정에 붙이고 새 토큰을 준다. source는 로그인을 시작한 계정이다
func (s *Server) finishLogin(ctx context.Context, w http.ResponseWriter, tx pgx.Tx, source int64, id loginIdentity) error {
	if id.subject == "" {
		return expired
	}
	result, err := linkIdentity(ctx, tx, id.provider, id.subject, id.email, id.nickname, source)
	if err != nil {
		return err
	}
	if id.provider == "apple" {
		if _, err = tx.Exec(ctx, "INSERT INTO apple_tokens(user_id,subject,sealed_refresh,client_id) VALUES($1,$2,$3,$4) ON CONFLICT(subject) DO UPDATE SET sealed_refresh=EXCLUDED.sealed_refresh,client_id=EXCLUDED.client_id", result, id.subject, id.sealed, id.clientID); err != nil {
			return err
		}
	}
	if err = recordSwitch(ctx, tx, source, result); err != nil {
		return err
	}
	token, err := issueToken(ctx, tx, result)
	if err != nil {
		return err
	}
	var nick string
	if err = tx.QueryRow(ctx, "SELECT COALESCE(nickname,'') FROM users WHERE id=$1", result).Scan(&nick); err != nil {
		return err
	}
	if err = tx.Commit(ctx); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"userId": result, "token": token, "switched": result != source, "nickname": nick})
	return nil
}

// claimLogin은 앱이 낸 표로 로그인을 끝낸다. take는 표를 지우면서 거기 적힌 신원을 읽는다(없으면 pgx.ErrNoRows)
func (s *Server) claimLogin(w http.ResponseWriter, r *http.Request, take func(tx pgx.Tx, ticket string, source int64) (loginIdentity, error)) error {
	source, err := s.loginUser(r)
	if err != nil {
		return err
	}
	var body struct {
		Ticket string `json:"ticket"`
	}
	if err = decode(r, &body); err != nil {
		return err
	}
	if body.Ticket == "" || len(body.Ticket) > 200 {
		return bad
	}
	ctx := r.Context()
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	id, err := take(tx, hash(body.Ticket), source)
	if errors.Is(err, pgx.ErrNoRows) {
		return expired
	}
	if err != nil {
		return err
	}
	return s.finishLogin(ctx, w, tx, source, id)
}

// logout은 지금 쓰는 로그인 토큰 하나를 못 쓰게 한다. POST /auth/logout
// 앱이 폰의 기록을 지운 뒤 부른다. 전에는 로그아웃해도 서버에서는 그 토큰이 끝없이 살아 있었다(2026-12-18)
func (s *Server) logout(w http.ResponseWriter, r *http.Request) error {
	token, ok := bearer(r.Header.Get("Authorization"))
	if !ok {
		return unauthorized
	}
	// 정지 · 연결 끊김과 상관없이 지운다. 모르는 토큰이어도 같은 답을 준다
	if _, err := s.DB.Exec(r.Context(), "UPDATE api_tokens SET revoked_at=now() WHERE token_hash=$1 AND revoked_at IS NULL", hash(token)); err != nil {
		return err
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}

var loginCleaned struct {
	sync.Mutex
	at time.Time
}

// loginCleanup은 앱이 찾아가지 않은 로그인 표를 지운다(한 시간에 한 번만 실제로 지운다). 표에는 이메일과 이름이 적혀 있다
func (s *Server) loginCleanup(ctx context.Context) {
	loginCleaned.Lock()
	due := time.Since(loginCleaned.at) >= time.Hour
	if due {
		loginCleaned.at = time.Now()
	}
	loginCleaned.Unlock()
	if !due || s.DB == nil {
		return
	}
	for _, q := range []string{
		"DELETE FROM google_logins WHERE expires_at<=now()", "DELETE FROM google_login_tickets WHERE expires_at<=now()",
		"DELETE FROM apple_logins WHERE expires_at<=now()", "DELETE FROM apple_login_tickets WHERE expires_at<=now()",
		"DELETE FROM kakao_logins WHERE created_at < now()-interval '15 minutes'",
	} {
		_, _ = s.DB.Exec(ctx, q)
	}
}
