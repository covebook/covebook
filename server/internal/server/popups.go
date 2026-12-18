package server

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

// 홈 화면 팝업(V39 popups, 2026-12-17 사용자 '관리자 페이지에서 몇 번 보이게 할 건지'): 운영자가 만들고 켜면 앱이 책장 탭을 열 때 물어 보고 띄운다.
//   - 만들면 꺼져 있다. 켜고 · 기간 안이고 · 대상과 기기가 맞고 · 정한 횟수를 다 보지 않았고 · '다시 보지 않기'를 누르지 않은 사람에게만 보인다
//   - 몇 번 봤는지는 서버가 사람마다 센다(popup_views): 앱을 다시 깔거나 휴대폰을 바꿔도 이어지고, 관리자 화면의 본 사람 · 누른 사람 수가 된다
//   - 한 번 물을 때 하나만 준다. 여럿이면 최근에 만든 것부터
//   - 스토어(유료 상품)로 보내는 팝업은 한 사람에게 한 번만: 거절한 사람에게 같은 구매 권유를 다시 띄우지 않는다(전자상거래법 다크패턴 규제, AGENTS.md)
//   - 앱의 '알림'에도 남는다(V40 inbox, 2026-12-17 사용자 '종 아이콘에 빨간 점, 알림에 기록, 누르면 페이지'): 지금 보이는 팝업과 이미 받은 팝업.
//     끄거나 기간이 끝나도 받은 사람의 알림에는 남고, 지우면 알림에서도 사라진다. 구매 권유(스토어)는 결제 고지와 섞이지 않게 남기지 않는다(ADR-0003 L7)
const (
	popupTitleMax  = 60
	popupBodyMax   = 500
	popupDetailMax = 5000
	popupButtonMax = 16
	popupLinkMax   = 500
	popupImageMax  = 1 << 20
)

// 단추가 여는 앱 안 화면. 앱(features/home/home_popup.dart popupScreens)과 같은 이름을 쓴다. page는 이 안내의 페이지(자세한 글)
var popupLinks = map[string]bool{"page": true, "books": true, "read": true, "records": true, "stats": true, "store": true, "inquiry": true}
var popupAudiences = map[string]bool{"all": true, "free": true, "plus": true, "admin": true}
var popupPlatforms = map[string]bool{"all": true, "android": true, "ios": true}
var popupEvery = map[string]bool{"open": true, "day": true, "week": true}

// popupForSQL은 지금 이 사람(u)에게 보일 수 있는 팝업(q)인지다: 켜져 있고 · 기간 안이고 · 기기($2)와 대상이 맞다
func popupForSQL(plus string) string {
	return `q.enabled AND (q.starts_at IS NULL OR q.starts_at<=now()) AND (q.ends_at IS NULL OR q.ends_at>now())
		AND q.platform IN ('all',$2)
		AND CASE q.audience WHEN 'all' THEN true WHEN 'admin' THEN u.role='admin' WHEN 'plus' THEN ` + plus + ` ELSE NOT ` + plus + ` END`
}

// popupInboxSQL은 이 사람(u)의 알림에 있는 안내인지다: 지금 보이는 것과 이미 받은 것
func popupInboxSQL(plus string) string {
	return "q.inbox AND (v.shown>0 OR v.read_at IS NOT NULL OR (" + popupForSQL(plus) + "))"
}

// popupPlusSQL은 지금 플러스 구독 중인지다(admin_members.go와 같은 기준). 결제를 켠 적 없는 서버는 결제 표가 없어 모두 무료다
func (s *Server) popupPlusSQL(ctx context.Context) (string, error) {
	has, err := hasIAPTable(ctx, s.DB)
	if err != nil || !has {
		return "false", err
	}
	return "EXISTS(SELECT 1 FROM iap_subscriptions p WHERE p.user_id=u.id AND p.state='paid' AND GREATEST(p.expires_at, p.grace_until) > now())", nil
}

