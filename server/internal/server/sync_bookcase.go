package server

import (
	"context"
	"encoding/json"
	"github.com/jackc/pgx/v5"
	"strings"
	"time"
	"unicode/utf8"
)

// 연도 책장(V17) 올리기·받기. 해가 바뀔 때 앱이 그해 책장을 한 벌 만들어 올린다.
// 한 사용자에 한 해 한 벌이고 처음 올린 것이 남는다(앱이 스스로 남긴 것을 다른 기기가 또 올리면 skipped).
// 다음 해 1월 7일까지는 사람이 고칠 수 있다(2026-12-17 사용자 '1월 7일까지 수정 가능하게'): updatedAt이 createdAt보다 늦으면 고친 것으로 보고
// 더 늦게 고친 쪽으로 통째로 바꾼다. 그 뒤에 고친 것은 받지 않는다(고친 때로 본다: 1월 6일에 고치고 10일에 올려도 받는다)
// 형식: {id, year, createdAt, updatedAt, shelves, placements, drawer, books:[{bookId, bindingId, status, rating, note, ribbonColor, currentPage, memo, tags}]}
// memo · tags(V50)는 칸이 없으면 '받은 적 없음'이다: 이 칸을 모르는 옛 앱이 고쳐 보내도 있던 값을 지키고, 비어 있던 칸은 나중에 온 값으로 채운다(fillBookNotes)
// 선반·책 자리는 지금 책장과 같은 형식과 같은 검사(parseLayoutRows)를 쓴다. 책 목록에 없는 책의 자리는 버린다.
// 책과 장정은 서버에 있어야 한다(외래키). 없으면 missing_reference로 앱이 서재 전체를 다시 올린 뒤 다시 보낸다.

const maxBookcases = 50

type wireBookcaseBook struct {
	BookID      string   `json:"bookId"`
	BindingID   *string  `json:"bindingId,omitempty"`
	Status      string   `json:"status"`
	Rating      *float64 `json:"rating,omitempty"`
	Note        *string  `json:"note,omitempty"`
	RibbonColor *string  `json:"ribbonColor,omitempty"`
	CurrentPage *float64 `json:"currentPage,omitempty"`
	// nil은 받은 적 없음, 빈 글 · 빈 목록은 그해에 없었음
	Memo *string   `json:"memo,omitempty"`
	Tags *[]string `json:"tags,omitempty"`
}

type wireBookcase struct {
	ID         string              `json:"id"`
	Year       int                 `json:"year"`
	CreatedAt  string              `json:"createdAt"`
	UpdatedAt  string              `json:"updatedAt"`
	Shelves    []*wireShelf        `json:"shelves"`
	Placements []*wirePlacement    `json:"placements"`
	Drawer     []*string           `json:"drawer"`
	Books      []*wireBookcaseBook `json:"books"`
}

var bookStatuses = map[string]bool{"want": true, "reading": true, "read": true, "paused": true}

// 그해 책장을 고칠 수 있는 끝: 다음 해 1월 7일이 세계 어디서나 끝나는 때(기기 현지 날짜로 세는 앱이 막는다. 서버는 넉넉히)
func bookcaseEditEnd(year int) time.Time {
	return time.Date(year+1, time.January, 8, 12, 0, 0, 0, time.UTC)
}

func emptyToNil(s *string) *string {
	if s == nil || *s == "" {
		return nil
	}
	return s
}

// 그해 태그를 표에 넣을 JSON 글로(unnest는 배열의 배열을 풀어 버린다). nil은 받은 적 없음
func bookcaseTags(tags *[]string) (*string, error) {
	if tags == nil {
		return nil, nil
	}
	if len(*tags) > maxTags {
		return nil, bad
	}
	for _, t := range *tags {
		if strings.TrimSpace(t) == "" || utf8.RuneCountInString(t) > maxTagRunes {
			return nil, bad
		}
	}
	data, e := json.Marshal(append([]string{}, *tags...))
	if e != nil {
		return nil, e
	}
	out := string(data)
	return &out, nil
}

