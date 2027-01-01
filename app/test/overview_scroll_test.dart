// 모아 보기(year_pager): 책장을 아래로 내려 둔 채 줄여도 맨 윗줄이 잘리지 않고 다른 해 책장과 나란하다(2027-01-01 사용자 사진)
import 'package:chaekjang/domain/bookcase.dart';
import 'package:chaekjang/domain/layout.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/features/home/year_pager.dart';
import 'package:chaekjang/store/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sentence_pick_test.dart' show fakeDb;

const _kept = Bookcase(
  id: 'bc-2026',
  year: 2026,
  createdAt: '2027-01-01T00:00:00.000Z',
  updatedAt: '2027-01-01T00:00:00.000Z',
  layout: ShelfLayout([Shelf('s1', 0)], [BookPlacement(bookId: 'a', shelfId: 's1', order: 0)], ['b']),
  books: [BookcaseBook(bookId: 'a', status: ReadStatus.read, rating: 4), BookcaseBook(bookId: 'b', status: ReadStatus.reading, currentPage: 80)],
);

void main() {
  setUpAll(fakeDb);

  Future<ScrollController> open(WidgetTester t) async {
    SettingsStore.instance.set({'reduceMotion': 'off'});
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(MaterialApp(
      home: YearPager(
        bookcases: const [_kept],
        blocked: false,
        onPinch: (_) {},
        scroll: scroll,
        current: (_) => SingleChildScrollView(controller: scroll, child: const SizedBox(height: 2000, width: 800)),
        page: (c) => Text('${c.year}년 쪽'),
      ),
    ));
    scroll.jumpTo(240);
    await t.pump();
    return scroll;
  }

  /// 두 손가락을 from만큼 벌렸다가 to로 좁힌다
  Future<(TestGesture, TestGesture)> pinch(WidgetTester t, double from, double to) async {
    final a = await t.startGesture(Offset(400 - from / 2, 300), pointer: 1);
    final b = await t.startGesture(Offset(400 + from / 2, 300), pointer: 2);
    for (var i = 1; i <= 8; i++) {
      final d = from + (to - from) * i / 8;
      await a.moveTo(Offset(400 - d / 2, 300));
      await b.moveTo(Offset(400 + d / 2, 300));
      await t.pump(const Duration(milliseconds: 16));
    }
    return (a, b);
  }

  Future<void> end(WidgetTester t, (TestGesture, TestGesture) g) async {
    await g.$1.up();
    await g.$2.up();
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 4));
  }

  testWidgets('내려 둔 책장을 모아 보기로 줄이면 맨 위로 올라가고, 다시 벌려도 맨 위다', (t) async {
    final scroll = await open(t);
    await end(t, await pinch(t, 400, 180));
    expect(scroll.offset, 0);
    await end(t, await pinch(t, 180, 400));
    expect(scroll.offset, 0);
    await close(t);
  });

  testWidgets('조금 줄이다 놓으면 보던 자리로 돌아온다', (t) async {
    final scroll = await open(t);
    final g = await pinch(t, 400, 376);
    expect(scroll.offset, inExclusiveRange(100, 240));
    await end(t, g);
    expect(scroll.offset, closeTo(240, 0.5));
    await close(t);
  });
}
