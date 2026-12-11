// 앱 오류 기록(services/error_log.dart): 무엇을 보내고 무엇을 보내지 않는지, 같은 오류를 몇 번까지 보내는지
import 'dart:async';
import 'dart:io';

import 'package:chaekjang/services/error_log.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

StackTrace _stack(String top) => StackTrace.fromString('#0      $top (package:chaekjang/x.dart:1:1)\n<asynchronous suspension>\n#1      main (package:chaekjang/main.dart:2:2)\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final log = ErrorLog.instance;
  final sent = <Map<String, Object?>>[];

  setUp(() {
    // 기기 저장소(sqflite)가 없는 시험 환경: 저장은 조용히 실패하고 메모리의 줄만 쓴다
    log.resetForTest();
    sent.clear();
    log.enabledForTest = true;
    log.sendForTest = (body) async => sent.add(body);
  });
  tearDown(log.resetForTest);

  test('통신 오류와 서버가 준 오류는 보내지 않는다', () {
    expect(errorWorthSending('StateError', 'Bad state: No element'), isTrue);
    expect(errorWorthSending('_TypeError', "type 'Null' is not a subtype of type 'String'"), isTrue);
    for (final t in ['SocketException', 'HttpException', 'TimeoutException', 'HandshakeException', 'ClientException', 'ApiError']) {
      expect(errorWorthSending(t, 'x'), isFalse, reason: t);
    }
    expect(errorWorthSending('StateError', 'Bad state: 서버 응답 시간이 초과됐어요. 다시 시도해 주세요.'), isFalse);
    log.capture(const SocketException('Failed host lookup'), _stack('a'));
    log.capture(TimeoutException('t'), _stack('b'));
    expect(log.queueForTest, isEmpty);
  });

  test('OS 글은 종류와 버전만 남긴다(기기 이름을 넣지 않는다)', () {
    expect(errorOsLabel(android: true, raw: 'Android 16 (SDK 36) · samsung SM-S921N'), 'android 16');
    expect(errorOsLabel(android: false, raw: 'Version 17.5.1 (Build 21F90)'), 'ios 17.5.1');
    expect(errorOsLabel(android: true, raw: 'TP1A.220624.014'), '');
  });

  test('오류 하나: 종류, 300자까지의 메시지, 코드 위치 줄, 화면 이름을 담아 보낸다', () async {
    log.screen = '/book';
    log.capture(StateError('가' * 400), _stack('BookScreen.save'), kind: 'flutter');
    expect(log.queueForTest, hasLength(1));
    await log.flush();
    expect(sent, hasLength(1));
    final e = (sent.single['errors'] as List).single as Map;
    expect((e['kind'], e['type'], e['screen']), ('flutter', 'StateError', '/book'));
    expect((e['message'] as String).runes.length, 300);
    expect(e['stack'], '#0      BookScreen.save (package:chaekjang/x.dart:1:1)\n#1      main (package:chaekjang/main.dart:2:2)');
    expect(e['agoSec'], inInclusiveRange(0, 5));
    expect(log.queueForTest, isEmpty, reason: '보낸 것은 줄에서 뺀다');
  });

  test('내용이 섞인 화면 이름은 보내지 않는다', () async {
    log.screen = '/book/어린 왕자';
    log.capture(StateError('x'), _stack('a'));
    await log.flush();
    expect(((sent.single['errors'] as List).single as Map).containsKey('screen'), isFalse);
  });

  test('같은 오류는 3번까지, 모두 합쳐 30번까지만 줄에 넣는다', () async {
    for (var i = 0; i < 10; i++) {
      log.capture(StateError('x$i'), _stack('same'));
    }
    expect(log.queueForTest, hasLength(3), reason: '메시지가 달라도 종류와 맨 위 위치가 같으면 같은 오류다');
    await log.flush();
    for (var i = 0; i < 40; i++) {
      log.capture(StateError('x'), _stack('f$i'));
      if (i % 5 == 4) await log.flush();
    }
    final all = [for (final b in sent) ...(b['errors'] as List)];
    expect(all, hasLength(30));
  });

  test('보내지 못하면 줄에 둔다. 다음에 다시 보낸다', () async {
    log.sendForTest = (_) async => throw const SocketException('offline');
    log.capture(StateError('x'), _stack('a'));
    await log.flush();
    expect(log.queueForTest, hasLength(1));
    log.sendForTest = (body) async => sent.add(body);
    await log.flush();
    expect((sent.length, log.queueForTest.length), (1, 0));
  });

  test('한 번에 10개씩 보낸다(서버 상한)', () async {
    for (var i = 0; i < 14; i++) {
      log.capture(StateError('x'), _stack('g$i'));
    }
    await log.flush();
    expect((sent.single['errors'] as List), hasLength(10));
    expect(log.queueForTest, hasLength(4));
  });

  test('네이티브 쪽 오류 종류 이름이 이상해도 보낸다', () {
    log.capture(PlatformException(code: 'x'), _stack('p'), kind: 'platform');
    expect(log.queueForTest.single['type'], 'PlatformException');
  });

  test('꺼져 있으면(서버 없는 빌드, 개발 빌드) 아무것도 쌓지 않는다', () {
    log.enabledForTest = false;
    log.capture(StateError('x'), _stack('a'));
    expect(log.queueForTest, isEmpty);
  });
}