// JSON 글(b.tags)을 text[]로. NULL은 그대로 둔다
const bookcaseTagsSQL = "CASE WHEN b.tags IS NULL THEN NULL ELSE ARRAY(SELECT jsonb_array_elements_text(b.tags::jsonb)) END"

// 이미 있는 그해 책장에서 비어 있는(받은 적 없는) 책 메모 · 태그만 채운다. 채운 줄 수.
// 옛 앱이 먼저 남긴 책장을 앱을 올린 뒤 채우는 일이라 고칠 수 있는 기간(1월 7일)과 상관없고, 이미 있는 값은 바꾸지 않는다
func fillBookNotes(ctx context.Context, tx pgx.Tx, user int64, id string, bookIDs []string, memo, tags []*string) (int64, error) {
	tag, e := tx.Exec(ctx, `UPDATE bookcase_books t SET memo=COALESCE(t.memo,b.memo), tags=COALESCE(t.tags,`+bookcaseTagsSQL+`)
		FROM unnest($3::text[],$4::text[],$5::text[]) AS b(book_id,memo,tags)
		WHERE t.user_id=$1 AND t.bookcase_id=$2 AND t.book_id=b.book_id
		  AND ((t.memo IS NULL AND b.memo IS NOT NULL) OR (t.tags IS NULL AND b.tags IS NOT NULL))`, user, id, bookIDs, memo, tags)
	if e != nil || tag.RowsAffected() == 0 {
		return 0, e
	}
	_, e = tx.Exec(ctx, "UPDATE bookcases SET rev=nextval('sync_rev_seq') WHERE user_id=$1 AND id=$2", user, id)
	return tag.RowsAffected(), e
}

func pushBookcases(ctx context.Context, tx pgx.Tx, user int64, raw json.RawMessage, out *pushOut) (int, error) {
	var list []*wireBookcase
	if json.Unmarshal(raw, &list) != nil || len(list) > maxBookcases {
		return 0, bad
	}
	applied := 0
	for _, c := range list {
		if c == nil || !validLayoutID(c.ID) {
			return 0, bad
		}
		n := 0
		err := savepoint(ctx, tx, func(sp pgx.Tx) (e error) {
			n, e = pushBookcase(ctx, sp, user, c, out)
			return e
		})
		if err != nil {
			if err = out.reject("bookcases:"+c.ID, err); err != nil {
				return 0, err
			}
			continue
		}
		applied += n
	}
	return applied, nil
}

