// 소리 없이 읽는 동안의 안드로이드 알림(2026-12-16): 값 이름과 단추가 네이티브와 이어져 있는지
import 'dart:io';

import 'package:chaekjang/services/ambient.dart' show nowReadingChanged;
import 'package:chaekjang/services/quiet_card.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, Object> x({String? book = '코스모스', String? cover = '/c.jpg', bool running = true, num ms = 60000, int now = 1000000}) => quietCardData(book: book, cover: cover, running: running, elapsedMs: ms, now: now);

  test('둘째 줄은 책 제목(소리 이름 없이), 책 없이 읽으면 책 없이 읽기', () {
    expect(x()['sub'], '코스모스');
    expect(x(book: null, cover: null)['sub'], '책 없이 읽기');
    expect(x(cover: null).containsKey('cover'), isFalse);
  });

  test('시간이 흐르기만 하면 다시 보내지 않는다', () {
    expect(nowReadingChanged(x(), x(ms: 120000, now: 1060000)), isFalse);
    expect(nowReadingChanged(x(), x(running: false)), isTrue);
  });

  test('네이티브가 같은 이름을 읽고 단추 · 채널이 이어져 있다', () {
    const dir = 'android/app/src/main/kotlin/app/covebook';
    final quiet = File('$dir/nowreading/NowReadingQuiet.kt').readAsStringSync();
    for (final k in x().keys.where((k) => k != 'reading')) {
      expect(quiet, contains('"$k"'), reason: k);
    }
    expect(quiet, contains('"app.covebook/now_reading"'));
    expect(File('$dir/chaekjang/MainActivity.kt').readAsStringSync(), contains('NowReadingQuiet.register'));
    // 소리 서비스와 같은 알림 채널(휴대폰 설정에서 하나로 보인다)
    final id = RegExp(r'CHANNEL = "([^"]+)"').firstMatch(quiet)!.group(1)!;
    expect(File('lib/services/ambient.dart').readAsStringSync(), contains("androidNotificationChannelId: '$id'"));
  });
}
