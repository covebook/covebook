package server

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"
)

// 마케팅 검수: 게시물 · 스레드 글 · 쇼츠 초안을 관리자 페이지에서 보고 승인 · 수정요청 · 반려한다.
//   - 초안과 결정 기록은 이 서버에 없다. 따로 도는 검수 데몬(contentdesk)에 있고, 여기는 운영자 세션을 확인한 뒤 요청을 넘겨 주기만 한다
//   - MARKETING_URL(데몬 주소, 예: http://127.0.0.1:8787)과 MARKETING_TOKEN(데몬의 검수 토큰)을 둘 다 넣은 서버에서만 켜진다.
//     비어 있으면 503 marketing_off다. 토큰은 이 서버만 알고 브라우저로 가지 않는다
//   - 누가 결정했는지는 요청 본문이 아니라 로그인한 운영자 이름으로 채운다(남의 이름으로 결정할 수 없다)
//   - 데몬에 승인자가 정해져 있으면 모두 승인해야 예약된다. 데몬은 그 이름(marketingBy)으로 디스코드의 같은 사람과 잇는다
//   - 승인은 예약을 거쳐 공개 게시로 이어진다. 결정은 조작 기록에 남는다

var (
	marketingOff  = apiError{503, "marketing_off", "마케팅 검수가 이어져 있지 않아요"}
	marketingDown = apiError{502, "marketing_down", "마케팅 검수 데몬이 응답하지 않아요"}
)

// 목록 · 결정은 짧게, 파일(영상 포함)은 길게 기다린다
var (
	marketingClient     = &http.Client{Timeout: 15 * time.Second}
	marketingFileClient = &http.Client{Timeout: 2 * time.Minute}
)

const marketingFileMax = 300 << 20 // 파일 하나의 상한(쇼츠 영상)

// marketingBase는 데몬 주소와 토큰을 준다. 하나라도 비었거나 주소가 http(s)가 아니면 꺼진 것이다
func marketingBase() (base, token string, ok bool) {
	base = strings.TrimRight(strings.TrimSpace(os.Getenv("MARKETING_URL")), "/")
	token = strings.TrimSpace(os.Getenv("MARKETING_TOKEN"))
	if base == "" || token == "" {
		return "", "", false
	}
	u, err := url.Parse(base)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return "", "", false
	}
	return base, token, true
}

// marketingDo는 데몬에 요청을 보낸다. 토큰은 여기서만 붙인다
func marketingDo(r *http.Request, c *http.Client, method, path string, body any) (*http.Response, error) {
	base, token, ok := marketingBase()
	if !ok {
		return nil, marketingOff
	}
	var rd io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		rd = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(r.Context(), method, base+path, rd)
	if err != nil {
		return nil, marketingDown
	}
	req.Header.Set("Authorization", "Bearer "+token)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	res, err := c.Do(req)
	if err != nil {
		return nil, marketingDown
	}
	return res, nil
}

// marketingBy는 데몬에 넘기는 운영자 식별자다. 개발 서버와 운영 서버는 회원 번호가 따로라, 같은 번호의 다른 사람으로 읽히지 않게 앞말을 붙인다
func marketingBy(who string) string {
	if devServer() {
		who = "dev:" + who
	}
	return clip(who, 40)
}

// marketingJSON은 데몬의 JSON 응답을 그대로 돌려준다. 데몬의 오류({"error":"말"})는 이 서버의 오류 모양으로 바꾼다.
// 데몬이 토큰을 거절하면(401) 설정이 틀린 것이라 502로 답한다(운영자 로그인이 끝난 것과 헷갈리지 않게)
func marketingJSON(w http.ResponseWriter, res *http.Response) error {
	defer res.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(res.Body, 4<<20))
	if err != nil {
		return marketingDown
	}
	if res.StatusCode >= 200 && res.StatusCode < 300 {
		if !json.Valid(raw) {
			return marketingDown
		}
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		w.WriteHeader(200)
		_, _ = w.Write(raw)
		return nil
	}
	var e struct {
		Error string `json:"error"`
	}
	_ = json.Unmarshal(raw, &e)
	switch res.StatusCode {
	case 400, 409:
		if e.Error == "" {
			e.Error = "요청을 받지 않았어요"
		}
		return apiError{res.StatusCode, "marketing_refused", clip(e.Error, 300)}
	case 404:
		return apiError{410, "marketing_gone", "그 초안이 없어요. 목록을 새로 고쳐 주세요"}
	}
	return marketingDown
}

