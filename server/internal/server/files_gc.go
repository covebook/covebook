package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// 사진 정리(2026-12-02): 기록을 지우거나 사진을 바꾸면 더는 쓰지 않는 사진을 서버에서도 지운다.
// 지운 만큼 사진 저장 공간 한도(limits.go)가 다시 늘어난다.
// 지운 기록은 삭제 표시 행으로 남아 사진 칸도 남는다 → 그 칸을 비우고(외래키) 파일 행과 저장소 파일을 지운다.
// 다른 기기가 지운 기록을 나중에 고쳐 되살리면(늦게 고친 쪽이 이긴다) 그 사진은 서버에 없다.
// 그때 올리기는 'missing_files'로 사진 id를 알려 주고, 앱은 올린 표시를 지워 기기에 있는 사진을 다시 올린다.

// 종류(표)별로 행 하나가 쓰는 사진 id를 내는 FROM 조각(표 별칭 t). 감상 사진은 JSONB 목록
var fileRefs = map[string]string{
	"editions":  "LATERAL (VALUES (t.cover_file_id)) r(id)",
	"bindings":  "LATERAL (VALUES (t.cover_art_file_id), (t.spine_art_file_id)) r(id)",
	"bookmarks": "LATERAL (VALUES (t.photo_file_id)) r(id)",
	"essays":    "LATERAL (SELECT p->>'fileId' FROM jsonb_array_elements(CASE WHEN jsonb_typeof(t.photos) = 'array' THEN t.photos ELSE '[]'::jsonb END) p) r(id)",
}

// 외래키가 걸린 사진 칸(감상 사진 JSONB는 외래키가 없다)
var fileRefCols = []struct{ table, col string }{
	{"editions", "cover_file_id"}, {"bindings", "cover_art_file_id"}, {"bindings", "spine_art_file_id"}, {"bookmarks", "photo_file_id"},
}

func refsSQL(cond string) string {
	parts := make([]string, 0, len(fileRefs))
	for _, t := range []string{"editions", "bindings", "bookmarks", "essays"} {
		parts = append(parts, "SELECT r.id FROM "+t+" t, "+fileRefs[t]+" WHERE t.user_id=$1 AND "+cond+" AND r.id IS NOT NULL")
	}
	return strings.Join(parts, " UNION ALL ")
}

// 지우지 않은 기록이 쓰는 사진. 연도 책장에 남은 책의 장정 · 판본은 지운 표시여도 쓴다고 본다
var liveFilesSQL = refsSQL("t.deleted_at IS NULL") +
	" UNION ALL SELECT r.id FROM bookcase_books bb JOIN bindings t ON t.user_id=bb.user_id AND t.id=bb.binding_id, " + fileRefs["bindings"] + " WHERE bb.user_id=$1 AND r.id IS NOT NULL" +
	" UNION ALL SELECT r.id FROM bookcase_books bb JOIN my_books m ON m.user_id=bb.user_id AND m.id=bb.book_id JOIN editions t ON t.user_id=m.user_id AND t.id=m.edition_id, " + fileRefs["editions"] + " WHERE bb.user_id=$1 AND r.id IS NOT NULL"

// 올린 뒤 이만큼 지나도 어떤 기록도 쓰지 않은 사진은 정리한다(올리기와 기록 보내기 사이, 기록 보내기가 실패한 사이를 넉넉히 기다린다)
var unusedFileGrace = 7 * 24 * time.Hour

// missingFilesError: 반영될 기록이 서버에 없는 사진을 쓴다(fail이 error.files에 id 목록을 함께 보낸다)
type missingFilesError struct{ ids []string }

func (e missingFilesError) Error() string {
	return "사진 일부가 서버에 없어 다시 올려야 해요. 앱을 최신 버전으로 업데이트해 주세요."
}