type popupInput struct {
	Title    string     `json:"title"`
	Body     string     `json:"body"`
	Detail   string     `json:"detail"`
	Image    string     `json:"image"`
	Button   string     `json:"button"`
	Link     string     `json:"link"`
	Inbox    *bool      `json:"inbox"`
	Audience string     `json:"audience"`
	Platform string     `json:"platform"`
	MaxShows int        `json:"maxShows"`
	Every    string     `json:"every"`
	StartsAt *time.Time `json:"startsAt"`
	EndsAt   *time.Time `json:"endsAt"`
}

func popupBad(message string) error { return apiError{400, "invalid_popup", message} }

// clean은 값을 다듬고 잘못된 값을 사람이 읽을 말로 돌려준다
func (p *popupInput) clean() error {
	p.Title, p.Body, p.Detail, p.Button, p.Link = strings.TrimSpace(p.Title), strings.TrimSpace(p.Body), strings.TrimSpace(p.Detail), strings.TrimSpace(p.Button), strings.TrimSpace(p.Link)
	if p.Inbox == nil { // 적지 않았으면 남긴다
		on := p.Link != "store"
		p.Inbox = &on
	}
	switch {
	case p.Title == "" || utf8.RuneCountInString(p.Title) > popupTitleMax:
		return popupBad(fmt.Sprintf("제목을 %d자 안으로 적어 주세요.", popupTitleMax))
	case utf8.RuneCountInString(p.Body) > popupBodyMax:
		return popupBad(fmt.Sprintf("내용은 %d자까지예요.", popupBodyMax))
	case utf8.RuneCountInString(p.Detail) > popupDetailMax:
		return popupBad(fmt.Sprintf("자세한 글은 %d자까지예요.", popupDetailMax))
	case p.Detail != "" && !*p.Inbox && p.Link != "page":
		return popupBad("자세한 글을 볼 곳이 없어요. 알림에 남기거나 단추가 이 안내의 페이지를 열게 해 주세요.")
	case p.Link == "store" && *p.Inbox:
		return popupBad("스토어로 보내는 팝업은 알림에 남길 수 없어요(결제 안내와 구매 권유를 섞지 않는 규정).")
	case utf8.RuneCountInString(p.Button) > popupButtonMax:
		return popupBad(fmt.Sprintf("단추 글은 %d자까지예요.", popupButtonMax))
	case (p.Button == "") != (p.Link == ""):
		return popupBad("단추를 쓰려면 단추 글과 여는 곳을 둘 다 정해 주세요.")
	case !popupAudiences[p.Audience] || !popupPlatforms[p.Platform] || !popupEvery[p.Every]:
		return bad
	case p.MaxShows < 0 || p.MaxShows > 100:
		return popupBad("횟수는 1~100번, 제한이 없으면 0으로 정해 주세요.")
	case p.StartsAt != nil && p.EndsAt != nil && !p.EndsAt.After(*p.StartsAt):
		return popupBad("끝나는 때는 시작보다 뒤여야 해요.")
	case p.Image != "" && !fileID.MatchString(p.Image):
		return bad
	}
	if p.Link != "" && !popupLinks[p.Link] {
		u, err := url.Parse(p.Link)
		if err != nil || u.Scheme != "https" || u.Host == "" || len(p.Link) > popupLinkMax {
			return popupBad("주소는 https://로 시작해야 해요.")
		}
	}
	if p.Link == "store" && p.MaxShows != 1 {
		return popupBad("스토어로 보내는 팝업은 한 사람에게 한 번만 보일 수 있어요(거절한 사람에게 같은 구매 권유를 다시 띄우지 않는 법 규정).")
	}
	return nil
}

// notePlatform은 이 로그인(기기)이 아이폰인지 안드로이드인지 적어 둔다(V44, 관리자 회원 화면의 '기기'). 앱이 홈을 열 때 알림을 물으며
// platform을 붙여 보내므로 앱을 고치지 않아도 된다. 바뀔 때만 쓰고, 못 적어도 알림은 그대로 준다
func (s *Server) notePlatform(r *http.Request, platform string) {
	token, ok := bearer(r.Header.Get("Authorization"))
	if !ok {
		return
	}
	if _, err := s.DB.Exec(r.Context(), "UPDATE api_tokens SET platform=$2 WHERE token_hash=$1 AND revoked_at IS NULL AND platform IS DISTINCT FROM $2", hash(token), platform); err != nil {
		log.Printf("token platform: %v", err)
	}
}