// adminMarketingDrafts는 초안 목록을 준다(글마다 가장 최근 판본). GET /admin/marketing/drafts?status=reviewing|changes_requested|approved|rejected
func (s *Server) adminMarketingDrafts(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	status := r.URL.Query().Get("status")
	switch status {
	case "":
		status = "reviewing"
	case "reviewing", "changes_requested", "approved", "rejected":
	default:
		return bad
	}
	res, err := marketingDo(r, marketingClient, "GET", "/api/drafts?status="+status, nil)
	if err != nil {
		return err
	}
	return marketingJSON(w, res)
}

// adminMarketingFile은 초안에 붙은 파일 하나를 준다. GET /admin/marketing/drafts/{id}/files/{n}
// 그림과 영상만 내보낸다. 관리자 페이지가 세션 헤더를 붙여 받아 화면에 넣는다(주소만으로는 열리지 않는다)
func (s *Server) adminMarketingFile(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err1 := strconv.ParseInt(r.PathValue("id"), 10, 64)
	n, err2 := strconv.Atoi(r.PathValue("n"))
	if err1 != nil || err2 != nil || id <= 0 || n < 0 || n > 99 {
		return bad
	}
	res, err := marketingDo(r, marketingFileClient, "GET", "/api/drafts/"+strconv.FormatInt(id, 10)+"/files/"+strconv.Itoa(n), nil)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		if res.StatusCode == 404 {
			return apiError{410, "marketing_gone", "그 파일이 없어요"}
		}
		return marketingDown
	}
	kind := strings.ToLower(strings.TrimSpace(strings.SplitN(res.Header.Get("Content-Type"), ";", 2)[0]))
	if !strings.HasPrefix(kind, "image/") && !strings.HasPrefix(kind, "video/") || kind == "image/svg+xml" {
		return marketingDown // 스크립트를 품을 수 있는 형식은 내보내지 않는다
	}
	h := w.Header()
	h.Set("Content-Type", kind)
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Cache-Control", "private, max-age=300")
	if res.ContentLength > 0 && res.ContentLength <= marketingFileMax {
		h.Set("Content-Length", strconv.FormatInt(res.ContentLength, 10))
	}
	w.WriteHeader(200)
	_, _ = io.Copy(w, io.LimitReader(res.Body, marketingFileMax))
	return nil
}

