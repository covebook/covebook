package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/oauth2"
	"golang.org/x/oauth2/google"
)

// 지금 나가 있는 버전(2026-12-24 사용자 '관리자페이지에 지금 운영서버, ios, 안드로이드가 몇 버전인지도 넣어줘'). 관리자가 볼 때 읽고 10분 동안 그대로 쓴다.
//   - 서버: 이름 붙인 판이 없어 배포한 커밋으로 보인다. 도커로 만든 실행 파일에는 커밋이 남지 않으므로(깃 폴더가 없다),
//     이 서버의 브랜치에서 배포 워크플로가 마지막으로 성공한 때와 커밋을 GitHub에서 읽는다(공개 저장소라 열쇠가 없다. 비공개로 바꾸면 '못 찾음'이 된다).
//     켠 때와 마이그레이션 번호는 이 서버 자신의 값이다
//   - 아이폰: 앱스토어의 공개 조회 주소. 열쇠가 없다. 새 판이 나온 뒤 몇 시간 늦게 바뀔 수 있다
//   - 안드로이드: Play의 출시 목록(프로덕션). 결제에 쓰는 서비스 계정을 같이 쓴다. 심사 중인 판도 알려 준다
const (
	versionsKeep      = 10 * time.Minute
	versionsWait      = 8 * time.Second
	versionsMax       = 1 << 20
	appleLookupURL    = "https://itunes.apple.com"
	playReleasesURL   = "https://androidpublisher.googleapis.com"
	githubAPIURL      = "https://api.github.com"
	deployRepo        = "covebook/covebook"
	deployWorkflow    = "kodeploy-server.yml"
	playReleasesScope = "https://www.googleapis.com/auth/androidpublisher"

	storeOff = "off" // 값을 넣지 않은 서버
)

type nextVersion struct {
	Version string `json:"version"`
	Build   string `json:"build"`
	State   string `json:"state"` // review(심사 중), approved(통과, 공개 전), rejected(거절)
}

type liveVersion struct {
	Version   string       `json:"version"`   // 앱은 0.2.3, 서버는 커밋 앞 여덟 글자. 모르면 빈 글자
	Build     string       `json:"build"`     // 안드로이드 버전 코드
	At        *time.Time   `json:"at"`        // 앱은 공개한 때, 서버는 배포를 마친 때(안드로이드는 스토어가 알려 주지 않는다)
	Note      string       `json:"note"`      // 서버: 커밋 제목(PR이면 PR 제목)
	Next      *nextVersion `json:"next"`      // 다음 판(안드로이드만)
	Problem   string       `json:"problem"`   // 못 읽은 까닭(off, key, permission, report, down). 읽었으면 빈 글자. 값은 전에 읽은 것을 그대로 준다
	CheckedAt *time.Time   `json:"checkedAt"` // 마지막으로 읽은 때
}

// versionBoard는 세 곳의 버전을 읽어 잠깐 들고 있는다. 시험은 주소와 환경을 바꿔 넣는다
type versionBoard struct {
	http                      *http.Client
	getenv                    func(string) string
	now                       func() time.Time
	appleURL, playURL, hubURL string
	mu                        sync.Mutex
	server, apple, android    liveVersion
	readAt                    time.Time
	seen                      atomic.Pointer[storeVersions] // 앱이 묻는 값(app/version). 잠금 없이 읽는다
	reading                   atomic.Bool
}

// storeVersions는 스토어 두 곳에 공개된 버전과 읽은 때다
type storeVersions struct {
	apple, android string
	at             time.Time
}

func newVersionBoard() *versionBoard {
	return &versionBoard{http: &http.Client{Timeout: versionsWait}, getenv: os.Getenv, now: time.Now, appleURL: appleLookupURL, playURL: playReleasesURL, hubURL: githubAPIURL}
}

// read는 10분이 지났으면 세 곳을 한꺼번에 다시 읽는다. 못 읽은 곳은 전에 읽은 값을 두고 까닭만 적는다
func (b *versionBoard) read(ctx context.Context) (server, apple, android liveVersion) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if now := b.now(); b.readAt.IsZero() || now.Sub(b.readAt) >= versionsKeep {
		// 화면을 닫아도 읽던 것은 끝내 둔다(다음 사람이 그 값을 본다)
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), versionsWait)
		defer cancel()
		var wg sync.WaitGroup
		for _, one := range []struct {
			name string
			to   *liveVersion
			get  func(context.Context) (liveVersion, error)
		}{{"server", &b.server, b.deployed}, {"apple", &b.apple, b.appStore}, {"google", &b.android, b.play}} {
			wg.Add(1)
			go func() {
				defer wg.Done()
				v, err := one.get(ctx)
				if err == nil {
					v.CheckedAt = &now
					*one.to = v
					return
				}
				code := storeDown
				var p storeProblem
				if errors.As(err, &p) {
					code = p.code
				}
				if code != storeOff && code != one.to.Problem {
					log.Printf("live_versions %s failed: %v", one.name, err)
				}
				one.to.Problem = code
			}()
		}
		wg.Wait()
		b.readAt = now
		b.seen.Store(&storeVersions{b.apple.Version, b.android.Version, now})
	}
	return b.server, b.apple, b.android
}

