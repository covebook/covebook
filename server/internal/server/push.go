package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math/rand/v2"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/dj258255/iapkit/kit"
	"github.com/jackc/pgx/v5"
	"golang.org/x/oauth2"
	"golang.org/x/oauth2/google"
)

// 푸시(V52, 2026-12-25): 앱을 열지 않아도 닿는 알림. Firebase Cloud Messaging(FCM) 하나로 두 플랫폼에 보낸다.
//   - 결제(iap): 키트가 알림함에 쌓은 고지 가운데 바로 알아야 하는 것만. 결제 완료(화면에서 방금 봤다) · 해지 접수 · 갱신 예정(기기 예약 알림이 있다)은 뺀다
//   - 문의 답변(reply) · 운영자가 보내는 소식(news) · 운영자가 자기에게 보내는 시험(test)
//
// 지키는 것:
//   - 광고를 보내지 않는다. 광고에는 따로 받은 동의 · (광고) 표시 · 야간 제한 · 수신거부가 있어야 한다(정보통신망법 제50조). 결제 글에 금액과 재구독 권유를 넣지 않는다
//   - 밤 9시부터 아침 8시 사이에 생긴 결제 · 답변 알림은 아침 9시에 보낸다. 그사이 앱에서 읽었거나 결제가 해결됐으면 보내지 않는다
//   - 한 일에 한 번: 보낼 글은 유일 키로, 기기마다의 줄은 (글, 기기)로 한 줄이다. FCM에는 중복을 막는 키가 없어서, 보낸 뒤 결과를 적기 전에
//     서버가 꺼지면 한 번 더 갈 수 있다. 그때도 같은 이름(tag · apns-collapse-id)이라 휴대폰에는 하나만 남는다
//   - 서비스 계정이 없는 서버(FCM_SERVICE_ACCOUNT)에서는 아무것도 하지 않는다
const (
	envFCM       = "FCM_SERVICE_ACCOUNT"
	fcmURL       = "https://fcm.googleapis.com"
	fcmScope     = "https://www.googleapis.com/auth/firebase.messaging"
	pushTick     = 15 * time.Second
	pushLease    = 5 * time.Minute
	pushBatch    = 200
	pushParallel = 8
	pushTries    = 5
	pushFresh    = "60 days"
	pushKeep     = "90 days"
	pushTTL      = 24 * time.Hour
	pushTitleMax = 60
	pushBodyMax  = 200
)

var seoul = time.FixedZone("KST", 9*3600)

// pusher는 FCM에 한 건씩 보낸다. 시험은 주소와 클라이언트를 바꿔 넣는다
type pusher struct {
	client  *http.Client
	url     string
	project string
}

// newPusher는 서비스 계정 JSON(그대로 또는 base64)을 읽는다. 없으면 nil이고, 있는데 못 읽으면 로그만 남긴다(푸시 때문에 서버가 못 뜨지 않게)
func newPusher(raw string) *pusher {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	text := secretText(raw, "{")
	var id struct {
		Project string `json:"project_id"`
	}
	cfg, err := google.JWTConfigFromJSON(text, fcmScope)
	if err != nil || json.Unmarshal(text, &id) != nil || id.Project == "" {
		log.Print("push: FCM_SERVICE_ACCOUNT is unreadable; push is off")
		return nil
	}
	c := cfg.Client(context.WithValue(context.Background(), oauth2.HTTPClient, &http.Client{Timeout: 10 * time.Second}))
	c.Timeout = 15 * time.Second
	return &pusher{client: c, url: fcmURL, project: id.Project}
}

type pushJob struct {
	ID, MessageID, DeviceID      int64
	Attempts                     int
	FID, Kind, Title, Body, Link string
	OK                           bool // 지금도 보내도 되는 기기인지(로그아웃 · 스위치 · 이용 정지)
}

// pushError는 보내지 못한 까닭이다. gone: 앱을 지운 기기, retry: 나중에 다시(after가 0이면 우리가 정한 간격)
type pushError struct {
	code        string
	gone, retry bool
	after       time.Duration
}

func (e *pushError) Error() string { return e.code }

