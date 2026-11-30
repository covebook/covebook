package server

import (
	"strings"
	"testing"
)

// 긴 감상(V19): 동기화 종류에 있고 책 연결이 필수, 본문은 빈 글로 바꿔 받는다
func TestEssayKind(t *testing.T) {
	var essay *kind
	for i := range kinds {
		if kinds[i].name == "essays" {
			essay = &kinds[i]
		}
	}
	if essay == nil || essay.table != "essays" {
		t.Fatalf("essays kind missing: %+v", kinds)
	}
	if kinds[len(kinds)-1].name != "essays" {
		t.Fatalf("essays must come after books (foreign key order)")
	}
	byJSON := map[string]field{}
	for _, f := range fields(*essay) {
		byJSON[f.json] = f
	}
	if f := byJSON["myBookId"]; !f.required || f.col != "my_book_id" {
		t.Fatalf("myBookId must be required: %+v", f)
	}
	if f := byJSON["title"]; f.required {
		t.Fatalf("title must be optional")
	}
	if v, err := parseField(nil, byJSON["body"]); err != nil || v != "" {
		t.Fatalf("missing body = empty text, got %v %v", v, err)
	}
	if sql := upsertSQL["essays"]; !strings.HasPrefix(sql, "INSERT INTO essays (user_id,id,my_book_id,title,body,photos,created_at,updated_at,rev,deleted_at)") {
		t.Fatalf("upsert %s", sql)
	}
}

// 책 태그 · 감상 사진(V21): 글자 목록과 [{fileId, ratio}]만 받고, 빈 목록은 NULL
func TestTagsAndEssayPhotos(t *testing.T) {
	field := func(kindName, json string) field {
		for _, k := range kinds {
			if k.name != kindName {
				continue
			}
			for _, f := range fields(k) {
				if f.json == json {
					return f
				}
			}
		}
		t.Fatalf("%s.%s missing", kindName, json)
		return field{}
	}
	tags := field("books", "tags")
	if v, err := parseField([]any{"소설", "다시 읽기"}, tags); err != nil || len(v.([]string)) != 2 {
		t.Fatalf("tags %v %v", v, err)
	}
	if v, err := parseField([]any{}, tags); err != nil || v != nil {
		t.Fatalf("empty tags = NULL, got %v %v", v, err)
	}
	for _, badTags := range []any{"소설", []any{""}, []any{" "}, []any{1}, []any{strings.Repeat("가", maxTagRunes+1)}} {
		if _, err := parseField(badTags, tags); err == nil {
			t.Fatalf("tags %v should fail", badTags)
		}
	}
	photos := field("essays", "photos")
	v, err := parseField([]any{map[string]any{"fileId": "essay_abc.jpg", "ratio": 1.5}, map[string]any{"fileId": "essay_def.png"}}, photos)
	if err != nil || v != `[{"fileId":"essay_abc.jpg","ratio":1.5},{"fileId":"essay_def.png"}]` {
		t.Fatalf("photos %v %v", v, err)
	}
	for _, badPhotos := range []any{map[string]any{}, []any{"a.jpg"}, []any{map[string]any{"fileId": "../x"}}, []any{map[string]any{"fileId": "a.jpg", "ratio": -1.0}}} {
		if _, err := parseField(badPhotos, photos); err == nil {
			t.Fatalf("photos %v should fail", badPhotos)
		}
	}
	if sql := upsertSQL["books"]; !strings.Contains(sql, "tags=EXCLUDED.tags") {
		t.Fatalf("books upsert %s", sql)
	}
}
