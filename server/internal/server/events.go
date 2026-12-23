package server

import (
	"context"
	"net/http"
	"regexp"
	"strconv"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
)

// 화면별 이용 기록(V28 events): 앱이 연 화면 이름을 모아 보낸다. 운영자는 화면별 합계만 본다(GET /admin/events).
//   - 담는 것: 사용자 번호, 화면 이름, 시각. 그 밖(책, 글, 검색어, 기기 정보)은 받지 않는다
//   - 화면 이름은 정해진 모양만 받는다: 앱이 실수로 다른 글을 실어 보내도 저장되지 않는다
//   - 90일 지난 줄은 지운다(eventsCleanup, 계정 삭제 작업이 도는 김에 한 시간에 한 번)
const (
	eventsPerRequest = 50
	eventsPerDay     = 2000 // 한 사람이 하루에 남길 수 있는 줄 수(고장 난 앱이나 장난이 표를 키우지 못하게)
	eventsMaxAgo     = 24 * 60 * 60
	eventsKeepDays   = 90
)

var eventName = regexp.MustCompile(`^(/[a-z]{1,16}){1,4}$|^tab/[a-z]{1,16}$`)

// events는 앱이 모아 둔 화면 기록을 받는다. POST /events {"events":[{"name":"/book","agoSec":12}]}
func (s *Server) events(w http.ResponseWriter, r *http.Request) error {
	user, err := s.user(r)
	if err != nil {
		return err
	}
	var in struct {
		Events []struct {
			Name   string `json:"name"`
			AgoSec int64  `json:"agoSec"`
		} `json:"events"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 16<<10)
	if err = decode(r, &in); err != nil {
		return err
	}
	if len(in.Events) > eventsPerRequest {
		return bad
	}
	names := make([]string, 0, len(in.Events))
	agos := make([]int64, 0, len(in.Events))
	for _, e := range in.Events {
		// 모르는 모양은 조용히 버린다(새 앱이 보낸 이름 때문에 묶음 전체를 잃지 않게)
		if !eventName.MatchString(e.Name) || e.AgoSec < 0 || e.AgoSec > eventsMaxAgo {
			continue
		}
		names = append(names, e.Name)
		agos = append(agos, e.AgoSec)
	}
	saved := int64(0)
	if len(names) > 0 {
		// 하루 상한을 넘으면 남는 자리만큼만 넣는다. 상한은 서버가 받은 시각(V32 received_at)으로 센다: 앱이 말한 시각(at)으로 세면
		// agoSec을 24시간으로 보내 상한을 피할 수 있었다. 세고 넣는 사이에 같은 사람의 다른 요청이 끼지 않게 사람마다 잠근다
		tx, err := s.DB.Begin(r.Context())
		if err != nil {
			return err
		}
		defer tx.Rollback(r.Context())
		if _, err = tx.Exec(r.Context(), "SELECT pg_advisory_xact_lock(hashtextextended('events:' || ($1::bigint)::text, 0))", user); err != nil {
			return err
		}
		// 넣은 줄로 이탈 기록(V34)도 고친다: 쓴 주(active_weeks)와 마지막으로 연 화면 · 시각(users). 늦게 도착한 옛 기록이 마지막 화면을 덮지 않게 더 늦을 때만
		err = tx.QueryRow(r.Context(), `WITH ins AS (INSERT INTO events(user_id,name,at)
				SELECT $1, n, now() - make_interval(secs => a) FROM unnest($2::text[], $3::bigint[]) WITH ORDINALITY AS t(n, a, i)
				WHERE i <= $4 - (SELECT count(*) FROM events WHERE user_id=$1 AND received_at > now() - interval '1 day') ORDER BY i
				RETURNING id, name, at),
			wk AS (INSERT INTO active_weeks(user_id, week) SELECT DISTINCT $1::bigint, date_trunc('week', at AT TIME ZONE 'Asia/Seoul')::date FROM ins ON CONFLICT DO NOTHING),
			up AS (UPDATE users u SET last_seen_at = l.at, last_screen = l.name FROM (SELECT name, at FROM ins ORDER BY at DESC, id DESC LIMIT 1) l
				WHERE u.id = $1 AND (u.last_screen IS NULL OR u.last_seen_at <= l.at))
			SELECT count(*) FROM ins`, user, names, agos, eventsPerDay).Scan(&saved)
		if err != nil {
			return err
		}
		if err = tx.Commit(r.Context()); err != nil {
			return err
		}
	}
	writeJSON(w, 200, map[string]int64{"saved": saved})
	return nil
}

var eventsCleaned struct {
	sync.Mutex
	at time.Time
}

// eventsCleanup은 오래된 기록을 지운다(한 시간에 한 번만 실제로 지운다)
func (s *Server) eventsCleanup(ctx context.Context) {
	eventsCleaned.Lock()
	due := time.Since(eventsCleaned.at) >= time.Hour
	if due {
		eventsCleaned.at = time.Now()
	}
	eventsCleaned.Unlock()
	if !due || s.DB == nil {
		return
	}
	_, _ = s.DB.Exec(ctx, "DELETE FROM events WHERE at < now() - make_interval(days => $1)", eventsKeepDays)
}

// adminEvents는 화면별 합계를 준다. GET /admin/events?days=14 (1~90)
func (s *Server) adminEvents(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	days := 14
	if v := r.URL.Query().Get("days"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > eventsKeepDays {
			return bad
		}
		days = n
	}
	rows, err := s.DB.Query(r.Context(), `SELECT name, count(*), count(DISTINCT user_id) FROM events
		WHERE at > now() - make_interval(days => $1) AND user_id NOT IN `+reviewerIDs+` GROUP BY name ORDER BY count(*) DESC, name LIMIT 200`, days)
	if err != nil {
		return err
	}
	type item struct {
		Name  string `json:"name"`
		Views int64  `json:"views"`
		Users int64  `json:"users"`
	}
	items, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (item, error) {
		var o item
		err := row.Scan(&o.Name, &o.Views, &o.Users)
		return o, err
	})
	if err != nil {
		return err
	}
	if items == nil {
		items = []item{}
	}
	var users int64
	if err = s.DB.QueryRow(r.Context(), "SELECT count(DISTINCT user_id) FROM events WHERE at > now() - make_interval(days => $1) AND user_id NOT IN "+reviewerIDs, days).Scan(&users); err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"days": days, "users": users, "items": items})
	return nil
}
