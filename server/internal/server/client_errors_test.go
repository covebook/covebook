package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

const testStack = `#0      BookScreen._save (package:chaekjang/features/book/book_screen.dart:120:7)
#1      _InkResponseState.handleTap (package:flutter/src/material/ink_well.dart:1203:21)
#2      SyncService.push (package:chaekjang/services/sync.dart:88:3)
어린 왕자 감상문이 여기 섞였다
<asynchronous suspension>
#3      main (package:chaekjang/main.dart:50:3)`

// 스택은 코드 위치 줄만 남기고, 지문은 우리 코드의 맨 위 3줄로 만든다(줄 번호 #n과 메시지는 지문에 넣지 않는다)
func TestClientErrorStack(t *testing.T) {
	stack, key := clientErrorStack(testStack)
	if strings.Contains(stack, "어린 왕자") || strings.Contains(stack, "asynchronous") || strings.Count(stack, "\n") != 3 {
		t.Fatalf("코드 위치 줄만 남아야 함:\n%s", stack)
	}
	if len(key) != 3 || !strings.HasPrefix(key[0], "BookScreen._save") || !strings.HasPrefix(key[1], "SyncService.push") || !strings.HasPrefix(key[2], "main ") {
		t.Fatalf("지문 줄: %q", key)
	}
	a := clientErrorFingerprint("flutter", "StateError", key)
	// 앞에 다른 틀(프레임워크) 줄이 끼어 번호가 밀려도 같은 오류다
	_, shifted := clientErrorStack("#0      a (package:flutter/x.dart:1:1)\n" + strings.NewReplacer("#0 ", "#1 ", "#1 ", "#2 ", "#2 ", "#3 ", "#3 ", "#4 ").Replace(testStack))
	if b := clientErrorFingerprint("flutter", "StateError", shifted); a != b {
		t.Fatalf("번호가 밀리면 지문이 달라짐: %s %s", a, b)
	}
	if b := clientErrorFingerprint("flutter", "FormatException", key); a == b {
		t.Fatal("종류가 다르면 지문이 달라야 함")
	}
	// 우리 코드 줄이 없으면 맨 위 3줄
	if _, key = clientErrorStack("#0      a (dart:core/x.dart:1:1)\n#1      b (dart:core/y.dart:2:2)"); len(key) != 2 {
		t.Fatalf("우리 코드가 없을 때: %q", key)
	}
	// 20줄까지만
	if stack, _ = clientErrorStack(strings.Repeat("#0      a (package:chaekjang/x.dart:1:1)\n", 50)); strings.Count(stack, "\n") != clientErrorStackLines-1 {
		t.Fatalf("줄 수 %d", strings.Count(stack, "\n")+1)
	}
	if got := cut("가나다", 4); got != "가" {
		t.Fatalf("글자를 깨지 않고 자른다: %q", got)
	}
}

