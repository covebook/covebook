package server

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// 앱 업데이트 세 단계(V51, 2026-12-25 사용자 '업데이트도 강제성 있이 없이 권유 이런것도 있지않나').
//   - 안내: 스토어에 새 버전이 나오면 앱이 버전마다 한 번 알린다. 정할 것이 없다
//   - 권유(recommend_version): 이보다 옛 앱에 닫을 수 있는 창을 띄운다. 며칠 간격으로 몇 번까지인지는 앱이 정한다
//   - 강제(min_version): 이보다 옛 앱은 업데이트해야 쓸 수 있다
//
// 받을 수 없는 버전을 강제하면 앱을 아예 쓸 수 없게 된다. 그래서 두 번 막는다:
//   - 저장할 때: 스토어에 공개된 버전보다 높으면(또는 공개된 버전을 모르면) 받지 않는다
//   - 줄 때: 그사이 스토어에서 버전이 내려갔거나 읽지 못하면 권유 · 강제를 빼고 준다
const updateMessageMax = 200

var exactVersion = regexp.MustCompile(`^\d{1,4}\.\d{1,4}\.\d{1,4}$`)

// versionLess는 a가 b보다 옛 버전인지다. 둘 다 exactVersion 모양이어야 한다
func versionLess(a, b string) bool {
	x, y := strings.Split(a, "."), strings.Split(b, ".")
	for i := range x {
		m, _ := strconv.Atoi(x[i])
		n, _ := strconv.Atoi(y[i])
		if m != n {
			return m < n
		}
	}
	return false
}

type updateRule struct {
	MinVersion       string     `json:"minVersion"`
	RecommendVersion string     `json:"recommendVersion"`
	Message          string     `json:"message"`
	UpdatedBy        string     `json:"updatedBy"`
	UpdatedAt        *time.Time `json:"updatedAt"`
}

func (s *Server) updateRule(ctx context.Context, platform string) (updateRule, error) {
	var u updateRule
	if s.DB == nil {
		return u, nil
	}
	err := s.DB.QueryRow(ctx, "SELECT min_version, recommend_version, message, updated_by, updated_at FROM app_update_rules WHERE platform=$1", platform).
		Scan(&u.MinVersion, &u.RecommendVersion, &u.Message, &u.UpdatedBy, &u.UpdatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		err = nil
	}
	return u, err
}

// reachable은 스토어에 공개된 버전(live)으로 채울 수 있는 규칙만 남긴다
func (u updateRule) reachable(live string) updateRule {
	keep := func(v string) string {
		if v == "" || !exactVersion.MatchString(live) || versionLess(live, v) {
			return ""
		}
		return v
	}
	u.MinVersion, u.RecommendVersion = keep(u.MinVersion), keep(u.RecommendVersion)
	if u.MinVersion == "" && u.RecommendVersion == "" {
		u.Message = ""
	}
	return u
}

// appVersion은 그 스토어에 지금 공개된 앱 버전과 권유 · 강제 규칙을 준다. 심사 중인 버전은 주지 않는다. GET /app/version?platform=ios|android
// 규칙을 읽지 못하면 버전만 준다: 서버가 아파서 앱이 막히는 일은 없어야 한다
func (s *Server) appVersion(w http.ResponseWriter, r *http.Request) error {
	platform, v := r.URL.Query().Get("platform"), ""
	switch platform {
	case "ios":
		v = s.versions.public().apple
	case "android":
		v = s.versions.public().android
	default:
		return apiError{400, "bad_request", "platform은 ios나 android여야 해요"}
	}
	if !versionName.MatchString(v) { // 스토어에서 이름을 바꿔 숫자가 없는 판
		v = ""
	}
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	rule, err := s.updateRule(ctx, platform)
	if err != nil {
		log.Printf("app update rule: %v", err)
		rule = updateRule{}
	}
	rule = rule.reachable(v)
	writeJSON(w, 200, map[string]string{"version": v, "minVersion": rule.MinVersion, "recommendVersion": rule.RecommendVersion, "message": rule.Message})
	return nil
}

type versionDevices struct {
	Version string `json:"version"` // 빈 글: 버전을 보내기 전의 앱
	Devices int64  `json:"devices"`
}