// open은 열쇠 없이 읽는 주소의 답을 JSON으로 푼다
func (b *versionBoard) open(ctx context.Context, name, u string, out any) error {
	req, err := http.NewRequestWithContext(ctx, "GET", u, nil)
	if err != nil {
		return storeProblem{storeReport, errors.New("bad request")}
	}
	req.Header.Set("Accept", "application/json")
	res, err := b.http.Do(req)
	if err != nil {
		return storeProblem{storeDown, errors.New(name + " request failed")}
	}
	defer res.Body.Close()
	switch {
	case res.StatusCode == 200:
	case res.StatusCode == 404:
		return storeProblem{storeReport, errors.New(name + " status 404")}
	default: // 403 · 429는 너무 자주 물어 막힌 것이라 다음에 다시 묻는다
		return storeProblem{storeDown, fmt.Errorf("%s status %d", name, res.StatusCode)}
	}
	if err = json.NewDecoder(io.LimitReader(res.Body, versionsMax)).Decode(out); err != nil {
		return storeProblem{storeReport, errors.New(name + " answer unreadable")}
	}
	return nil
}

func deployBranch() string {
	if devServer() {
		return "dev"
	}
	return "main"
}

// deployed는 이 서버의 브랜치에서 마지막으로 성공한 배포다. PR에서 돈 것은 시험뿐이라 뺀다
func (b *versionBoard) deployed(ctx context.Context) (liveVersion, error) {
	var got struct {
		Runs []struct {
			Event   string    `json:"event"`
			SHA     string    `json:"head_sha"`
			Updated time.Time `json:"updated_at"`
			Commit  struct {
				Message string `json:"message"`
			} `json:"head_commit"`
		} `json:"workflow_runs"`
	}
	q := url.Values{"branch": {deployBranch()}, "status": {"success"}, "per_page": {"20"}}
	if err := b.open(ctx, "github", b.hubURL+"/repos/"+deployRepo+"/actions/workflows/"+deployWorkflow+"/runs?"+q.Encode(), &got); err != nil {
		return liveVersion{}, err
	}
	for _, r := range got.Runs {
		if r.Event == "pull_request" || len(r.SHA) < 8 {
			continue
		}
		return liveVersion{Version: r.SHA[:8], At: &r.Updated, Note: clip(commitTitle(r.Commit.Message), 240)}, nil
	}
	return liveVersion{}, storeProblem{storeReport, errors.New("github has no finished deploy")}
}

// commitTitle은 커밋 제목이다. PR을 합친 커밋은 제목이 'Merge pull request #…'라 그 아래의 PR 제목을 쓴다
func commitTitle(message string) string {
	title, rest, _ := strings.Cut(strings.TrimSpace(message), "\n")
	if strings.HasPrefix(title, "Merge pull request ") {
		if pr, _, _ := strings.Cut(strings.TrimSpace(rest), "\n"); strings.TrimSpace(pr) != "" {
			return strings.TrimSpace(pr)
		}
	}
	return strings.TrimSpace(title)
}

func (b *versionBoard) appStore(ctx context.Context) (liveVersion, error) {
	var got struct {
		Results []struct {
			Version string    `json:"version"`
			At      time.Time `json:"currentVersionReleaseDate"`
		} `json:"results"`
	}
	if err := b.open(ctx, "apple", b.appleURL+"/lookup?"+url.Values{"id": {appleAppID}, "country": {"kr"}}.Encode(), &got); err != nil {
		return liveVersion{}, err
	}
	if len(got.Results) == 0 || got.Results[0].Version == "" {
		return liveVersion{}, storeProblem{storeReport, errors.New("apple has no such app")}
	}
	r := got.Results[0]
	v := liveVersion{Version: r.Version}
	if !r.At.IsZero() {
		v.At = &r.At
	}
	return v, nil
}

func (b *versionBoard) play(ctx context.Context) (liveVersion, error) {
	raw := strings.TrimSpace(b.getenv(envReportsGoogle))
	if raw == "" {
		return liveVersion{}, storeProblem{storeOff, errors.New("no service account")}
	}
	cfg, err := google.JWTConfigFromJSON(secretText(raw, "{"), playReleasesScope)
	if err != nil {
		return liveVersion{}, storeProblem{storeKey, errors.New("unreadable service account key")}
	}
	client := cfg.Client(context.WithValue(ctx, oauth2.HTTPClient, b.http))
	client.Timeout = b.http.Timeout
	body, err := googleGet(ctx, client, b.playURL+"/androidpublisher/v3/applications/"+androidPackage+"/tracks/production/releases")
	if err != nil {
		return liveVersion{}, err
	}
	return parsePlayReleases(body)
}

