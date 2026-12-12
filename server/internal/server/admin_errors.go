package server

import (
	"context"
	"errors"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

// 앱 오류 묶음의 상태와 메모(V33 client_error_groups). 운영자가 적는 값만 둔다.
//   - 상태: open(미해결, 줄이 없을 때도) | resolved(해결함) | ignored(무시)
//   - 해결함으로 두면 그때 그 묶음에서 본 가장 새 앱 판을 적는다(resolved_version).
//     해결한 뒤 그보다 새 판에서 다시 나오면 '다시 나타남'(regressed)이다. 같은 판이나 옛 판에서 나는 것은 아직 업데이트하지 않은 사람이라
//     다시 나타남으로 보지 않고 oldVersionHits로만 센다(Crashlytics 규칙, research-ops.md 3.2)
//   - 바꾸는 요청(POST)은 조작 기록에 남는다(adminAudit). 메모 글은 기록에 남기지 않는다
const errorNoteMax = 1000

var errorFingerprintRe = regexp.MustCompile(`^[0-9a-f]{1,128}$`)

type errState struct {
	Status           string     `json:"status"`
	Note             string     `json:"note"`
	ResolvedAt       *time.Time `json:"resolvedAt"`
	ResolvedVersion  string     `json:"resolvedVersion"`
	UpdatedAt        *time.Time `json:"updatedAt"`
	UpdatedBy        string     `json:"updatedBy"`
	Regressed        bool       `json:"regressed"`        // 해결한 뒤 더 새 판에서 다시 나왔다
	RegressedVersion string     `json:"regressedVersion"` // 다시 나온 판 중 가장 새 것
	RegressedAt      *time.Time `json:"regressedAt"`      // 다시 나온 마지막 시각
	OldVersionHits   int64      `json:"oldVersionHits"`   // 해결한 뒤 같은 판이나 옛 판(또는 판 모름)에서 난 건수
}

// compareVersion은 앱 판(0.2.0+13 같은 모양)을 숫자 마디로 견준다. a가 더 새 판이면 1, 같으면 0, 옛 판이면 -1.
// 숫자가 아닌 글자는 마디를 나누는 데만 쓴다. 빈 판은 가장 옛 판으로 본다
func compareVersion(a, b string) int {
	split := func(v string) []int {
		var out []int
		for _, p := range strings.FieldsFunc(v, func(r rune) bool { return r < '0' || r > '9' }) {
			n, err := strconv.Atoi(p)
			if err != nil {
				n = 0
			}
			out = append(out, n)
		}
		return out
	}
	x, y := split(a), split(b)
	for i := 0; i < len(x) || i < len(y); i++ {
		var p, q int
		if i < len(x) {
			p = x[i]
		}
		if i < len(y) {
			q = y[i]
		}
		if p != q {
			if p > q {
				return 1
			}
			return -1
		}
	}
	switch {
	case len(x) > len(y):
		return 1
	case len(x) < len(y):
		return -1
	}
	return 0
}

// errorStates는 묶음들의 상태를 읽고, 해결한 묶음은 그 뒤에 난 오류를 판별로 견줘 다시 나타났는지 정한다.
// 줄이 없는 묶음은 결과에 없다(open으로 본다)
func (s *Server) errorStates(ctx context.Context, fps []string) (map[string]*errState, error) {
	out := map[string]*errState{}
	if len(fps) == 0 {
		return out, nil
	}
	rows, err := s.DB.Query(ctx, `SELECT fingerprint, status, note, resolved_at, resolved_version, updated_at, updated_by FROM client_error_groups WHERE fingerprint = ANY($1)`, fps)
	if err != nil {
		return nil, err
	}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var fp string
			st := &errState{}
			var up time.Time
			if err := rows.Scan(&fp, &st.Status, &st.Note, &st.ResolvedAt, &st.ResolvedVersion, &up, &st.UpdatedBy); err != nil {
				return err
			}
			st.UpdatedAt = &up
			out[fp] = st
		}
		return rows.Err()
	}()
	if err != nil {
		return nil, err
	}
	// 해결한 묶음: 해결한 시각 뒤에 난 오류를 판별로 센다(client_errors_fp_idx를 탄다)
	rows, err = s.DB.Query(ctx, `SELECT c.fingerprint, c.app_version, count(*), max(c.at) FROM client_errors c JOIN client_error_groups g USING (fingerprint)
		WHERE g.status = 'resolved' AND c.fingerprint = ANY($1) AND c.at > g.resolved_at GROUP BY 1, 2`, fps)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var fp, ver string
		var n int64
		var last time.Time
		if err := rows.Scan(&fp, &ver, &n, &last); err != nil {
			return nil, err
		}
		st := out[fp]
		if st == nil {
			continue
		}
		// 해결할 때 판을 몰랐으면(판이 없는 기록뿐) 그 뒤의 오류는 모두 다시 나타난 것으로 본다
		if st.ResolvedVersion == "" || (ver != "" && compareVersion(ver, st.ResolvedVersion) > 0) {
			st.Regressed = true
			if st.RegressedVersion == "" || compareVersion(ver, st.RegressedVersion) > 0 {
				st.RegressedVersion = ver
			}
			if st.RegressedAt == nil || last.After(*st.RegressedAt) {
				l := last
				st.RegressedAt = &l
			}
		} else {
			st.OldVersionHits += n
		}
	}
	return out, rows.Err()
}

