// 꾸미기 › 책 배치 › 배치: 세우기 | 눕히기 | 크기(2026-12-02 사용자 '세우기 눕히기 크기 이런식으로 3개로 나눠서 … 두께 크기 알맞는 단어').
// 크기는 앞뒤 표지가 가로 · 세로 함께('높이가 왜 필요해 … 좌우 상하가 표지쪽이랑 뒷면이 커져야지'): 값은 '가로 × 세로 mm'
import 'package:chaekjang/domain/geometry.dart' show shelfThickRange;
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/features/home/decorate_panel.dart';
import 'package:chaekjang/scene_config/spine_look.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget host(Widget child) => MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(360, 640)),
          child: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: child)),
        ),
      );

  Widget panel({required List<Pose> poses, required List<double> heights, List<double>? thicks, bool custom = false, VoidCallback? onReset}) => host(DecoratePanel(
        title: '데미안',
        pose: Pose.upright,
        lean: 0,
        canLean: (left: true, right: true),
        msg: null,
        spin: 0,
        spinMax: 30,
        spinRange: null,
        turn: 0,
        turnRange: (lo: 0, hi: 90),
        onTurn: (_) {},
        depth: (lo: -20.0, hi: 20.0, z: 0.0, back: 20.0),
        onPose: poses.add,
        onLean: (_) {},
        onSpin: (_) {},
        onDepth: (_) {},
        spine: SpineLook.color,
        onSpine: (_) {},
        onBinding: () {},
        size: (value: 200, custom: custom, aspect: 0.7),
        thick: (value: 40, custom: false, auto: 36.7),
        onSize: heights.add,
        onThick: (v) => thicks?.add(v),
        onSizeReset: onReset,
      ));

  testWidgets('세 칸 전환: 크기를 누르면 자세는 그대로 크기 · 두께만, 세우기로 돌아오면 돌리기 · 기대기', (t) async {
    final poses = <Pose>[], heights = <double>[];
    await t.pumpWidget(panel(poses: poses, heights: heights));
    for (final s in ['세우기', '눕히기', '크기', '돌리기', '앞뒤 위치']) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
    expect(find.text('두께'), findsNothing);

    await t.tap(find.text('크기'));
    await t.pump();
    expect(find.text('크기'), findsNWidgets(2)); // 전환 칸과 줄 이름
    expect(find.text('두께'), findsOneWidget);
    expect(find.text('140 × 200 mm'), findsOneWidget); // 앞뒤 표지 가로 × 세로
    expect(find.text('높이'), findsNothing);
    expect(find.text('40 mm'), findsOneWidget);
    expect(find.text('돌리기'), findsNothing);
    expect(find.text('기본'), findsNothing); // 기대기 칸도 숨긴다
    expect(find.text('원래 크기로'), findsNothing); // 고친 값이 없으면
    expect(poses, isEmpty); // 자세는 바꾸지 않는다

    await t.tap(find.text('세우기'));
    await t.pump();
    expect(find.text('돌리기'), findsOneWidget);
    expect(find.text('두께'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('두께 막대: 왼쪽 끝은 20mm, 기본값 눈금(37mm) 바로 옆에서는 눈금에 붙는다', (t) async {
    final thicks = <double>[];
    await t.pumpWidget(panel(poses: [], heights: [], thicks: thicks));
    await t.tap(find.text('크기'));
    await t.pump();
    final bar = t.getRect(find.bySemanticsLabel('두께').last);
    // 막대 안쪽 여백을 재서 mm → 화면 x로(손잡이 반지름만큼 들어가 있다)
    await t.tapAt(Offset(bar.left + 1, bar.center.dy));
    expect(thicks.last, 20);
    await t.tapAt(Offset(bar.right - 1, bar.center.dy));
    final hi = thicks.last;
    expect(hi, shelfThickRange.hi);
    // 왼쪽부터 조금씩 눌러 가면 36 · 38은 나오지 않고 37만 나온다
    thicks.clear();
    for (var x = bar.left; x < bar.right; x += 1) {
      await t.tapAt(Offset(x, bar.center.dy));
    }
    expect(thicks, contains(37));
    expect(thicks, isNot(contains(36)));
    expect(thicks, isNot(contains(38)));
    expect(thicks, containsAll([35, 39]));
  });

  testWidgets('고쳐 둔 크기면 크기 칸에 원래 크기로', (t) async {
    var reset = 0;
    await t.pumpWidget(panel(poses: [], heights: [], custom: true, onReset: () => reset++));
    await t.tap(find.text('크기'));
    await t.pump();
    await t.tap(find.text('원래 크기로'));
    expect(reset, 1);
  });
}