// 한 해 한 벌(받은 것 1, 이미 그해가 있으면 0)
func pushBookcase(ctx context.Context, tx pgx.Tx, user int64, c *wireBookcase, out *pushOut) (int, error) {
	// 앞날의 책장은 없다(한 해에 한 벌이라 이것이 계정 하나의 책장 수 한도도 된다). 해가 바뀌는 때의 시차를 봐 한 해 넉넉히
	if c.Year < 2000 || c.Year > out.now.Year()+1 {
		return 0, bad
	}
	created, e := time.Parse(time.RFC3339Nano, c.CreatedAt)
	if e != nil {
		return 0, bad
	}
	updated, e := time.Parse(time.RFC3339Nano, c.UpdatedAt)
	if e != nil {
		return 0, bad
	}
	if len(c.Shelves)+len(c.Placements)+len(c.Drawer)+len(c.Books) > maxBookcaseRows {
		return 0, bad
	}
	var books struct {
		id, status            []string
		binding, note, ribbon []*string
		memo, tags            []*string
		page                  []*int32
		rating                []*float64
	}
	known := map[string]bool{}
	for _, b := range c.Books {
		if b == nil || !validLayoutID(b.BookID) || !bookStatuses[b.Status] {
			return 0, bad
		}
		if b.BindingID != nil && *b.BindingID != "" && !validLayoutID(*b.BindingID) {
			return 0, bad
		}
		if known[b.BookID] {
			continue
		}
		known[b.BookID] = true
		if b.Note != nil && utf8.RuneCountInString(*b.Note) > textMax["books.note"].max {
			return 0, tooLong(textMax["books.note"])
		}
		if b.RibbonColor != nil && utf8.RuneCountInString(*b.RibbonColor) > textMaxDefault {
			return 0, tooLong(textLimit{textMaxDefault, "글은"})
		}
		if b.Memo != nil && utf8.RuneCountInString(*b.Memo) > textMax["books.memo"].max {
			return 0, tooLong(textMax["books.memo"])
		}
		tags, e := bookcaseTags(b.Tags)
		if e != nil {
			return 0, e
		}
		rating := halfStar(b.Rating)
		page := roundInt(b.CurrentPage)
		if page != nil && *page < 0 {
			page = nil
		}
		books.id = append(books.id, b.BookID)
		books.status = append(books.status, b.Status)
		books.binding = append(books.binding, emptyToNil(b.BindingID))
		books.note = append(books.note, emptyToNil(b.Note))
		books.ribbon = append(books.ribbon, emptyToNil(b.RibbonColor))
		books.rating = append(books.rating, rating)
		books.page = append(books.page, page)
		books.memo = append(books.memo, b.Memo)
		books.tags = append(books.tags, tags)
	}
	// 자리는 책 목록에 있는 책만(형식 검사는 parseLayoutRows가 전부 한다)
	placements := make([]*wirePlacement, 0, len(c.Placements))
	for _, p := range c.Placements {
		if p != nil && !known[p.BookID] {
			continue
		}
		placements = append(placements, p)
	}
	drawer := make([]*string, 0, len(c.Drawer))
	for _, id := range c.Drawer {
		if id != nil && !known[*id] {
			continue
		}
		drawer = append(drawer, id)
	}
	rows, e := parseLayoutRows(c.Shelves, placements, drawer)
	if e != nil {
		return 0, e
	}
	tag, e := tx.Exec(ctx, "INSERT INTO bookcases(user_id,id,year,created_at,updated_at,rev) VALUES($1,$2,$3,$4,$5,nextval('sync_rev_seq')) ON CONFLICT DO NOTHING", user, c.ID, c.Year, created, updated)
	if e != nil {
		return 0, e
	}
	if tag.RowsAffected() == 0 {
		updated = notFuture(updated, out.now)
		if updated.After(created) && updated.Before(bookcaseEditEnd(c.Year)) {
			tag, e = tx.Exec(ctx, "UPDATE bookcases SET updated_at=$4,rev=nextval('sync_rev_seq') WHERE user_id=$1 AND id=$2 AND year=$3 AND updated_at<$4", user, c.ID, c.Year, updated)
			if e != nil {
				return 0, e
			}
		}
		if tag.RowsAffected() == 0 {
			filled, e := fillBookNotes(ctx, tx, user, c.ID, books.id, books.memo, books.tags)
			if e != nil {
				return 0, e
			}
			if filled > 0 {
				return 1, nil
			}
			out.skipped = append(out.skipped, "bookcases:"+c.ID)
			return 0, nil
		}
		if e = keepBookNotes(ctx, tx, user, c.ID, books.id, books.memo, books.tags); e != nil {
			return 0, e
		}
		// 자리는 책 · 선반을 지우면 함께 지워진다(외래키)
		for _, t := range []string{"bookcase_placements", "bookcase_books", "bookcase_shelves"} {
			if _, e = tx.Exec(ctx, "DELETE FROM "+t+" WHERE user_id=$1 AND bookcase_id=$2", user, c.ID); e != nil {
				return 0, e
			}
		}
	}
	b := &pgx.Batch{}
	b.Queue("INSERT INTO bookcase_shelves(user_id,bookcase_id,id,position) SELECT $1,$2,s.id,s.position FROM unnest($3::text[],$4::int[]) AS s(id,position)", user, c.ID, rows.shelfIDs, rows.shelfPos)
	b.Queue(`INSERT INTO bookcase_books(user_id,bookcase_id,book_id,binding_id,status,rating,note,ribbon_color,current_page,memo,tags)
		SELECT $1,$2,b.book_id,b.binding_id,b.status,b.rating,b.note,b.ribbon_color,b.current_page,b.memo,`+bookcaseTagsSQL+`
		FROM unnest($3::text[],$4::text[],$5::text[],$6::numeric[],$7::text[],$8::text[],$9::int[],$10::text[],$11::text[]) AS b(book_id,binding_id,status,rating,note,ribbon_color,current_page,memo,tags)`,
		user, c.ID, books.id, books.binding, books.status, books.rating, books.note, books.ribbon, books.page, books.memo, books.tags)
	b.Queue(`INSERT INTO bookcase_placements(user_id,bookcase_id,book_id,`+placementCols+`)
		SELECT $1,$21,p.* FROM `+placementUnnest, append(append([]any{user}, rows.args()...), c.ID)...)
	if e = tx.SendBatch(ctx, b).Close(); e != nil {
		return 0, e
	}
	return 1, nil
}

