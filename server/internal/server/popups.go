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
	"slices"
	"strconv"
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
//   - 팝업 · 알림 한 줄 · 게시물(그 안내의 페이지)이 각자 내용을 가진다(V45, 2026-12-18 사용자 '팝업이랑 게시물이랑 알람 내용 다르게').
//     비운 칸은 팝업 것을 쓴다. 팝업에는 왼쪽 회색 단추도 둘 수 있고(글 · 여는 곳), 팝업을 끄고 알림에만 남길 수도 있다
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

// 게시물 그림: 빈 값은 팝업 그림 그대로, popupNoImage는 그림 없음
const popupNoImage = "none"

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

// popupPlusSQL은 지금 플러스인지다: 스토어 구독 또는 운영자 지급(iap.go). 지급받은 사람도 플러스를 쓰고 있어 '무료' 대상 안내를 받지 않는다.
// 결제를 켠 적 없는 서버는 결제 표가 없어 모두 무료다
func (s *Server) popupPlusSQL(ctx context.Context) (string, error) {
	has, err := hasIAPTable(ctx, s.DB)
	if err != nil || !has {
		return "false", err
	}
	return "(" + plusSubSQL + " OR " + plusGrantSQL + ")", nil
}

type popupInput struct {
	Title      string     `json:"title"`
	Body       string     `json:"body"`
	Image      string     `json:"image"`
	Button     string     `json:"button"`
	Link       string     `json:"link"`
	LeftButton string     `json:"leftButton"` // 왼쪽 회색 단추 글(비면 '닫기')
	LeftLink   string     `json:"leftLink"`   // 왼쪽 단추가 여는 곳(비면 닫기만)
	ShowPopup  *bool      `json:"showPopup"`  // 팝업으로 띄울지(적지 않으면 띄운다)
	Inbox      *bool      `json:"inbox"`
	InboxTitle string     `json:"inboxTitle"` // 알림 한 줄(비면 팝업 것)
	InboxBody  string     `json:"inboxBody"`
	PageTitle  string     `json:"pageTitle"` // 게시물(비면 팝업 것)
	PageImage  string     `json:"pageImage"` // 빈 값 팝업 그림 그대로 · "none" 그림 없음 · 그림 번호
	Detail     string     `json:"detail"`    // 게시물 글(비면 팝업 내용)
	PageButton string     `json:"pageButton"`
	PageLink   string     `json:"pageLink"`
	Audience   string     `json:"audience"`
	Platform   string     `json:"platform"`
	MaxShows   int        `json:"maxShows"`
	Every      string     `json:"every"`
	StartsAt   *time.Time `json:"startsAt"`
	EndsAt     *time.Time `json:"endsAt"`
}

func popupBad(message string) error { return apiError{400, "invalid_popup", message} }

