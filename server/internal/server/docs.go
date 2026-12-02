package server

import "net/http"

// API 문서(/docs): site/openapi.yaml을 Swagger UI로 보여 준다. 명세는 /openapi.yaml로도 받는다.
//   - 저장소가 공개라 명세 자체는 숨길 것이 없다. 검색에는 안 잡히게 한다(noindex)
//   - Swagger UI는 버전을 못 박은 unpkg에서 받는다. 그 밖의 스크립트는 못 돌게 CSP로 막는다
//   - 화면에서 요청을 보내는 기능("Try it out")은 꺼 두었다(site/docs.js)
const docsCSP = "default-src 'none'; script-src 'self' https://unpkg.com; style-src https://unpkg.com 'unsafe-inline'; " +
	"img-src 'self' data:; font-src https://unpkg.com; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

func docsPage(name, contentType string) http.HandlerFunc {
	next := page(name, contentType)
	return func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Content-Security-Policy", docsCSP)
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Robots-Tag", "noindex")
		next(w, r)
	}
}
