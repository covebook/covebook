// 키보드를 열어도 숨은 탭 · 덮인 탭이 받는 화면 값은 키보드가 없을 때와 꼭 같아야 한다(같으면 다시 만들거나 배치하지 않는다).
// 2026-12-06 사용자 '키보드 올라오는 것들 전부 렉, 드드득': 키보드에 덮여 0이 된 아래 안전 여백이 숨은 책장에 넘어가 키보드마다 책장을 다시 구웠다
import 'package:chaekjang/app/app_shell.dart' show withoutKeyboard;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('키보드 연 값을 숨은 탭 값으로 바꾸면 키보드 없는 값과 같다(아래 안전 여백은 시스템 막대 몫 그대로)', () {
    const bar = 24.0, keyboard = 300.0;
    const closed = MediaQueryData(
      size: Size(360, 800),
      padding: EdgeInsets.only(top: 32, bottom: bar),
      viewPadding: EdgeInsets.only(top: 32, bottom: bar),
    );
    // 엔진은 키보드가 열리면 padding = viewPadding − viewInsets(0 아래로는 안 감)로 준다
    final open = closed.copyWith(viewInsets: const EdgeInsets.only(bottom: keyboard), padding: const EdgeInsets.only(top: 32));
    expect(withoutKeyboard(open), closed);
    expect(withoutKeyboard(open).padding.bottom, bar);
    expect(withoutKeyboard(closed), closed);
    // 예전 값(removeViewInsets)은 아래 여백이 0이라 달랐다
    expect(open.removeViewInsets(removeBottom: true) == closed, isFalse);
  });
}
