package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

// 운영 경보를 디스코드로 보낸다(이슈 #39). 서버가 로그에 남기는 경보(지금은 결제의 "iap alert:")와 같은 글이 간다.
//   - 주소는 환경 변수 ALERT_DISCORD_WEBHOOK(디스코드 채널의 웹훅 주소). 없으면 아무것도 보내지 않는다
//   - 주소는 비밀이다(아는 사람은 그 채널에 글을 쓸 수 있다). 로그와 응답에 남기지 않는다
//   - 디스코드 주소 모양만 받는다. 잘못 넣은 값으로 서버가 엉뚱한 곳에 요청을 보내지 않게 한다
//   - 보내기는 따로 돈다. 경보를 올린 쪽(결제 정기 처리)을 기다리게 하지 않는다. 실패해도 다시 보내지 않는다(같은 경보가 한 시간 뒤 다시 온다)
//   - 같은 글은 6시간에 한 번만 보낸다. 서버는 조건이 이어지는 동안 한 시간마다 경보를 남기는데, 채널에는 그만큼 자주 필요하지 않다
//   - 경보 글에는 개인을 가리키는 값이 없다(건수, 시간, 설정 이름). 새 경보를 만들 때도 사용자 번호나 거래 번호를 넣지 않는다

const (
	alertRepeat  = 6 * time.Hour
	alertTimeout = 5 * time.Second
	alertMaxLen  = 1800 // 디스코드 content는 2000자까지
	alertPrefix  = "[책장한켠 서버] "
)

var errAlertURL = errors.New("ALERT_DISCORD_WEBHOOK must be https://discord.com/api/webhooks/<id>/<token>")

type alerter struct {
	url    string
	client *http.Client
	mu     sync.Mutex
	sent   map[string]time.Time
	now    func() time.Time
	wg     sync.WaitGroup // 시험이 보내기가 끝나기를 기다릴 때 쓴다
}

// alertWebhookURL은 디스코드 웹훅 주소인지 본다. 호스트와 경로 앞부분이 맞고 다른 것(사용자 정보, 포트, 쿼리)이 없어야 한다
func alertWebhookURL(raw string) (string, error) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || u.Scheme != "https" || u.User != nil || u.Port() != "" || u.RawQuery != "" || u.Fragment != "" {
		return "", errAlertURL
	}
	if h := u.Hostname(); h != "discord.com" && h != "discordapp.com" {
		return "", errAlertURL
	}
	parts := strings.Split(strings.Trim(u.Path, "/"), "/")
	if len(parts) != 4 || parts[0] != "api" || parts[1] != "webhooks" || parts[2] == "" || parts[3] == "" {
		return "", errAlertURL
	}
	return u.String(), nil
}

// newAlerterFromEnv는 환경 변수로 보내는 쪽을 만든다. 설정이 없으면 nil이다. 값이 틀리면 nil이고 로그에 이유만 남긴다(값은 남기지 않는다)
func newAlerterFromEnv() *alerter {
	raw := os.Getenv("ALERT_DISCORD_WEBHOOK")
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	u, err := alertWebhookURL(raw)
	if err != nil {
		log.Printf("alert webhook off: %v", err)
		return nil
	}
	return &alerter{url: u, client: &http.Client{Timeout: alertTimeout}, sent: map[string]time.Time{}, now: time.Now}
}

// Send는 경보 한 건을 보낸다. 바로 돌아온다. 같은 글을 6시간 안에 다시 보내면 건너뛴다
func (a *alerter) Send(msg string) {
	if a == nil {
		return
	}
	a.mu.Lock()
	now := a.now()
	if at, ok := a.sent[msg]; ok && now.Sub(at) < alertRepeat {
		a.mu.Unlock()
		return
	}
	for k, at := range a.sent { // 오래된 것은 버린다(글이 계속 달라져도 쌓이지 않게)
		if now.Sub(at) >= alertRepeat {
			delete(a.sent, k)
		}
	}
	a.sent[msg] = now
	a.mu.Unlock()
	a.wg.Add(1)
	go func() {
		defer a.wg.Done()
		if err := a.post(msg); err != nil {
			log.Printf("alert webhook failed: %v", err)
		}
	}()
}

// post는 디스코드에 글 하나를 올린다. 오류 글에 주소가 들어가지 않게 상태만 돌려준다
func (a *alerter) post(msg string) error {
	text := alertPrefix + msg
	if devServer() {
		text = "[개발] " + text
	}
	if utf8.RuneCountInString(text) > alertMaxLen {
		text = string([]rune(text)[:alertMaxLen]) + "…"
	}
	// allowed_mentions를 비워 글 안의 @everyone 같은 것이 사람을 부르지 않게 한다
	body, err := json.Marshal(map[string]any{"content": text, "allowed_mentions": map[string]any{"parse": []string{}}})
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), alertTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, a.url, bytes.NewReader(body))
	if err != nil {
		return errors.New("bad request")
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := a.client.Do(req)
	if err != nil {
		var ue *url.Error
		if errors.As(err, &ue) { // url.Error의 글에는 주소가 들어 있다
			return errors.New("request failed: " + ue.Err.Error())
		}
		return errors.New("request failed")
	}
	defer res.Body.Close()
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		return errors.New("status " + res.Status)
	}
	return nil
}

// adminAlertTest는 경보가 채널까지 가는지 본다. POST /admin/alert/test
// 설정이 없으면 409다. 디스코드의 답을 기다렸다가 결과를 준다(시험이라 기다린다). 6시간 건너뛰기를 타지 않는다
func (s *Server) adminAlertTest(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	if s.alerts == nil {
		return apiError{409, "alert_off", "경보 받을 곳이 설정되지 않았어요(ALERT_DISCORD_WEBHOOK)"}
	}
	if err := s.alerts.post("경보 연결 시험이에요. 이 글이 보이면 연결된 거예요."); err != nil {
		log.Printf("alert webhook test failed: %v", err)
		return apiError{502, "alert_failed", "디스코드로 보내지 못했어요. 웹훅 주소를 확인해 주세요"}
	}
	writeJSON(w, 200, map[string]any{"sent": true})
	return nil
}
