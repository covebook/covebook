// API 문서 화면(/docs): 같은 서버의 /openapi.yaml을 읽어 그린다. "Try it out"은 꺼 둔다(운영 서버에 실수로 요청을 보내지 않게)
window.ui = SwaggerUIBundle({
  url: '/openapi.yaml',
  dom_id: '#swagger-ui',
  deepLinking: true,
  docExpansion: 'none',
  supportedSubmitMethods: [],
});
