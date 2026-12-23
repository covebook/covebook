package server

import (
	"bytes"
	"embed"
	"net/http"
	"path"
	"strings"
	"sync"
	"time"
)

// 앱 소개 홈페이지와 개인정보 처리방침(https://covebook.kodeploy.com/, /privacy).
// Google 브랜딩 인증은 홈페이지·처리방침이 우리 소유 도메인에 있어야 로그인 창에 '책장한켠'을 띄운다(2026-11-18).
// 계정 삭제 안내(/delete-account)는 Google Play의 계정 삭제 웹 링크에 넣는 주소다(이슈 #52). 앱 없이도 삭제를 요청할 길과
// 지우는 것·남는 것을 보여 준다. 내용은 처리방침의 '회원탈퇴' 항목과 같아야 하니 한쪽을 고치면 다른 쪽도 고친다
// 처리방침을 고치면 site/privacy.html을 고치고 '최종 수정' 줄을 바꾼다
//
// 관리자 페이지(/admin)는 admin.go가 따로 낸다(보안 헤더가 다르다)
//
// 검색 설정(2026-12-24): /robots.txt · /sitemap.xml · /llms.txt(AI 검색이 읽는 앱 소개). 공개 페이지를 새로 만들면 sitemap.xml에 더한다.
// 홈의 '자주 묻는 질문'을 고치면 머리말의 구조화 데이터(FAQPage)도 같이 고친다(TestSearchSettings가 본다).
// 실제 /robots.txt에는 Cloudflare가 AI 학습 로봇을 막는 줄을 앞에 덧붙인다. 개발 서버는 검색에 잡히지 않게 한다(guard.go의 secure)
//
//go:embed site/index.html site/story.html site/privacy.html site/delete-account.html site/admin.html site/icon.png site/docs.html site/docs.js site/openapi.yaml site/robots.txt site/sitemap.xml site/llms.txt site/img site/font site/media
var site embed.FS

func page(name, contentType string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		b, err := site.ReadFile("site/" + name)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", contentType)
		w.Header().Set("Cache-Control", "public, max-age=600")
		_, _ = w.Write(b)
	}
}

// 관리자 페이지 글꼴(site/font/, 라이선스는 site/font/OFL.txt). 내용이 바뀌면 파일 이름을 바꾸니 1년 동안 저장해 둬도 된다
func adminFont(w http.ResponseWriter, r *http.Request) {
	name := r.PathValue("name")
	if path.Ext(name) != ".woff2" || strings.ContainsAny(name, "/\\") {
		http.NotFound(w, r)
		return
	}
	b, err := site.ReadFile("site/font/" + name)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "font/woff2")
	w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	_, _ = w.Write(b)
}

// 홈페이지 그림(site/img/). 앱이 쓰는 그림을 그대로 옮긴 것: 로그인 화면 책장, 갈피 보드 하늘, 분위기 장면, 머리 아이콘.
// 앱 쪽 그림을 바꾸면 여기도 다시 복사한다
var siteImageTypes = map[string]string{".webp": "image/webp", ".png": "image/png", ".jpg": "image/jpeg"}

func siteImage(w http.ResponseWriter, r *http.Request) {
	name := r.PathValue("name")
	ct, ok := siteImageTypes[path.Ext(name)]
	if !ok || strings.ContainsAny(name, "/\\") {
		http.NotFound(w, r)
		return
	}
	b, err := site.ReadFile("site/img/" + name)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", ct)
	w.Header().Set("Cache-Control", "public, max-age=86400")
	_, _ = w.Write(b)
}

// 홈페이지 영상(site/media/, 소리 없는 H.264 · faststart). shelf-demo는 홈의 '책장 꾸미기' 시연, story-*는 /story가 쓴다
// (story-shelf는 스크롤로 앞뒤로 돌려 보여 주느라 키프레임이 6장마다 있다). 아이폰 Safari는 Range 요청(206)을 받아야 영상을 튼다.
// 주소가 고정이라 하루만 저장하게 하고, 바뀌었는지는 ETag로 확인한다
func siteMedia(name string) http.HandlerFunc {
	// 한 번만 읽어 둔다(Safari는 영상 하나에 Range 요청을 여러 번 보낸다)
	file := sync.OnceValue(func() mediaFile {
		b, err := site.ReadFile("site/media/" + name)
		if err != nil {
			return mediaFile{}
		}
		return mediaFile{body: b, tag: `"` + hash(string(b))[:16] + `"`}
	})
	return func(w http.ResponseWriter, r *http.Request) {
		v := file()
		if len(v.body) == 0 {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "video/mp4")
		w.Header().Set("Cache-Control", "public, max-age=86400")
		w.Header().Set("ETag", v.tag)
		http.ServeContent(w, r, name, time.Time{}, bytes.NewReader(v.body))
	}
}

type mediaFile struct {
	body []byte
	tag  string
}
