package server

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"github.com/jackc/pgx/v5"
	"github.com/yuntyu01/chaekjang-hankyeon/server/internal/appleauth"
	"log"
	"net/http"
	"os"
	"strings"
)

func (s *Server) appleClient() (*appleauth.Client, error) {
	return appleauth.FromEnv(strings.TrimRight(os.Getenv("PUBLIC_BASE_URL"), "/")+"/auth/apple/callback", s.HTTP)
}
func (s *Server) appleEnabled() bool { _, err := s.appleClient(); return err == nil }

func (s *Server) appleStart(w http.ResponseWriter, r *http.Request) error {
	user, err := s.user(r)
	if err != nil {
		return err
	}
	if !s.appleEnabled() {
		return apiError{503, "not_configured", "Apple 로그인이 아직 준비되지 않았어요"}
	}
	var body struct {
		ReturnURL string `json:"returnUrl"`
		Lifecycle string `json:"accountLifecycle"`
	}
	if err = decode(r, &body); err != nil {
		return err
	}
	if body.Lifecycle != "1" {
		return lifecycleError()
	}
	if body.ReturnURL != "chaekjang://auth/apple" {
		return bad
	}
	state, err := random(32)
	if err != nil {
		return err
	}
	nonce, err := random(32)
	if err != nil {
		return err
	}
	verifier, err := random(32)
	if err != nil {
		return err
	}
	if _, err = s.DB.Exec(r.Context(), "DELETE FROM apple_logins WHERE expires_at<=now()"); err != nil {
		return err
	}
	if _, err = s.DB.Exec(r.Context(), "DELETE FROM apple_login_tickets WHERE expires_at<=now()"); err != nil {
		return err
	}
	if _, err = s.DB.Exec(r.Context(), "INSERT INTO apple_logins(state_hash,user_id,return_url,nonce_hash,upstream_verifier) VALUES($1,$2,$3,$4,$5)", hash(state), user, body.ReturnURL, hash(nonce), verifier); err != nil {
		return err
	}
	client, _ := s.appleClient()
	writeJSON(w, 200, map[string]string{"url": client.AuthorizationURL(state, nonce)})
	return nil
}

func (s *Server) appleCallback(w http.ResponseWriter, r *http.Request) error {
	r.Body = http.MaxBytesReader(w, r.Body, 16384)
	if r.ParseForm() != nil {
		return bad
	}
	if !s.appleEnabled() {
		return upstream
	}
	state := r.PostForm.Get("state")
	if state == "" || len(state) > 200 {
		return expired
	}
	var source int64
	var ret, nonceHash, verifier string
	err := s.DB.QueryRow(r.Context(), "DELETE FROM apple_logins WHERE state_hash=$1 AND expires_at>now() RETURNING user_id,return_url,nonce_hash,upstream_verifier", hash(state)).Scan(&source, &ret, &nonceHash, &verifier)
	if errors.Is(err, pgx.ErrNoRows) {
		return expired
	}
	if err != nil {
		return err
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	code := r.PostForm.Get("code")
	if r.PostForm.Get("error") != "" || code == "" || len(code) > 4096 {
		http.Redirect(w, r, redirectParam(ret, "error", "denied"), http.StatusFound)
		return nil
	}
	nonceBytes, err := hex.DecodeString(nonceHash)
	if err != nil {
		return expired
	}
	client, _ := s.appleClient()
	identity, err := client.Exchange(r.Context(), code, nonceBytes)
	if err != nil {
		http.Redirect(w, r, redirectParam(ret, "error", "failed"), http.StatusFound)
		return nil
	}
	tx, err := s.DB.Begin(r.Context())
	if err != nil {
		return err
	}
	defer tx.Rollback(r.Context())
	result, err := linkIdentity(r.Context(), tx, "apple", identity.Subject, identity.Email, "", source)
	if err != nil {
		return err
	}
	if _, err = tx.Exec(r.Context(), "INSERT INTO apple_tokens(user_id,subject,sealed_refresh) VALUES($1,$2,$3) ON CONFLICT(subject) DO UPDATE SET sealed_refresh=EXCLUDED.sealed_refresh,client_id=NULL", result, identity.Subject, identity.SealedRefresh); err != nil {
		return err
	}
	ticket, err := random(32)
	if err != nil {
		return err
	}
	if _, err = tx.Exec(r.Context(), "INSERT INTO apple_login_tickets(ticket_hash,source_user_id,result_user_id) VALUES($1,$2,$3)", hash(ticket), source, result); err != nil {
		return err
	}
	if err = tx.Commit(r.Context()); err != nil {
		return err
	}
	http.Redirect(w, r, redirectParam(ret, "ticket", ticket), http.StatusFound)
	return nil
}

func (s *Server) appleClaim(w http.ResponseWriter, r *http.Request) error {
	source, err := s.user(r)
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
	tx, err := s.DB.Begin(r.Context())
	if err != nil {
		return err
	}
	defer tx.Rollback(r.Context())
	var result int64
	err = tx.QueryRow(r.Context(), "DELETE FROM apple_login_tickets WHERE ticket_hash=$1 AND source_user_id=$2 AND expires_at>now() RETURNING result_user_id", hash(body.Ticket), source).Scan(&result)
	if errors.Is(err, pgx.ErrNoRows) {
		return expired
	}
	if err != nil {
		return err
	}
	if err = recordSwitch(r.Context(), tx, source, result); err != nil {
		return err
	}
	token, err := issueToken(r.Context(), tx, result)
	if err != nil {
		return err
	}
	var nickname string
	if err = tx.QueryRow(r.Context(), "SELECT COALESCE(nickname,'') FROM users WHERE id=$1", result).Scan(&nickname); err != nil {
		return err
	}
	if err = tx.Commit(r.Context()); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"userId": result, "token": token, "switched": result != source, "nickname": nickname})
	return nil
}

