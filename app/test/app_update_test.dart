// 업데이트 알리기(452 · 453 · 454 · 455): 스토어에 받을 새 버전이 있을 때만, 안내는 한 번 · 권유는 몇 번까지 · 강제는 막는 화면
import 'package:chaekjang/features/home/update_notice.dart';
import 'package:chaekjang/services/app_update.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

UpdateInfo info(String version, {String min = '', String recommend = '', String message = ''}) => (version: version, min: min, recommend: recommend, message: message);

void main() {
  test('버전 비교: 숫자로 견주고, 같거나 옛것이거나 버전 글이 아니면 새것이 아니다', () {
    expect(isNewer('0.2.10', '0.2.9'), isTrue);
    expect(isNewer('1.0.0', '0.9.9'), isTrue);
    expect(isNewer('0.2.5', '0.2.5'), isFalse);
    // TestFlight · 내부 테스트는 스토어보다 앞선다
    expect(isNewer('0.2.4', '0.2.5'), isFalse);
    expect(isNewer('', '0.2.5'), isFalse);
    expect(isNewer('1038777', '0.2.5'), isFalse);
  });

  test('단계: 받을 수 있는 버전일 때만 권유 · 강제한다', () {
    UpdateLevel at(UpdateInfo i) => updateLevel(i, '0.2.5');
    expect(at(info('0.2.6')), UpdateLevel.notice);
    expect(at(info('0.2.6', recommend: '0.2.6')), UpdateLevel.recommend);
    expect(at(info('0.2.6', min: '0.2.5', recommend: '0.2.5')), UpdateLevel.notice);
    expect(at(info('0.2.7', min: '0.2.6', recommend: '0.2.7')), UpdateLevel.force);
    // 스토어에 새 버전이 없거나 모르면 막지 않는다
    expect(at(info('0.2.5', min: '0.2.6')), UpdateLevel.none);
    expect(at(info('', min: '9.9.9')), UpdateLevel.none);
    expect(at(info('0.2.6', min: '9.9.9')), UpdateLevel.notice);
    // 옛 서버의 답
    expect(updateInfoOf({'version': '0.2.6'}), info('0.2.6'));
    expect(updateInfoOf('x'), info(''));
  });

  late UpdateInfo answer;
  late bool cut;
  late int asked;
  late DateTime now;
  late Map<String, String> kv;
  setUp(() => (answer, cut, asked, now, kv) = (info(''), false, 0, DateTime(2026, 12, 25), {}));
  AppUpdate make() => AppUpdate(
        fetch: () async {
          asked++;
          if (cut) throw StateError('끊김');
          return answer;
        },
        current: () async => '0.2.5',
        now: () => now,
        read: (k) async => kv[k],
        write: (k, v) async => kv[k] = v,
      );

  test('여섯 시간에 한 번 묻는다. 실패했거나 서버가 아직 모르면 다음에 다시 묻는다', () async {
    final u = make();
    cut = true;
    await u.check();
    cut = false;
    await u.check();
    answer = info('0.2.6');
    await u.check();
    expect((asked, u.version), (3, '0.2.6'));
    await u.check();
    expect(asked, 3);
    now = now.add(const Duration(hours: 6));
    await u.check();
    expect(asked, 4);
  });

  test('권유: 일주일 간격으로 세 번까지, 권유 버전이 오르면 다시 센다', () async {
    final u = make();
    answer = info('0.2.7', recommend: '0.2.6');
    var shown = 0;
    for (var day = 0; day < 40; day++) {
      await u.check();
      final v = await u.due();
      if (v != null) {
        shown++;
        await u.markShown(v);
      }
      now = now.add(const Duration(days: 1));
    }
    expect(shown, recommendMax);
    answer = info('0.2.7', recommend: '0.2.7');
    await u.check();
    expect(await u.due(), '0.2.7');
    // 권유를 거두면 이미 알린 버전을 안내로 또 띄우지 않는다
    answer = info('0.2.7');
    now = now.add(const Duration(days: 1));
    await u.check();
    expect((u.level, await u.due()), (UpdateLevel.notice, null));
  });

  late BuildContext c;
  Future<void> open(WidgetTester t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: const TextScaler.linear(1.6)), child: child!),
      home: Builder(builder: (x) {
        c = x;
        return const Text('책장');
      }),
    ));
  }

  testWidgets('안내 창은 버전마다 한 번, 닫을 수 있고, 책장을 쓰는 중이면 띄우지 않는다', (t) async {
    await open(t);
    answer = info('0.2.6');
    final u = make();
    expect(await offerUpdate(c, free: () => false, update: u), isFalse);
    expect(kv, isEmpty);
    final done = offerUpdate(c, free: () => true, update: u);
    await t.pumpAndSettle();
    expect(find.text('새 버전이 나왔어요'), findsOneWidget);
    expect(find.textContaining('0.2.6'), findsOneWidget);
    expect(find.text('업데이트'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.text('닫기'));
    await t.pumpAndSettle();
    expect(await done, isTrue);
    expect(await offerUpdate(c, free: () => true, update: u), isFalse);
    expect(find.text('새 버전이 나왔어요'), findsNothing);
  });

  testWidgets('권유 창: 운영자가 적은 까닭을 보이고 나중에로 닫는다', (t) async {
    await open(t);
    answer = info('0.2.6', recommend: '0.2.6', message: '동기화가 더 빨라졌어요.');
    final done = offerUpdate(c, free: () => true, update: make());
    await t.pumpAndSettle();
    expect(find.text('업데이트를 권해요'), findsOneWidget);
    expect(find.textContaining('동기화가 더 빨라졌어요.'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.text('나중에'));
    await t.pumpAndSettle();
    expect(await done, isTrue);
  });

  testWidgets('강제 화면: 뒤로 닫히지 않고, 운영자가 풀면 스스로 닫힌다', (t) async {
    await open(t);
    answer = info('0.2.6', min: '0.2.6', message: '저장 방식이 바뀌었어요.');
    final u = make();
    // 책이 없는 사람(free false)도 막는다
    final done = offerUpdate(c, free: () => false, gate: () => true, update: u);
    await t.pumpAndSettle();
    expect(find.text('업데이트하고 이어서 써 주세요'), findsOneWidget);
    expect(find.text('저장 방식이 바뀌었어요.'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('업데이트하고 이어서 써 주세요'), findsOneWidget);
    answer = info('0.2.6');
    await u.check();
    await t.pumpAndSettle();
    expect(find.text('책장'), findsOneWidget);
    expect(await done, isTrue);
  });

  testWidgets('강제 화면: 서버에 닿지 않으면 연다', (t) async {
    await open(t);
    answer = info('0.2.6', min: '0.2.6');
    final u = make();
    final done = offerUpdate(c, free: () => true, update: u);
    await t.pumpAndSettle();
    cut = true;
    await u.check();
    await t.pumpAndSettle();
    expect(find.text('책장'), findsOneWidget);
    expect(await done, isTrue);
  });
}
