// 새해 책장 안내 창(423 · 424): 맨 위에 해를 새긴 예시 책장이 보이고, 작은 화면 · 큰 글씨에서도 넘치지 않고 단추를 누를 수 있다
import 'package:chaekjang/features/home/year_notice_dialog.dart';
import 'package:chaekjang/store/year_notice.dart';
import 'package:chaekjang/ui/alert.dart';
import 'package:chaekjang/ui/engraved_year.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (name, size, scale) in [('보통 폰', const Size(360, 800), 1.0), ('작은 폰 큰 글씨', const Size(320, 568), 1.6)]) {
    for (final n in const [YearNotice(year: 2026, kept: false, shelves: 1), YearNotice(year: 2026, kept: true, shelves: 1)]) {
      testWidgets('$name · ${n.id}: 2026이 새겨진 책장 그림과 단추', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        var went = false;
        await t.pumpWidget(MaterialApp(
          builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
          home: Builder(
            builder: (c) => TextButton(
              onPressed: () => appNotice(c, title: n.title, message: n.body, picture: YearShelfPicture(year: n.year), action: n.action == null ? null : AlertButton(n.action!, onPress: () => went = true)),
              child: const Text('열기'),
            ),
          ),
        ));
        await t.tap(find.text('열기'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        final year = find.byType(EngravedYear);
        expect(year, findsOneWidget);
        expect(t.widget<EngravedYear>(year).label, '2026');
        // 위에서부터 해 · 책장 · 제목
        final shelf = t.getRect(find.byType(Image)), title = t.getRect(find.text(n.title));
        expect(t.getRect(year).bottom, lessThanOrEqualTo(shelf.top));
        expect(shelf.bottom, lessThan(title.top));
        expect(shelf.center.dx, closeTo(size.width / 2, 0.5));
        await t.tap(find.text(n.action ?? '확인'));
        await t.pumpAndSettle();
        expect(find.text(n.title), findsNothing);
        expect(went, n.action != null);
      });
    }
  }
}
