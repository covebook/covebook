// 구독(플러스) 모양: 선반 · 벽 · 벽지 가운데 일부만 구독으로 쓴다(2026-12-02 '보고 예쁜 것을 유료로').
// 결제를 끈 빌드는 전부 무료, 켠 빌드에서 구독하지 않은 사람은 미리 보기만(저장되지 않는다), 구독이 끝나면 고른 값은 두고 기본 모양으로 보인다
import 'package:chaekjang/features/home/decorate_panel.dart';
import 'package:chaekjang/features/iap/plan_screen.dart' show plusBenefitText;
import 'package:chaekjang/gen/skin_lights.g.dart';
import 'package:chaekjang/scene_config/skin.dart';
import 'package:chaekjang/store/skin_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  planCopyTests();
  test('구독 모양 목록은 실제로 있는 모양이고, 기본 모양은 무료다', () {
    expect(plankSkins.keys, containsAll(paidPlanks));
    expect(frameSkins.keys, containsAll(paidFrames));
    expect(wallSkins.keys, containsAll(paidWalls));
    expect(skinPaid(defaultSkin), isFalse);
    // 묶음마다 무료가 하나는 남는다(구독하지 않아도 고를 것이 있다)
    expect(plankSkins.keys.toSet().difference(paidPlanks), isNotEmpty);
    expect(wallSkins.keys.toSet().difference(paidWalls), isNotEmpty);
    expect(frameSkins.entries.where((e) => e.value != null && !paidFrames.contains(e.key)), isNotEmpty);
  });

  test('구독이 끝났을 때 보이는 모양: 구독 부분만 기본으로, 고를 수 있는 조합이고 무료다', () {
    for (final key in skinLights.keys) {
      final c = SkinChoice.parse(key)!;
      final free = freeSkin(c);
      expect(skinPaid(free), isFalse, reason: key);
      expect(skinLights.containsKey(free.key), isTrue, reason: key);
      if (!skinPaid(c)) expect(free, c, reason: key);
    }
    // 무료로 고른 부분은 그대로 둔다
    expect(freeSkin(const SkinChoice(plank: 'walnut', frame: 'pine', wall: 'paper')), const SkinChoice(plank: 'pine', frame: 'pine', wall: 'paper'));
  });

  test('잠금: 결제를 끈 빌드는 전부 무료, 켠 빌드는 구독하지 않은 사람의 구독 모양만', () {
    const paid = SkinChoice(plank: 'oak', frame: 'white', wall: 'sage');
    expect(skinLocked(paid, on: false, plus: false), isFalse);
    expect(skinLocked(paid, on: true, plus: false), isTrue);
    expect(skinLocked(paid, on: true, plus: true), isFalse);
    expect(skinLocked(defaultSkin, on: true, plus: false), isFalse);
    expect(shownSkin(paid, on: true, plus: false), defaultSkin);
    expect(shownSkin(paid, on: true, plus: true), paid);
    expect(shownSkin(paid, on: false, plus: false), paid);
  });

  Widget host(Widget child, {double scale = 1}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: const Size(360, 640), textScaler: TextScaler.linear(scale)),
          child: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: child)),
        ),
      );

  testWidgets('잠기지 않았으면 표시도 안내도 없다(결제를 끈 빌드 · 구독한 사람)', (tester) async {
    await tester.pumpWidget(host(SkinSheet(tab: DecorateTab.wall, choice: defaultSkin, onPick: (_) {})));
    expect(find.text('플러스'), findsNothing);
    expect(find.text('플러스 보기'), findsNothing);
  });

  testWidgets('잠겼으면 구독 모양 칸에만 표시가 붙고, 눌러서 미리 볼 수 있다', (tester) async {
    final picked = <SkinChoice>[];
    await tester.pumpWidget(host(SkinSheet(tab: DecorateTab.wall, choice: defaultSkin, onPick: picked.add, paidLocked: true)));
    expect(tester.takeException(), isNull);
    expect(find.text('플러스'), findsNWidgets(paidWalls.length));
    expect(find.text('플러스 보기'), findsNothing); // 미리 보기 전에는 권하지 않는다
    await tester.tap(find.text(wallSkins['sage']!.name));
    expect(picked.single, defaultSkin.copyWith(wall: 'sage'));
    // 선반 탭: 선반 둘 + 벽 하나
    await tester.pumpWidget(host(SkinSheet(tab: DecorateTab.shelf, choice: defaultSkin, onPick: picked.add, paidLocked: true)));
    expect(find.text('플러스'), findsNWidgets(paidPlanks.length + paidFrames.length));
  });

  testWidgets('미리 보는 중이면 안내와 구독 화면으로 가는 단추가 있다. 큰 글씨에서도 넘치지 않는다', (tester) async {
    var opened = 0;
    for (final scale in [1.0, 2.0]) {
      await tester.pumpWidget(host(
        SkinSheet(tab: DecorateTab.wall, choice: defaultSkin.copyWith(wall: 'sage'), onPick: (_) {}, paidLocked: true, preview: true, onPlans: () => opened++),
        scale: scale,
      ));
      expect(tester.takeException(), isNull, reason: 'scale $scale');
      expect(find.textContaining('미리 보고 있어요'), findsOneWidget);
    }
    await tester.ensureVisible(find.text('플러스 보기'));
    await tester.tap(find.text('플러스 보기'));
    expect(opened, 1);
  });
}

// 결제 화면 첫 줄은 실제로 잠겨 있는 혜택만 적는다: 투명 위젯은 안드로이드에만 있다. 소리(ASMR)는 구독 전용이 없어 적지 않는다
void planCopyTests() {
  test('결제 화면 혜택 문구: 안드로이드만 투명 위젯을 적고, 없는 혜택은 적지 않는다', () {
    final android = plusBenefitText(android: true), ios = plusBenefitText(android: false);
    expect(android, contains('투명한 책장 위젯'));
    expect(ios, isNot(contains('위젯')));
    for (final t in [android, ios]) {
      expect(t, contains('유료 벽지와 선반 색'));
      expect(t, contains('구독하지 않아도 그대로 쓸 수 있어요'));
      expect(t, isNot(contains('소리')));
      expect(t, isNot(contains('ASMR')));
    }
  });
}
