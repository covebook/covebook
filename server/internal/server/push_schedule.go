package server

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"slices"
	"time"

	"github.com/jackc/pgx/v5"
)

// 정기 푸시(V53, 2026-12-26): 매일 · 매주 · 매달 같은 소식을 보낸다. 규칙은 다음 회차의 때(next_at)만 들고 있고,
// 때가 되면 push_messages에 소식 하나를 만든다. 기기마다 나누기 · 다시 보내기 · 결과는 push.go가 한 번 보내기와 똑같이 한다.
//   - 보내는 때는 아침 8시부터 밤 9시 전까지만 고른다. 광고를 보내지 않는 것도 같다(pushInput.clean)
//   - 서버가 꺼져 있어 두 시간 넘게 늦었거나 밤이 됐으면 그 회차는 건너뛴다. 밀린 회차를 몰아 보내지 않는다
const pushScheduleLate = 2 * time.Hour

type pushRule struct {
	Every    string
	Weekdays []int16
	MonthDay int16
	Minute   int32
	EndsOn   *time.Time // 날짜만
}

// next는 after보다 뒤의 첫 회차다. 끝나는 날을 넘으면 nil
func (p pushRule) next(after time.Time) *time.Time {
	k := after.In(seoul)
	for i := range 63 { // 매달이면 길어도 두 달 안에 온다
		day := time.Date(k.Year(), k.Month(), k.Day()+i, 0, 0, 0, 0, seoul)
		last := time.Date(day.Year(), day.Month()+1, 0, 0, 0, 0, 0, seoul).Day()
		if p.EndsOn != nil && day.Format(time.DateOnly) > p.EndsOn.Format(time.DateOnly) {
			return nil
		}
		if p.Every == "week" && !slices.Contains(p.Weekdays, int16(day.Weekday())) || p.Every == "month" && day.Day() != min(int(p.MonthDay), last) {
			continue
		}
		if at := day.Add(time.Duration(p.Minute) * time.Minute); at.After(after) {
			return &at
		}
	}
	return nil
}

// pushFromSchedules는 때가 된 정기 푸시를 소식으로 만들고 다음 회차를 적는다. 여러 서버가 함께 돌아도 한 회차는 한 번이다(잠금 + 유일 키)
func (s *Server) pushFromSchedules(ctx context.Context, now time.Time) error {
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	rows, err := tx.Query(ctx, "SELECT id, next_at, every, weekdays, month_day, minute, ends_on FROM push_schedules WHERE next_at<=$1 ORDER BY next_at LIMIT 100 FOR UPDATE SKIP LOCKED", now)
	if err != nil {
		return err
	}
	type due struct {
		ID int64
		At time.Time
		pushRule
	}
	list, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (d due, err error) {
		err = r.Scan(&d.ID, &d.At, &d.Every, &d.Weekdays, &d.MonthDay, &d.Minute, &d.EndsOn)
		return d, err
	})
	if err != nil || len(list) == 0 {
		return err
	}
	for _, d := range list {
		if now.Sub(d.At) > pushScheduleLate || !pushDaytime(now).Equal(now) {
			log.Printf("push: schedule=%d skipped, due %s", d.ID, d.At.In(seoul).Format(time.DateTime))
		} else if _, err = tx.Exec(ctx, `INSERT INTO push_messages(kind, source, schedule_id, title, body, link, audience, platform, scheduled_at, created_by)
			SELECT 'news', $2, id, title, body, link, audience, platform, $3, created_by FROM push_schedules WHERE id=$1 ON CONFLICT (kind, source) DO NOTHING`,
			d.ID, fmt.Sprintf("schedule:%d:%s", d.ID, d.At.In(seoul).Format(time.DateOnly)), now); err != nil {
			return err
		}
		if _, err = tx.Exec(ctx, "UPDATE push_schedules SET next_at=$2::timestamptz, enabled=$2::timestamptz IS NOT NULL WHERE id=$1", d.ID, d.next(now)); err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}

// ───── 관리자 ─────