func (p *pusher) send(ctx context.Context, j pushJob) *pushError {
	tag := "m" + strconv.FormatInt(j.MessageID, 10)
	channel := "iap"
	switch j.Kind {
	case "reply":
		channel = "reply"
	case "news", "test":
		channel = "news"
	}
	body, _ := json.Marshal(map[string]any{"message": map[string]any{
		"fid":          j.FID,
		"notification": map[string]string{"title": j.Title, "body": j.Body},
		"data":         map[string]string{"m": strconv.FormatInt(j.MessageID, 10), "link": j.Link},
		"android": map[string]any{"ttl": fmt.Sprintf("%ds", int(pushTTL.Seconds())), "priority": "HIGH",
			"notification": map[string]string{"channel_id": channel, "tag": tag}},
		"apns": map[string]any{
			"headers": map[string]string{"apns-collapse-id": tag, "apns-priority": "10", "apns-expiration": strconv.FormatInt(time.Now().Add(pushTTL).Unix(), 10)},
			"payload": map[string]any{"aps": map[string]any{"sound": "default", "thread-id": channel}}},
	}})
	req, err := http.NewRequestWithContext(ctx, "POST", p.url+"/v1/projects/"+p.project+"/messages:send", bytes.NewReader(body))
	if err != nil {
		return &pushError{code: "bad_request"}
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := p.client.Do(req)
	if err != nil {
		var refused *oauth2.RetrieveError
		if errors.As(err, &refused) {
			return &pushError{code: "KEY_REFUSED", retry: true}
		}
		return &pushError{code: "NETWORK", retry: true}
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(res.Body, 64<<10))
	if res.StatusCode == 200 {
		return nil
	}
	return fcmError(res.StatusCode, res.Header.Get("Retry-After"), raw)
}

var fcmCode = regexp.MustCompile(`^[A-Z_]{1,40}$`)

// fcmError는 FCM의 답을 어떻게 할지 가른다. 지울 기기는 UNREGISTERED 하나뿐이다(INVALID_ARGUMENT는 우리 글이 잘못됐을 때도 온다)
func fcmError(status int, after string, raw []byte) *pushError {
	var got struct {
		Error struct {
			Status  string `json:"status"`
			Details []struct {
				Code string `json:"errorCode"`
			} `json:"details"`
		} `json:"error"`
	}
	_ = json.Unmarshal(raw, &got)
	e := &pushError{code: got.Error.Status}
	for _, d := range got.Error.Details {
		if d.Code != "" {
			e.code = d.Code
		}
	}
	if !fcmCode.MatchString(e.code) {
		e.code = fmt.Sprintf("HTTP_%d", status)
	}
	e.gone = e.code == "UNREGISTERED"
	// 401 · 403은 키나 권한 설정이 틀린 것이다. 고치면 나가도록 다시 해 본다
	e.retry = !e.gone && (status == 429 || status >= 500 || status == 401 || status == 403)
	if n, err := strconv.Atoi(strings.TrimSpace(after)); err == nil && n > 0 {
		e.after = min(time.Duration(n)*time.Second, time.Hour)
	}
	return e
}

// pushBackoff는 n번째 실패 뒤 쉬는 시간이다(1 · 4 · 16 · 64분, 조금씩 흩는다)
func pushBackoff(n int) time.Duration {
	d := time.Minute << (2 * min(max(n-1, 0), 3))
	return d + time.Duration(rand.Int64N(int64(d)/4))
}

// pushDaytime은 밤(21시 ~ 8시, 한국 시간)이면 다음 아침 9시, 아니면 그대로다
func pushDaytime(t time.Time) time.Time {
	k := t.In(seoul)
	if h := k.Hour(); h >= 8 && h < 21 {
		return t
	}
	day := k
	if k.Hour() >= 21 {
		day = k.AddDate(0, 0, 1)
	}
	return time.Date(day.Year(), day.Month(), day.Day(), 9, 0, 0, 0, seoul)
}

// pushIAPText는 결제 고지를 푸시 한 줄로 줄인다. 자세한 내용(상품 · 날짜)은 누르면 열리는 알림함에 있다.
// 잠금 화면에 보일 수 있어 금액과 상품 이름을 적지 않고, 다시 구독하라는 말도 하지 않는다(docs/legal/notice-templates.md T18)
var pushIAPText = map[string][2]string{
	"payment_failed":        {"결제가 이뤄지지 않았어요", "스토어 계정의 결제 수단을 확인해 주세요. 지금은 계속 이용할 수 있어요."},
	"billing_retry":         {"결제가 이뤄지지 않아 이용이 멈췄어요", "스토어 계정의 결제 수단을 확인해 주세요. 책장과 기록은 그대로 있어요."},
	"expired":               {"구독이 끝났어요", "책장과 기록은 그대로 있어요."},
	"subscription_refunded": {"구독 결제가 환불됐어요", "알림에서 자세한 내용을 볼 수 있어요."},
	"product_refunded":      {"선반 결제가 환불됐어요", "알림에서 자세한 내용을 볼 수 있어요."},
	"product_over_cap":      {"선반을 열지 못한 결제가 있어요", "알림에서 자세한 내용을 볼 수 있어요."},
}

// pushStillTrue는 결제 고지가 아직 맞는지다(u: 받을 사람, n: 고지). 밤새 결제가 됐거나 다시 구독했으면 보내지 않는다
const pushStillTrue = `n.read_at IS NULL AND CASE n.kind
	WHEN 'payment_failed' THEN EXISTS(SELECT 1 FROM iap_subscriptions p WHERE p.user_id=u.id AND p.state='paid' AND p.grace_until > now())
	WHEN 'billing_retry' THEN NOT ` + plusSubSQL + `
	WHEN 'expired' THEN NOT ` + plusSubSQL + `
	ELSE true END`

// pushDeviceOK는 지금 보내도 되는 기기(d)인지다: 로그인이 살아 있고, 최근에 앱을 열었고, 그 종류를 켜 두었다
const pushDeviceOK = `t.revoked_at IS NULL AND u.suspended_at IS NULL AND u.deleting_at IS NULL AND d.seen_at > now() - interval '` + pushFresh + `'
	AND CASE m.kind WHEN 'news' THEN d.news WHEN 'test' THEN true ELSE d.service END`

func (s *Server) StartPushWorker(ctx context.Context) {
	if s.fcm == nil {
		return
	}
	log.Print("push: on")
	go func() {
		tick := time.NewTicker(pushTick)
		defer tick.Stop()
		for {
			c, cancel := context.WithTimeout(ctx, pushLease-time.Minute)
			if err := s.pushRound(c); err != nil && ctx.Err() == nil {
				log.Printf("push: %v", err)
			}
			cancel()
			select {
			case <-ctx.Done():
				return
			case <-tick.C:
			case <-s.pushWake:
			}
		}
	}()
}

func (s *Server) wakePush() {
	select {
	case s.pushWake <- struct{}{}:
	default:
	}
}

// pushRound는 한 바퀴다: 결제 고지와 때가 된 정기 푸시를 글로 만들고 → 때가 된 글을 기기마다 나누고 → 보내고 → 다 보낸 글을 닫는다
func (s *Server) pushRound(ctx context.Context) error {
	if err := s.pushFromNotices(ctx); err != nil {
		return fmt.Errorf("notices: %w", err)
	}
	if err := s.pushFromSchedules(ctx, time.Now()); err != nil {
		return fmt.Errorf("schedules: %w", err)
	}
	for {
		more, err := s.pushExpand(ctx)
		if err != nil {
			return fmt.Errorf("expand: %w", err)
		}
		if !more {
			break
		}
	}
	for {
		n, err := s.pushSend(ctx)
		if err != nil {
			return fmt.Errorf("send: %w", err)
		}
		if n < pushBatch {
			break
		}
	}
	if _, err := s.DB.Exec(ctx, `UPDATE push_messages m SET status='done', finished_at=now() WHERE status='sending'
		AND NOT EXISTS(SELECT 1 FROM push_deliveries d WHERE d.message_id=m.id AND d.status='pending')`); err != nil {
		return err
	}
	_, err := s.DB.Exec(ctx, "DELETE FROM push_messages WHERE status IN ('done','canceled') AND created_at < now() - interval '"+pushKeep+"'")
	return err
}

// pushFromNotices는 아직 푸시로 만들지 않은 결제 고지를 옮긴다. 하루가 지난 것은 보내지 않는다(푸시를 처음 켠 날 옛 고지가 쏟아지지 않게).
// 막 생긴 고지는 1분을 둔다: 앱을 열어 둔 사람은 화면에서 먼저 본다. 샌드박스 고지는 알림함이 보여 주는 서버에서만 보낸다
func (s *Server) pushFromNotices(ctx context.Context) error {
	has, err := hasIAPTable(ctx, s.DB)
	if err != nil || !has {
		return err
	}
	kinds := make([]string, 0, len(pushIAPText))
	for k := range pushIAPText {
		kinds = append(kinds, k)
	}
	rows, err := s.DB.Query(ctx, `SELECT n.id, n.user_id, n.kind FROM iap_notices n JOIN users u ON u.id=n.user_id
		WHERE n.kind=ANY($1) AND n.created_at BETWEEN now()-interval '1 day' AND now()-interval '1 minute' AND (n.env='production' OR $2)
		AND `+pushStillTrue+` AND NOT EXISTS(SELECT 1 FROM push_messages m WHERE m.kind='iap' AND m.source=n.id::text)
		ORDER BY n.id LIMIT 500`, kinds, iapkit.SandboxFromEnv())
	if err != nil {
		return err
	}
	type notice struct {
		ID, User int64
		Kind     string
	}
	list, err := pgx.CollectRows(rows, pgx.RowToStructByPos[notice])
	if err != nil {
		return err
	}
	for _, n := range list {
		text := pushIAPText[n.Kind]
		if err = s.pushToUser(ctx, "iap", strconv.FormatInt(n.ID, 10), n.User, text[0], text[1], "notices"); err != nil {
			return err
		}
	}
	return nil
}

// pushToUser는 한 사람에게 보낼 글을 만든다. 같은 일(kind, source)이면 아무것도 하지 않는다
func (s *Server) pushToUser(ctx context.Context, kind, source string, user int64, title, body, link string) error {
	_, err := s.DB.Exec(ctx, `INSERT INTO push_messages(kind, source, user_id, title, body, link, scheduled_at) VALUES($1,$2,$3,$4,$5,$6,$7) ON CONFLICT (kind, source) DO NOTHING`,
		kind, source, user, title, body, link, pushDaytime(time.Now()))
	return err
}

// pushExpand는 때가 된 글 하나를 받을 기기마다 한 줄로 나눈다. 여러 서버가 같은 글을 집지 않게 잠근 줄은 건너뛴다
func (s *Server) pushExpand(ctx context.Context) (bool, error) {
	plus, err := s.popupPlusSQL(ctx)
	if err != nil {
		return false, err
	}
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return false, err
	}
	defer tx.Rollback(ctx)
	var id int64
	var kind string
	var source *string
	err = tx.QueryRow(ctx, "SELECT id, kind, source FROM push_messages WHERE status='scheduled' AND scheduled_at<=now() ORDER BY scheduled_at LIMIT 1 FOR UPDATE SKIP LOCKED").Scan(&id, &kind, &source)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	live := true
	if kind == "iap" && source != nil {
		err = tx.QueryRow(ctx, "SELECT EXISTS(SELECT 1 FROM iap_notices n JOIN users u ON u.id=n.user_id WHERE n.id=$1::bigint AND "+pushStillTrue+")", *source).Scan(&live)
		if err != nil {
			return false, err
		}
	}
	if kind == "reply" && source != nil {
		// 답을 이미 봤거나 문의를 지웠으면 보내지 않는다
		if err = tx.QueryRow(ctx, "SELECT EXISTS(SELECT 1 FROM inquiries WHERE id=split_part($1,':',1)::bigint AND reply_read_at IS NULL)", *source).Scan(&live); err != nil {
			return false, err
		}
	}
	if live {
		if _, err = tx.Exec(ctx, "INSERT INTO push_deliveries(message_id, device_id, user_id) SELECT m.id, d.id, u.id "+pushTargetSQL(plus)+" AND m.id=$1 ON CONFLICT DO NOTHING", id); err != nil {
			return false, err
		}
	}
	if _, err = tx.Exec(ctx, "UPDATE push_messages SET status='sending' WHERE id=$1", id); err != nil {
		return false, err
	}
	return true, tx.Commit(ctx)
}

