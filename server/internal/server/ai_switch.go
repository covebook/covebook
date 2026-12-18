package server

import (
	"context"
	"errors"
	"net/http"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
)

// AI로 책 목록 읽기를 관리자 페이지에서 켜고 끈다(2026-12-18 사용자 'AI가 연결되어 있으면 사용하고 안 되어 있으면 평소대로, 관리자 페이지에서 끄고 킬 수 있게').
// 쓰이려면 둘 다여야 한다: 서버에 Google 키가 있고(geminiFromEnv), 스위치가 켜져 있다(app_settings 'ai_import', 줄이 없으면 켜짐).
// 하나라도 아니면 /healthz의 llmKeys가 0이라 앱은 'AI로 읽기'를 보이지 않고 파일을 평소처럼 스스로 읽는다. 이미 화면에 떠 있던 단추를 눌러도 POST /books/import가 503 ai_off다.
const (
	aiSetting   = "ai_import"
	aiSwitchTTL = 15 * time.Second // /healthz는 자주 불린다. 서버가 여럿이면 다른 서버는 이만큼 늦게 안다
)

type aiSwitch struct {
	mu sync.Mutex
	on bool // 한 번도 읽지 못했으면 꺼짐(글을 밖으로 보내는 기능이라 모를 때는 보내지 않는다)
	at time.Time
}

func (s *Server) aiSwitchOn(ctx context.Context) bool {
	if s.DB == nil {
		return false
	}
	a := &s.aiSwitch
	a.mu.Lock()
	defer a.mu.Unlock()
	if !a.at.IsZero() && time.Since(a.at) < aiSwitchTTL {
		return a.on
	}
	// 물어본 사람이 끊어도 끝까지 읽어 기억한다
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), time.Second)
	defer cancel()
	on := true
	err := s.DB.QueryRow(ctx, "SELECT enabled FROM app_settings WHERE name=$1", aiSetting).Scan(&on)
	if err == nil || errors.Is(err, pgx.ErrNoRows) {
		a.on = on
	} // 읽지 못하면 마지막으로 안 값을 그대로 쓴다
	a.at = time.Now()
	return a.on
}

// aiKeys는 지금 AI로 책 목록 읽기에 쓸 수 있는 키 수. 키가 없거나 관리자가 껐으면 0
func (s *Server) aiKeys(ctx context.Context) int {
	if s.askAI == nil || !s.aiSwitchOn(ctx) {
		return 0
	}
	return s.LLM.Available()
}

type aiState struct {
	Connected bool       `json:"connected"` // 서버에 Google 키가 있다
	Enabled   bool       `json:"enabled"`   // 관리자가 켜 두었다
	UpdatedBy string     `json:"updatedBy"`
	UpdatedAt *time.Time `json:"updatedAt"`
}

func (s *Server) aiState(ctx context.Context) (aiState, error) {
	o := aiState{Connected: s.askAI != nil, Enabled: true}
	err := s.DB.QueryRow(ctx, "SELECT enabled, updated_by, updated_at FROM app_settings WHERE name=$1", aiSetting).Scan(&o.Enabled, &o.UpdatedBy, &o.UpdatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		err = nil
	}
	return o, err
}

// adminAI는 AI로 책 목록 읽기를 켜고 끈다. POST /admin/ai {"enabled": true}. 누가 했는지는 조작 기록에 남는다
func (s *Server) adminAI(w http.ResponseWriter, r *http.Request) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	var in struct {
		Enabled *bool `json:"enabled"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 1<<10)
	if err := decode(r, &in); err != nil {
		return err
	}
	if in.Enabled == nil {
		return bad
	}
	// 저장과 기억해 둔 값을 함께 바꾼다: 그 사이 /healthz가 옛 값을 읽어 다시 기억하지 않게
	a := &s.aiSwitch
	a.mu.Lock()
	_, err := s.DB.Exec(r.Context(), `INSERT INTO app_settings(name, enabled, updated_by) VALUES($1,$2,$3)
		ON CONFLICT (name) DO UPDATE SET enabled=EXCLUDED.enabled, updated_by=EXCLUDED.updated_by, updated_at=now()`, aiSetting, *in.Enabled, clip(who, 64))
	if err == nil {
		a.on, a.at = *in.Enabled, time.Now()
	}
	a.mu.Unlock()
	if err != nil {
		return err
	}
	auditDetail(r, map[bool]string{true: "ai=on", false: "ai=off"}[*in.Enabled])
	state, err := s.aiState(r.Context())
	if err != nil {
		return err
	}
	writeJSON(w, 200, state)
	return nil
}