// clean은 값을 다듬고 잘못된 값을 사람이 읽을 말로 돌려준다
func (p *popupInput) clean() error {
	for _, v := range []*string{&p.Title, &p.Body, &p.Detail, &p.Button, &p.Link, &p.LeftButton, &p.LeftLink, &p.InboxTitle, &p.InboxBody, &p.PageTitle, &p.PageImage, &p.PageButton, &p.PageLink} {
		*v = strings.TrimSpace(*v)
	}
	// 스토어(유료 상품)로 보내는 단추가 하나라도 있으면 구매 권유다
	shop := p.Link == "store" || p.LeftLink == "store" || p.PageLink == "store"
	if p.ShowPopup == nil {
		on := true
		p.ShowPopup = &on
	}
	if p.Inbox == nil { // 적지 않았으면 남긴다
		on := !shop
		p.Inbox = &on
	}
	runes := utf8.RuneCountInString
	switch {
	case p.Title == "" || runes(p.Title) > popupTitleMax:
		return popupBad(fmt.Sprintf("제목을 %d자 안으로 적어 주세요.", popupTitleMax))
	case runes(p.InboxTitle) > popupTitleMax || runes(p.PageTitle) > popupTitleMax:
		return popupBad(fmt.Sprintf("제목은 %d자까지예요.", popupTitleMax))
	case runes(p.Body) > popupBodyMax || runes(p.InboxBody) > popupBodyMax:
		return popupBad(fmt.Sprintf("내용은 %d자까지예요.", popupBodyMax))
	case runes(p.Detail) > popupDetailMax:
		return popupBad(fmt.Sprintf("게시물 글은 %d자까지예요.", popupDetailMax))
	case !*p.ShowPopup && !*p.Inbox:
		return popupBad("팝업도 알림도 끄면 보일 곳이 없어요. 둘 가운데 하나는 켜 주세요.")
	case shop && *p.Inbox:
		return popupBad("스토어로 보내는 안내는 알림에 남길 수 없어요(결제 안내와 구매 권유를 섞지 않는 규정).")
	case runes(p.Button) > popupButtonMax || runes(p.LeftButton) > popupButtonMax || runes(p.PageButton) > popupButtonMax:
		return popupBad(fmt.Sprintf("단추 글은 %d자까지예요.", popupButtonMax))
	case (p.Button == "") != (p.Link == ""):
		return popupBad("단추를 쓰려면 단추 글과 여는 곳을 둘 다 정해 주세요.")
	case p.Button == "" && (p.LeftButton != "" || p.LeftLink != ""):
		return popupBad("왼쪽 단추는 오른쪽 단추가 있을 때만 둘 수 있어요.")
	case p.LeftLink != "" && p.LeftButton == "":
		return popupBad("왼쪽 단추 글을 적어 주세요.")
	case (p.PageButton == "") != (p.PageLink == ""):
		return popupBad("게시물 단추를 쓰려면 단추 글과 여는 곳을 둘 다 정해 주세요.")
	case p.PageLink == "page":
		return popupBad("게시물 단추는 다른 곳을 열어야 해요.")
	case !popupAudiences[p.Audience] || !popupPlatforms[p.Platform] || !popupEvery[p.Every]:
		return bad
	case p.MaxShows < 0 || p.MaxShows > 100:
		return popupBad("횟수는 1~100번, 제한이 없으면 0으로 정해 주세요.")
	case p.StartsAt != nil && p.EndsAt != nil && !p.EndsAt.After(*p.StartsAt):
		return popupBad("끝나는 때는 시작보다 뒤여야 해요.")
	case p.Image != "" && !fileID.MatchString(p.Image):
		return bad
	case p.PageImage != "" && p.PageImage != popupNoImage && !fileID.MatchString(p.PageImage):
		return bad
	}
	for _, l := range []string{p.Link, p.LeftLink, p.PageLink} {
		if l == "" || popupLinks[l] {
			continue
		}
		u, err := url.Parse(l)
		if err != nil || u.Scheme != "https" || u.Host == "" || len(l) > popupLinkMax {
			return popupBad("주소는 https://로 시작해야 해요.")
		}
	}
	// 게시물은 알림에서 누르거나 팝업 단추로 연다. 볼 길이 없는데 게시물 내용을 적었으면 알린다
	pageOpen := *p.Inbox || *p.ShowPopup && (p.Link == "page" || p.LeftLink == "page")
	if !pageOpen && (p.Detail != "" || p.PageTitle != "" || p.PageImage != "" || p.PageButton != "") {
		return popupBad("게시물을 볼 곳이 없어요. 알림에 남기거나 팝업 단추가 게시물을 열게 해 주세요.")
	}
	if !*p.Inbox { // 알림 한 줄은 알림에 남길 때만 쓴다
		p.InboxTitle, p.InboxBody = "", ""
	}
	if shop && *p.ShowPopup && p.MaxShows != 1 {
		return popupBad("스토어로 보내는 팝업은 한 사람에게 한 번만 보일 수 있어요(거절한 사람에게 같은 구매 권유를 다시 띄우지 않는 법 규정).")
	}
	return nil
}

