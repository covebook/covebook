// 푸시 설정(456): 켜기 전에는 Firebase를 건드리지 않고, 권한이 없거나 서버에 닿지 않으면 켜진 것처럼 보이지 않는다
import 'dart:async';

import 'package:chaekjang/features/settings/push_sheet.dart';
import 'package:chaekjang/services/push.dart';
import 'package:chaekjang/ui/kit.dart' show Toggle;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Port implements PushPort {
  final ids = StreamController<String>.broadcast(sync: true), taps = StreamController<PushTap>.broadcast(sync: true), come = StreamController<void>.broadcast(sync: true);
  final log = <String>[];
  PushTap? first;
  bool answers = true;
  @override
  Future<void> init() async => log.add('init');
  @override
  Stream<String> get registered => ids.stream;
  @override
  Future<void> register() async {
    log.add('register');
    if (answers) ids.add('fid-1234567');
  }

  @override
  Future<void> unregister() async => log.add('unregister');
  @override
  Future<PushTap?> openedBy() async => first;
  @override
  Stream<PushTap> get opened => taps.stream;
  @override
  Stream<void> get arrived => come.stream;
}

void main() {
  late _Port port;
  late Map<String, String> kv;
  late List<String> sent;
  late bool allow, cut;
  setUp(() => (port, kv, sent, allow, cut) = (_Port(), {}, [], true, false));
  Push make() => Push(
        port: port,
        configured: true,
        wait: const Duration(milliseconds: 50),
        platform: 'android',
        ask: () async => allow,
        read: (k) async => kv[k],
        write: (k, v) async => kv[k] = v,
        send: (m, p, b) async {
          if (cut) throw StateError('끊김');
          sent.add('$m $p ${b ?? ''}');
        },
      );

  test('켜지 않은 사람에게는 Firebase를 시작하지 않는다. 켜 둔 사람은 켤 때마다 기기를 다시 알린다', () async {
    await make().start(open: (_) {});
    expect(port.log, isEmpty);
    await make().set(service: true);
    sent.clear();
    port = _Port()..first = (id: 7, link: 'notices');
    final opened = <PushTap>[];
    var arrived = 0;
    await make().start(open: opened.add, arrived: () => arrived++);
    expect(sent, ['PUT /push/device {fid: fid-1234567, platform: android, service: true, news: false}', 'POST /push/opened {id: 7}']);
    port.taps.add((id: null, link: 'inquiry'));
    port.come.add(null);
    expect([for (final t in opened) t.link], ['notices', 'inquiry']);
    expect(arrived, 1);
  });

  test('권한을 거절했거나 서버에 닿지 않으면 켜지지 않는다. 모두 끄면 등록을 지운다', () async {
    final p = make();
    allow = false;
    expect(await p.set(service: true), isFalse);
    expect(p.on, isFalse);
    expect(port.log, isEmpty);
    expect(kv, isEmpty);
    allow = true;
    await p.set(news: true);
    cut = true;
    await expectLater(p.set(service: true), throwsStateError);
    expect((p.service, p.news), (false, true));
    cut = false;
    await p.set(news: false);
    expect((sent.last.trim(), port.log.last, p.on), ('DELETE /push/device', 'unregister', false));
    // 다시 켜면 다시 등록한다
    await p.set(service: true);
    expect(sent.last, contains('service: true'));
  });

  test('번호가 오지 않으면 켜진 것으로 치지 않는다. 늦게 와도 켜지 않은 것은 알리지 않고, 다시 켜면 된다', () async {
    final p = make();
    port.answers = false;
    await expectLater(p.set(service: true), throwsA(isA<TimeoutException>()));
    expect(p.on, isFalse);
    expect(kv, isEmpty);
    port.ids.add('fid-late-1');
    expect(sent, isEmpty);
    await p.set(service: true);
    expect(sent.single, contains('fid-late-1'));
  });

  test('켜는 사이 로그아웃하면 켜지지 않는다', () async {
    final p = make();
    port.answers = false;
    final going = p.set(service: true);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    port.ids.add('fid-1234567');
    await p.forget();
    expect(await going, isFalse);
    expect((p.on, kv.isEmpty), (false, true));
  });

  test('로그아웃하면 이 폰의 등록을 지운다. 눌러 온 값이 이상해도 멈추지 않는다', () async {
    final p = make();
    await p.set(service: true, news: true);
    await p.forget();
    expect((p.on, port.log.last), (false, 'unregister'));
    expect(pushTapOf({'m': 'x', 'link': 3}), (id: null, link: ''));
  });

  testWidgets('시트: 큰 글씨 · 작은 화면에서 두 스위치, 거절하면 까닭을 보인다', (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final p = make();
    await t.pumpWidget(MaterialApp(
      builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: const TextScaler.linear(1.6)), child: child!),
      home: Builder(builder: (c) => TextButton(onPressed: () => showPushSheet(c, push: p), child: const Text('열기'))),
    ));
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    allow = false;
    await t.tap(find.byType(Toggle).last);
    await t.pumpAndSettle();
    expect(find.text('알림 권한이 꺼져 있어요. 기기 설정에서 켜 주세요.'), findsOneWidget);
    allow = true;
    await t.tap(find.byType(Toggle).last);
    await t.pumpAndSettle();
    expect((p.news, pushRowValue(p)), (true, '소식'));
    expect(t.takeException(), isNull);
  });
}