// pushTargetSQL은 글(m)을 받을 기기(d)다
func pushTargetSQL(plus string) string {
	return `FROM push_messages m JOIN push_devices d ON m.platform IN ('all', d.platform) JOIN api_tokens t ON t.token_hash=d.token_hash JOIN users u ON u.id=t.user_id
		WHERE ` + pushDeviceOK + ` AND (m.user_id IS NULL OR m.user_id=u.id)
		AND CASE m.audience WHEN 'all' THEN true WHEN 'admin' THEN u.role='admin' WHEN 'plus' THEN ` + plus + ` ELSE NOT ` + plus + ` END`
}

// pushSend는 보낼 줄을 한 묶음 집어 보낸다. 집을 때 next_at을 뒤로 밀어 두어, 보내다 서버가 꺼지면 그 뒤에 다시 집힌다
func (s *Server) pushSend(ctx context.Context) (int, error) {
	rows, err := s.DB.Query(ctx, `WITH due AS (SELECT p.id FROM push_deliveries p JOIN push_messages m ON m.id=p.message_id
			WHERE p.status='pending' AND p.next_at<=now() AND m.status='sending' ORDER BY p.next_at LIMIT $1 FOR UPDATE OF p SKIP LOCKED),
		mine AS (UPDATE push_deliveries p SET attempts=attempts+1, next_at=now()+$2::interval FROM due WHERE p.id=due.id RETURNING p.id, p.message_id, p.device_id, p.attempts)
		SELECT mine.id, mine.message_id, COALESCE(d.id,0), mine.attempts, COALESCE(d.fid,''), m.kind, m.title, m.body, m.link, COALESCE(`+pushDeviceOK+`, false)
		FROM mine JOIN push_messages m ON m.id=mine.message_id LEFT JOIN push_devices d ON d.id=mine.device_id
		LEFT JOIN api_tokens t ON t.token_hash=d.token_hash LEFT JOIN users u ON u.id=t.user_id`, pushBatch, pushLease)
	if err != nil {
		return 0, err
	}
	jobs, err := pgx.CollectRows(rows, pgx.RowToStructByPos[pushJob])
	if err != nil {
		return 0, err
	}
	var wg sync.WaitGroup
	slots := make(chan struct{}, pushParallel)
	for _, j := range jobs {
		wg.Add(1)
		slots <- struct{}{}
		go func() {
			defer func() { <-slots; wg.Done() }()
			s.pushOne(ctx, j)
		}()
	}
	wg.Wait()
	return len(jobs), ctx.Err()
}