// popupNext는 이 사람에게 지금 보일 팝업 하나를 준다. GET /popups/next?platform=android|ios → {"popup": null | {id,title,body,detail,image,button,link,at,unread,again}, "unread": n}
// again: 닫아도 또 보일 수 있는 팝업인지(앱이 '다시 보지 않기'를 둘지 정한다). unread: 알림에 남은 안 읽은 안내 수(책장 머리 종의 빨간 점)
func (s *Server) popupNext(w http.ResponseWriter, r *http.Request) error {
	user, err := s.user(r)
	if err != nil {
		return err
	}
	platform := r.URL.Query().Get("platform")
	if platform != "android" && platform != "ios" {
		return bad
	}
	s.notePlatform(r, platform)
	var out struct {
		popupPage
		Again bool `json:"again"`
	}
	plus, err := s.popupPlusSQL(r.Context())
	if err != nil {
		return err
	}
	unread, err := s.popupUnread(r.Context(), user, platform, plus)
	if err != nil {
		return err
	}
	err = s.DB.QueryRow(r.Context(), `SELECT `+popupPageCols+`, q.max_shows=0 OR COALESCE(v.shown,0)+1 < q.max_shows
		FROM `+popupFrom+`
		WHERE u.id=$1 AND `+popupForSQL(plus)+`
			AND v.hidden_at IS NULL
			AND (q.max_shows=0 OR COALESCE(v.shown,0) < q.max_shows)
			AND (v.last_at IS NULL OR CASE q.every
				WHEN 'open' THEN true
				WHEN 'day' THEN (v.last_at AT TIME ZONE 'Asia/Seoul')::date < (now() AT TIME ZONE 'Asia/Seoul')::date
				ELSE v.last_at < now() - interval '7 days' END)
		ORDER BY q.id DESC LIMIT 1`, user, platform).Scan(append(out.fields(), &out.Again)...)
	if errors.Is(err, pgx.ErrNoRows) {
		writeJSON(w, 200, map[string]any{"popup": nil, "unread": unread})
		return nil
	}
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"popup": out, "unread": unread})
	return nil
}

// popupPage는 앱이 받는 안내 하나(팝업 · 알림 한 줄 · 그 안내의 페이지가 같은 값을 쓴다)
type popupPage struct {
	ID     int64     `json:"id"`
	Title  string    `json:"title"`
	Body   string    `json:"body"`
	Detail string    `json:"detail"`
	Image  string    `json:"image"`
	Button string    `json:"button"`
	Link   string    `json:"link"`
	At     time.Time `json:"at"`     // 올린 때
	Unread bool      `json:"unread"` // 알림에 남고 아직 안 읽었다
}

const popupFrom = "users u CROSS JOIN popups q LEFT JOIN popup_views v ON v.popup_id=q.id AND v.user_id=u.id"
const popupPageCols = "q.id, q.title, q.body, q.detail, COALESCE(q.image_id,''), q.button, q.link, GREATEST(COALESCE(q.published_at, q.created_at), q.starts_at) AS at, q.inbox AND v.read_at IS NULL"

func (p *popupPage) fields() []any {
	return []any{&p.ID, &p.Title, &p.Body, &p.Detail, &p.Image, &p.Button, &p.Link, &p.At, &p.Unread}
}

func (s *Server) popupUnread(ctx context.Context, user int64, platform, plus string) (int64, error) {
	var n int64
	err := s.DB.QueryRow(ctx, "SELECT count(*) FROM "+popupFrom+" WHERE u.id=$1 AND v.read_at IS NULL AND "+popupInboxSQL(plus), user, platform).Scan(&n)
	return n, err
}

