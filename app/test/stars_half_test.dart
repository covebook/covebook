// 별점 반 개 단위(2026-12-02 사용자 '1개 단위로 되는 거 같은데 반개 단위로 설정할 수 있게 해줘')
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<List<num?>> pump(WidgetTester t, {num? start, bool half = true}) async {
    final got = <num?>[];
    num? value = start;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: StatefulBuilder(
            builder: (_, set) => Stars(
              value: value,
              half: half,
              onChange: (v) => set(() {
                value = v;
                got.add(v);
              }),
            ),
          ),
        ),
      ),
    ));
    return got;
  }

  // n번째 별 칸(48)의 왼쪽 · 오른쪽 반
  Offset at(WidgetTester t, int n, {required bool left}) {
    final row = t.getRect(find.byType(Stars));
    final cell = row.width / 5;
    return Offset(row.left + (n - 1) * cell + (left ? cell * 0.25 : cell * 0.75), row.center.dy);
  }

  testWidgets('왼쪽 반은 반 개, 오른쪽 반은 한 개, 같은 값을 다시 누르면 지운다', (t) async {
    final got = await pump(t);
    await t.tapAt(at(t, 4, left: true));
    await t.pump();
    await t.tapAt(at(t, 4, left: false));
    await t.pump();
    await t.tapAt(at(t, 1, left: true));
    await t.pump();
    await t.tapAt(at(t, 1, left: true));
    await t.pump();
    expect(got, [3.5, 4, 0.5, null]);
  });

  testWidgets('옆으로 끌면 손가락을 따라 바뀐다', (t) async {
    final got = await pump(t, start: 1);
    final g = await t.startGesture(at(t, 1, left: false));
    for (final p in [at(t, 2, left: true), at(t, 3, left: false), at(t, 5, left: true)]) {
      await g.moveTo(p);
      await t.pump();
    }
    await g.up();
    await t.pump();
    expect(got.last, 4.5);
    expect(got, isNot(contains(null)), reason: '끌기는 지우지 않는다');
  });

  testWidgets('보이기만: 3.5면 별 셋은 다 채우고 넷째는 반만, 화면 읽기는 한 줄', (t) async {
    final s = t.ensureSemantics();
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: Stars(value: 3.5)))));
    final clips = t.widgetList<ClipRect>(find.descendant(of: find.byType(Stars), matching: find.byType(ClipRect))).toList();
    expect(clips.length, 4, reason: '채운 별 3 + 반 별 1');
    final rects = [for (final c in clips) (c.clipper! as CustomClipper<Rect>).getClip(const Size(24, 24)).width];
    expect(rects, [24, 24, 24, 12]);
    expect(find.bySemanticsLabel('별점 3.5점'), findsOneWidget);
    s.dispose();
  });

  testWidgets('화면 읽기: 별마다 n점(누르면 n개), 위아래로 반 개씩', (t) async {
    final s = t.ensureSemantics();
    final got = await pump(t, start: 3);
    final star = t.getSemantics(find.bySemanticsLabel('별점 2점'));
    expect(star.value, '3점');
    expect(star.increasedValue, '3.5점');
    final owner = t.binding.pipelineOwner.semanticsOwner!;
    owner.performAction(star.id, SemanticsAction.increase);
    await t.pump();
    owner.performAction(t.getSemantics(find.bySemanticsLabel('별점 2점')).id, SemanticsAction.decrease);
    await t.pump();
    owner.performAction(t.getSemantics(find.bySemanticsLabel('별점 5점')).id, SemanticsAction.tap);
    await t.pump();
    expect(got, [3.5, 3, 5]);
    s.dispose();
  });

  testWidgets('half: false(공개 후기)면 한 개 단위', (t) async {
    final got = await pump(t, half: false);
    await t.tapAt(at(t, 3, left: true));
    await t.pump();
    expect(got, [3]);
  });
}