// appleNotificationMax는 애플 서버 알림 본문의 최대 크기다
const appleNotificationMax = 64 << 10

// appleNotification은 애플 로그인 서버 간 알림을 받는다(POST /auth/apple/notifications, 이슈 #52).
// 한국 개발자는 Services ID에 이 주소를 알려야 한다(심사 지침 5.1.1(v)). 본문은 {"payload":"<JWT>"}이다.
//   - 서명, iss, aud(웹 Services ID 또는 번들 ID), 만료를 확인한다. 실패는 401이다(애플이 다시 보내도 같은 결과라 5xx를 쓰지 않는다)
//   - 애플 공개 키를 가져오지 못한 것은 우리 쪽 문제라 503이다
//   - 통과하면 이벤트 종류와 "우리 계정에 그 sub가 있는지"만 로그 한 줄로 남기고 200을 준다. 로그에 이메일, sub, JWT는 남기지 않는다
//   - 계정 데이터는 바꾸지 않는다. 연결 해제 표시나 삭제 예약은 앱 주인이 정해야 해서 이번에는 하지 않았다(이슈 #52에서 결정).
//     계정이 있다고 로그에 남은 consent-revoked·account-deleted를 이슈에서 어떻게 다룰지 정한 뒤 여기에 붙인다
//   - 애플 로그인 설정이 없는 서버에서는 없는 경로처럼 404다
func (s *Server) appleNotification(w http.ResponseWriter, r *http.Request) error {
	web, err := s.appleClient()
	if err != nil {
		return notFound
	}
	r.Body = http.MaxBytesReader(w, r.Body, appleNotificationMax)
	var body struct {
		Payload string `json:"payload"`
	}
	if err = json.NewDecoder(r.Body).Decode(&body); err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			return apiError{413, "payload_too_large", "본문이 너무 커요"}
		}
		return bad
	}
	if body.Payload == "" {
		return bad
	}
	clients := []*appleauth.Client{web}
	if native, nerr := appleauth.NativeFromEnv(s.HTTP); nerr == nil {
		clients = append(clients, native)
	}
	// aud가 웹 Services ID이거나 번들 ID인 알림을 받는다. 하나라도 통과하면 된다
	var note appleauth.Notification
	var unavailable, ok bool
	for _, c := range clients {
		n, verr := c.VerifyNotification(r.Context(), body.Payload)
		if verr == nil {
			note, ok = n, true
			break
		}
		if errors.Is(verr, appleauth.ErrNotificationUnavailable) {
			unavailable = true
		}
	}
	if !ok {
		if unavailable {
			return apiError{503, "apple_keys_unavailable", "애플 공개 키를 가져오지 못했어요"}
		}
		return apiError{401, "invalid_notification", "알림을 확인하지 못했어요"}
	}
	var known bool
	if err = s.DB.QueryRow(r.Context(), "SELECT EXISTS (SELECT 1 FROM auth_identities WHERE provider='apple' AND subject=$1)", note.Subject).Scan(&known); err != nil {
		return err
	}
	// 이벤트 종류는 애플이 정한 값이지만 로그에 그대로 쓰므로 알려진 것만 적는다
	kind := "unknown"
	switch note.Type {
	case "email-disabled", "email-enabled", "consent-revoked", "account-deleted":
		kind = note.Type
	}
	log.Printf("apple notification: type=%s account_found=%t", kind, known)
	writeJSON(w, 200, map[string]bool{"ok": true})
	return nil
}

func (s *Server) revokeApple(ctx context.Context, tx pgx.Tx, user int64) error {
	rows, err := tx.Query(ctx, "SELECT subject,sealed_refresh,COALESCE(client_id,'') FROM apple_tokens WHERE user_id=$1 FOR UPDATE", user)
	if err != nil {
		return err
	}
	type token struct{ subject, sealed, client string }
	var tokens []token
	for rows.Next() {
		var t token
		if err = rows.Scan(&t.subject, &t.sealed, &t.client); err != nil {
			rows.Close()
			return err
		}
		tokens = append(tokens, t)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	if len(tokens) == 0 {
		return nil
	}
	web, err := s.appleClient()
	if err != nil {
		return err
	}
	// 앱 안 로그인으로 받은 토큰은 번들 ID 클라이언트로 끊는다
	native, err := appleauth.NativeFromEnv(s.HTTP)
	if err != nil {
		return err
	}
	for _, t := range tokens {
		client := web
		if t.client == native.ID {
			client = native
		}
		if err = client.Revoke(ctx, t.subject, t.sealed); err != nil {
			return err
		}
	}
	return nil
}
