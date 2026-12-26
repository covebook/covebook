package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestPushRuleNext(t *testing.T) {
	at := func(y, m, d, h, min int) time.Time { return time.Date(y, time.Month(m), d, h, min, 0, 0, seoul) }
	day := func(y, m, d int) *time.Time { v := time.Date(y, time.Month(m), d, 0, 0, 0, 0, time.UTC); return &v }
	for _, c := range []struct {
		name        string
		rule        pushRule
		after, want time.Time
	}{
		{"오늘 아직", pushRule{Every: "day", Minute: 600}, at(2026, 12, 26, 9, 59), at(2026, 12, 26, 10, 0)},
		{"바로 그때면 내일", pushRule{Every: "day", Minute: 600}, at(2026, 12, 26, 10, 0), at(2026, 12, 27, 10, 0)},
		{"해를 넘김", pushRule{Every: "day", Minute: 600}, at(2026, 12, 31, 12, 0), at(2027, 1, 1, 10, 0)},
		{"토요일 다음은 월요일", pushRule{Every: "week", Weekdays: []int16{1, 3}, Minute: 600}, at(2026, 12, 26, 12, 0), at(2026, 12, 28, 10, 0)},
		{"같은 요일이 지났으면 다음 주", pushRule{Every: "week", Weekdays: []int16{6}, Minute: 600}, at(2026, 12, 26, 12, 0), at(2027, 1, 2, 10, 0)},
		{"2월에는 31일이 없다", pushRule{Every: "month", MonthDay: 31, Minute: 600}, at(2027, 1, 31, 12, 0), at(2027, 2, 28, 10, 0)},
		{"윤년", pushRule{Every: "month", MonthDay: 30, Minute: 600}, at(2028, 2, 1, 0, 0), at(2028, 2, 29, 10, 0)},
		{"이달이 지났으면 다음 달", pushRule{Every: "month", MonthDay: 1, Minute: 600}, at(2026, 12, 1, 10, 0), at(2027, 1, 1, 10, 0)},
		{"끝나는 날 당일은 보낸다", pushRule{Every: "day", Minute: 600, EndsOn: day(2026, 12, 27)}, at(2026, 12, 26, 12, 0), at(2026, 12, 27, 10, 0)},
	} {
		// 서버 시간대가 UTC여도 한국 날짜로 센다
		if got := c.rule.next(c.after.UTC()); got == nil || !got.Equal(c.want) {
			t.Errorf("%s: %v, want %v", c.name, got, c.want)
		}
	}
	if got := (pushRule{Every: "day", Minute: 600, EndsOn: day(2026, 12, 26)}).next(at(2026, 12, 26, 12, 0)); got != nil {
		t.Errorf("끝났는데 %v", got)
	}
}

