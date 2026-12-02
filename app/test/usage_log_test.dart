// 화면별 이용 기록: 보낼 수 있는 이름의 모양(서버 events.go의 eventName과 같다)과, 앱이 쓰는 화면 이름이 그 모양에 드는지
import 'dart:io';

import 'package:chaekjang/app/app_shell.dart' show usageTabNames;
import 'package:chaekjang/services/usage_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('정해진 모양의 화면 이름만 기록한다', () {
    for (final ok in ['/book', '/me/plans', '/bookmark/sentence', 'tab/shelf', ...usageTabNames]) {
      expect(usageNameOk(ok), isTrue, reason: ok);
    }
    for (final no in [null, '', '/', '/Book', '/book/어린 왕자', '/search?q=x', '/book/123', 'tab/shelf/x', '/a/b/c/d/e', 'book']) {
      expect(usageNameOk(no), isFalse, reason: '$no');
    }
  });

  test('앱의 화면 이름은 모두 기록할 수 있는 모양이다(내용이 섞인 이름이 없다)', () {
    final names = <String>{};
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final m in RegExp(r"RouteSettings\(name:\s*'([^']*)'").allMatches(f.readAsStringSync())) {
        names.add(m.group(1)!);
      }
    }
    expect(names, isNotEmpty);
    expect(names.where((n) => !usageNameOk(n)), isEmpty);
  });

  test('서버 없는 빌드에서는 아무것도 쌓지 않는다', () {
    UsageLog.instance.screen('/book'); // 타이머가 남으면 시험이 실패한다
  });
}
