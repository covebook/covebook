package server

import (
	"bufio"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"testing"
)

// OpenAPI 명세(site/openapi.yaml)와 실제 경로가 어긋나지 않게 지키는 시험.
// YAML 라이브러리를 새로 들이지 않고 `paths:` 아래의 경로 줄(들여쓰기 2칸)과 그 밑 메서드 줄(4칸)만 읽는다.
// 서버의 등록 경로는 ServeMux에서 뽑을 수 없어 소스의 `HandleFunc("METHOD /path", ...)`를 정규식으로 모은다.
// 경로를 등록하는 파일을 새로 만들면 아래 openAPISources에 더한다(안 더하면 '명세에만 있는 경로'로 시험이 실패해 알게 된다).

// 경로를 등록하는 소스(이 시험 파일이 있는 폴더 기준)
var openAPISources = []string{
	"server.go",
	"community.go",
}

// 결제 키트는 저장소 밖 모듈이다(go.mod에 판 고정). 경로를 등록하는 소스는 내려받은 모듈 폴더에서 읽는다
const iapkitModule = "github.com/dj258255/iapkit"

var iapkitSources = []string{"purchase.go", "notify.go", "admin_journal.go", "recon.go", "grants.go"}

// iapkitDir는 go.mod가 고정한 판의 키트 소스 폴더다(모듈 캐시)
func iapkitDir(t *testing.T) string {
	t.Helper()
	out, err := exec.Command("go", "list", "-m", "-f", "{{.Dir}}", iapkitModule).Output()
	dir := strings.TrimSpace(string(out))
	if err != nil || dir == "" {
		t.Fatalf("결제 키트 모듈 폴더를 찾지 못했어요: %v %q", err, dir)
	}
	return dir
}

var (
	registerRe = regexp.MustCompile(`\.HandleFunc\("([A-Z]+) (/[^"]*)"`)
	methodsSet = map[string]bool{"get": true, "put": true, "post": true, "delete": true, "options": true, "head": true, "patch": true, "trace": true}
)

// openAPIKey는 "METHOD /path" 모양으로 맞춘다. ServeMux의 `/{$}`(정확히 루트)는 명세에서 `/`다
func openAPIKey(method, path string) string {
	if path == "/{$}" {
		path = "/"
	}
	return strings.ToUpper(method) + " " + path
}

func registeredRoutes(t *testing.T) map[string]string {
	t.Helper()
	out := map[string]string{}
	sources := append([]string{}, openAPISources...)
	kit := iapkitDir(t)
	for _, name := range iapkitSources {
		sources = append(sources, filepath.Join(kit, "kit", name))
	}
	for _, src := range sources {
		b, err := os.ReadFile(filepath.FromSlash(src))
		if err != nil {
			t.Fatalf("소스를 읽지 못했어요: %v", err)
		}
		for _, line := range strings.Split(string(b), "\n") {
			// 주석 안의 예시 줄은 건너뛴다
			if strings.HasPrefix(strings.TrimSpace(line), "//") {
				continue
			}
			if m := registerRe.FindStringSubmatch(line); m != nil {
				out[openAPIKey(m[1], m[2])] = src
			}
		}
	}
	return out
}

func unquote(s string) string {
	s = strings.TrimSpace(s)
	if len(s) >= 2 && (s[0] == '"' || s[0] == '\'') && s[len(s)-1] == s[0] {
		return s[1 : len(s)-1]
	}
	return s
}

// specOperations는 명세에서 "METHOD /path" 목록과 operationId 목록을 읽는다
func specOperations(t *testing.T) (ops map[string]bool, operationIDs []string) {
	t.Helper()
	f, err := os.Open(filepath.Join("site", "openapi.yaml"))
	if err != nil {
		t.Fatalf("명세를 열지 못했어요: %v", err)
	}
	defer f.Close()
	ops = map[string]bool{}
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	inPaths := false
	path := ""
	method := ""
	for sc.Scan() {
		line := strings.TrimRight(sc.Text(), " \t\r")
		if strings.Contains(line, "\t") && strings.HasPrefix(line, "\t") {
			t.Fatalf("탭 들여쓰기가 있어요: %q", line)
		}
		trim := strings.TrimSpace(line)
		if trim == "" || strings.HasPrefix(trim, "#") {
			continue
		}
		indent := len(line) - len(strings.TrimLeft(line, " "))
		if indent == 0 {
			inPaths = trim == "paths:"
			path, method = "", ""
			continue
		}
		if !inPaths {
			continue
		}
		switch indent {
		case 2:
			if !strings.HasSuffix(trim, ":") {
				t.Fatalf("paths 아래 경로 줄 모양이 이상해요: %q", line)
			}
			path = unquote(strings.TrimSuffix(trim, ":"))
			method = ""
			if !strings.HasPrefix(path, "/") {
				t.Fatalf("경로가 /로 시작하지 않아요: %q", line)
			}
		case 4:
			name, _, _ := strings.Cut(trim, ":")
			if !methodsSet[name] {
				continue // parameters, summary 같은 경로 공통 칸
			}
			if path == "" {
				t.Fatalf("경로 없이 메서드가 나왔어요: %q", line)
			}
			key := openAPIKey(name, path)
			if ops[key] {
				t.Errorf("명세에 같은 경로·메서드가 두 번 있어요: %s", key)
			}
			ops[key] = true
			method = name
		case 6:
			if method != "" && strings.HasPrefix(trim, "operationId:") {
				operationIDs = append(operationIDs, unquote(strings.TrimSpace(strings.TrimPrefix(trim, "operationId:"))))
			}
		}
	}
	if err := sc.Err(); err != nil {
		t.Fatal(err)
	}
	return ops, operationIDs
}

func sortedKeys[V any](m map[string]V) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

func TestOpenAPISpecMatchesRoutes(t *testing.T) {
	routes := registeredRoutes(t)
	if len(routes) < 50 {
		t.Fatalf("등록 경로를 너무 적게 찾았어요(%d). 정규식이나 소스 목록을 확인하세요", len(routes))
	}
	spec, _ := specOperations(t)
	if len(spec) == 0 {
		t.Fatal("명세에서 경로를 하나도 읽지 못했어요")
	}
	for _, key := range sortedKeys(spec) {
		if _, ok := routes[key]; !ok {
			t.Errorf("명세에는 있는데 서버에 등록되지 않은 경로: %s", key)
		}
	}
	for _, key := range sortedKeys(routes) {
		if !spec[key] {
			t.Errorf("서버에 등록됐는데 명세에 없는 경로: %s (%s)", key, routes[key])
		}
	}
}

func TestOpenAPIOperationIDsUnique(t *testing.T) {
	ops, ids := specOperations(t)
	if len(ids) != len(ops) {
		t.Errorf("operationId가 %d개인데 경로·메서드는 %d개예요. 빠졌거나 칸 위치가 달라요", len(ids), len(ops))
	}
	seen := map[string]bool{}
	for _, id := range ids {
		if id == "" || seen[id] {
			t.Errorf("operationId가 비었거나 겹쳐요: %q", id)
		}
		seen[id] = true
	}
}
