package server

// 올리기의 줄 하나하나(2026-12-17 전체 QA).
// 올리기는 요청 하나가 한 트랜잭션이라, 한 줄만 DB 검사에 걸려도 그 사람의 모든 변경이 되돌아가고 앱은 1분마다 같은 요청을 되풀이했다
// (지난 날짜로 완독해 완독일이 시작일보다 앞선 회차, 사진만 있는 갈피 지우기, 쪽수 칸에 넣은 ISBN). 그래서 두 겹으로 막는다.
//  1. 저장할 수 없는 값은 그 칸만 바로잡는다(tidyRow). 이미 폰에 그렇게 저장된 기록도 풀린다.
//  2. 그래도 걸리는 줄은 그 줄만 빼고 나머지를 저장한 뒤 rejected로 알린다(pushOut.reject).
// 요청에 "partial": true가 있으면(rejected를 아는 앱) 너무 긴 글 · 없는 참조도 그 줄만 뺀다. 없으면(옛 앱) 지금까지처럼 요청을 거절해 안내 글이 보인다.

import (
	"context"
	"errors"
	"math"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

type rejectedRow struct {
	ID      string `json:"id"` // "books:<id>" · "bookcases:<id>" · "prefs:<key>" · "layout"
	Code    string `json:"code"`
	Message string `json:"message"`
	why     string // 서버 기록용
}

// pushOut은 올리기 한 번의 결과를 모은다
type pushOut struct {
	now      time.Time
	partial  bool
	skipped  []string
	rejected []rejectedRow
	drop     []string // 쓰지 않게 됐을 수 있는 사진(files_gc.go)
}

// reject는 그 줄만 빼도 되는 오류면 적고 nil을 돌려준다. 아니면 오류를 그대로 돌려줘 요청을 거절한다
func (o *pushOut) reject(id string, err error) error {
	add := func(code, message string) error {
		o.rejected = append(o.rejected, rejectedRow{ID: id, Code: code, Message: message, why: err.Error()})
		return nil
	}
	var ae apiError
	if errors.As(err, &ae) {
		if ae == bad || (o.partial && ae.code == "too_long") {
			return add(ae.code, ae.message)
		}
		return err
	}
	var pe *pgconn.PgError
	if errors.As(err, &pe) {
		if pe.Code == "23503" {
			// 부모가 서버에 없다: 옛 앱은 요청이 거절돼야 전부 다시 올린다. 부모가 이 요청에서 빠졌으면 다시 올려도 같다
			if o.partial || len(o.rejected) > 0 {
				return add("missing_reference", "참조하는 항목이 서버에 아직 없어요")
			}
			return err
		}
		if strings.HasPrefix(pe.Code, "22") || strings.HasPrefix(pe.Code, "23") {
			return add(bad.code, bad.message)
		}
		return err
	}
	if strings.Contains(err.Error(), "failed to encode args") { // 열의 형과 맞지 않는 값(pgx는 보내기 전에 막는다)
		return add(bad.code, bad.message)
	}
	return err
}

// savepoint는 fn을 중첩 트랜잭션에서 돌린다. 실패하면 fn이 쓴 것만 되돌려 바깥 트랜잭션을 이어 쓸 수 있다
func savepoint(ctx context.Context, tx pgx.Tx, fn func(pgx.Tx) error) error {
	sp, err := tx.Begin(ctx)
	if err != nil {
		return err
	}
	if err = fn(sp); err != nil {
		if e := sp.Rollback(ctx); e != nil {
			return errors.Join(err, e)
		}
		return err
	}
	return sp.Commit(ctx)
}

// notFuture는 시계가 앞선 폰의 시각을 받은 시각으로 낮춘다. 그대로 두면 시계를 되돌린 뒤 고친 것이 모두 옛 것으로 밀린다(늦은 쪽이 이긴다).
// 조금 앞선 시계는 흔해 5분까지 둔다
func notFuture(t, now time.Time) time.Time {
	if t.After(now.Add(5 * time.Minute)) {
		return now
	}
	return t
}

// 숫자 칸이 받을 수 있는 값. 범위 밖이면 비운다(clamp면 가장 가까운 값)
type numRange struct {
	min, max float64
	whole    bool // DB 열이 정수
	clamp    bool // 비울 수 없는 칸
}

var numRanges = map[string]numRange{
	"editions.pageCount":   {1, math.MaxInt32, true, false},
	"editions.widthMm":     {1, math.MaxInt32, true, false},
	"editions.heightMm":    {1, math.MaxInt32, true, false},
	"editions.art.version": {0, math.MaxInt32, true, false},
	"books.currentPage":    {0, math.MaxInt32, true, false},
	"books.shelfHeightMm":  {1, 1000, false, false}, // 책장에서 고친 크기(V25): mm로 말이 되는 값만(아니면 판형대로)
	"books.shelfThickMm":   {1, 1000, false, false},
	"bindings.seed":        {math.MinInt32, math.MaxInt32, true, true},
	"rounds.index":         {1, math.MaxInt32, true, true},
	"sessions.durationMs":  {0, 1e12, true, true},
	"sessions.startPage":   {0, math.MaxInt32, true, false},
	"sessions.pagesRead":   {0, math.MaxInt32, true, false},
	"bookmarks.page":       {1, math.MaxInt32, true, false},
	"bookmarks.photoRatio": {1e-3, 1e3, false, false},
}

// 없어도 되는 이름 칸이 받는 값. 모르는 이름(더 새로운 앱)은 비운다: 장정 재질에서 이 검사에 걸려 올리기가 통째로 멈춘 적이 있다(V14)
var optionalEnums = map[string][]string{
	"editions.coverSource":       {"api", "photo"},
	"editions.art.layoutVariant": {"spine_a", "spine_b", "spine_c"},
	"bindings.layout":            {"spine_a", "spine_b", "spine_c"},
}

// tidyValue는 한 칸의 값을 저장할 수 있게 바로잡는다
func tidyValue(k kind, f field, v any) any {
	key := k.name + "." + f.json
	if n, ok := v.(float64); ok {
		// 별점은 0.5 간격(V24): 옛 앱의 정수도, 범위 밖 값은 없음으로
		if key == "books.rating" {
			if h := halfStar(&n); h != nil {
				return *h
			}
			return nil
		}
		if r, has := numRanges[key]; has {
			if r.whole {
				n = math.Round(n)
			}
			if n < r.min || n > r.max {
				if !r.clamp {
					return nil
				}
				n = math.Max(r.min, math.Min(r.max, n))
			}
			return n
		}
		return v
	}
	if s, ok := v.(string); ok {
		if names, has := optionalEnums[key]; has {
			for _, n := range names {
				if n == s {
					return v
				}
			}
			return nil
		}
	}
	return v
}

// tidyRow는 칸끼리 어긋난 값을 바로잡는다(vals는 fields(k) 순서)
func tidyRow(k kind, vals []any) {
	at := func(json string) *any {
		for i, f := range fields(k) {
			if f.json == json {
				return &vals[i]
			}
		}
		return nil
	}
	switch k.name {
	case "rounds":
		// 지난 날짜로 완독하면 완독일이 회차 시작일보다 앞선다 → 그날 시작한 것으로
		started, ok1 := (*at("startedAt")).(time.Time)
		finished, ok2 := (*at("finishedAt")).(time.Time)
		if ok1 && ok2 && finished.Before(started) {
			*at("startedAt") = finished
		}
	case "sessions":
		// 읽는 동안 폰 시계가 뒤로 가면 끝이 시작보다 앞선다 → 읽은 시간만큼 뒤로
		started, ok1 := (*at("startedAt")).(time.Time)
		ended, ok2 := (*at("endedAt")).(time.Time)
		if ok1 && ok2 && ended.Before(started) {
			ms, _ := (*at("durationMs")).(float64)
			*at("endedAt") = started.Add(time.Duration(math.Min(ms, 48*3600*1000)) * time.Millisecond)
		}
	}
}

// 올릴 줄 하나(값 검사와 정리를 마친 것)
type pushRow struct {
	id      string
	deleted bool
	sql     string
	args    []any
	authors []string
	uses    []fileUse // 이 줄이 쓰는 사진(files_gc.go)
}

// 책을 지운 때보다 늦게 다른 기기에서 그 책을 고쳤으면 책은 살아남는다: 그 책의 책 정보 · 장정도 지우지 않는다
// (지우면 다른 기기가 다시 올려 줄 때까지 제목도 표지도 없는 책이 된다). 지우지 않은 것은 skipped로 알려 앱이 다시 받는다
var stillUsed = map[string]string{
	"editions": " AND NOT EXISTS (SELECT 1 FROM my_books b WHERE b.user_id=$1 AND b.edition_id=$2 AND b.deleted_at IS NULL AND b.updated_at > $3)",
	"bindings": " AND NOT EXISTS (SELECT 1 FROM my_books b WHERE b.user_id=$1 AND b.binding_id=$2 AND b.deleted_at IS NULL AND b.updated_at > $3)",
}

// parseRow는 받은 항목 하나를 쓸 값으로 바꾼다
func parseRow(user int64, k kind, id string, item map[string]any, now time.Time) (pushRow, error) {
	p := pushRow{id: id}
	v, err := parseField(item["updatedAt"], field{typ: "time", required: true})
	if err != nil {
		return p, err
	}
	at := notFuture(v.(time.Time), now)
	p.deleted, _ = item["deleted"].(bool)
	if p.deleted {
		p.sql = "UPDATE " + k.table + " SET deleted_at=$3, updated_at=$3, rev=nextval('sync_rev_seq') WHERE user_id=$1 AND id=$2 AND (updated_at <= $3 OR updated_at > now() + interval '5 minutes')" + stillUsed[k.name]
		p.args = []any{user, id, at}
		return p, nil
	}
	list := fields(k)
	vals := make([]any, len(list))
	for i, f := range list {
		v := getValue(item, f.json)
		if f.json == "createdAt" && v == nil {
			v = item["updatedAt"]
		}
		parsed, e := parseField(v, f)
		if e != nil {
			return p, e
		}
		if f.json == "updatedAt" {
			parsed = at
		}
		parsed = tidyValue(k, f, parsed)
		// 글 칸 길이 한도(limits.go)
		if str, ok := parsed.(string); ok && (f.typ == "string" || f.typ == "text" || f.typ == "kept") {
			if l := textLimitOf(k, f); utf8.RuneCountInString(str) > l.max {
				return p, tooLong(l)
			}
		}
		for _, fid := range usedFiles(k.table, f, parsed) {
			p.uses = append(p.uses, fileUse{id, fid, at})
		}
		vals[i] = parsed
	}
	tidyRow(k, vals)
	if k.name == "editions" {
		if a, ok := item["authors"].([]any); ok {
			if len(a) > maxAuthors {
				return p, bad
			}
			p.authors = make([]string, len(a))
			for i, v := range a {
				if p.authors[i], ok = v.(string); !ok {
					return p, bad
				}
				p.authors[i] = strings.ReplaceAll(p.authors[i], "\x00", "")
				if utf8.RuneCountInString(p.authors[i]) > textMaxDefault {
					return p, tooLong(textLimit{textMaxDefault, "지은이 이름은"})
				}
			}
		}
	}
	p.sql = upsertSQL[k.name]
	p.args = append([]any{user, id}, vals...)
	return p, nil
}

// writeRows는 줄들을 한 번의 batch로 쓰고(항목마다 왕복하지 않게) 줄마다 바뀐 행 수를 돌려준다
func writeRows(ctx context.Context, tx pgx.Tx, rows []pushRow) ([]int64, error) {
	batch := &pgx.Batch{}
	for _, p := range rows {
		batch.Queue(p.sql, p.args...)
	}
	results := tx.SendBatch(ctx, batch)
	out := make([]int64, len(rows))
	for i := range rows {
		tag, err := results.Exec()
		if err != nil {
			results.Close()
			return nil, err
		}
		out[i] = tag.RowsAffected()
	}
	return out, results.Close()
}

// 한 종류를 묶어서 쓴다: 값 검사를 먼저 다 하고, upsert·삭제 표시를 한 번의 batch로 보낸다. 걸리는 줄이 있으면 한 줄씩 다시 써서 그 줄만 뺀다.
// 반영된 판본은 저자 표를 그 판본만 지우고 다시 넣는다(두 번째 batch).
func pushKind(ctx context.Context, tx pgx.Tx, user int64, k kind, items []map[string]any, out *pushOut) (int, error) {
	if len(items) == 0 {
		return 0, nil
	}
	list := make([]pushRow, 0, len(items))
	for _, item := range items {
		id, ok := item["id"].(string)
		if !ok || strings.TrimSpace(id) == "" || len(id) > 80 || strings.Contains(id, "\x00") {
			return 0, bad
		}
		p, err := parseRow(user, k, id, item, out.now)
		if err != nil {
			if err = out.reject(k.name+":"+id, err); err != nil {
				return 0, err
			}
			continue
		}
		list = append(list, p)
	}
	if len(list) == 0 {
		return 0, nil
	}
	// 사진 정리(files_gc.go): 바꾸거나 지우기 전에 쓰던 사진을 후보로 모은다(모든 종류를 반영한 뒤 쓰지 않게 된 것만 지운다).
	// 반영될 기록이 서버에 없는(정리된) 사진을 쓰면 거절해 앱이 다시 올리게 한다(외래키에 걸려 동기화가 통째로 막히지 않게)
	if _, ok := fileRefs[k.table]; ok {
		ids := make([]string, len(list))
		uses := []fileUse{}
		for i, p := range list {
			ids[i] = p.id
			uses = append(uses, p.uses...)
		}
		old, err := oldFileRefs(ctx, tx, user, k.table, ids)
		if err != nil {
			return 0, err
		}
		out.drop = append(out.drop, old...)
		missing, err := missingFiles(ctx, tx, user, k.table, uses)
		if err != nil {
			return 0, err
		}
		if len(missing) > 0 {
			return 0, missingFilesError{missing}
		}
	}
	// 개수 한도(limits.go): 이 요청으로 지우지 않은 행이 늘어 한도를 넘으면 거절한다(이미 넘은 계정도 고치기 · 지우기는 된다)
	adds := false
	for _, p := range list {
		adds = adds || !p.deleted
	}
	before := 0
	if adds {
		var e error
		if before, e = liveCount(ctx, tx, user, k); e != nil {
			return 0, e
		}
	}
	rowsBefore := 0
	if len(list) > 0 {
		var e error
		if rowsBefore, e = rowCount(ctx, tx, user, k); e != nil {
			return 0, e
		}
	}
	var affected []int64
	err := savepoint(ctx, tx, func(sp pgx.Tx) (e error) {
		affected, e = writeRows(ctx, sp, list)
		return e
	})
	if err != nil {
		// 어느 줄이 걸렸는지 한 줄씩 다시 쓴다
		affected = make([]int64, len(list))
		kept := list[:0:0]
		keptRows := affected[:0]
		for _, p := range list {
			var one []int64
			e := savepoint(ctx, tx, func(sp pgx.Tx) (e error) {
				one, e = writeRows(ctx, sp, []pushRow{p})
				return e
			})
			if e != nil {
				if e = out.reject(k.name+":"+p.id, e); e != nil {
					return 0, e
				}
				continue
			}
			kept = append(kept, p)
			keptRows = append(keptRows, one[0])
		}
		list, affected = kept, keptRows
	}
	applied := 0
	authors := &pgx.Batch{}
	missed := []string{} // 지우려 했는데 바뀐 행이 없는 것: 서버가 더 새롭거나, 올린 적이 없다
	for i, p := range list {
		if affected[i] == 0 {
			if p.deleted {
				missed = append(missed, p.id)
			} else {
				out.skipped = append(out.skipped, k.name+":"+p.id)
			}
			continue
		}
		applied++
		if k.name == "editions" && !p.deleted {
			authors.Queue("DELETE FROM edition_authors WHERE user_id=$1 AND edition_id=$2", user, p.id)
			for i, name := range p.authors {
				if strings.TrimSpace(name) != "" {
					authors.Queue("INSERT INTO edition_authors(user_id,edition_id,position,name) VALUES($1,$2,$3,$4)", user, p.id, i, name)
				}
			}
		}
	}
	if len(missed) > 0 {
		// 올리기 전에 만들고 지운 기록은 서버에 없다: 이미 지워진 것과 같아 skipped가 아니다(앱이 서재 전체를 다시 받지 않게)
		rows, e := tx.Query(ctx, "SELECT id FROM "+k.table+" WHERE user_id=$1 AND id=ANY($2)", user, missed)
		if e != nil {
			return 0, e
		}
		known, e := pgx.CollectRows(rows, pgx.RowTo[string])
		if e != nil {
			return 0, e
		}
		for _, id := range known {
			out.skipped = append(out.skipped, k.name+":"+id)
		}
	}
	if adds {
		after, e := liveCount(ctx, tx, user, k)
		if e != nil {
			return 0, e
		}
		if l, ok := kindMax[k.name]; ok && after > before && after > l.max {
			return 0, tooMany(l)
		}
	}
	if l, ok := kindMax[k.name]; ok && len(list) > 0 && rowsBefore+len(list) > l.max*deadRowsFactor {
		// 새 줄이 늘었을 때만 막는다(있는 줄을 고치거나 지우는 것은 언제나 된다)
		rows, e := rowCount(ctx, tx, user, k)
		if e != nil {
			return 0, e
		}
		if rows > rowsBefore && rows > l.max*deadRowsFactor {
			return 0, tooMany(l)
		}
	}
	if authors.Len() > 0 {
		if err := tx.SendBatch(ctx, authors).Close(); err != nil {
			return 0, err
		}
	}
	return applied, nil
}