var versionName = regexp.MustCompile(`\d+\.\d+\.\d+`)

// playStates는 Play의 출시 상태 → 화면이 쓰는 짧은 글자다. 초안과 보내지 않은 판은 보이지 않는다
var playStates = map[string]string{
	"RELEASE_LIFECYCLE_STATE_IN_REVIEW": "review", "RELEASE_LIFECYCLE_STATE_QUEUED": "review",
	"RELEASE_LIFECYCLE_STATE_APPROVED_NOT_PUBLISHED": "approved", "RELEASE_LIFECYCLE_STATE_NOT_APPROVED": "rejected",
}

// parsePlayReleases는 공개된 판 가운데 버전 코드가 가장 큰 것과, 그보다 새로 낸 판을 고른다.
// 판 이름은 우리 워크플로가 '0.2.3 (1038777, …)'로 적는다(android-flutter-play.yml). 사람이 이름을 바꿔 숫자가 없으면 이름을 그대로 쓴다
func parsePlayReleases(body []byte) (liveVersion, error) {
	var got struct {
		Releases []struct {
			Name      string `json:"releaseName"`
			State     string `json:"releaseLifecycleState"`
			Artifacts []struct {
				Code int64 `json:"versionCode"`
			} `json:"activeArtifacts"`
		} `json:"releases"`
	}
	if json.Unmarshal(body, &got) != nil {
		return liveVersion{}, storeProblem{storeReport, errors.New("google releases unreadable")}
	}
	var live, next int64
	v := liveVersion{}
	var soon *nextVersion
	for _, r := range got.Releases {
		var code int64
		for _, a := range r.Artifacts {
			code = max(code, a.Code)
		}
		name := versionName.FindString(r.Name)
		if name == "" {
			name = clip(strings.TrimSpace(r.Name), 40)
		}
		build := ""
		if code > 0 {
			build = strconv.FormatInt(code, 10)
		}
		if r.State == "RELEASE_LIFECYCLE_STATE_PUBLISHED" && (v.Version == "" || code > live) {
			live, v.Version, v.Build = code, name, build
		} else if st := playStates[r.State]; st != "" && (soon == nil || code > next) {
			next, soon = code, &nextVersion{Version: name, Build: build, State: st}
		}
	}
	if v.Version == "" && soon == nil {
		return liveVersion{}, storeProblem{storeReport, errors.New("google has no production release")}
	}
	if soon != nil && next > live {
		v.Next = soon
	}
	return v, nil
}

// public은 앱에 알릴 버전을 기다리지 않고 준다. 10분이 지났으면 뒤에서 다시 읽어 다음에 묻는 사람이 새 값을 본다
// (앱을 켜는 사람 모두가 스토어의 답을 기다리지 않게). 아직 한 번도 못 읽었으면 빈 값이다
func (b *versionBoard) public() storeVersions {
	got := b.seen.Load()
	if (got == nil || b.now().Sub(got.at) >= versionsKeep) && b.reading.CompareAndSwap(false, true) {
		go func() {
			defer b.reading.Store(false)
			b.read(context.Background())
		}()
	}
	if got == nil {
		return storeVersions{}
	}
	return *got
}

// appVersion은 그 스토어에 지금 공개된 앱 버전을 준다(업데이트 안내). 심사 중인 버전은 주지 않는다. GET /app/version?platform=ios|android
func (s *Server) appVersion(w http.ResponseWriter, r *http.Request) error {
	v := ""
	switch r.URL.Query().Get("platform") {
	case "ios":
		v = s.versions.public().apple
	case "android":
		v = s.versions.public().android
	default:
		return apiError{400, "bad_request", "platform은 ios나 android여야 해요"}
	}
	if !versionName.MatchString(v) { // 스토어에서 이름을 바꿔 숫자가 없는 판
		v = ""
	}
	writeJSON(w, 200, map[string]string{"version": v})
	return nil
}

// adminVersions는 지금 나가 있는 서버 · 아이폰 · 안드로이드의 버전을 준다. GET /admin/versions
func (s *Server) adminVersions(w http.ResponseWriter, r *http.Request) error {
	if !adminOK(r) {
		return notFound
	}
	var schema int64
	if err := s.DB.QueryRow(r.Context(), "SELECT COALESCE(max(version),0) FROM go_schema_history").Scan(&schema); err != nil {
		return err
	}
	server, apple, android := s.versions.read(r.Context())
	writeJSON(w, 200, map[string]any{"dev": devServer(), "startedAt": adminServerStart, "schemaVersion": schema, "server": server, "apple": apple, "google": android})
	return nil
}