// notePlatform은 이 로그인(기기)이 아이폰인지 안드로이드인지 적어 둔다(V44, 관리자 회원 화면의 '기기'). 앱이 홈을 열 때 알림을 물으며
// platform을 붙여 보내므로 앱을 고치지 않아도 된다. 바뀔 때만 쓰고, 못 적어도 알림은 그대로 준다.
// 앱 버전(v)도 같이 적는다(V51, 업데이트 권유 · 강제를 몇 대가 받을지 본다). 보내지 않는 옛 앱이면 그대로 둔다
func (s *Server) notePlatform(r *http.Request, platform string) {
	token, ok := bearer(r.Header.Get("Authorization"))
	if !ok {
		return
	}
	version := r.URL.Query().Get("v")
	if !exactVersion.MatchString(version) {
		version = ""
	}
	if _, err := s.DB.Exec(r.Context(), `UPDATE api_tokens SET platform=$2, app_version=COALESCE(NULLIF($3,''), app_version)
		WHERE token_hash=$1 AND revoked_at IS NULL AND (platform IS DISTINCT FROM $2 OR ($3<>'' AND app_version IS DISTINCT FROM $3))`, hash(token), platform, version); err != nil {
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
			AND q.show_popup AND v.hidden_at IS NULL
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
	out.fill()
	writeJSON(w, 200, map[string]any{"popup": out, "unread": unread})
	return nil
}

// popupPage는 앱이 받는 안내 하나. 팝업 · 알림 한 줄(inbox) · 게시물(page)이 각자 내용을 가진다(V45). 비운 칸은 팝업 것으로 채워 보낸다.
// 맨 위 title · body · image · button · link는 팝업. detail은 옛 앱(12-18 전)이 게시물에서 팝업 내용 아래 잇는 글이다
type popupPage struct {
	ID         int64     `json:"id"`
	Title      string    `json:"title"`
	Body       string    `json:"body"`
	Detail     string    `json:"detail"`
	Image      string    `json:"image"`
	Button     string    `json:"button"`
	Link       string    `json:"link"`
	LeftButton string    `json:"leftButton"` // 왼쪽 회색 단추 글(빈 값이면 '닫기')
	LeftLink   string    `json:"leftLink"`   // 왼쪽 단추가 여는 곳(빈 값이면 닫기만)
	Inbox      popupLine `json:"inbox"`
	Page       popupPost `json:"page"`
	At         time.Time `json:"at"`     // 올린 때
	Unread     bool      `json:"unread"` // 알림에 남고 아직 안 읽었다
}

// popupLine은 알림 한 줄
type popupLine struct {
	Title string `json:"title"`
	Body  string `json:"body"`
}

// popupPost는 게시물(알림에서 누르거나 팝업 단추로 여는 그 안내의 페이지)
type popupPost struct {
	Title  string `json:"title"`
	Body   string `json:"body"`
	Image  string `json:"image"`
	Button string `json:"button"`
	Link   string `json:"link"`
}

const popupFrom = "users u CROSS JOIN popups q LEFT JOIN popup_views v ON v.popup_id=q.id AND v.user_id=u.id"
const popupPageCols = `q.id, q.title, q.body, q.detail, COALESCE(q.image_id,''), q.button, q.link, q.left_button, q.left_link,
	q.inbox_title, q.inbox_body, q.page_title, q.page_image, q.page_button, q.page_link,
	GREATEST(COALESCE(q.published_at, q.created_at), q.starts_at) AS at, q.inbox AND v.read_at IS NULL`

func (p *popupPage) fields() []any {
	return []any{&p.ID, &p.Title, &p.Body, &p.Page.Body, &p.Image, &p.Button, &p.Link, &p.LeftButton, &p.LeftLink,
		&p.Inbox.Title, &p.Inbox.Body, &p.Page.Title, &p.Page.Image, &p.Page.Button, &p.Page.Link, &p.At, &p.Unread}
}

// fill은 읽은 뒤 비운 칸을 팝업 것으로 채운다
func (p *popupPage) fill() {
	or := func(v *string, base string) {
		if *v == "" {
			*v = base
		}
	}
	or(&p.Inbox.Title, p.Title)
	or(&p.Inbox.Body, p.Body)
	or(&p.Page.Title, p.Title)
	or(&p.Page.Body, p.Body)
	switch p.Page.Image {
	case "":
		p.Page.Image = p.Image
	case popupNoImage:
		p.Page.Image = ""
	}
	// 옛 앱은 게시물에 팝업 내용을 먼저 보이고 detail을 잇는다: 겹치는 앞부분은 빼고 준다
	p.Detail = strings.TrimSpace(strings.TrimPrefix(p.Page.Body, p.Body))
}

func (s *Server) popupUnread(ctx context.Context, user int64, platform, plus string) (int64, error) {
	var n int64
	err := s.DB.QueryRow(ctx, "SELECT (SELECT count(*) FROM "+popupFrom+" WHERE u.id=$1 AND v.read_at IS NULL AND "+popupInboxSQL(plus)+") + (SELECT count(*) FROM ("+pushInboxSQL+") p WHERE p.unread)", user, platform).Scan(&n)
	return n, err
}

// 받은 소식 푸시도 앱 '알림'에 남는다(V54, 2026-12-28). 팝업과 같은 모양으로 섞어 주어 이미 깔린 앱에도 보인다.
// 번호는 팝업과 겹치지 않게 pushInboxBase를 더한다. 실제로 보낸 것만이고, 푸시 글이 지워지면(90일) 함께 사라진다
const (
	pushInboxBase = int64(1) << 40
	popupInboxMax = 100
	pushInboxSQL  = `SELECT m.id, m.title, m.body, m.link, min(p.sent_at) AS at, bool_and(p.read_at IS NULL) AS unread
		FROM push_deliveries p JOIN push_messages m ON m.id=p.message_id WHERE p.user_id=$1 AND p.status='sent' AND m.kind IN ('news','test') GROUP BY m.id`
)

func (s *Server) pushInbox(ctx context.Context, user int64) ([]popupPage, error) {
	rows, err := s.DB.Query(ctx, pushInboxSQL+" ORDER BY at DESC, m.id DESC LIMIT "+strconv.Itoa(popupInboxMax), user)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (p popupPage, err error) {
		var link string
		err = row.Scan(&p.ID, &p.Title, &p.Body, &link, &p.At, &p.Unread)
		p.ID += pushInboxBase
		p.fill()
		// 알림 화면에서 다시 알림 화면을 여는 단추는 두지 않는다
		if link != "" && link != "notices" {
			p.Page.Button, p.Page.Link = "바로 가기", link
		}
		return p, err
	})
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
	rows, err := s.DB.Query(r.Context(), "SELECT "+popupPageCols+" FROM "+popupFrom+" WHERE u.id=$1 AND "+popupInboxSQL(plus)+" ORDER BY at DESC, q.id DESC LIMIT "+strconv.Itoa(popupInboxMax), user, platform)
	if err != nil {
		return err
	}
	items, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (p popupPage, err error) {
		err = row.Scan(p.fields()...)
		p.fill()
		return p, err
	})
	if err != nil {
		return err
	}
	news, err := s.pushInbox(r.Context(), user)
	if err != nil {
		return err
	}
	items = append(items, news...)
	slices.SortStableFunc(items, func(a, b popupPage) int { return b.At.Compare(a.At) })
	items = items[:min(len(items), popupInboxMax)]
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

