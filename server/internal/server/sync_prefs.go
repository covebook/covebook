package server

import (
	"context"
	"encoding/json"
	"regexp"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// 계정에 저장하는 꾸미기 · 목록(V41): 선반 · 벽지(skin), 책마다 고른 옆면(spine · spine:<책 id>), 읽기 탭 목록(read-list).
// 값의 뜻은 앱만 안다(모르는 값은 앱이 버린다). 서버는 이름 · 길이 · 개수만 보고, 다른 항목처럼 updatedAt이 더 늦은 쪽을 남긴다.
// 형식: [{key, value, updatedAt}]. 값이 빈 글이면 '고른 적 없음'

const (
	maxPrefs       = 1000  // 요청 하나
	maxPrefRunes   = 20000 // 읽기 목록
	maxPrefShort   = 500   // 나머지 값(고른 선반 · 벽지 · 옆면 이름). 책마다 하나씩 쌓이므로 짧아야 한다
	maxPrefsOfUser = 30100 // 계정 하나: 책마다 하나(책 한도 30000) + 나머지
)

var prefKey = regexp.MustCompile(`^(skin|spine|read-list|spine:[A-Za-z0-9_.:~-]{1,80})$`)

func prefRunes(key string) int {
	if key == "read-list" {
		return maxPrefRunes
	}
	return maxPrefShort
}

type wirePref struct {
	Key       string `json:"key"`
	Value     string `json:"value"`
	UpdatedAt string `json:"updatedAt"`
}

func pushPrefs(ctx context.Context, tx pgx.Tx, user int64, raw json.RawMessage, out *pushOut) (int, error) {
	var list []wirePref
	if json.Unmarshal(raw, &list) != nil || len(list) > maxPrefs {
		return 0, bad
	}
	if len(list) == 0 {
		return 0, nil
	}
	var have int
	if err := tx.QueryRow(ctx, "SELECT count(*) FROM account_prefs WHERE user_id=$1", user).Scan(&have); err != nil {
		return 0, err
	}
	applied := 0
	for _, p := range list {
		at, e := time.Parse(time.RFC3339Nano, p.UpdatedAt)
		if e != nil || !prefKey.MatchString(p.Key) || utf8.RuneCountInString(p.Value) > prefRunes(p.Key) || have+applied >= maxPrefsOfUser {
			if e = out.reject("prefs:"+p.Key, bad); e != nil {
				return 0, e
			}
			continue
		}
		n := int64(0)
		e = savepoint(ctx, tx, func(sp pgx.Tx) error {
			tag, e := sp.Exec(ctx, `INSERT INTO account_prefs(user_id,key,value,updated_at,rev) VALUES($1,$2,$3,$4,nextval('sync_rev_seq'))
				ON CONFLICT(user_id,key) DO UPDATE SET value=EXCLUDED.value,updated_at=EXCLUDED.updated_at,rev=EXCLUDED.rev
				WHERE account_prefs.updated_at<=EXCLUDED.updated_at OR account_prefs.updated_at>now()+interval '5 minutes'`,
				user, p.Key, p.Value, notFuture(at, out.now))
			n = tag.RowsAffected()
			return e
		})
		if e != nil {
			if e = out.reject("prefs:"+p.Key, e); e != nil {
				return 0, e
			}
			continue
		}
		if n == 0 {
			out.skipped = append(out.skipped, "prefs:"+p.Key)
		}
		applied += int(n)
	}
	return applied, nil
}

// 받기: rev가 (since, cut]인 값. 가장 큰 rev도 돌려준다
func readPrefs(ctx context.Context, tx pgx.Tx, user, since, cut int64) ([]wirePref, int64, error) {
	rows, err := tx.Query(ctx, "SELECT key,value,updated_at,rev FROM account_prefs WHERE user_id=$1 AND rev>$2 AND rev<=$3 ORDER BY rev", user, since, cut)
	if err != nil {
		return nil, 0, err
	}
	defer rows.Close()
	out, max := []wirePref{}, int64(0)
	for rows.Next() {
		var p wirePref
		var at time.Time
		if err = rows.Scan(&p.Key, &p.Value, &at, &max); err != nil {
			return nil, 0, err
		}
		p.UpdatedAt = at.UTC().Format(time.RFC3339Nano)
		out = append(out, p)
	}
	return out, max, rows.Err()
}
