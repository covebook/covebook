package server

import (
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 개발 서버가 운영과 같은 버킷을 보게 돼도 운영 파일을 읽지도 쓰지도 지우지도 않는다
func TestDevStorageKeepsProductionObjects(t *testing.T) {
	var mu sync.Mutex
	objects := map[string]string{journalPrefix + "prod": "prod-journal", "7/photo.png": "prod-photo"}
	fake := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		key := strings.TrimPrefix(r.URL.Path, "/b/")
		switch {
		case r.Method == "GET" && r.URL.Query().Get("list-type") == "2":
			w.Header().Set("Content-Type", "application/xml")
			fmt.Fprint(w, `<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><IsTruncated>false</IsTruncated>`)
			for k := range objects {
				if strings.HasPrefix(k, r.URL.Query().Get("prefix")) {
					fmt.Fprint(w, "<Contents><Key>")
					_ = xml.EscapeText(w, []byte(k))
					fmt.Fprint(w, "</Key></Contents>")
				}
			}
			fmt.Fprint(w, "</ListBucketResult>")
		case r.Method == "PUT":
			b, _ := io.ReadAll(r.Body)
			objects[key] = string(b)
		case r.Method == "GET" && objects[key] != "":
			fmt.Fprint(w, objects[key])
		case r.Method == "DELETE":
			delete(objects, key)
			w.WriteHeader(204)
		default:
			http.Error(w, "not found", 404)
		}
	}))
	defer fake.Close()
	for k, v := range map[string]string{"S3_BUCKET": "b", "S3_ENDPOINT": fake.URL, "S3_REGION": "auto", "S3_ACCESS_KEY": "a", "S3_SECRET_KEY": "s", "APP_ENV": "dev"} {
		t.Setenv(k, v)
	}
	ctx, s := context.Background(), &Server{}
	if keys, err := s.storageList(ctx, journalPrefix); err != nil || len(keys) != 0 {
		t.Fatalf("개발 서버가 운영 삭제 기록을 봤다: %v %v", keys, err)
	}
	if _, err := s.storageRead(ctx, "7/photo.png"); err == nil {
		t.Fatal("개발 서버가 운영 사진을 읽었다")
	}
	if err := s.storagePut(ctx, "7/photo.png", []byte("dev-photo")); err != nil {
		t.Fatal(err)
	}
	if keys, err := s.storageList(ctx, "7/"); err != nil || len(keys) != 1 || keys[0] != "7/photo.png" {
		t.Fatalf("목록은 앞말 없는 열쇠여야 한다: %v %v", keys, err)
	}
	if b, err := s.storageRead(ctx, "7/photo.png"); err != nil || string(b) != "dev-photo" {
		t.Fatalf("읽기: %q %v", b, err)
	}
	if err := s.storageDelete(ctx, "7/photo.png"); err != nil {
		t.Fatal(err)
	}
	if objects["7/photo.png"] != "prod-photo" || objects[journalPrefix+"prod"] != "prod-journal" || len(objects) != 2 {
		t.Fatalf("운영 파일이 바뀌었다: %v", objects)
	}
	t.Setenv("APP_ENV", "")
	if b, err := s.storageRead(ctx, "7/photo.png"); err != nil || string(b) != "prod-photo" {
		t.Fatalf("운영 서버의 열쇠는 그대로여야 한다: %q %v", b, err)
	}
}

// 개발 서버에서 탈퇴해도 카카오 · Apple에 연결 끊기를 요청하지 않는다(요청하면 같은 사람의 운영 계정이 막힌다)
func TestDevDoesNotDisconnectProviders(t *testing.T) {
	calls := 0
	s := &Server{HTTP: &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		calls++
		return nil, errors.New("blocked")
	})}}
	t.Setenv("KAKAO_ADMIN_KEY", "admin-test")
	t.Setenv("APP_ENV", "dev")
	if err := s.unlinkKakao(context.Background(), "1"); err != nil || calls != 0 {
		t.Fatalf("개발 서버가 카카오 연결을 끊었다: %v %d", err, calls)
	}
	if err := s.revokeApple(context.Background(), nil, 1); err != nil || calls != 0 {
		t.Fatalf("개발 서버가 Apple 토큰을 회수했다: %v %d", err, calls)
	}
	t.Setenv("APP_ENV", "")
	if err := s.unlinkKakao(context.Background(), "1"); err == nil || calls != 1 {
		t.Fatalf("운영 서버는 카카오에 요청해야 한다: %v %d", err, calls)
	}
}

func TestDevKakaoNeedsNoAdminKey(t *testing.T) {
	for k, v := range map[string]string{"KAKAO_REST_KEY": "k", "KAKAO_ADMIN_KEY": "", "KAKAO_APP_ID": "1", "PUBLIC_BASE_URL": "https://dev.example.test"} {
		t.Setenv(k, v)
	}
	if kakaoEnabled() {
		t.Fatal("운영은 관리자 키 없이 카카오 로그인을 열지 않는다")
	}
	t.Setenv("APP_ENV", "dev")
	if !kakaoEnabled() {
		t.Fatal("개발 서버는 관리자 키 없이도 연다")
	}
}

// 서버와 DB의 짝이 맞지 않으면 켜지지 않는다
func TestCheckEnvDB(t *testing.T) {
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("set TEST_DATABASE_URL to a disposable PostgreSQL database")
	}
	ctx := context.Background()
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.RuntimeParams["search_path"] = "env_check"
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	run := func(sql string) {
		t.Helper()
		if _, err := db.Exec(ctx, sql); err != nil {
			t.Fatal(err)
		}
	}
	run("DROP SCHEMA IF EXISTS env_check CASCADE")
	run("CREATE SCHEMA env_check")
	defer func() { _, _ = db.Exec(ctx, "DROP SCHEMA IF EXISTS env_check CASCADE") }()
	check := func(env string, want error) {
		t.Helper()
		t.Setenv("APP_ENV", env)
		if err := CheckEnvDB(ctx, db); !errors.Is(err, want) {
			t.Fatalf("APP_ENV=%q: %v, 바란 것 %v", env, err, want)
		}
	}
	// 빈 DB: 어느 서버든 켜진다
	check("", nil)
	check("dev", nil)
	// 운영 DB(옛 판이라 설정 표가 없는 때도): 개발 서버는 켜지지 않는다
	run("CREATE TABLE users(id BIGINT)")
	check("", nil)
	check("dev", errDevOnProdDB)
	run("CREATE TABLE app_settings(name TEXT PRIMARY KEY, enabled BOOLEAN NOT NULL, updated_by TEXT NOT NULL DEFAULT '')")
	check("", nil)
	check("dev", errDevOnProdDB)
	// 운영 서버는 표시를 남기지 않는다
	t.Setenv("APP_ENV", "")
	if err := MarkDevDB(ctx, db); err != nil {
		t.Fatal(err)
	}
	check("", nil)
	// 개발 DB: 운영 서버는 켜지지 않는다
	t.Setenv("APP_ENV", "dev")
	for range 2 { // 다시 켜도 같다
		if err := MarkDevDB(ctx, db); err != nil {
			t.Fatal(err)
		}
	}
	check("dev", nil)
	check("", errProdOnDevDB)
}