type pushScheduleInput struct {
	pushInput
	Every    string  `json:"every"`    // day · week · month
	Weekdays []int16 `json:"weekdays"` // 0 일요일 ~ 6 토요일
	MonthDay int16   `json:"monthDay"`
	Time     string  `json:"time"`   // 한국 시간 "HH:MM"
	EndsOn   string  `json:"endsOn"` // "YYYY-MM-DD", 비우면 끄기 전까지
}

func (p *pushScheduleInput) rule(now time.Time) (pushRule, *time.Time, error) {
	var out pushRule
	p.Test, p.ScheduledAt = false, nil
	if err := p.clean(now); err != nil {
		return out, nil, err
	}
	out.Every, out.Weekdays = p.Every, []int16{}
	switch p.Every {
	case "day":
	case "week":
		for _, d := range p.Weekdays {
			if d < 0 || d > 6 {
				return out, nil, pushBad("요일을 다시 골라 주세요.")
			}
		}
		if len(p.Weekdays) == 0 {
			return out, nil, pushBad("보낼 요일을 하나 이상 골라 주세요.")
		}
		out.Weekdays = slices.Clone(p.Weekdays)
		slices.Sort(out.Weekdays)
		out.Weekdays = slices.Compact(out.Weekdays)
	case "month":
		if p.MonthDay < 1 || p.MonthDay > 31 {
			return out, nil, pushBad("보낼 날을 1일부터 31일 사이로 골라 주세요.")
		}
		out.MonthDay = p.MonthDay
	default:
		return out, nil, pushBad("얼마나 자주 보낼지 골라 주세요.")
	}
	at, err := time.Parse("15:04", p.Time)
	if err != nil || at.Hour() < 8 || at.Hour() >= 21 {
		return out, nil, pushBad("보내는 시각은 아침 8시부터 밤 8시 59분 사이로 골라 주세요.")
	}
	out.Minute = int32(at.Hour()*60 + at.Minute())
	if p.EndsOn != "" {
		end, err := time.Parse(time.DateOnly, p.EndsOn)
		if err != nil {
			return out, nil, pushBad("끝나는 날을 다시 골라 주세요.")
		}
		out.EndsOn = &end
	}
	next := out.next(now)
	if next == nil {
		return out, nil, pushBad("끝나는 날까지 보낼 회차가 없어요. 끝나는 날을 뒤로 옮겨 주세요.")
	}
	return out, next, nil
}

type pushScheduleItem struct {
	ID        int64      `json:"id"`
	Title     string     `json:"title"`
	Body      string     `json:"body"`
	Link      string     `json:"link"`
	Audience  string     `json:"audience"`
	Platform  string     `json:"platform"`
	Every     string     `json:"every"`
	Weekdays  []int16    `json:"weekdays"`
	MonthDay  int16      `json:"monthDay"`
	Time      string     `json:"time"`
	EndsOn    string     `json:"endsOn"`
	Enabled   bool       `json:"enabled"`
	NextAt    *time.Time `json:"nextAt"`
	CreatedBy string     `json:"createdBy"`
	LastAt    *time.Time `json:"lastAt"`
	Rounds    int64      `json:"rounds"` // 보관 기간(90일) 안에 보낸 회차
}

func (s *Server) pushSchedules(ctx context.Context) ([]pushScheduleItem, error) {
	rows, err := s.DB.Query(ctx, `SELECT p.id, p.title, p.body, p.link, p.audience, p.platform, p.every, p.weekdays, p.month_day,
		to_char(p.minute/60,'FM00')||':'||to_char(p.minute%60,'FM00'), COALESCE(to_char(p.ends_on,'YYYY-MM-DD'),''), p.enabled, p.next_at, p.created_by, max(m.scheduled_at), count(m.id)
		FROM push_schedules p LEFT JOIN push_messages m ON m.schedule_id=p.id AND m.status<>'canceled' GROUP BY p.id ORDER BY p.enabled DESC, p.next_at, p.id DESC`)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[pushScheduleItem])
}