func TestPushSchedules(t *testing.T) {
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set TEST_DATABASE_URL to a disposable PostgreSQL database")
	}
	ctx := context.Background()
	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err = Migrate(ctx, db); err != nil {
		t.Fatal(err)
	}
	exec := func(sql string, args ...any) {
		t.Helper()
		if _, err := db.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	count := func(sql string, args ...any) (n int) {
		t.Helper()
		if err := db.QueryRow(ctx, sql, args...).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	exec("DELETE FROM push_messages")
	exec("DELETE FROM push_schedules")
	s := New(db)
	h := s.Handler()
	admin := adminTestSession(t, "ops")
	call := func(want int, method, path, session string, body any) map[string]any {
		t.Helper()
		raw, _ := json.Marshal(body)
		req := httptest.NewRequest(method, path, bytes.NewReader(raw))
		req.Header.Set("X-Admin-Session", session)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != want {
			t.Fatalf("%s %s %v: %d %s, want %d", method, path, body, w.Code, w.Body, want)
		}
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return out
	}
	with := func(over map[string]any) map[string]any {
		m := map[string]any{"title": "이번 주 기록", "body": "돌아봐요", "link": "stats", "every": "day", "time": "10:00", "notAd": true}
		for k, v := range over {
			m[k] = v
		}
		return m
	}
	const path = "/admin/push-schedules"
	call(409, "POST", path, admin, with(nil)) // 푸시 설정이 없는 서버
	s.fcm = &pusher{client: http.DefaultClient, url: "http://127.0.0.1:1", project: "p"}
	for _, c := range []struct{ method, path string }{{"POST", path}, {"POST", path + "/1"}, {"POST", path + "/1/enabled"}, {"DELETE", path + "/1"}} {
		call(404, c.method, c.path, "", with(nil))
	}
	for _, over := range []map[string]any{
		{"notAd": false}, {"link": "store"}, {"title": ""}, {"every": "hour"}, {"every": "week"}, {"every": "week", "weekdays": []int{7}}, {"every": "month"}, {"every": "month", "monthDay": 32},
		{"time": "21:00"}, {"time": "07:59"}, {"time": "x"}, {"endsOn": "2020-01-01"}, {"endsOn": "x"},
	} {
		call(400, "POST", path, admin, with(over))
	}
	call(404, "POST", path+"/999999", admin, with(nil))
	made := call(201, "POST", path, admin, with(map[string]any{"every": "week", "weekdays": []int{3, 1, 3}}))
	id := int64(made["id"].(float64))
	one := fmt.Sprintf("%s/%d", path, id)
	call(200, "POST", one, admin, with(nil)) // 매일로 고친다

	// 때가 되면 한 회차에 한 번. 여러 서버가 같이 돌아도 하나다
	due := time.Date(2026, 12, 28, 10, 0, 0, 0, seoul)
	at := func(now time.Time) {
		t.Helper()
		var wg sync.WaitGroup
		for range 4 {
			wg.Add(1)
			go func() {
				defer wg.Done()
				if err := s.pushFromSchedules(ctx, now); err != nil {
					t.Error(err)
				}
			}()
		}
		wg.Wait()
	}
	made4 := func() int { return count("SELECT count(*) FROM push_messages WHERE schedule_id=$1", id) }
	exec("UPDATE push_schedules SET next_at=$2 WHERE id=$1", id, due)
	at(due.Add(-time.Second))
	if made4() != 0 {
		t.Fatal("때가 되기 전에 만들었다")
	}
	at(due.Add(10 * time.Second))
	if made4() != 1 || count("SELECT count(*) FROM push_schedules WHERE id=$1 AND next_at=$2", id, due.AddDate(0, 0, 1)) != 1 {
		t.Fatalf("회차 %d", made4())
	}
	// 같은 날로 시각을 되돌려도 그날은 다시 보내지 않는다
	exec("UPDATE push_schedules SET next_at=$2 WHERE id=$1", id, due)
	at(due.Add(time.Minute))
	if made4() != 1 {
		t.Fatal("같은 날 두 번 만들었다")
	}
	// 사흘 꺼져 있었으면 밀린 것을 보내지 않고 다음 회차로
	at(due.AddDate(0, 0, 3).Add(3 * time.Hour))
	if made4() != 1 || count("SELECT count(*) FROM push_schedules WHERE id=$1 AND next_at=$2", id, due.AddDate(0, 0, 4)) != 1 {
		t.Fatal("밀린 회차를 보냈거나 다음 회차가 틀렸다")
	}
	// 밤으로 밀렸으면 두 시간 안이라도 보내지 않는다
	late := time.Date(2027, 1, 5, 20, 30, 0, 0, seoul)
	exec("UPDATE push_schedules SET next_at=$2 WHERE id=$1", id, late)
	at(late.Add(time.Hour))
	if made4() != 1 {
		t.Fatal("밤에 보냈다")
	}
	// 끝나는 날이 지나면 꺼진다
	exec("UPDATE push_schedules SET next_at=$2, ends_on='2027-01-06' WHERE id=$1", id, time.Date(2027, 1, 6, 10, 0, 0, 0, seoul))
	at(time.Date(2027, 1, 6, 10, 0, 5, 0, seoul))
	if made4() != 2 || count("SELECT count(*) FROM push_schedules WHERE id=$1 AND NOT enabled AND next_at IS NULL", id) != 1 {
		t.Fatal("끝난 뒤에도 켜져 있다")
	}
	exec("UPDATE push_schedules SET ends_on='2020-01-01' WHERE id=$1", id)
	call(400, "POST", one+"/enabled", admin, map[string]any{"enabled": true})
	call(400, "POST", one+"/enabled", admin, map[string]any{})
	exec("UPDATE push_schedules SET ends_on=NULL WHERE id=$1", id)
	call(204, "POST", one+"/enabled", admin, map[string]any{"enabled": true})
	list := call(200, "GET", "/admin/push", admin, nil)
	row := list["schedules"].([]any)[0].(map[string]any)
	if row["enabled"] != true || row["nextAt"] == nil || row["time"] != "10:00" || row["rounds"] != 2.0 || list["items"].([]any)[0].(map[string]any)["repeat"] != true {
		t.Fatalf("목록 %v", list)
	}
	// 멈추면 때가 와도 만들지 않고, 지워도 보낸 소식은 남는다
	call(204, "POST", one+"/enabled", admin, map[string]any{"enabled": false})
	at(time.Now().AddDate(1, 0, 0))
	call(204, "DELETE", one, admin, nil)
	call(404, "DELETE", one, admin, nil)
	if count("SELECT count(*) FROM push_messages WHERE source LIKE 'schedule:'||$1||':%'", fmt.Sprint(id)) != 2 {
		t.Fatal("보낸 소식이 없어졌거나 멈춘 것을 보냈다")
	}
}