// 앱 오류 기록: 정해진 모양만 저장하고, 운영자는 같은 오류끼리 묶어 본다
func TestClientErrors(t *testing.T) {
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
	resetAdminLogin()
	t.Setenv("ADMIN_TOKEN", "admin-secret")
	if _, err = db.Exec(ctx, "DELETE FROM client_errors; DELETE FROM events"); err != nil {
		t.Fatal(err)
	}
	s := New(db)
	h := s.Handler()
	call := func(method, path, token string, admin bool, body any) (int, map[string]any) {
		var buf bytes.Buffer
		if body != nil {
			_ = json.NewEncoder(&buf).Encode(body)
		}
		req := httptest.NewRequest(method, path, &buf)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if admin {
			req.Header.Set("X-Admin-Token", "admin-secret")
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		out := map[string]any{}
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	account := func() (string, int64) {
		code, out := call("POST", "/auth/device", "", false, nil)
		if code != 201 {
			t.Fatalf("device %d", code)
		}
		return out["token"].(string), int64(out["userId"].(float64))
	}
	one := func(typ, msg, stack string) map[string]any {
		return map[string]any{"kind": "flutter", "type": typ, "message": msg, "stack": stack, "screen": "/book", "agoSec": 5}
	}
	send := func(token, app string, errs ...any) (int, map[string]any) {
		return call("POST", "/errors", token, false, map[string]any{"app": app, "os": "android 14", "errors": errs})
	}
	a, aID := account()
	b, _ := account()
	if code, _ := send("", "0.2.0+1", one("StateError", "x", testStack)); code != 401 {
		t.Fatalf("without login %d", code)
	}
	other := "#0      Shelf.build (package:chaekjang/features/shelf/shelf.dart:9:1)"
	// 같은 오류 둘(메시지가 달라도 한 묶음), 다른 오류 하나. 모양이 틀린 것(모르는 kind, 이상한 type, 범위 밖 시각)은 버린다
	code, out := send(a, "0.2.0+1",
		one("StateError", "Bad state: 1", testStack), one("StateError", strings.Repeat("가", 500), testStack), one("RangeError", "index 3", other),
		map[string]any{"kind": "web", "type": "X", "agoSec": 1}, map[string]any{"kind": "dart", "type": "제목이 든 글", "agoSec": 1},
		map[string]any{"kind": "dart", "type": "X", "agoSec": -1}, map[string]any{"kind": "dart", "type": "X", "agoSec": 8 * 24 * 3600})
	if code != 200 || out["saved"].(float64) != 3 {
		t.Fatalf("save %d %v", code, out)
	}
	// 버전·OS·화면 이름은 모양이 맞을 때만 남긴다
	if code, out = call("POST", "/errors", b, false, map[string]any{"app": "책 제목", "os": "windows 어쩌고", "errors": []any{
		map[string]any{"kind": "flutter", "type": "StateError", "message": "Bad state: 2", "stack": testStack, "screen": "/book/어린 왕자", "agoSec": 0}}}); code != 200 || out["saved"].(float64) != 1 {
		t.Fatalf("save b %d %v", code, out)
	}
	var msgLen int
	var stack, app, osName, screen string
	if err = db.QueryRow(ctx, "SELECT max(octet_length(message)) FROM client_errors WHERE user_id=$1", aID).Scan(&msgLen); err != nil || msgLen > clientErrorMessageMax {
		t.Fatalf("메시지 길이 %d %v", msgLen, err)
	}
	if err = db.QueryRow(ctx, "SELECT stack, app_version, os, screen FROM client_errors WHERE user_id<>$1", aID).Scan(&stack, &app, &osName, &screen); err != nil ||
		strings.Contains(stack, "어린 왕자") || app != "" || osName != "" || screen != "" {
		t.Fatalf("모양이 틀린 값이 저장됨: %q %q %q %q %v", stack, app, osName, screen, err)
	}
	big := make([]any, clientErrorsPerRequest+1)
	for i := range big {
		big[i] = one("StateError", "x", testStack)
	}
	if code, _ = send(a, "0.2.0+1", big...); code != 400 {
		t.Fatalf("too many %d", code)
	}
	if code, _ = call("GET", "/admin/errors", "", false, nil); code != 404 {
		t.Fatalf("admin without login %d", code)
	}
	if code, _ = call("GET", "/admin/errors?days=31", "", true, nil); code != 400 {
		t.Fatalf("days=31 %d", code)
	}
	// 화면을 연 사람 3명 중 2명이 오류를 겪었다
	c, _ := account()
	for _, tok := range []string{a, b, c} {
		call("POST", "/events", tok, false, map[string]any{"events": []any{map[string]any{"name": "/book", "agoSec": 1}}})
	}
	code, out = call("GET", "/admin/errors", "", true, nil)
	groups, _ := out["groups"].([]any)
	if code != 200 || out["total"].(float64) != 4 || out["users"].(float64) != 2 || out["activeUsers"].(float64) != 3 || len(groups) != 2 || len(out["daily"].([]any)) != 7 {
		t.Fatalf("admin errors %d %v", code, out)
	}
	// 겪은 사람이 많은 오류가 먼저
	first := groups[0].(map[string]any)
	if first["type"] != "StateError" || first["count"].(float64) != 3 || first["users"].(float64) != 2 || first["new"] != true ||
		len(first["versions"].([]any)) != 1 || first["versions"].([]any)[0] != "0.2.0+1" || first["screens"].([]any)[0] != "/book" ||
		!strings.Contains(first["stack"].(string), "BookScreen._save") {
		t.Fatalf("first group %v", first)
	}
	today := out["daily"].([]any)[6].(map[string]any)
	if today["count"].(float64) != 4 || today["users"].(float64) != 2 {
		t.Fatalf("today %v", today)
	}
	// 오류 하나를 자세히: 버전 · OS · 화면별 건수, 처음 나타난 버전, 최근 발생
	fp := first["fingerprint"].(string)
	if code, _ = call("GET", "/admin/errors/"+fp, "", false, nil); code != 404 {
		t.Fatalf("detail without login %d", code)
	}
	if code, _ = call("GET", "/admin/errors/none", "", true, nil); code != 404 {
		t.Fatalf("detail of unknown %d", code)
	}
	code, out = call("GET", "/admin/errors/"+fp+"?days=7", "", true, nil)
	vers, _ := out["versions"].([]any)
	recent, _ := out["recent"].([]any)
	if code != 200 || out["firstVersion"] != "0.2.0+1" || len(vers) != 2 || len(recent) != 3 {
		t.Fatalf("detail %d %v", code, out)
	}
	// b는 버전이 버려져 빈 이름으로 1건, a는 0.2.0+1로 2건(많은 것이 먼저)
	if v := vers[0].(map[string]any); v["name"] != "0.2.0+1" || v["count"].(float64) != 2 || v["users"].(float64) != 1 {
		t.Fatalf("detail versions %v", vers)
	}
	if h := recent[0].(map[string]any); h["userId"] == nil || h["at"] == nil {
		t.Fatalf("detail recent %v", recent)
	}
	// 하루 상한: 남는 자리만큼만 들어간다
	if _, err = db.Exec(ctx, "INSERT INTO client_errors(user_id,fingerprint,kind,type) SELECT $1,'x','dart','X' FROM generate_series(1,$2)", aID, clientErrorsPerDay-3-1); err != nil {
		t.Fatal(err)
	}
	if code, out = send(a, "0.2.0+1", one("StateError", "x", testStack), one("StateError", "x", testStack), one("StateError", "x", testStack)); code != 200 || out["saved"].(float64) != 1 {
		t.Fatalf("daily cap %d %v", code, out)
	}
	// 시각을 며칠 전으로 말해도 상한을 피하지 못한다(상한은 서버가 받은 시각으로 센다)
	old3 := one("StateError", "x", testStack)
	old3["agoSec"] = 3 * 24 * 3600
	if code, out = send(a, "0.2.0+1", old3, old3); code != 200 || out["saved"].(float64) != 0 {
		t.Fatalf("며칠 전 시각으로 상한을 넘김 %d %v", code, out)
	}
	// 상한이 찬 사람이 한꺼번에 보내도 넘지 않는다
	b2, b2ID := account()
	if _, err = db.Exec(ctx, "INSERT INTO client_errors(user_id,fingerprint,kind,type) SELECT $1,'y','dart','X' FROM generate_series(1,$2)", b2ID, clientErrorsPerDay-5); err != nil {
		t.Fatal(err)
	}
	done := make(chan struct{}, 8)
	for i := 0; i < 8; i++ {
		go func() {
			send(b2, "0.2.0+1", one("StateError", "x", testStack), one("StateError", "x", testStack), one("StateError", "x", testStack))
			done <- struct{}{}
		}()
	}
	for i := 0; i < 8; i++ {
		<-done
	}
	var rows int
	if err = db.QueryRow(ctx, "SELECT count(*) FROM client_errors WHERE user_id=$1", b2ID).Scan(&rows); err != nil || rows != clientErrorsPerDay {
		t.Fatalf("동시에 보내 상한을 넘김: %d %v", rows, err)
	}
	// 30일 지난 줄은 지운다. 계정을 지우면 같이 지워진다(ON DELETE CASCADE)
	if _, err = db.Exec(ctx, "UPDATE client_errors SET received_at = now() - interval '31 days' WHERE fingerprint='x'"); err != nil {
		t.Fatal(err)
	}
	clientErrorsCleaned.at = clientErrorsCleaned.at.AddDate(-1, 0, 0)
	s.clientErrorsCleanup(ctx)
	var old int
	if err = db.QueryRow(ctx, "SELECT count(*) FROM client_errors WHERE fingerprint='x'").Scan(&old); err != nil || old != 0 {
		t.Fatalf("오래된 줄이 남음 %d %v", old, err)
	}
}