// adminClientErrorStatus는 묶음의 상태나 메모를 바꾼다. POST /admin/errors/{fingerprint}/status {"status":"resolved","note":"..."}
// status와 note 중 하나는 있어야 한다. 해결함으로 두면 지금까지 본 가장 새 앱 판을 서버가 적는다.
// 오류 기록이 남아 있지 않고(30일이 지남) 상태 줄도 없는 묶음은 404다
func (s *Server) adminClientErrorStatus(w http.ResponseWriter, r *http.Request) error {
	who, ok := adminWho(r)
	if !ok {
		return notFound
	}
	fp := r.PathValue("fingerprint")
	if !errorFingerprintRe.MatchString(fp) {
		return bad
	}
	var in struct {
		Status *string `json:"status"`
		Note   *string `json:"note"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	if in.Status == nil && in.Note == nil {
		return bad
	}
	if in.Status != nil && *in.Status != "open" && *in.Status != "resolved" && *in.Status != "ignored" {
		return bad
	}
	if in.Note != nil {
		v := strings.TrimSpace(*in.Note)
		if utf8.RuneCountInString(v) > errorNoteMax || !utf8.ValidString(v) {
			return bad
		}
		in.Note = &v
	}
	ctx := r.Context()
	tx, err := s.DB.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	// 같은 묶음을 두 사람이 동시에 바꿔도 한 번에 하나씩(마지막 것이 남는다)
	if _, err = tx.Exec(ctx, "SELECT pg_advisory_xact_lock(hashtextextended('client_error_groups:' || $1, 0))", fp); err != nil {
		return err
	}
	var seen, stored bool
	if err = tx.QueryRow(ctx, "SELECT EXISTS(SELECT 1 FROM client_errors WHERE fingerprint=$1), EXISTS(SELECT 1 FROM client_error_groups WHERE fingerprint=$1)", fp).Scan(&seen, &stored); err != nil {
		return err
	}
	if !seen && !stored {
		return notFound
	}
	cur := errState{Status: "open"}
	if stored {
		if err = tx.QueryRow(ctx, "SELECT status, note, resolved_at, resolved_version FROM client_error_groups WHERE fingerprint=$1", fp).Scan(&cur.Status, &cur.Note, &cur.ResolvedAt, &cur.ResolvedVersion); err != nil {
			return err
		}
	}
	var detail []string
	if in.Status != nil {
		detail = append(detail, "status="+*in.Status)
		switch *in.Status {
		case "resolved":
			// 지금까지 본 가장 새 판. 판 비교는 숫자 마디로 해서 DB 정렬(글자 순)에 맡기지 않는다
			rows, err := tx.Query(ctx, "SELECT DISTINCT app_version FROM client_errors WHERE fingerprint=$1 AND app_version <> ''", fp)
			if err != nil {
				return err
			}
			vers, err := pgx.CollectRows(rows, pgx.RowTo[string])
			if err != nil {
				return err
			}
			newest := ""
			for _, v := range vers {
				if newest == "" || compareVersion(v, newest) > 0 {
					newest = v
				}
			}
			now := time.Now()
			cur.Status, cur.ResolvedAt, cur.ResolvedVersion = "resolved", &now, newest
		default:
			cur.Status, cur.ResolvedAt, cur.ResolvedVersion = *in.Status, nil, ""
		}
	}
	if in.Note != nil {
		detail = append(detail, "note")
		cur.Note = *in.Note
	}
	_, err = tx.Exec(ctx, `INSERT INTO client_error_groups(fingerprint, status, note, resolved_at, resolved_version, updated_at, updated_by)
		VALUES($1, $2, $3, $4, $5, now(), $6)
		ON CONFLICT (fingerprint) DO UPDATE SET status=EXCLUDED.status, note=EXCLUDED.note, resolved_at=EXCLUDED.resolved_at,
			resolved_version=EXCLUDED.resolved_version, updated_at=now(), updated_by=EXCLUDED.updated_by`,
		fp, cur.Status, cur.Note, cur.ResolvedAt, cur.ResolvedVersion, clip(who, 64))
	if err != nil {
		return err
	}
	if err = tx.Commit(ctx); err != nil {
		return err
	}
	auditDetail(r, strings.Join(detail, ","))
	states, err := s.errorStates(ctx, []string{fp})
	if err != nil {
		return err
	}
	st := states[fp]
	if st == nil {
		return errors.New("client error group vanished")
	}
	writeJSON(w, 200, map[string]any{"fingerprint": fp, "state": st})
	return nil
}
