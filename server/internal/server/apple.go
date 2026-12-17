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
	user, err := s.loginUser(r)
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
	if errors.Is(err, relinkMismatch) {
		http.Redirect(w, r, redirectParam(ret, "error", "mismatch"), http.StatusFound)
		return nil
	}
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
//   - 통과하면 계정에 반영하고(applyAppleNotification) 이벤트 종류와 한 일만 로그 한 줄로 남긴 뒤 200을 준다. 로그에 이메일, sub, JWT는 남기지 않는다
//   - 반영하다 실패하면 5xx다(애플이 다시 보낸다)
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
	// 이벤트 종류는 애플이 정한 값이지만 로그에 그대로 쓰므로 알려진 것만 적는다
	kind := "unknown"
	switch note.Type {
	case "email-disabled", "email-enabled", "consent-revoked", "account-deleted":
		kind = note.Type
	}
	known, action, err := s.applyAppleNotification(r.Context(), kind, note.Subject)
	if err != nil {
		// 5xx면 애플이 다시 보낸다. 처리는 다시 해도 결과가 같다
		log.Printf("apple notification: type=%s failed: %v", kind, err)
		return err
	}
	log.Printf("apple notification: type=%s account_found=%t action=%s", kind, known, action)
	writeJSON(w, 200, map[string]bool{"ok": true})
	return nil
}

// applyAppleNotification은 확인을 마친 애플 로그인 알림을 계정에 반영한다(이슈 #52, 2026-12-06 결정).
//   - consent-revoked(사용자가 애플 설정에서 이 앱 연결을 끊음): 저장한 애플 토큰을 지우고, 다시 연결할 때까지 앱을 막는다(relink.go).
//     기록과 애플 연결(sub)은 그대로 둔다. 다시 애플로 로그인하면 같은 sub라 같은 계정으로 돌아온다. 다른 로그인이 있으면 애플 연결만 지운다
//   - account-deleted(애플 계정 자체를 지움): 다른 로그인 수단(카카오 · 구글)이 있으면 계정은 두고 애플 연결과 토큰만 지운다.
//     없으면 앱 안 탈퇴(DELETE /me)와 같은 절차로 지운다(결제 기록 보존 같은 탈퇴 규칙도 그대로)
//   - email-disabled · email-enabled · 모르는 종류: 아무것도 바꾸지 않는다
//
// 애플은 같은 알림을 다시 보낼 수 있다. 모든 동작은 다시 해도 같은 상태가 된다. 돌려주는 action은 로그용이다
func (s *Server) applyAppleNotification(ctx context.Context, kind, subject string) (known bool, action string, err error) {
	if kind != "consent-revoked" && kind != "account-deleted" {
		err = s.DB.QueryRow(ctx, "SELECT EXISTS (SELECT 1 FROM auth_identities WHERE provider='apple' AND subject=$1)", subject).Scan(&known)
		return known, "none", err
	}
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return false, "", err
	}
	defer tx.Rollback(ctx)
	var user int64
	err = tx.QueryRow(ctx, "SELECT user_id FROM auth_identities WHERE provider='apple' AND subject=$1 FOR UPDATE", subject).Scan(&user)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, "none", nil
	}
	if err != nil {
		return false, "", err
	}
	// 저장한 애플 토큰은 이제 쓸 수 없다. 남겨 두면 탈퇴 때 애플에 회수를 요청하다 실패한다
	if _, err = tx.Exec(ctx, "DELETE FROM apple_tokens WHERE subject=$1", subject); err != nil {
		return true, "", err
	}
	if kind == "consent-revoked" {
		_, blocked, err := disconnect(ctx, tx, "apple", subject, false)
		if err != nil {
			return true, "", err
		}
		if action = "apple_unlinked"; blocked {
			action = "relink"
		}
		return true, action, tx.Commit(ctx)
	}
	var others int
	if err = tx.QueryRow(ctx, "SELECT count(*) FROM auth_identities WHERE user_id=$1 AND NOT (provider='apple' AND subject=$2)", user, subject).Scan(&others); err != nil {
		return true, "", err
	}
	if others > 0 {
		if _, err = tx.Exec(ctx, "DELETE FROM auth_identities WHERE provider='apple' AND subject=$1", subject); err != nil {
			return true, "", err
		}
		return true, "apple_unlinked", tx.Commit(ctx)
	}
	if err = tx.Commit(ctx); err != nil {
		return true, "", err
	}
	// 다른 로그인 수단이 없다: 앱 안 탈퇴와 같은 길로 보낸다(삭제 기록을 남기고 토큰을 끊은 뒤 정기 작업이 지운다)
	if err = s.requestDeletion(ctx, user, "", churnExit{via: "apple"}); err != nil {
		return true, "", err
	}
	s.wakeDeletionWorker()
	return true, "deletion_requested", nil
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
