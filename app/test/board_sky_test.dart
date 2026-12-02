// 갈피 보드 시간대별 하늘(2026-12-02 사용자 시안): 머리 오른쪽 해 · 달 아이콘을 누르면 지금 시각의 하늘, 다시 누르면 흰 바탕.
// 하늘 위 글 카드는 조금 비친다(사용자 '갈피 메모장은 조금 투명끼')
import 'package:chaekjang/db/library_write.dart';
import 'package:chaekjang/domain/board_sky.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/features/bookmark/board_card.dart';
import 'package:chaekjang/features/bookmark/board_screen.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:chaekjang/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const t1 = '2026-11-10T01:00:00.000Z';

Library lib() => Library(
      editions: {'e1': Edition(id: 'e1', title: '가호', authors: const ['무라카미 하루키'], source: 'photo', createdAt: t1, updatedAt: t1)},
      books: {'b1': MyBook(id: 'b1', editionId: 'e1', status: ReadStatus.reading, createdAt: t1, updatedAt: t1)},
      bookmarks: {'m1': Bookmark(id: 'm1', myBookId: 'b1', text: 'ㅇㅇ', page: 11, createdAt: t1, updatedAt: t1)},
    );

Finder skyImage() => find.byWidgetPredicate((w) => w is Image && w.image is AssetImage && (w.image as AssetImage).assetName.startsWith('assets/board_sky/'));

void main() {
  group('시간대', () {
    DateTime at(int h, [int m = 0]) => DateTime(2026, 12, 2, h, m);
    test('새벽 05–07 · 아침 07–11 · 한낮 11–16 · 노을 16–19 · 초저녁 19–22 · 깊은 밤 22–05', () {
      final cases = <(int, int), BoardSky>{
        (0, 0): BoardSky.night,
        (4, 59): BoardSky.night,
        (5, 0): BoardSky.dawn,
        (6, 59): BoardSky.dawn,
        (7, 0): BoardSky.morning,
        (10, 59): BoardSky.morning,
        (11, 0): BoardSky.midday,
        (15, 59): BoardSky.midday,
        (16, 0): BoardSky.sunset,
        (18, 59): BoardSky.sunset,
        (19, 0): BoardSky.twilight,
        (21, 59): BoardSky.twilight,
        (22, 0): BoardSky.night,
        (23, 59): BoardSky.night,
      };
      for (final e in cases.entries) {
        expect(boardSkyAt(at(e.key.$1, e.key.$2)), e.value, reason: '${e.key}');
      }
    });

    test('다음에 바뀌는 때', () {
      expect(boardSkyNextChange(at(4, 30)), at(5));
      expect(boardSkyNextChange(at(5)), at(7));
      expect(boardSkyNextChange(at(21, 10)), at(22));
      expect(boardSkyNextChange(at(22, 30)), DateTime(2026, 12, 3, 5));
    });

    test('어두운 하늘은 초저녁 · 깊은 밤만', () {
      expect([for (final s in BoardSky.values) if (s.dark) s], [BoardSky.twilight, BoardSky.night]);
    });
  });

  testWidgets('해 · 달 아이콘: 누르면 지금 하늘 + 비치는 카드, 다시 누르면 흰 바탕', (t) async {
    final m = LibraryModel.instance;
    addTearDown(() => m.writeChanges = applyLocalChanges);
    m.writeChanges = (_) async {};
    m.useForTest(lib());
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.625;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: BookmarkBoardScreen(first: 'b1')));
    await t.pumpAndSettle();

    expect(skyImage(), findsNothing);
    expect(t.widget<BoardCard>(find.byType(BoardCard)).glass, isFalse);

    await t.tap(find.bySemanticsLabel('시간대별 하늘 켜기'));
    await t.pumpAndSettle();
    final img = t.widget<Image>(skyImage());
    expect((img.image as AssetImage).assetName, boardSkyAt(DateTime.now()).asset);
    expect(t.widget<BoardCard>(find.byType(BoardCard)).glass, isTrue);
    expect(find.bySemanticsLabel(RegExp('^시간대별 하늘 끄기')), findsOneWidget);
    // 하늘 위 단추는 바탕 없이 선만(2026-12-03 사용자 '버튼 배경이 없어 선만 있고 불투명이 아니라')
    final dark = boardSkyAt(DateTime.now()).dark;
    final box = t.widget<Container>(find.descendant(of: find.widgetWithText(Btn, '목록 보기'), matching: find.byType(Container)).first);
    final deco = box.decoration! as BoxDecoration;
    expect(deco.color, Colors.transparent);
    expect((deco.border! as Border).top.color, dark ? AppColors.skyLineDark : AppColors.skyLine);

    await t.tap(find.bySemanticsLabel(RegExp('^시간대별 하늘 끄기')));
    await t.pumpAndSettle();
    expect(skyImage(), findsNothing);
    expect(t.widget<BoardCard>(find.byType(BoardCard)).glass, isFalse);
    expect(t.takeException(), isNull);
  });
}