type updateState struct {
	Platform string           `json:"platform"`
	Live     string           `json:"live"` // 스토어에 공개된 버전. 모르면 빈 글(권유 · 강제를 정할 수 없다)
	Rule     updateRule       `json:"rule"`
	Devices  []versionDevices `json:"devices"` // 최근 30일에 쓴 로그인한 기기, 버전별
}

// adminAppUpdate는 스토어마다 공개된 버전 · 규칙 · 버전별 기기 수를 준다. GET /admin/app-update
func (s *Server) adminAppUpdate(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	_, apple, google := s.versions.read(r.Context())
	out := []updateState{{Platform: "ios", Live: apple.Version}, {Platform: "android", Live: google.Version}}
	for i := range out {
		o := &out[i]
		if !exactVersion.MatchString(o.Live) {
			o.Live = ""
		}
		var err error
		if o.Rule, err = s.updateRule(r.Context(), o.Platform); err != nil {
			return err
		}
		rows, err := s.DB.Query(r.Context(), `SELECT COALESCE(app_version,''), count(*) FROM api_tokens
			WHERE platform=$1 AND revoked_at IS NULL AND last_used_at > now() - interval '30 days' GROUP BY 1`, o.Platform)
		if err != nil {
			return err
		}
		if o.Devices, err = pgx.CollectRows(rows, pgx.RowToStructByPos[versionDevices]); err != nil {
			return err
		}
		if o.Devices == nil {
			o.Devices = []versionDevices{}
		}
	}
	writeJSON(w, 200, map[string]any{"items": out})
	return nil
}

func updateBad(message string) error { return apiError{400, "invalid_update", message} }

// adminAppUpdateSave는 한 스토어의 규칙을 통째로 바꾼다. POST /admin/app-update/{platform}
func (s *Server) adminAppUpdateSave(w http.ResponseWriter, r *http.Request) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	platform := r.PathValue("platform")
	if platform != "ios" && platform != "android" {
		return notFound
	}
	var in struct {
		MinVersion       string `json:"minVersion"`
		RecommendVersion string `json:"recommendVersion"`
		Message          string `json:"message"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 4<<10)
	if err := decode(r, &in); err != nil {
		return err
	}
	in.MinVersion, in.RecommendVersion, in.Message = strings.TrimSpace(in.MinVersion), strings.TrimSpace(in.RecommendVersion), strings.TrimSpace(in.Message)
	_, apple, google := s.versions.read(r.Context())
	live := map[string]string{"ios": apple.Version, "android": google.Version}[platform]
	for _, v := range []string{in.MinVersion, in.RecommendVersion} {
		switch {
		case v == "":
		case !exactVersion.MatchString(v):
			return updateBad("버전은 0.2.5처럼 숫자 셋으로 적어 주세요.")
		case !exactVersion.MatchString(live):
			return updateBad("스토어에 공개된 버전을 읽지 못해 지금은 정할 수 없어요. 잠시 뒤 다시 해 주세요.")
		case versionLess(live, v):
			return updateBad(fmt.Sprintf("스토어에 공개된 버전은 %s이에요. 그보다 높은 버전은 받을 수 없어 정할 수 없어요.", live))
		}
	}
	if in.MinVersion != "" && in.RecommendVersion != "" && !versionLess(in.MinVersion, in.RecommendVersion) {
		return updateBad("권유 버전은 최소 버전보다 높아야 해요.")
	}
	if utf8.RuneCountInString(in.Message) > updateMessageMax {
		return updateBad(fmt.Sprintf("안내 글은 %d자까지예요.", updateMessageMax))
	}
	if _, err := s.DB.Exec(r.Context(), `INSERT INTO app_update_rules(platform, min_version, recommend_version, message, updated_by) VALUES($1,$2,$3,$4,$5)
		ON CONFLICT (platform) DO UPDATE SET min_version=EXCLUDED.min_version, recommend_version=EXCLUDED.recommend_version, message=EXCLUDED.message, updated_by=EXCLUDED.updated_by, updated_at=now()`,
		platform, in.MinVersion, in.RecommendVersion, in.Message, clip(who, 64)); err != nil {
		return err
	}
	auditDetail(r, fmt.Sprintf("min=%s recommend=%s", in.MinVersion, in.RecommendVersion))
	w.WriteHeader(204)
	return nil
}
