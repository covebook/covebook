// 재생 카드(휴대폰 알림 · 잠금 화면). 안드로이드는 앱이 그린 알림(2026-12-16 사용자 시안: 시간 · '코스모스 · 빗소리' · 멈추기 · 끝내기),
// iOS는 휴대폰이 그리는 카드(2026-12-11 사용자 시안 '시간이랑 책 제목이랑 시작정지'):
// 큰 글자 = 읽는 책 제목, 작은 글자 = 읽은 시간 · 장면. 시간은 분까지(카드는 1분마다 고친다). 카드 그림은 장면마다 1:1 그림
import 'dart:convert';
import 'dart:io';

import 'package:chaekjang/services/ambient.dart' show nowPlayingText, nowReadingChanged, nowReadingExtras, scenes;
import 'package:flutter_test/flutter_test.dart';

void main() {
  const rain = '창가의 빗소리';

  test('읽는 중: 책 제목 · 몇 분째 읽는 중 · 장면', () {
    final t = nowPlayingText(book: '코스모스', scene: rain, reading: true, running: true, elapsedMs: 23 * 60000 + 12000);
    expect(t.title, '코스모스');
    expect(t.line, '23분째 읽는 중 · 창가의 빗소리');
  });

  test('한 시간이 넘으면 시간 · 분', () {
    final t = nowPlayingText(book: '코스모스', scene: rain, reading: true, running: true, elapsedMs: 65 * 60000);
    expect(t.line, '1시간 5분째 읽는 중 · 창가의 빗소리');
  });

  test('1분이 안 되면 방금 읽기 시작(초는 매초 고쳐야 해서 쓰지 않는다)', () {
    final t = nowPlayingText(book: '코스모스', scene: rain, reading: true, running: true, elapsedMs: 40000);
    expect(t.line, '방금 읽기 시작 · 창가의 빗소리');
  });

  test('멈추면 몇 분 읽고 멈춤', () {
    expect(nowPlayingText(book: '코스모스', scene: rain, reading: true, running: false, elapsedMs: 23 * 60000).line, '23분 읽고 멈춤 · 창가의 빗소리');
    expect(nowPlayingText(book: '코스모스', scene: rain, reading: true, running: false, elapsedMs: 5000).line, '읽기 멈춤 · 창가의 빗소리');
  });

  test('책 없이 읽으면 큰 글자가 장면 이름, 작은 글자는 시간만', () {
    final t = nowPlayingText(scene: '벽난로', reading: true, running: true, elapsedMs: 3 * 60000);
    expect(t.title, '벽난로');
    expect(t.line, '3분째 읽는 중');
  });

  test('읽지 않고 소리만 나면 장면 이름 · 앱 이름', () {
    final t = nowPlayingText(book: '코스모스', scene: rain, reading: false, running: false, elapsedMs: 0);
    expect(t.title, rain);
    expect(t.line, '책장한켠');
  });

  group('안드로이드 알림', () {
    Map<String, Object> x({String? book = '코스모스', bool reading = true, bool running = true, num ms = 1398000, int now = 10000000}) =>
        nowReadingExtras(book: book, sound: '빗소리', reading: reading, running: running, elapsedMs: ms, now: now);

    test('둘째 줄: 책 · 소리, 책 없이 읽으면 소리만, 읽지 않으면 앱 이름', () {
      expect(x()['sub'], '코스모스 · 빗소리');
      expect(x(book: null)['sub'], '빗소리');
      expect(x(reading: false, running: false, ms: 0)['sub'], '책장한켠');
    });

    test('알림 시계는 읽은 시간만큼 앞선 시각부터 센다', () {
      expect(x()['since'], 10000000 - 1398000);
      expect(x(running: false)['elapsed'], 1398000);
    });

    test('재는 동안 시간이 흐르기만 하면 다시 보내지 않고, 시계가 벌어지거나 멈추거나 책이 바뀌면 보낸다', () {
      expect(nowReadingChanged(x(), x(ms: 1398000 + 60000, now: 10060000)), isFalse);
      expect(nowReadingChanged(x(), x(ms: 1398000 + 40000, now: 10060000)), isTrue);
      expect(nowReadingChanged(x(), x(running: false)), isTrue);
      expect(nowReadingChanged(x(), x(book: '데미안')), isTrue);
      expect(nowReadingChanged(x(running: false), x(running: false, now: 10060000)), isFalse);
    });

    test('그리는 쪽이 앱이 넘기는 이름을 그대로 읽고, 단추가 앱과 이어져 있다', () {
      final card = File('android/app/src/main/kotlin/app/covebook/nowreading/NowReadingCard.kt').readAsStringSync();
      for (final key in x().keys) {
        expect(card, contains('"$key"'), reason: key);
      }
      expect(card, contains('sendCustomAction("end"'));
      expect(File('lib/services/ambient.dart').readAsStringSync(), contains("const _endAction = 'end'"));
      expect(File('android/app/src/main/AndroidManifest.xml').readAsStringSync(), contains('app.covebook.nowreading.NowReadingReceiver'));
      expect(File('android/app/src/main/kotlin/app/covebook/chaekjang/MainActivity.kt').readAsStringSync(), contains('AudioService.notificationMaker'));
      expect(File('third_party/audio_service/android/src/main/java/com/ryanheise/audioservice/AudioService.java').readAsStringSync(), contains('notificationMaker.make('));
    });
  });

  test('카드 단추 그림은 모두 출시 빌드가 지우지 않게 keep.xml에 있다(지워지면 알림이 안 떠 소리가 멈췄다, 2026-11-15)', () {
    final src = File('lib/services/ambient.dart').readAsStringSync();
    final keep = File('android/app/src/main/res/raw/keep.xml').readAsStringSync();
    final kept = RegExp(r'@drawable/([a-z_*]+)').allMatches(keep).map((m) => m.group(1)!).toList();
    final used = RegExp(r"'drawable/([a-z_]+)'").allMatches(src).map((m) => m.group(1)!).toSet();
    expect(used, contains('ic_card_end'));
    for (final name in used) {
      final ok = kept.any((k) => k.endsWith('*') ? name.startsWith(k.substring(0, k.length - 1)) : k == name);
      expect(ok, isTrue, reason: '$name 이 keep.xml에 없음');
      final file = File('android/app/src/main/res/drawable/$name.xml');
      if (!name.startsWith('audio_service_')) expect(file.existsSync(), isTrue, reason: '$name 그림 파일');
    }
  });

  test('장면마다 카드 그림(1:1)이 있고 출처 기록이 있다', () {
    final prov = jsonDecode(File('assets/scenes/posters.provenance.json').readAsStringSync()) as Map<String, dynamic>;
    final src = File('lib/services/ambient.dart').readAsStringSync();
    for (final s in scenes) {
      final m = RegExp("'${s.id}': 'assets/scenes/([a-z-]+-card\\.jpg)'").firstMatch(src);
      expect(m, isNotNull, reason: '${s.id} 카드 그림');
      final name = m!.group(1)!;
      expect(File('assets/scenes/$name').existsSync(), isTrue, reason: name);
      expect((prov[name] as Map<String, dynamic>)['size'], '720x720');
    }
  });
}