// oldFileRefs는 바뀌기 전 이 기록들이 쓰던 사진이다(바꾸거나 지운 뒤 쓰지 않게 된 것을 고르는 후보)
func oldFileRefs(ctx context.Context, tx pgx.Tx, user int64, table string, ids []string) ([]string, error) {
	frag, ok := fileRefs[table]
	if !ok || len(ids) == 0 {
		return nil, nil
	}
	rows, err := tx.Query(ctx, "SELECT r.id FROM "+table+" t, "+frag+" WHERE t.user_id=$1 AND t.id=ANY($2) AND r.id IS NOT NULL", user, ids)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

type fileUse struct {
	row, file string
	at        time.Time
}

// usedFiles는 받은 값 가운데 사진 칸의 사진 id다(감상 사진은 parsePhotos가 만든 JSON 글)
func usedFiles(table string, f field, parsed any) []string {
	s, ok := parsed.(string)
	if !ok || s == "" {
		return nil
	}
	if f.typ == "photos" {
		var ps []struct {
			FileID string `json:"fileId"`
		}
		if json.Unmarshal([]byte(s), &ps) != nil {
			return nil
		}
		out := make([]string, 0, len(ps))
		for _, p := range ps {
			out = append(out, p.FileID)
		}
		return out
	}
	for _, c := range fileRefCols {
		if c.table == table && c.col == f.col {
			return []string{s}
		}
	}
	return nil
}

// missingFiles는 실제로 반영될 기록(서버 행이 더 새롭지 않은 것)이 쓰는데 서버에 없는 사진이다
func missingFiles(ctx context.Context, tx pgx.Tx, user int64, table string, uses []fileUse) ([]string, error) {
	if len(uses) == 0 {
		return nil, nil
	}
	rowIDs, fileIDs, ats := make([]string, len(uses)), make([]string, len(uses)), make([]time.Time, len(uses))
	for i, u := range uses {
		rowIDs[i], fileIDs[i], ats[i] = u.row, u.file, u.at
	}
	rows, err := tx.Query(ctx, `SELECT DISTINCT x.fid FROM unnest($2::text[], $3::text[], $4::timestamptz[]) x(rid, fid, at)
		WHERE NOT EXISTS (SELECT 1 FROM files f WHERE f.user_id=$1 AND f.id=x.fid)
		AND NOT EXISTS (SELECT 1 FROM `+table+` t WHERE t.user_id=$1 AND t.id=x.rid AND t.updated_at > x.at)
		ORDER BY 1`, user, rowIDs, fileIDs, ats)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// dropFiles는 후보 가운데 지우지 않은 기록이 쓰지 않는 파일 행을 지우고, 커밋 뒤 저장소에서 지울 열쇠를 돌려준다.
// 지운 기록(삭제 표시 행)의 사진 칸을 먼저 비운다(외래키). 사용자 행을 잠근 트랜잭션에서 부른다
func dropFiles(ctx context.Context, tx pgx.Tx, user int64, cands []string) ([]string, error) {
	if len(cands) == 0 {
		return nil, nil
	}
	rows, err := tx.Query(ctx, "WITH live AS ("+liveFilesSQL+") SELECT f.id FROM files f WHERE f.user_id=$1 AND f.id=ANY($2) AND NOT EXISTS (SELECT 1 FROM live WHERE live.id=f.id)", user, cands)
	if err != nil {
		return nil, err
	}
	gone, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil || len(gone) == 0 {
		return nil, err
	}
	for _, c := range fileRefCols {
		if _, err = tx.Exec(ctx, "UPDATE "+c.table+" SET "+c.col+"=NULL WHERE user_id=$1 AND deleted_at IS NOT NULL AND "+c.col+"=ANY($2)", user, gone); err != nil {
			return nil, err
		}
	}
	rows, err = tx.Query(ctx, "DELETE FROM files WHERE user_id=$1 AND id=ANY($2) RETURNING storage_key", user, gone)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// removeBlobs는 커밋한 뒤 저장소 파일을 지운다(응답을 기다리게 하지 않는다). 실패하면 기록만 남긴다: 파일 행은 이미 없어 한도에 잡히지 않는다
func (s *Server) removeBlobs(keys []string) {
	if len(keys) == 0 {
		return
	}
	s.blobs.Add(1)
	go func() {
		defer s.blobs.Done()
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
		defer cancel()
		for _, k := range keys {
			if err := s.storageDelete(ctx, k); err != nil {
				log.Printf("file_blob_delete_failed %s: %v", k, err)
			}
		}
	}()
}

// sweepUser는 이 사용자의 남은 사진을 정리한다: 지운 기록만 쓰던 사진(이 기능 전에 지운 것), 올린 지 오래됐는데 어떤 기록도 쓰지 않는 사진
func (s *Server) sweepUser(ctx context.Context, user int64) (int, error) {
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return 0, err
	}
	defer tx.Rollback(ctx)
	// 동기화(FOR UPDATE) · 사진 올리기(FOR KEY SHARE)와 겹치지 않게 사용자 행을 잠근다
	var locked int64
	if err = tx.QueryRow(ctx, "SELECT id FROM users WHERE id=$1 FOR UPDATE", user).Scan(&locked); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return 0, nil
		}
		return 0, err
	}
	rows, err := tx.Query(ctx, "WITH live AS ("+liveFilesSQL+"), dead AS ("+refsSQL("t.deleted_at IS NOT NULL")+`)
		SELECT f.id FROM files f WHERE f.user_id=$1 AND NOT EXISTS (SELECT 1 FROM live WHERE live.id=f.id)
		AND (f.created_at < $2 OR EXISTS (SELECT 1 FROM dead WHERE dead.id=f.id))`, user, time.Now().Add(-unusedFileGrace))
	if err != nil {
		return 0, err
	}
	cands, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		return 0, err
	}
	keys, err := dropFiles(ctx, tx, user, cands)
	if err != nil {
		return 0, err
	}
	if err = tx.Commit(ctx); err != nil {
		return 0, err
	}
	s.removeBlobs(keys)
	return len(keys), nil
}

// sweepFiles는 사진이 있는 모든 사용자를 정리한다
func (s *Server) sweepFiles(ctx context.Context) (int, error) {
	rows, err := s.DB.Query(ctx, "SELECT DISTINCT user_id FROM files")
	if err != nil {
		return 0, err
	}
	users, err := pgx.CollectRows(rows, pgx.RowTo[int64])
	if err != nil {
		return 0, err
	}
	total := 0
	var failed error
	for _, u := range users {
		n, e := s.sweepUser(ctx, u)
		if e != nil {
			if ctx.Err() != nil {
				return total, e
			}
			failed = errors.Join(failed, fmt.Errorf("user %d: %w", u, e)) // 한 사람에서 걸려도 나머지는 정리한다
			continue
		}
		total += n
	}
	return total, failed
}

// StartFileSweeper는 켠 뒤 잠시 있다가 한 번, 그 뒤 하루에 한 번 남은 사진을 정리한다
func (s *Server) StartFileSweeper(ctx context.Context) {
	go func() {
		t := time.NewTimer(2 * time.Minute)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
			}
			jobCtx, cancel := context.WithTimeout(ctx, 30*time.Minute)
			n, err := s.sweepFiles(jobCtx)
			cancel()
			if err != nil && ctx.Err() == nil {
				log.Printf("file_sweep_failed after %d: %v", n, err)
			} else if n > 0 {
				log.Printf("file_sweep removed %d", n)
			}
			t.Reset(24 * time.Hour)
		}
	}()
}