// popupInbox는 앱 '알림'에 남은 안내를 올린 지 얼마 안 된 것부터 준다. GET /popups?platform=android|ios → {"items": [...], "unread": n}
func (s *Server) popupInbox(w http.ResponseWriter, r *http.Request) error {
	user, err := s.user(r)
	if err != nil {
		return err
	}
	platform := r.URL.Query().Get("platform")
	if platform != "android" && platform != "ios" {
		return bad
	}
	s.notePlatform(r, platform)
	plus, err := s.popupPlusSQL(r.Context())
	if err != nil {
		return err
	}
	rows, err := s.DB.Query(r.Context(), "SELECT "+popupPageCols+" FROM "+popupFrom+" WHERE u.id=$1 AND "+popupInboxSQL(plus)+" ORDER BY at DESC, q.id DESC LIMIT 100", user, platform)
	if err != nil {
		return err
	}
	items, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (p popupPage, err error) { return p, row.Scan(p.fields()...) })
	if err != nil {
		return err
	}
	if items == nil {
		items = []popupPage{}
	}
	unread, err := s.popupUnread(r.Context(), user, platform, plus)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"items": items, "unread": unread})
	return nil
}

// popupEvent는 앱이 팝업에서 일어난 일을 알린다. POST /popups/{id}/events {"event":"shown"|"click"|"hide"|"read"}
// read: 알림 화면에서 봤다. 팝업에서 단추나 '다시 보지 않기'를 눌러도 읽은 것으로 친다(종의 빨간 점이 꺼진다)
func (s *Server) popupEvent(w http.ResponseWriter, r *http.Request) error {
	user, err := s.user(r)
	if err != nil {
		return err
	}
	id, err := idParam(r, "id")
	if err != nil {
		return err
	}
	var in struct {
		Event string `json:"event"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 1<<10)
	if err = decode(r, &in); err != nil {
		return err
	}
	set := map[string]string{
		"shown": "shown=popup_views.shown+1, last_at=now()",
		"click": "clicked_at=COALESCE(popup_views.clicked_at, now()), read_at=COALESCE(popup_views.read_at, now())",
		"hide":  "hidden_at=COALESCE(popup_views.hidden_at, now()), read_at=COALESCE(popup_views.read_at, now())",
		"read":  "read_at=COALESCE(popup_views.read_at, now())",
	}[in.Event]
	if set == "" {
		return bad
	}
	// 없는(그사이 지운) 팝업이면 아무것도 적지 않는다
	tag, err := s.DB.Exec(r.Context(), `INSERT INTO popup_views(popup_id, user_id, shown, last_at, clicked_at, hidden_at, read_at)
		SELECT id, $2, CASE WHEN $3='shown' THEN 1 ELSE 0 END, CASE WHEN $3='shown' THEN now() END, CASE WHEN $3='click' THEN now() END, CASE WHEN $3='hide' THEN now() END, CASE WHEN $3<>'shown' THEN now() END
		FROM popups WHERE id=$1
		ON CONFLICT (popup_id, user_id) DO UPDATE SET `+set, id, user, in.Event)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return notFound
	}
	w.WriteHeader(204)
	return nil
}

// popupImage는 팝업 그림을 준다. GET /popups/images/{id}. id가 내용의 해시라 바뀌지 않는다
func (s *Server) popupImage(w http.ResponseWriter, r *http.Request) error {
	var typ string
	var data []byte
	err := s.DB.QueryRow(r.Context(), "SELECT type, data FROM popup_images WHERE id=$1", r.PathValue("id")).Scan(&typ, &data)
	if errors.Is(err, pgx.ErrNoRows) {
		return notFound
	}
	if err != nil {
		return err
	}
	h := w.Header()
	h.Set("Content-Type", typ)
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Cache-Control", "public, max-age=31536000, immutable")
	_, _ = w.Write(data)
	return nil
}

// ───── 관리자 화면 '홈 팝업' ─────

type popupRow struct {
	ID int64 `json:"id"`
	popupInput
	Enabled   bool      `json:"enabled"`
	CreatedBy string    `json:"createdBy"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedBy string    `json:"updatedBy"`
	UpdatedAt time.Time `json:"updatedAt"`
	People    int64     `json:"people"`  // 한 번이라도 본 사람
	Shows     int64     `json:"shows"`   // 보인 횟수
	Clicked   int64     `json:"clicked"` // 단추를 누른 사람
	Hidden    int64     `json:"hidden"`  // '다시 보지 않기'를 누른 사람
	Read      int64     `json:"read"`    // 알림에서 읽은 사람(팝업에서 단추 · '다시 보지 않기'를 누른 사람도)
}

const popupListSQL = `SELECT q.id, q.title, q.body, q.detail, COALESCE(q.image_id,''), q.button, q.link, q.inbox, q.audience, q.platform, q.max_shows, q.every, q.starts_at, q.ends_at,
		q.enabled, q.created_by, q.created_at, q.updated_by, q.updated_at,
		count(v.user_id) FILTER (WHERE v.shown>0), COALESCE(sum(v.shown),0)::bigint, count(v.clicked_at), count(v.hidden_at), count(v.read_at)
	FROM popups q LEFT JOIN popup_views v ON v.popup_id=q.id`

func scanPopup(row pgx.CollectableRow) (popupRow, error) {
	var o popupRow
	err := row.Scan(&o.ID, &o.Title, &o.Body, &o.Detail, &o.Image, &o.Button, &o.Link, &o.Inbox, &o.Audience, &o.Platform, &o.MaxShows, &o.Every, &o.StartsAt, &o.EndsAt,
		&o.Enabled, &o.CreatedBy, &o.CreatedAt, &o.UpdatedBy, &o.UpdatedAt, &o.People, &o.Shows, &o.Clicked, &o.Hidden, &o.Read)
	return o, err
}

// adminPopups는 팝업을 최근에 만든 것부터 준다. GET /admin/popups
func (s *Server) adminPopups(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	rows, err := s.DB.Query(r.Context(), popupListSQL+" GROUP BY q.id ORDER BY q.id DESC LIMIT 200")
	if err != nil {
		return err
	}
	items, err := pgx.CollectRows(rows, scanPopup)
	if err != nil {
		return err
	}
	if items == nil {
		items = []popupRow{}
	}
	writeJSON(w, 200, map[string]any{"items": items})
	return nil
}

// adminPopupCreate는 팝업을 만든다(꺼진 채로). POST /admin/popups
func (s *Server) adminPopupCreate(w http.ResponseWriter, r *http.Request) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	var in popupInput
	if err := decode(r, &in); err != nil {
		return err
	}
	if err := in.clean(); err != nil {
		return err
	}
	var id int64
	err := s.DB.QueryRow(r.Context(), `INSERT INTO popups(title, body, image_id, button, link, audience, platform, max_shows, every, starts_at, ends_at, created_by, updated_by, detail, inbox)
		VALUES($1,$2,NULLIF($3,''),$4,$5,$6,$7,$8,$9,$10,$11,$12,$12,$13,$14) RETURNING id`,
		in.Title, in.Body, in.Image, in.Button, in.Link, in.Audience, in.Platform, in.MaxShows, in.Every, in.StartsAt, in.EndsAt, who, in.Detail, *in.Inbox).Scan(&id)
	if err != nil {
		return popupImageGone(err)
	}
	auditDetail(r, fmt.Sprintf("popup=%d", id))
	writeJSON(w, 201, map[string]any{"id": id})
	return nil
}