// adminPushScheduleSave는 정기 푸시를 만들거나(POST /admin/push-schedules → 201) 통째로 고친다(POST /admin/push-schedules/{id} → 200). 저장하면 켜지고 다음 회차를 준다
func (s *Server) adminPushScheduleSave(w http.ResponseWriter, r *http.Request) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	if s.fcm == nil {
		return apiError{409, "push_off", "이 서버는 푸시 설정이 없어 보낼 수 없어요."}
	}
	var id int64
	var err error
	if r.PathValue("id") != "" {
		if id, err = idParam(r, "id"); err != nil {
			return err
		}
	}
	var in pushScheduleInput
	if err = decodeUpTo(r, &in, 8<<10); err != nil {
		return err
	}
	rule, next, err := in.rule(time.Now())
	if err != nil {
		return err
	}
	args := []any{in.Title, in.Body, in.Link, in.Audience, in.Platform, rule.Every, rule.Weekdays, rule.MonthDay, rule.Minute, rule.EndsOn, next}
	status := 200
	if id == 0 {
		status = 201
		err = s.DB.QueryRow(r.Context(), `INSERT INTO push_schedules(title, body, link, audience, platform, every, weekdays, month_day, minute, ends_on, next_at, created_by)
			VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12) RETURNING id`, append(args, clip(who, 64))...).Scan(&id)
	} else {
		err = s.DB.QueryRow(r.Context(), `UPDATE push_schedules SET title=$1, body=$2, link=$3, audience=$4, platform=$5, every=$6, weekdays=$7, month_day=$8, minute=$9, ends_on=$10, next_at=$11, enabled=true, updated_at=now()
			WHERE id=$12 RETURNING id`, append(args, id)...).Scan(&id)
	}
	if errors.Is(err, pgx.ErrNoRows) {
		return notFound
	}
	if err != nil {
		return err
	}
	auditDetail(r, fmt.Sprintf("id=%d every=%s audience=%s platform=%s", id, rule.Every, in.Audience, in.Platform))
	writeJSON(w, status, map[string]any{"id": id, "nextAt": next})
	return nil
}

// adminPushScheduleEnabled는 정기 푸시를 멈추거나 다시 켠다. 켜면 지금 뒤의 첫 회차부터다. POST /admin/push-schedules/{id}/enabled {"enabled"} → 204
func (s *Server) adminPushScheduleEnabled(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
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
	tx, err := s.DB.Begin(r.Context())
	if err != nil {
		return err
	}
	defer tx.Rollback(r.Context())
	var rule pushRule
	err = tx.QueryRow(r.Context(), "SELECT every, weekdays, month_day, minute, ends_on FROM push_schedules WHERE id=$1 FOR UPDATE", id).Scan(&rule.Every, &rule.Weekdays, &rule.MonthDay, &rule.Minute, &rule.EndsOn)
	if errors.Is(err, pgx.ErrNoRows) {
		return notFound
	}
	if err != nil {
		return err
	}
	var next *time.Time
	if *in.Enabled {
		if next = rule.next(time.Now()); next == nil {
			return pushBad("끝나는 날이 지났어요. 끝나는 날을 고친 뒤 켜 주세요.")
		}
	}
	if _, err = tx.Exec(r.Context(), "UPDATE push_schedules SET enabled=$2, next_at=$3, updated_at=now() WHERE id=$1", id, *in.Enabled, next); err != nil {
		return err
	}
	if err = tx.Commit(r.Context()); err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

// adminPushScheduleDelete는 정기 푸시를 지운다. 이미 보낸 회차와 결과는 남는다. DELETE /admin/push-schedules/{id} → 204
func (s *Server) adminPushScheduleDelete(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	id, err := idParam(r, "id")
	if err != nil {
		return err
	}
	tag, err := s.DB.Exec(r.Context(), "DELETE FROM push_schedules WHERE id=$1", id)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return notFound
	}
	w.WriteHeader(204)
	return nil
}