func (s *Server) pushOne(ctx context.Context, j pushJob) {
	mark := func(status, code string) {
		if _, err := s.DB.Exec(ctx, "UPDATE push_deliveries SET status=$2, error=$3, sent_at=CASE WHEN $2='sent' THEN now() END WHERE id=$1", j.ID, status, code); err != nil {
			log.Printf("push: mark: %v", err)
		}
	}
	if !j.OK {
		mark("skipped", "")
		return
	}
	bad := s.fcm.send(ctx, j)
	switch {
	case bad == nil:
		mark("sent", "")
	case bad.gone:
		mark("failed", bad.code)
		// 그사이 새 번호로 바꿨으면 지우지 않는다
		if _, err := s.DB.Exec(ctx, "DELETE FROM push_devices WHERE id=$1 AND fid=$2", j.DeviceID, j.FID); err != nil {
			log.Printf("push: device: %v", err)
		}
	case bad.retry && j.Attempts < pushTries:
		wait := bad.after
		if wait == 0 {
			wait = pushBackoff(j.Attempts)
		}
		if _, err := s.DB.Exec(ctx, "UPDATE push_deliveries SET next_at=now()+$2::interval, error=$3 WHERE id=$1", j.ID, wait, bad.code); err != nil {
			log.Printf("push: retry: %v", err)
		}
	default:
		log.Printf("push: failed message=%d code=%s", j.MessageID, bad.code)
		mark("failed", bad.code)
	}
}

