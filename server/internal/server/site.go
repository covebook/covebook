package server

import (
	"embed"
	"net/http"
	"path"
	"strings"
)

// 앱 소개 홈페이지와 개인정보 처리방침(https://covebook.kodeploy.com/, /privacy).
// Google 브랜딩 인증은 홈페이지·처리방침이 우리 소유 도메인에 있어야 로그인 창에 '책장한켠'을 띄운다(2026-11-18).
// 계정 삭제 안내(/delete-account)는 Google Play의 계정 삭제 웹 링크에 넣는 주소다(이슈 #52). 앱 없이도 삭제를 요청할 길과
// 지우는 것·남는 것을 보여 준다. 내용은 처리방침의 '회원탈퇴' 항목과 같아야 하니 한쪽을 고치면 다른 쪽도 고친다
// 처리방침을 고치면 site/privacy.html을 고치고 '최종 수정' 줄을 바꾼다
//
// 관리자 페이지(/admin)는 admin.go가 따로 낸다(보안 헤더가 다르다)
//
//go:embed site/index.html site/privacy.html site/delete-account.html site/admin.html site/icon.png site/docs.html site/docs.js site/openapi.yaml site/img site/font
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
