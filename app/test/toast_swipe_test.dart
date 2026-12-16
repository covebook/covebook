// 토스트 밀어서 없애기(2026-12-16 사용자 '되돌리기 이런 거 되는 거 우측이나 좌측으로 밀어서 없애게')
import 'package:chaekjang/ui/feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Finder get toast => find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().replaceAll('⁠', '') == '책장에서 뺐어요.');

void main() {
  late int undone;

  Future<void> open(WidgetTester t) async {
    undone = 0;
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => Center(
          child: TextButton(onPressed: () => showToast(c, '책장에서 뺐어요.', action: '되돌리기', onAction: () => undone++), child: const Text('빼기')),
        ),
      ),
    ));
    await t.tap(find.text('빼기'));
    await t.pump();
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(toast, findsOneWidget);
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  for (final (name, dx) in [('오른쪽', 320.0), ('왼쪽', -320.0)]) {
    testWidgets('$name으로 밀면 바로 사라지고 되돌리기는 하지 않는다', (t) async {
      await open(t);
      await t.drag(toast, Offset(dx, 0));
      await settle(t);
      expect(toast, findsNothing);
      expect(undone, 0);
    });
  }

  testWidgets('짧게 튕겨도 사라진다', (t) async {
    await open(t);
    await t.fling(toast, const Offset(60, 0), 1200);
    await settle(t);
    expect(toast, findsNothing);
  });

  testWidgets('조금만 밀면 제자리로 오고 되돌리기가 그대로 된다', (t) async {
    await open(t);
    final at = t.getTopLeft(toast);
    await t.timedDrag(toast, const Offset(60, 0), const Duration(milliseconds: 600));
    await settle(t);
    expect(toast, findsOneWidget);
    expect(t.getTopLeft(toast), at);
    await t.tap(find.text('되돌리기'));
    await settle(t);
    expect(undone, 1);
    expect(toast, findsNothing);
  });

  testWidgets('되돌리기를 빠르게 두 번 눌러도 한 번만 한다(2026-12-17 QA)', (t) async {
    await open(t);
    final at = t.getCenter(find.text('되돌리기'));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 60));
    await t.tapAt(at);
    await settle(t);
    expect(undone, 1);
  });

  testWidgets('잡고 있는 동안은 시간이 흘러도 사라지지 않는다', (t) async {
    await open(t);
    final g = await t.startGesture(t.getCenter(toast));
    await g.moveBy(const Offset(40, 0));
    for (var i = 0; i < 80; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(toast, findsOneWidget);
    await g.moveBy(const Offset(400, 0));
    await g.up();
    await settle(t);
    expect(toast, findsNothing);
  });
}