// ───── 앱이 부르는 곳 ─────

// pushDevice는 이 로그인의 기기를 적는다. PUT /push/device {"fid","platform","service","news"} → 204. 둘 다 끄면 지운다
func (s *Server) pushDevice(w http.ResponseWriter, r *http.Request) error {
	if _, err := s.user(r); err != nil {
		return err
	}
	var in struct {
		FID      string `json:"fid"`
		Platform string `json:"platform"`
		Service  bool   `json:"service"`
		News     bool   `json:"news"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	if !in.Service && !in.News {
		return s.pushDeviceDelete(w, r)
	}
	if len(in.FID) < 10 || len(in.FID) > 512 || (in.Platform != "ios" && in.Platform != "android") {
		return bad
	}
	token, _ := bearer(r.Header.Get("Authorization"))
	tx, err := s.DB.Begin(r.Context())
	if err != nil {
		return err
	}
	defer tx.Rollback(r.Context())
	// 같은 폰에서 다른 계정으로 로그인했으면 앞 계정의 줄을 지운다
	if _, err = tx.Exec(r.Context(), "DELETE FROM push_devices WHERE fid=$1 AND token_hash<>$2", in.FID, hash(token)); err != nil {
		return err
	}
	if _, err = tx.Exec(r.Context(), `INSERT INTO push_devices(token_hash, fid, platform, service, news) VALUES($1,$2,$3,$4,$5)
		ON CONFLICT (token_hash) DO UPDATE SET fid=EXCLUDED.fid, platform=EXCLUDED.platform, service=EXCLUDED.service, news=EXCLUDED.news, seen_at=now()`,
		hash(token), in.FID, in.Platform, in.Service, in.News); err != nil {
		return err
	}
	if err = tx.Commit(r.Context()); err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

// pushDeviceDelete는 이 로그인의 기기를 지운다. DELETE /push/device → 204
func (s *Server) pushDeviceDelete(w http.ResponseWriter, r *http.Request) error {
	if _, err := s.userAny(r); err != nil {
		return err
	}
	token, _ := bearer(r.Header.Get("Authorization"))
	if _, err := s.DB.Exec(r.Context(), "DELETE FROM push_devices WHERE token_hash=$1", hash(token)); err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

// pushOpened는 알림을 눌러 앱을 연 것을 적는다. POST /push/opened {"id": 글 번호} → 204
func (s *Server) pushOpened(w http.ResponseWriter, r *http.Request) error {
	if _, err := s.userAny(r); err != nil {
		return err
	}
	var in struct {
		ID int64 `json:"id"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	token, _ := bearer(r.Header.Get("Authorization"))
	if _, err := s.DB.Exec(r.Context(), `UPDATE push_deliveries p SET opened_at=now(), read_at=COALESCE(p.read_at, now()) FROM push_devices d
		WHERE d.id=p.device_id AND d.token_hash=$2 AND p.message_id=$1 AND p.opened_at IS NULL`, in.ID, hash(token)); err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

// ───── 관리자 ─────

// 알림을 누르면 여는 곳. 유료 상품으로 보내면 광고가 되므로 store는 없다. 앱 app/app_link.dart와 같은 이름
var pushLinks = map[string]bool{"": true, "notices": true, "books": true, "read": true, "records": true, "stats": true, "inquiry": true}

type pushInput struct {
	Title       string     `json:"title"`
	Body        string     `json:"body"`
	Link        string     `json:"link"`
	Audience    string     `json:"audience"`
	Platform    string     `json:"platform"`
	ScheduledAt *time.Time `json:"scheduledAt"`
	Test        bool       `json:"test"`  // 나에게만 보내 본다
	NotAd       bool       `json:"notAd"` // 광고가 아니라고 확인했다
}

func pushBad(message string) error { return apiError{400, "invalid_push", message} }

func (p *pushInput) clean(now time.Time) error {
	p.Title, p.Body, p.Link = strings.TrimSpace(p.Title), strings.TrimSpace(p.Body), strings.TrimSpace(p.Link)
	if p.Audience == "" {
		p.Audience = "all"
	}
	if p.Platform == "" {
		p.Platform = "all"
	}
	switch {
	case p.Title == "" || utf8.RuneCountInString(p.Title) > pushTitleMax:
		return pushBad(fmt.Sprintf("제목을 %d자 안으로 적어 주세요.", pushTitleMax))
	case utf8.RuneCountInString(p.Body) > pushBodyMax:
		return pushBad(fmt.Sprintf("내용은 %d자까지예요.", pushBodyMax))
	case !pushLinks[p.Link]:
		return pushBad("누르면 여는 곳을 다시 골라 주세요. 스토어로 보내는 알림은 광고라 보낼 수 없어요.")
	case !popupAudiences[p.Audience] || !popupPlatforms[p.Platform]:
		return pushBad("받는 사람을 다시 골라 주세요.")
	case p.Test:
		return nil
	case !p.NotAd:
		return pushBad("광고가 아닌지 확인해 주세요. 광고는 따로 동의를 받은 사람에게만 보낼 수 있어요.")
	case p.ScheduledAt != nil && p.ScheduledAt.After(now.Add(60*24*time.Hour)):
		return pushBad("예약은 60일 안으로 해 주세요.")
	}
	return nil
}

type pushItem struct {
	ID          int64      `json:"id"`
	Title       string     `json:"title"`
	Body        string     `json:"body"`
	Link        string     `json:"link"`
	Audience    string     `json:"audience"`
	Platform    string     `json:"platform"`
	Status      string     `json:"status"`
	ScheduledAt time.Time  `json:"scheduledAt"`
	CreatedBy   string     `json:"createdBy"`
	CreatedAt   time.Time  `json:"createdAt"`
	FinishedAt  *time.Time `json:"finishedAt"`
	Total       int64      `json:"total"`
	Sent        int64      `json:"sent"`
	Failed      int64      `json:"failed"`
	Skipped     int64      `json:"skipped"`
	Opened      int64      `json:"opened"`
	Repeat      bool       `json:"repeat"` // 정기 푸시의 한 회차
}

// adminPush는 푸시가 켜져 있는지, 받을 수 있는 기기 수, 보낸 소식과 최근 30일의 자동 알림을 준다. GET /admin/push
func (s *Server) adminPush(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	ctx := r.Context()
	var out struct {
		On      bool `json:"on"`
		Devices struct {
			IOS     int64 `json:"ios"`
			Android int64 `json:"android"`
			Service int64 `json:"service"`
			News    int64 `json:"news"`
		} `json:"devices"`
		Items     []pushItem         `json:"items"`
		Schedules []pushScheduleItem `json:"schedules"`
		Auto      []struct {
			Kind   string `json:"kind"`
			Sent   int64  `json:"sent"`
			Failed int64  `json:"failed"`
			Opened int64  `json:"opened"`
		} `json:"auto"`
		Errors []struct {
			Code  string `json:"code"`
			Count int64  `json:"count"`
		} `json:"errors"`
	}
	out.On = s.fcm != nil
	d := &out.Devices
	if err := s.DB.QueryRow(ctx, `SELECT count(*) FILTER (WHERE d.platform='ios'), count(*) FILTER (WHERE d.platform='android'), count(*) FILTER (WHERE d.service), count(*) FILTER (WHERE d.news)
		FROM push_devices d JOIN api_tokens t ON t.token_hash=d.token_hash WHERE t.revoked_at IS NULL AND d.seen_at > now()-interval '`+pushFresh+`'`).Scan(&d.IOS, &d.Android, &d.Service, &d.News); err != nil {
		return err
	}
	rows, err := s.DB.Query(ctx, `SELECT m.id, m.title, m.body, m.link, m.audience, m.platform, m.status, m.scheduled_at, m.created_by, m.created_at, m.finished_at,
		count(p.id), count(p.id) FILTER (WHERE p.status='sent'), count(p.id) FILTER (WHERE p.status='failed'), count(p.id) FILTER (WHERE p.status='skipped'), count(p.opened_at), COALESCE(m.source LIKE 'schedule:%', false)
		FROM push_messages m LEFT JOIN push_deliveries p ON p.message_id=m.id WHERE m.kind='news' GROUP BY m.id ORDER BY m.id DESC LIMIT 100`)
	if err != nil {
		return err
	}
	if out.Items, err = pgx.CollectRows(rows, pgx.RowToStructByPos[pushItem]); err != nil {
		return err
	}
	if out.Schedules, err = s.pushSchedules(ctx); err != nil {
		return err
	}
	if rows, err = s.DB.Query(ctx, `SELECT m.kind, count(*) FILTER (WHERE p.status='sent'), count(*) FILTER (WHERE p.status='failed'), count(p.opened_at)
		FROM push_messages m JOIN push_deliveries p ON p.message_id=m.id WHERE m.kind IN ('iap','reply') AND m.created_at > now()-interval '30 days' GROUP BY 1 ORDER BY 1`); err != nil {
		return err
	}
	for rows.Next() {
		out.Auto = append(out.Auto, struct {
			Kind   string `json:"kind"`
			Sent   int64  `json:"sent"`
			Failed int64  `json:"failed"`
			Opened int64  `json:"opened"`
		}{})
		a := &out.Auto[len(out.Auto)-1]
		if err = rows.Scan(&a.Kind, &a.Sent, &a.Failed, &a.Opened); err != nil {
			rows.Close()
			return err
		}
	}
	if err = rows.Err(); err != nil {
		return err
	}
	if rows, err = s.DB.Query(ctx, `SELECT p.error, count(*) FROM push_deliveries p JOIN push_messages m ON m.id=p.message_id
		WHERE p.error<>'' AND p.status<>'sent' AND m.created_at > now()-interval '30 days' GROUP BY 1 ORDER BY 2 DESC LIMIT 10`); err != nil {
		return err
	}
	for rows.Next() {
		out.Errors = append(out.Errors, struct {
			Code  string `json:"code"`
			Count int64  `json:"count"`
		}{})
		e := &out.Errors[len(out.Errors)-1]
		if err = rows.Scan(&e.Code, &e.Count); err != nil {
			rows.Close()
			return err
		}
	}
	if err = rows.Err(); err != nil {
		return err
	}
	writeJSON(w, 200, out)
	return nil
}

// adminPushAudience는 지금 고른 조건으로 보내면 받을 사람과 기기 수다. GET /admin/push/audience?audience=&platform=
func (s *Server) adminPushAudience(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	in := pushInput{Title: "x", Audience: r.URL.Query().Get("audience"), Platform: r.URL.Query().Get("platform"), NotAd: true}
	if err := in.clean(time.Now()); err != nil {
		return err
	}
	plus, err := s.popupPlusSQL(r.Context())
	if err != nil {
		return err
	}
	var people, devices int64
	sql := strings.Replace(pushTargetSQL(plus), "push_messages m", "(SELECT 'news'::text AS kind, NULL::bigint AS user_id, $1::text AS audience, $2::text AS platform) m", 1)
	if err = s.DB.QueryRow(r.Context(), "SELECT count(DISTINCT u.id), count(*) "+sql, in.Audience, in.Platform).Scan(&people, &devices); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]int64{"people": people, "devices": devices})
	return nil
}

