package server

// 기록 한도(2026-12-02 사용자 '갯수제한 필요하지 않나' → '제한을 걸어야 하는 건 맞는 거 같아').
// 보통 쓰는 사람은 닿지 않는 넉넉한 값으로, 스크립트로 끝없이 쌓기와 저장 비용을 막는다.
// 앱(app/lib/domain/library.dart '기록 한도')은 더 작은 값으로 먼저 막고 안내한다. 서버는 조금 넉넉히 막는다
// (앱은 글자를 글자 덩어리로, 서버는 코드 포인트로 세고, 두 기기가 따로 쌓은 것이 합쳐질 수 있다).

import (
	"context"
	"fmt"
	"strconv"

	"github.com/jackc/pgx/v5"
)

type countLimit struct {
	max         int
	topic, unit string // 안내 글: '갈피는 150,000개까지'
}

// 계정 하나가 지우지 않고 가진 행 수(종류별). 지운 행(deleted_at)은 세지 않는다
var kindMax = map[string]countLimit{
	"editions":  {60000, "책 정보는", "개"},
	"books":     {30000, "책은", "권"},
	"bindings":  {60000, "장정은", "개"},
	"rounds":    {150000, "회차는", "개"},
	"sessions":  {300000, "독서 기록은", "개"},
	"bookmarks": {150000, "갈피는", "개"},
	"essays":    {15000, "감상은", "편"},
}

type textLimit struct {
	max   int
	topic string
}

// 글 칸 길이(코드 포인트). 목록에 없는 글 칸(제목 · 출판사 · 주소 · 색 등)은 textMaxDefault
var textMax = map[string]textLimit{
	"bookmarks.text": {10000, "갈피 글은"},
	"bookmarks.memo": {4000, "갈피 메모는"},
	"essays.title":   {200, "감상 제목은"},
	"essays.body":    {40000, "감상은"},
	"sessions.memo":  {4000, "독서 메모는"},
	"books.note":     {1000, "한줄평은"},
	"books.memo":     {10000, "책 메모는"},
}

const textMaxDefault = 2000

// 판본 하나의 지은이 수
const maxAuthors = 100

// 계정 하나의 사진 파일 합계(한 장은 10MB, files.go). 서버는 지운 갈피의 사진도 계정을 지울 때까지 남겨 두므로 넉넉히 잡는다
var fileQuotaBytes int64 = 5 << 30

func textLimitOf(k kind, f field) textLimit {
	if l, ok := textMax[k.name+"."+f.json]; ok {
		return l
	}
	return textLimit{textMaxDefault, "글은"}
}

func tooLong(l textLimit) error {
	return apiError{400, "too_long", fmt.Sprintf("%s %s자까지 저장할 수 있어요. 줄인 뒤 다시 동기화해 주세요.", l.topic, comma(int64(l.max)))}
}

func tooMany(l countLimit) error {
	return apiError{422, "limit", fmt.Sprintf("%s %s%s까지 남길 수 있어요. 지운 뒤 다시 동기화해 주세요.", l.topic, comma(int64(l.max)), l.unit)}
}

func storageFull() error {
	return apiError{413, "storage_full", fmt.Sprintf("사진 저장 공간(%dGB)이 가득 찼어요. 기록은 기기에 남아 있어요.", fileQuotaBytes>>30)}
}

// liveCount는 이 사용자가 지우지 않고 가진 k 행 수
func liveCount(ctx context.Context, tx pgx.Tx, user int64, k kind) (int, error) {
	var n int
	err := tx.QueryRow(ctx, "SELECT count(*) FROM "+k.table+" WHERE user_id=$1 AND deleted_at IS NULL", user).Scan(&n)
	return n, err
}

// 지운 줄까지 친 행 수의 한도(살아 있는 줄 한도의 몇 배까지). 만들고 지우기를 되풀이해 표를 끝없이 키우는 것을 막는다
const deadRowsFactor = 3

// rowCount는 지운 줄까지 친 k 행 수
func rowCount(ctx context.Context, tx pgx.Tx, user int64, k kind) (int, error) {
	var n int
	err := tx.QueryRow(ctx, "SELECT count(*) FROM "+k.table+" WHERE user_id=$1", user).Scan(&n)
	return n, err
}

// fileUsage는 이 사용자가 올린 사진 파일 합계(except는 같은 이름으로 다시 올리는 파일: 덮어쓰니 빼고 센다)
func fileUsage(ctx context.Context, q interface {
	QueryRow(context.Context, string, ...any) pgx.Row
}, user int64, except string) (int64, error) {
	var n int64
	err := q.QueryRow(ctx, "SELECT COALESCE(SUM(size_bytes),0)::bigint FROM files WHERE user_id=$1 AND id<>$2", user, except).Scan(&n)
	return n, err
}

// comma는 1234567 → "1,234,567"
func comma(n int64) string {
	s := strconv.FormatInt(n, 10)
	out := make([]byte, 0, len(s)+len(s)/3)
	for i := range s {
		if i > 0 && (len(s)-i)%3 == 0 {
			out = append(out, ',')
		}
		out = append(out, s[i])
	}
	return string(out)
}