// adminPopupUpdate는 팝업 내용을 통째로 고친다(켜짐과 본 횟수는 그대로). POST /admin/popups/{id}
func (s *Server) adminPopupUpdate(w http.ResponseWriter, r *http.Request) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	id, err := idParam(r, "id")
	if err != nil {
		return err
	}
	var in popupInput
	if err = decode(r, &in); err != nil {
		return err
	}
	if err = in.clean(); err != nil {
		return err
	}
	tag, err := s.DB.Exec(r.Context(), `UPDATE popups SET title=$2, body=$3, image_id=NULLIF($4,''), button=$5, link=$6, audience=$7, platform=$8, max_shows=$9, every=$10,
		starts_at=$11, ends_at=$12, updated_by=$13, detail=$14, inbox=$15, updated_at=now() WHERE id=$1`,
		id, in.Title, in.Body, in.Image, in.Button, in.Link, in.Audience, in.Platform, in.MaxShows, in.Every, in.StartsAt, in.EndsAt, who, in.Detail, *in.Inbox)
	if err != nil {
		return popupImageGone(err)
	}
	if tag.RowsAffected() == 0 {
		return notFound
	}
	s.popupImagesCleanup(r)
	w.WriteHeader(204)
	return nil
}

// popupImageGone은 올린 그림이 그사이 정리됐을 때를 사람이 읽을 말로 바꾼다
func popupImageGone(err error) error {
	var pe *pgconn.PgError
	if errors.As(err, &pe) && pe.Code == "23503" {
		return popupBad("그림을 다시 올려 주세요.")
	}
	return err
}

