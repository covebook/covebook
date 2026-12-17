// 큰 글씨 · 작은 화면(2026-12-17 QA 영숙): 그래프 눈금 · 달력 숫자 · 갈피 카드 날짜 · 꾸미기 되돌리기가 잘리거나 좁지 않은지
import 'dart:io';

import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/features/bookmark/bookmark_card.dart';
import 'package:chaekjang/features/home/decorate_panel.dart';
import 'package:chaekjang/features/stats/chart_data.dart';
import 'package:chaekjang/features/stats/stats_widgets.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_test/flutter_test.dart';

Future<void> show(WidgetTester t, Widget child, {double text = 1, double width = 320}) async {
  t.view.physicalSize = const Size(360, 640) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    key: UniqueKey(),
    builder: (context, c) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)), child: c!),
    home: Scaffold(body: SingleChildScrollView(child: Align(alignment: Alignment.topCenter, child: SizedBox(width: width, child: child)))),
  ));
  await t.pump();
}

/// 보이는 글자가 한 글자도 잘리거나 줄이 넘치지 않는다
void expectWhole(WidgetTester t, String why) {
  for (final p in t.renderObjectList<RenderParagraph>(find.byType(RichText))) {
    expect(p.didExceedMaxLines, isFalse, reason: "$why '${p.text.toPlainText()}' 줄이 잘림");
    expect(p.size.height, greaterThanOrEqualTo(p.getMaxIntrinsicHeight(p.size.width) - 0.5), reason: "$why '${p.text.toPlainText()}' 아래가 잘림");
  }
}

void main() {
  testWidgets('날짜별 그래프: 날짜는 한 줄로 온전히, 눈금끼리 겹치지 않는다', (t) async {
    for (final text in [1.0, 1.5, 2.0]) {
      await show(t, ReadingChart(bars: [for (var i = 1; i <= 31; i++) Bar('$i', i, i == 7 ? 130 * 60000 : 0)], selected: null, unit: '일', onSelect: (_) {}), text: text);
      final shown = [for (final e in t.widgetList<Text>(find.byType(Text))) e.data!];
      expect(shown, containsAll(['1', '31', '0', '1시간', '2시간']), reason: '$text배');
      if (text == 1) expect(shown, containsAll(['5', '10', '15', '20', '25']));
      expectWhole(t, '$text배');
      final boxes = [for (final e in find.byType(Text).evaluate()) t.getRect(find.byWidget(e.widget))];
      for (final s in shown) {
        expect(t.getSize(find.text(s).first).height, lessThan(t.getSize(find.text('0')).height * 1.5), reason: '$text배 $s 한 줄');
      }
      final days = [for (final (i, s) in shown.indexed) if (int.tryParse(s) != null && s != '0') boxes[i]]..sort((a, b) => a.center.dx.compareTo(b.center.dx));
      final wide = [for (final r in days) r.center.dx];
      for (var i = 1; i < wide.length; i++) {
        expect(wide[i] - wide[i - 1], greaterThan(14 * text), reason: '$text배 날짜 사이');
      }
    }
  });

  testWidgets('작은 막대 그래프 이름과 달력 날짜도 큰 글씨에서 잘리지 않는다', (t) async {
    for (final text in [1.0, 1.5, 2.0]) {
      await show(
        t,
        MiniBars(
          title: '한 번에 읽은 시간',
          bars: const [MiniBar('a', '5분 이하', 1), MiniBar('b', '5~15분', 2), MiniBar('c', '15~30분', 1), MiniBar('d', '30분~1시간', 4), MiniBar('e', '1시간 이상', 1)],
          labels: const [(0, '5분 이하'), (1, '5~15분'), (2, '15~30분'), (3, '30분~1시간'), (4, '1시간 이상')],
          labelLines: 2,
          emptyText: '',
          valueText: (b) => '${b.value}회',
        ),
        text: text,
      );
      for (final p in t.renderObjectList<RenderParagraph>(find.byType(RichText))) {
        expect(p.didExceedMaxLines, isFalse, reason: '$text배 ${p.text.toPlainText()}');
      }
      expect(t.takeException(), isNull);
      await show(t, ReadingCalendar(lib: Library(), y: 2026, m: 12, days: const {}, selected: '2026-12-17', today: '2026-12-17', onSelect: (_) {}), text: text);
      expectWhole(t, '달력 $text배');
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('갈피 카드: 저자가 길어도 날짜는 끝까지 보인다', (t) async {
    for (final text in [1.0, 1.5, 2.0]) {
      await show(t, const BookmarkCard(compact: true, seed: 'b1', width: 320, data: BookmarkCardData(text: '마음으로 보아야 잘 보여.', title: '어린 왕자', author: '앙투안 드 생텍쥐페리', date: '12월 11일')), text: text);
      final p = t.renderObjectList<RenderParagraph>(find.byType(RichText)).firstWhere((p) => p.text.toPlainText(includeSemanticsLabels: false).replaceAll('⁠', '').contains('12월 11일'));
      expect(p.didExceedMaxLines, isFalse, reason: '$text배');
    }
  });

  testWidgets('꾸미기 맨 위 줄: 실제 글꼴로 어느 폭 · 글자 크기에서도 탭 이름이 한 줄이다(360 화면에서 책 배 / 치로 접혔다)', (t) async {
    await t.runAsync(() async {
      for (final (family, file) in [('PretendardRegular', 'Pretendard-Regular'), ('PretendardSemiBold', 'Pretendard-SemiBold')]) {
        await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File('assets/fonts/$file.otf').readAsBytesSync())))).load();
      }
    });
    // 화면 폭 320 · 360 · 375 · 393 · 412에서 양옆 24를 뺀 폭
    for (final width in [272.0, 312.0, 327.0, 345.0, 364.0]) {
      for (final text in [1.0, 1.15, 1.3, 2.0]) {
        for (final tab in DecorateTab.values) {
          await show(t, DecorateBar(tab: tab, onTab: (_) {}, canUndo: true, onUndo: () {}, onDone: () {}), text: text, width: width);
          expect(t.takeException(), isNull, reason: '$width · $text배');
          for (final name in ['책 배치', '선반', '벽지', '완료']) {
            final p = t.renderObject<RenderParagraph>(find.descendant(of: find.text(name), matching: find.byType(RichText)));
            expect(p.size.height, lessThan(p.getMaxIntrinsicHeight(1000) * 1.2), reason: '$width · $text배 $name');
          }
        }
      }
    }
    // 가장 흔한 360 화면 · 보통 글씨에서는 '되돌리기' 글자가 남는다
    await show(t, DecorateBar(tab: DecorateTab.books, onTab: (_) {}, canUndo: true, onUndo: () {}, onDone: () {}), width: 312);
    expect(find.text('되돌리기'), findsOneWidget);
  });

  testWidgets('꾸미기 되돌리기 · 완료: 그림만 남아도 누르는 폭이 넉넉하다', (t) async {
    var undo = 0, done = 0;
    await show(t, DecorateBar(tab: DecorateTab.books, onTab: (_) {}, canUndo: true, onUndo: () => undo++, onDone: () => done++), text: 1.5);
    final icon = t.getRect(find.byType(LucideIcon)), word = t.getRect(find.text('완료'));
    await t.tapAt(Offset(icon.left - 10, icon.center.dy));
    await t.tapAt(Offset(icon.right + 6, icon.center.dy));
    await t.pump(const Duration(seconds: 1));
    expect(undo, 2);
    await t.tapAt(Offset(word.left - 3, word.center.dy));
    await t.pump(const Duration(seconds: 1));
    expect(done, 1);
  });
}
