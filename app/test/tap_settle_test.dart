// 빨리 두 번 누른 둘째 누르기가 바뀐 화면의 단추에 닿지 않는다(2026-12-17 QA 민혁: ■ 두 번 → 스토어, '기록하기' 두 번 → 달력, 꾸미기 '완료' 두 번 → 내 정보)
import 'package:chaekjang/ui/tap_settle.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  var now = Duration.zero;
  final real = TapSettle.clock;
  setUp(() {
    now = const Duration(seconds: 10);
    TapSettle.clock = () => now;
    TapSettle.reset();
  });
  tearDown(() {
    TapSettle.clock = real;
    TapSettle.reset();
  });
  Future<void> pass(WidgetTester t, int ms) async {
    now += Duration(milliseconds: ms);
    await t.pump(Duration(milliseconds: ms));
  }

  testWidgets('화면이 닫힌 바로 뒤 같은 자리 누르기는 밑의 단추에 닿지 않고, 떨어진 자리와 조금 뒤에는 바로 눌린다', (t) async {
    var under = 0, far = 0;
    await t.pumpWidget(MaterialApp(
      navigatorObservers: [TapSettleObserver()],
      builder: (_, child) => TapSettleGuard(child: child!),
      home: Builder(
        builder: (context) => Scaffold(
          body: Stack(children: [
            Positioned(left: 100, top: 100, width: 120, height: 60, child: TextButton(onPressed: () => under++, child: const Text('밑'))),
            Positioned(left: 500, top: 400, width: 120, height: 60, child: TextButton(onPressed: () => far++, child: const Text('먼 곳'))),
          ]),
        ),
      ),
    ));
    final nav = t.state<NavigatorState>(find.byType(Navigator));
    nav.push(PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => Stack(children: [
        Positioned(left: 100, top: 100, width: 120, height: 60, child: TextButton(onPressed: nav.pop, child: const Text('정지'))),
      ]),
    ));
    await pass(t, 10);
    await pass(t, 1000);
    const at = Offset(160, 130), away = Offset(560, 430);
    await t.tapAt(at); // 정지: 닫힌다
    await pass(t, 16);
    expect(find.text('정지'), findsNothing);
    for (var i = 0; i < 5; i++) {
      await t.tapAt(at); // 계속 두드려도(모두 600ms) 밑의 단추는 눌리지 않는다
      await pass(t, 120);
    }
    expect(under, 0);
    await t.tapAt(away);
    expect(far, 1, reason: '떨어진 자리는 바로');
    await pass(t, 400);
    await t.tapAt(at);
    expect(under, 1, reason: '쉬었다 누르면 눌린다');
    await t.tapAt(at);
    expect(under, 2, reason: '화면이 바뀌지 않았으면 빠르게 이어 눌러도 다 받는다');
  });

  testWidgets('한 화면 안에서 단추가 갈려도(꾸미기 · 알림) 막는다', (t) async {
    var edit = false, inner = 0;
    await t.pumpWidget(MaterialApp(
      builder: (_, child) => TapSettleGuard(child: child!),
      home: StatefulBuilder(
        builder: (context, set) => Center(
          child: edit
              ? TextButton(onPressed: () => inner++, child: const Text('벽지'))
              : TextButton(
                  onPressed: () {
                    set(() => edit = true);
                    TapSettle.changed();
                  },
                  child: const Text('꾸미기'),
                ),
        ),
      ),
    ));
    await t.tap(find.text('꾸미기'));
    await pass(t, 16);
    await t.tap(find.text('벽지'), warnIfMissed: false);
    expect(inner, 0);
    await pass(t, 400);
    await t.tap(find.text('벽지'));
    expect(inner, 1);
  });
}