// 통째로 바꾸기 전에: 보낸 앱이 모르는 칸(nil)이면 있던 책 메모 · 태그를 이어받는다
func keepBookNotes(ctx context.Context, tx pgx.Tx, user int64, id string, bookIDs []string, memo, tags []*string) error {
	at := make(map[string]int, len(bookIDs))
	for i, b := range bookIDs {
		if memo[i] == nil || tags[i] == nil {
			at[b] = i
		}
	}
	if len(at) == 0 {
		return nil
	}
	rows, e := tx.Query(ctx, "SELECT book_id,memo,to_jsonb(tags)::text FROM bookcase_books WHERE user_id=$1 AND bookcase_id=$2 AND (memo IS NOT NULL OR tags IS NOT NULL)", user, id)
	if e != nil {
		return e
	}
	defer rows.Close()
	for rows.Next() {
		var book string
		var m, t *string
		if e = rows.Scan(&book, &m, &t); e != nil {
			return e
		}
		i, ok := at[book]
		if !ok {
			continue
		}
		if memo[i] == nil {
			memo[i] = m
		}
		if tags[i] == nil {
			tags[i] = t
		}
	}
	return rows.Err()
}

// 받기: rev가 (since, cut]인 연도 책장을 통째로. 가장 큰 rev도 돌려준다
func readBookcases(ctx context.Context, tx pgx.Tx, user, since, cut int64) ([]map[string]any, int64, error) {
	type head struct {
		id               string
		year             int32
		created, updated time.Time
		rev              int64
	}
	rows, e := tx.Query(ctx, "SELECT id,year,created_at,updated_at,rev FROM bookcases WHERE user_id=$1 AND rev>$2 AND rev<=$3 ORDER BY rev", user, since, cut)
	if e != nil {
		return nil, 0, e
	}
	var heads []head
	for rows.Next() {
		var h head
		if e = rows.Scan(&h.id, &h.year, &h.created, &h.updated, &h.rev); e != nil {
			rows.Close()
			return nil, 0, e
		}
		heads = append(heads, h)
	}
	rows.Close()
	if e = rows.Err(); e != nil {
		return nil, 0, e
	}
	out := []map[string]any{}
	max := int64(0)
	for _, h := range heads {
		id := h.id
		body, e := readLayoutBody(ctx, tx, user, &id)
		if e != nil {
			return nil, 0, e
		}
		books := []wireBookcaseBook{}
		r, e := tx.Query(ctx, "SELECT book_id,binding_id,status,rating,note,ribbon_color,current_page,memo,tags FROM bookcase_books WHERE user_id=$1 AND bookcase_id=$2 ORDER BY book_id", user, id)
		if e != nil {
			return nil, 0, e
		}
		for r.Next() {
			var b wireBookcaseBook
			var page *int32
			if e = r.Scan(&b.BookID, &b.BindingID, &b.Status, &b.Rating, &b.Note, &b.RibbonColor, &page, &b.Memo, &b.Tags); e != nil {
				r.Close()
				return nil, 0, e
			}
			if page != nil {
				v := float64(*page)
				b.CurrentPage = &v
			}
			books = append(books, b)
		}
		r.Close()
		if e = r.Err(); e != nil {
			return nil, 0, e
		}
		out = append(out, map[string]any{
			"id": id, "year": h.year, "createdAt": h.created.UTC().Format(time.RFC3339Nano), "updatedAt": h.updated.UTC().Format(time.RFC3339Nano),
			"shelves": body.Shelves, "placements": body.Placements, "drawer": body.Drawer, "books": books,
		})
		if h.rev > max {
			max = h.rev
		}
	}
	return out, max, nil
}