// popupEvent는 앱이 팝업에서 일어난 일을 알린다. POST /popups/{id}/events {"event":"shown"|"click"|"left"|"hide"|"read"}
// click: 오른쪽 단추(또는 게시물 단추), left: 왼쪽 회색 단추(V45)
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
		"left":  "left_at=COALESCE(popup_views.left_at, now()), read_at=COALESCE(popup_views.read_at, now())",
		"hide":  "hidden_at=COALESCE(popup_views.hidden_at, now()), read_at=COALESCE(popup_views.read_at, now())",
		"read":  "read_at=COALESCE(popup_views.read_at, now())",
	}[in.Event]
	if set == "" {
		return bad
	}
	if id > pushInboxBase { // 받은 소식 푸시: 팝업으로 뜨지 않으므로 읽은 것만 적는다
		tag, err := s.DB.Exec(r.Context(), "UPDATE push_deliveries SET read_at=COALESCE(read_at, now()) WHERE message_id=$1 AND user_id=$2", id-pushInboxBase, user)
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 {
			return notFound
		}
		w.WriteHeader(204)
		return nil
	}
	// 없는(그사이 지운) 팝업이면 아무것도 적지 않는다
	tag, err := s.DB.Exec(r.Context(), `INSERT INTO popup_views(popup_id, user_id, shown, last_at, clicked_at, left_at, hidden_at, read_at)
		SELECT id, $2, CASE WHEN $3='shown' THEN 1 ELSE 0 END, CASE WHEN $3='shown' THEN now() END, CASE WHEN $3='click' THEN now() END, CASE WHEN $3='left' THEN now() END,
			CASE WHEN $3='hide' THEN now() END, CASE WHEN $3<>'shown' THEN now() END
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
	People    int64     `json:"people"`      // 한 번이라도 본 사람
	Shows     int64     `json:"shows"`       // 보인 횟수
	Clicked   int64     `json:"clicked"`     // 오른쪽 단추(또는 게시물 단추)를 누른 사람
	LeftClick int64     `json:"leftClicked"` // 왼쪽 단추로 어딘가 간 사람
	Hidden    int64     `json:"hidden"`      // '다시 보지 않기'를 누른 사람
	Read      int64     `json:"read"`        // 알림에서 읽은 사람(팝업에서 단추 · '다시 보지 않기'를 누른 사람도)
}

const popupListSQL = `SELECT q.id, q.title, q.body, q.detail, COALESCE(q.image_id,''), q.button, q.link, q.inbox, q.audience, q.platform, q.max_shows, q.every, q.starts_at, q.ends_at,
		q.left_button, q.left_link, q.show_popup, q.inbox_title, q.inbox_body, q.page_title, q.page_image, q.page_button, q.page_link,
		q.enabled, q.created_by, q.created_at, q.updated_by, q.updated_at,
		count(v.user_id) FILTER (WHERE v.shown>0), COALESCE(sum(v.shown),0)::bigint, count(v.clicked_at), count(v.left_at), count(v.hidden_at), count(v.read_at)
	FROM popups q LEFT JOIN popup_views v ON v.popup_id=q.id`

func scanPopup(row pgx.CollectableRow) (popupRow, error) {
	var o popupRow
	err := row.Scan(&o.ID, &o.Title, &o.Body, &o.Detail, &o.Image, &o.Button, &o.Link, &o.Inbox, &o.Audience, &o.Platform, &o.MaxShows, &o.Every, &o.StartsAt, &o.EndsAt,
		&o.LeftButton, &o.LeftLink, &o.ShowPopup, &o.InboxTitle, &o.InboxBody, &o.PageTitle, &o.PageImage, &o.PageButton, &o.PageLink,
		&o.Enabled, &o.CreatedBy, &o.CreatedAt, &o.UpdatedBy, &o.UpdatedAt, &o.People, &o.Shows, &o.Clicked, &o.LeftClick, &o.Hidden, &o.Read)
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
	if err := s.popupPageImageOK(r.Context(), in.PageImage); err != nil {
		return err
	}
	var id int64
	err := s.DB.QueryRow(r.Context(), `INSERT INTO popups(title, body, image_id, button, link, audience, platform, max_shows, every, starts_at, ends_at, created_by, updated_by, detail, inbox,
			left_button, left_link, show_popup, inbox_title, inbox_body, page_title, page_image, page_button, page_link)
		VALUES($1,$2,NULLIF($3,''),$4,$5,$6,$7,$8,$9,$10,$11,$12,$12,$13,$14,$15,$16,$17,$18,$19,$20,$21,$22,$23) RETURNING id`,
		in.Title, in.Body, in.Image, in.Button, in.Link, in.Audience, in.Platform, in.MaxShows, in.Every, in.StartsAt, in.EndsAt, who, in.Detail, *in.Inbox,
		in.LeftButton, in.LeftLink, *in.ShowPopup, in.InboxTitle, in.InboxBody, in.PageTitle, in.PageImage, in.PageButton, in.PageLink).Scan(&id)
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
	if err = s.popupPageImageOK(r.Context(), in.PageImage); err != nil {
		return err
	}
	tag, err := s.DB.Exec(r.Context(), `UPDATE popups SET title=$2, body=$3, image_id=NULLIF($4,''), button=$5, link=$6, audience=$7, platform=$8, max_shows=$9, every=$10,
		starts_at=$11, ends_at=$12, updated_by=$13, detail=$14, inbox=$15, left_button=$16, left_link=$17, show_popup=$18, inbox_title=$19, inbox_body=$20,
		page_title=$21, page_image=$22, page_button=$23, page_link=$24, updated_at=now() WHERE id=$1`,
		id, in.Title, in.Body, in.Image, in.Button, in.Link, in.Audience, in.Platform, in.MaxShows, in.Every, in.StartsAt, in.EndsAt, who, in.Detail, *in.Inbox,
		in.LeftButton, in.LeftLink, *in.ShowPopup, in.InboxTitle, in.InboxBody, in.PageTitle, in.PageImage, in.PageButton, in.PageLink)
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

// popupPageImageOK는 게시물에 따로 고른 그림이 아직 있는지 본다(팝업 그림과 달리 외래 키가 없다: 빈 값 · "none"도 쓰는 칸이라)
func (s *Server) popupPageImageOK(ctx context.Context, id string) error {
	if id == "" || id == popupNoImage {
		return nil
	}
	var ok bool
	if err := s.DB.QueryRow(ctx, "SELECT EXISTS(SELECT 1 FROM popup_images WHERE id=$1)", id).Scan(&ok); err != nil {
		return err
	}
	if !ok {
		return popupBad("그림을 다시 올려 주세요.")
	}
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
	if _, err := s.DB.Exec(r.Context(), "DELETE FROM popup_images i WHERE created_at < now() - interval '1 day' AND NOT EXISTS(SELECT 1 FROM popups WHERE image_id=i.id OR page_image=i.id)"); err != nil {
		log.Printf("popup images cleanup: %v", err)
	}
}
