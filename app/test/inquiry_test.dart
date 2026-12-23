// 앱 안 문의(2026-11-30): 답장 이메일 모양 · 하루 한도 오류 판정
import 'package:chaekjang/services/api_error.dart';
import 'package:chaekjang/services/inquiry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('답장 이메일은 주소 모양만(이름 붙은 주소 · 빈칸 · @ 없음은 아님)', () {
    expect(looksLikeEmail(' reader@example.com '), isTrue);
    for (final bad in ['reader', 'reader@', '@example.com', 'a b@example.com', 'Name <a@b.com>', 'a@b']) {
      expect(looksLikeEmail(bad), isFalse, reason: bad);
    }
  });

  test('하루 한도는 서버 오류 코드 inquiry_limit로 안다', () {
    expect(isInquiryLimit(ApiError(429, 'inquiry_limit', '문의는 하루 3개까지')), isTrue);
    expect(isInquiryLimit(ApiError(429, 'too_many', 'x')), isFalse);
    expect(isInquiryLimit(StateError('x')), isFalse);
  });

  test('문의 종류는 서버와 같은 다섯 가지', () {
    expect([for (final k in inquiryKinds) k.id], ['bug', 'idea', 'account', 'payment', 'other']);
  });
}
