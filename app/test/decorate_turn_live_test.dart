// 꾸미기 › 돌리기 막대: 끄는 동안 각도를 바로바로 알리고(책이 따라 돈다), 놓을 때 한 번만 저장한다(2026-12-17)
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/features/home/decorate_panel.dart';
import 'package:chaekjang/features/home/home_screen.dart' show ShelfPainter;
import 'package:chaekjang/scene_config/spine_look.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget host(String key, List<double?> live, List<double> saved) => MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(360, 640)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: DecoratePanel(
                bookKey: key,
                title: '책 $key',
                pose: Pose.upright,
                lean: 0,
                canLean: (left: true, right: true),
                msg: null,
                spin: 0,
                spinMax: 30,
                spinRange: null,
                turn: 0,
                turnRange: (lo: 0, hi: 90),
                onTurn: saved.add,
                onTurnLive: live.add,
                depth: (lo: -20.0, hi: 20.0, z: 0.0, back: 20.0),
                onPose: (_) {},
                onLean: (_) {},
                onSpin: (_) {},
                onDepth: (_) {},
                spine: SpineLook.color,
                onSpine: (_) {},
                onBinding: () {},
              ),
            ),
          ),
        ),
      );

  Finder bar() => find.bySemanticsLabel('돌리기');

  testWidgets('끄는 동안 각도가 이어서 오고, 저장은 놓을 때 한 번', (t) async {
    final live = <double?>[], saved = <double>[];
    await t.pumpWidget(host('a', live, saved));
    final box = t.getRect(bar().last);
    final g = await t.startGesture(Offset(box.left + 14, box.center.dy));
    for (var i = 0; i < 8; i++) {
      await g.moveBy(const Offset(12, 0));
      await t.pump();
    }
    expect(live.length, greaterThan(4));
    expect(live.whereType<double>().toList(), orderedEquals(live.whereType<double>().toList()..sort()));
    expect(saved, isEmpty);
    await g.up();
    await t.pump();
    expect(saved, [live.last]);
    expect(live, isNot(contains(null)));
  });

  testWidgets('끄던 중에 다른 책으로 바뀌면 미리 보기를 걷는다(저장하지 않는다)', (t) async {
    final live = <double?>[], saved = <double>[];
    await t.pumpWidget(host('a', live, saved));
    final box = t.getRect(bar().last);
    final g = await t.startGesture(Offset(box.left + 14, box.center.dy));
    for (var i = 0; i < 4; i++) {
      await g.moveBy(const Offset(12, 0));
      await t.pump();
    }
    await t.pumpWidget(host('b', live, saved));
    await t.pump();
    expect(live.last, isNull);
    await g.up();
    await t.pump();
    expect(saved, isEmpty);
  });

  // 끄는 동안 이어 고치는 그림에서 윗칸 책 발치가 번지지 않게, 아래 칸은 윗선반 판 위를 건드리지 않는다
  test('아래 칸이 그리는 자리에는 윗선반 판과 그 위가 없다', () {
    // 판: 뒤 모서리 y 10(좁다), 앞 모서리 y 14, 아래 끝 y 30
    final up = Path()..addPolygon(const [Offset(20, 10), Offset(80, 10), Offset(95, 14), Offset(95, 30), Offset(5, 30), Offset(5, 14)], true);
    final clip = ShelfPainter.rowClip(const Rect.fromLTRB(0, 4, 100, 200), up);
    expect(clip.contains(const Offset(50, 7)), isFalse); // 판 위: 윗칸 책 발치
    expect(clip.contains(const Offset(50, 20)), isFalse); // 판
    expect(clip.contains(const Offset(2, 20)), isTrue); // 판 옆(벽)
    expect(clip.contains(const Offset(50, 100)), isTrue); // 이 칸
    expect(ShelfPainter.rowClip(const Rect.fromLTRB(0, 4, 100, 200), null).contains(const Offset(50, 7)), isTrue); // 맨 윗칸은 위 끝부터
  });
}