// adminPushCreate는 소식을 보내거나 예약한다. test면 나에게만 바로 보낸다. POST /admin/push → 201 {"id"}
func (s *Server) adminPushCreate(w http.ResponseWriter, r *http.Request) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	if s.fcm == nil {
		return apiError{409, "push_off", "이 서버는 푸시 설정이 없어 보낼 수 없어요."}
	}
	var in pushInput
	r.Body = http.MaxBytesReader(w, r.Body, 8<<10)
	if err := decode(r, &in); err != nil {
		return err
	}
	now := time.Now()
	if err := in.clean(now); err != nil {
		return err
	}
	kind, user, at := "news", (*int64)(nil), now
	if in.Test {
		me := adminSessionUser(r.Header.Get("X-Admin-Session"))
		var has bool
		if err := s.DB.QueryRow(r.Context(), "SELECT EXISTS(SELECT 1 FROM push_devices d JOIN api_tokens t ON t.token_hash=d.token_hash WHERE t.user_id=$1 AND t.revoked_at IS NULL)", me).Scan(&has); err != nil {
			return err
		}
		if me == 0 || !has {
			return pushBad("내 계정으로 로그인한 앱에서 내 정보 › 푸시 알림을 먼저 켜 주세요.")
		}
		kind, user, in.Audience, in.Platform = "test", &me, "all", "all"
	} else if in.ScheduledAt != nil && in.ScheduledAt.After(now) {
		at = *in.ScheduledAt
	}
	// 같은 글을 두 번 누른 것은 하나로 본다
	var id int64
	err := s.DB.QueryRow(r.Context(), `INSERT INTO push_messages(kind, user_id, title, body, link, audience, platform, scheduled_at, created_by)
		SELECT $1,$2::bigint,$3,$4,$5,$6,$7,$8::timestamptz,$9 WHERE $1='test' OR NOT EXISTS(SELECT 1 FROM push_messages WHERE kind='news' AND title=$3 AND body=$4 AND status<>'canceled' AND created_at > now()-interval '10 minutes')
		RETURNING id`, kind, user, in.Title, in.Body, in.Link, in.Audience, in.Platform, at, clip(who, 64)).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) {
		return apiError{409, "push_duplicate", "방금 같은 글을 보냈어요. 두 번 보내지 않았어요."}
	}
	if err != nil {
		return err
	}
	auditDetail(r, fmt.Sprintf("id=%d kind=%s audience=%s platform=%s", id, kind, in.Audience, in.Platform))
	s.wakePush()
	writeJSON(w, 201, map[string]int64{"id": id})
	return nil
}

// adminPushCancel은 예약을 취소하거나 보내던 것을 멈춘다. 이미 간 것은 되돌릴 수 없다. POST /admin/push/{id}/cancel → 204
func (s *Server) adminPushCancel(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err := idParam(r, "id")
	if err != nil {
		return err
	}
	tx, err := s.DB.Begin(r.Context())
	if err != nil {
		return err
	}
	defer tx.Rollback(r.Context())
	tag, err := tx.Exec(r.Context(), "UPDATE push_messages SET status='canceled', finished_at=now() WHERE id=$1 AND kind='news' AND status IN ('scheduled','sending')", id)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return apiError{409, "push_finished", "이미 다 보냈거나 멈춘 알림이에요."}
	}
	if _, err = tx.Exec(r.Context(), "UPDATE push_deliveries SET status='skipped' WHERE message_id=$1 AND status='pending'", id); err != nil {
		return err
	}
	if err = tx.Commit(r.Context()); err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}