// adminMarketingDecide는 초안 하나를 결정한다. POST /admin/marketing/drafts/{id}/decision {"action":"approve"|"request_changes"|"reject","reason":"..."}
// 수정요청과 반려는 사유가 있어야 한다. 옛 판본이면 409다(그 사이 새 판본이 올라왔다)
func (s *Server) adminMarketingDecide(w http.ResponseWriter, r *http.Request) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		return bad
	}
	var in struct {
		Action string `json:"action"`
		Reason string `json:"reason"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 8<<10)
	if err := decode(r, &in); err != nil {
		return err
	}
	in.Reason = strings.TrimSpace(in.Reason)
	switch in.Action {
	case "approve":
	case "request_changes", "reject":
		if in.Reason == "" {
			return apiError{400, "reason_required", "사유를 적어 주세요"}
		}
	default:
		return bad
	}
	if len([]rune(in.Reason)) > 500 {
		return apiError{400, "reason_too_long", "사유는 500자까지 적을 수 있어요"}
	}
	auditDetail(r, "action="+in.Action)
	res, err := marketingDo(r, marketingClient, "POST", "/api/drafts/"+strconv.FormatInt(id, 10)+"/decision",
		map[string]string{"action": in.Action, "by": marketingBy(who), "reason": in.Reason})
	if err != nil {
		return err
	}
	return marketingJSON(w, res)
}

// marketingPost는 초안 하나에 하는 일을 데몬에 넘긴다. in에 본문을 읽고, 데몬에 보낼 값은 body가 만든다
func (s *Server) marketingPost(w http.ResponseWriter, r *http.Request, what string, in any, body func() (map[string]any, error)) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		return bad
	}
	r.Body = http.MaxBytesReader(w, r.Body, 8<<10)
	if err := decode(r, in); err != nil {
		return err
	}
	out, err := body()
	if err != nil {
		return err
	}
	out["by"] = marketingBy(who)
	auditDetail(r, "action="+what)
	res, err := marketingDo(r, marketingClient, "POST", "/api/drafts/"+strconv.FormatInt(id, 10)+"/"+what, out)
	if err != nil {
		return err
	}
	return marketingJSON(w, res)
}

// adminMarketingSchedule은 예약 시각을 바꾼다. POST /admin/marketing/drafts/{id}/schedule {"at":"2027-01-05 12:30"} (데몬의 시간대, 한국 시각)
func (s *Server) adminMarketingSchedule(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		At string `json:"at"`
	}
	return s.marketingPost(w, r, "schedule", &in, func() (map[string]any, error) {
		if _, err := time.Parse("2006-01-02 15:04", in.At); err != nil {
			return nil, apiError{400, "at_invalid", "시각을 다시 골라 주세요"}
		}
		return map[string]any{"at": in.At}, nil
	})
}

// adminMarketingDone은 사람이 직접 올린 게시물의 주소를 남긴다. POST /admin/marketing/drafts/{id}/done {"url":"https://..."}
func (s *Server) adminMarketingDone(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		URL string `json:"url"`
	}
	return s.marketingPost(w, r, "done", &in, func() (map[string]any, error) {
		in.URL = strings.TrimSpace(in.URL)
		if u, err := url.Parse(in.URL); err != nil || u.Scheme != "https" || u.Host == "" || len(in.URL) > 1000 {
			return nil, apiError{400, "url_invalid", "https로 시작하는 게시 주소를 넣어 주세요"}
		}
		return map[string]any{"url": in.URL}, nil
	})
}

// adminMarketingMetrics는 게시물의 성과를 넣는다. 다시 넣으면 덮어쓴다. POST /admin/marketing/drafts/{id}/metrics {"views":1200,"saves":35,"installs":4}
func (s *Server) adminMarketingMetrics(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Views    int `json:"views"`
		Saves    int `json:"saves"`
		Installs int `json:"installs"`
	}
	return s.marketingPost(w, r, "metrics", &in, func() (map[string]any, error) {
		if in.Views < 0 || in.Saves < 0 || in.Installs < 0 {
			return nil, apiError{400, "metrics_invalid", "0 이상의 숫자를 넣어 주세요"}
		}
		return map[string]any{"views": in.Views, "saves": in.Saves, "installs": in.Installs}, nil
	})
}

// adminMarketingClips는 배경 영상을 바깥 AI 비서에게 맡긴 쇼츠의 상태를 준다. GET /admin/marketing/clips
func (s *Server) adminMarketingClips(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	res, err := marketingDo(r, marketingClient, "GET", "/api/clips", nil)
	if err != nil {
		return err
	}
	return marketingJSON(w, res)
}

// adminMarketingClipRequest는 쇼츠 하나를 만들어 달라고 한다. POST /admin/marketing/clips/requests {"about":"..."}
// 만든 것은 검수 목록에 올라온다. 이 요청만으로는 게시되지 않는다
func (s *Server) adminMarketingClipRequest(w http.ResponseWriter, r *http.Request) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	var in struct {
		About string `json:"about"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 8<<10)
	if err := decode(r, &in); err != nil {
		return err
	}
	in.About = strings.TrimSpace(in.About)
	if in.About == "" {
		return apiError{400, "about_required", "무엇을 만들지 적어 주세요"}
	}
	if len([]rune(in.About)) > 500 {
		return apiError{400, "about_too_long", "500자까지 적을 수 있어요"}
	}
	res, err := marketingDo(r, marketingClient, "POST", "/api/clips/requests", map[string]string{"about": in.About, "by": marketingBy(who)})
	if err != nil {
		return err
	}
	return marketingJSON(w, res)
}