// adminPopupEnabled는 팝업을 켜고 끈다. POST /admin/popups/{id}/enabled {"enabled": true}
func (s *Server) adminPopupEnabled(w http.ResponseWriter, r *http.Request) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	id, err := idParam(r, "id")
	if err != nil {
		return err
	}
	var in struct {
		Enabled *bool `json:"enabled"`
	}
	if err = decode(r, &in); err != nil {
		return err
	}
	if in.Enabled == nil {
		return bad
	}
	tag, err := s.DB.Exec(r.Context(), "UPDATE popups SET enabled=$2, published_at=CASE WHEN $2 THEN COALESCE(published_at, now()) ELSE published_at END, updated_by=$3, updated_at=now() WHERE id=$1", id, *in.Enabled, who)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return notFound
	}
	auditDetail(r, map[bool]string{true: "on", false: "off"}[*in.Enabled])
	log.Printf("admin popup: id=%d enabled=%v", id, *in.Enabled)
	w.WriteHeader(204)
	return nil
}

// adminPopupDelete는 팝업과 본 기록을 지운다. DELETE /admin/popups/{id}
func (s *Server) adminPopupDelete(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err := idParam(r, "id")
	if err != nil {
		return err
	}
	tag, err := s.DB.Exec(r.Context(), "DELETE FROM popups WHERE id=$1", id)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return notFound
	}
	s.popupImagesCleanup(r)
	w.WriteHeader(204)
	return nil
}

// adminPopupImage는 팝업 그림 하나를 받는다(본문이 그림 그대로). POST /admin/popups/images → {"id"}. JPEG · PNG · WebP, 1MB까지
func (s *Server) adminPopupImage(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	data, err := io.ReadAll(io.LimitReader(r.Body, popupImageMax+1))
	if err != nil {
		return err
	}
	if len(data) > popupImageMax {
		return apiError{413, "too_large", "그림이 너무 커요. 1MB 안으로 줄여 주세요."}
	}
	// 보낸 쪽의 말 대신 내용 앞부분을 보고 종류를 정한다
	var typ string
	switch {
	case bytes.HasPrefix(data, []byte("\xff\xd8\xff")):
		typ = "image/jpeg"
	case bytes.HasPrefix(data, []byte("\x89PNG\r\n\x1a\n")):
		typ = "image/png"
	case len(data) > 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP":
		typ = "image/webp"
	default:
		return popupBad("JPEG, PNG, WebP 그림만 올릴 수 있어요.")
	}
	id := hash(string(data))[:32]
	// 같은 그림을 다시 올리면 올린 때를 새로 적는다(아직 저장하지 않은 그림을 정리할 때 본다)
	if _, err = s.DB.Exec(r.Context(), "INSERT INTO popup_images(id, type, data) VALUES($1,$2,$3) ON CONFLICT (id) DO UPDATE SET created_at=now()", id, typ, data); err != nil {
		return err
	}
	writeJSON(w, 201, map[string]any{"id": id})
	return nil
}

// popupImagesCleanup은 어느 팝업도 쓰지 않는 그림을 지운다(올리고 하루가 지난 것만: 지금 적고 있는 팝업의 그림일 수 있다)
func (s *Server) popupImagesCleanup(r *http.Request) {
	if _, err := s.DB.Exec(r.Context(), "DELETE FROM popup_images i WHERE created_at < now() - interval '1 day' AND NOT EXISTS(SELECT 1 FROM popups WHERE image_id=i.id)"); err != nil {
		log.Printf("popup images cleanup: %v", err)
	}
}
