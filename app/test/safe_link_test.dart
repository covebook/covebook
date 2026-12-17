import 'package:chaekjang/services/safe_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('웹 · 메일 · 스토어 주소만 앱 밖으로 연다', () {
    for (final ok in ['https://www.yes24.com/Product/Goods/1', ' http://www.yes24.com/1 ', 'mailto:a@b.c', 'market://details?id=x', 'itms-apps://apps.apple.com/app/id1']) {
      expect(safeLink(ok), isNotNull, reason: ok);
    }
    for (final bad in ['', 'intent://x#Intent;end', 'file:///data/data/x', 'content://x/1', 'javascript:alert(1)', 'chaekjang://auth/kakao?ticket=1', 'tel:112', 'https://', 'www.yes24.com', '::']) {
      expect(safeLink(bad), isNull, reason: bad);
    }
  });

  test('로그인 창은 구글 · 카카오 · 애플만', () {
    for (final ok in ['https://accounts.google.com/o/oauth2/v2/auth?x=1', 'https://kauth.kakao.com/oauth/authorize?x=1', 'https://appleid.apple.com/auth/authorize']) {
      expect(loginPage(ok), isNotNull, reason: ok);
    }
    for (final bad in ['http://accounts.google.com/', 'https://accounts.google.com.evil.test/', 'https://evil.test/accounts.google.com', 'https://accounts.google.com@evil.test/', 'https://a@accounts.google.com/', 'https://accounts.google.com:8443/', 'chaekjang://auth/kakao']) {
      expect(loginPage(bad), isNull, reason: bad);
    }
  });
}
