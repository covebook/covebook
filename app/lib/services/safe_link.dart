// 앱 밖으로 여는 주소를 가린다(2026-12-18 보안 점검). 책 정보 · 안내에 담긴 주소는 서버와 책 검색 결과에서 오므로,
// 웹 · 메일 · 스토어가 아닌 주소(다른 앱을 여는 주소 · 파일)는 열지 않는다
library;

const _schemes = {'https', 'http', 'mailto', 'market', 'itms-apps'};

/// 앱 밖으로 열어도 되는 주소면 그 주소, 아니면 null
Uri? safeLink(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null || !_schemes.contains(u.scheme)) return null;
  if ((u.scheme == 'https' || u.scheme == 'http') && u.host.isEmpty) return null;
  return u;
}

const _loginHosts = {'accounts.google.com', 'kauth.kakao.com', 'appleid.apple.com'};

/// 서버가 준 로그인 창 주소가 정말 구글 · 카카오 · 애플인지. 아니면 null(가짜 로그인 창을 앱 안에 띄우지 않는다)
Uri? loginPage(String url) {
  final u = Uri.tryParse(url);
  return u != null && u.scheme == 'https' && u.userInfo.isEmpty && u.port == 443 && _loginHosts.contains(u.host) ? u : null;
}
