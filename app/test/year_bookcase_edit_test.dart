// 지난해 책장 고치기(1월 1일 ~ 7일)와 새해 책장 안내(12월 25일 · 1월 1일). 2026-12-17 사용자
import 'package:chaekjang/domain/bookcase.dart';
import 'package:chaekjang/domain/layout.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/features/book/place_books.dart' show placeInYear;
import 'package:chaekjang/features/home/year_pager.dart';
import 'package:chaekjang/features/home/year_shelf.dart' show YearHeader;
import 'package:chaekjang/store/placement_store.dart';
import 'package:chaekjang/store/settings_store.dart';
import 'package:chaekjang/store/year_notice.dart';
import 'package:chaekjang/ui/engraved_year.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sentence_pick_test.dart' show fakeDb;

const _t0 = '2026-12-31T15:00:00.000Z', _t1 = '2027-01-03T03:00:00.000Z';

MyBook _book(String id, {ReadStatus status = ReadStatus.reading, num? rating, String? note, num? page}) =>
    MyBook(id: id, editionId: 'ed-$id', status: status, bindingId: 'bd-$id', createdAt: '2026-03-01T00:00:00.000Z', updatedAt: '2026-03-01T00:00:00.000Z', rating: rating, note: note, currentPage: page);

Library _lib(List<MyBook> books, {List<Round> rounds = const []}) {
  final lib = Library();
  for (final b in books) {
    lib.books[b.id] = b;
    lib.bindings['bd-${b.id}'] = Binding(id: 'bd-${b.id}', myBookId: b.id, spineColor: '#111111', motif: 'none', source: 'default', status: 'ready', seed: 0, createdAt: _t0, updatedAt: _t0);
  }
  for (final r in rounds) {
    lib.rounds[r.id] = r;
  }
  return lib;
}

const _kept = Bookcase(
  id: 'bc-2026',
  year: 2026,
  createdAt: _t0,
  updatedAt: _t0,
  layout: ShelfLayout([Shelf('s1', 0)], [BookPlacement(bookId: 'a', shelfId: 's1', order: 0)], ['b']),
  books: [BookcaseBook(bookId: 'a', status: ReadStatus.read, rating: 4), BookcaseBook(bookId: 'b', status: ReadStatus.reading, currentPage: 80)],
);

/// 마지막 선반까지 찬 지난해 책장: 선반을 새로 열어야 꽂힌다
class _Full extends PlacementStore {
  _Full(int shelves) : super.of(read: () async => throw UnimplementedError(), writeLayout: (_, _) async {}) {
    layout = ShelfLayout([for (var i = 0; i < shelves; i++) Shelf('s$i', i)], const [], const []);
  }
  var opened = 0;

  @override
  Future<bool> placeOnShelf(String bookId) async => opened > 0;

  @override
  Future<bool> addShelf() async {
    opened++;
    return true;
  }
}

void main() {
  group('고칠 수 있는 기간', () {
    test('다음 해 1월 1일부터 7일 자정까지', () {
      expect(bookcaseEditable(2026, DateTime(2026, 12, 31, 23, 59)), isFalse);
      expect(bookcaseEditable(2026, DateTime(2027, 1, 1)), isTrue);
      expect(bookcaseEditable(2026, DateTime(2027, 1, 7, 23, 59)), isTrue);
      expect(bookcaseEditable(2026, DateTime(2027, 1, 8)), isFalse);
      expect(bookcaseEditable(2025, DateTime(2027, 1, 3)), isFalse);
    });
  });

  group('고친 배치 담기', () {
    test('빠뜨린 책을 꽂으면 지금 값과 장정 복사본이 들어간다', () {
      final lib = _lib([_book('a'), _book('b'), _book('c', status: ReadStatus.read, rating: 5, note: '좋았다')]);
      const next = ShelfLayout([Shelf('s1', 0)], [BookPlacement(bookId: 'a', shelfId: 's1', order: 0), BookPlacement(bookId: 'c', shelfId: 's1', order: 1)], ['b', 'd']);
      final r = relayBookcase(_kept, next, lib, _t1);
      expect(r.bookcase.updatedAt, _t1);
      expect(r.bookcase.createdAt, _t0);
      expect([for (final b in r.bookcase.books) b.bookId], ['a', 'b', 'c']);
      expect(r.bookcase.books.last, const BookcaseBook(bookId: 'c', status: ReadStatus.read, bindingId: 'bc-2026-c', rating: 5, note: '좋았다', memo: '', tags: []));
      expect([for (final b in r.bindings) b.id], ['bc-2026-c']);
      // 그해에 있던 책의 값은 그대로, 고치려고 함께 읽은 책(d)은 서랍에 남기지 않는다
      expect(r.bookcase.books.first, _kept.books.first);
      expect(r.bookcase.layout.drawer, ['b']);
    });
    test('책장에서 빼도 그해 책으로 남는다', () {
      const next = ShelfLayout([Shelf('s1', 0)], [], ['a', 'b']);
      final r = relayBookcase(_kept, next, _lib([_book('a'), _book('b')]), _t1);
      expect(r.bookcase.books, _kept.books);
      expect(r.bookcase.layout.drawer, ['a', 'b']);
      expect(r.bindings, isEmpty);
    });
  });

  group('새해에 뒤늦게 적은 완독', () {
    Round done(String id, String at) => Round(id: 'r-$id', myBookId: id, index: 1, createdAt: _t0, updatedAt: _t0, finishedAt: at);
    test('그해에 끝낸 것이면 완독으로, 별점 · 감상도', () {
      final r = lateFinishes(_kept, _lib([_book('a'), _book('b', status: ReadStatus.read, rating: 4.5, note: '끝', page: 300)], rounds: [done('b', '2026-12-31')]))!;
      expect(r.last, const BookcaseBook(bookId: 'b', status: ReadStatus.read, rating: 4.5, note: '끝', currentPage: 300));
      expect(r.first, _kept.books.first);
    });
    test('올해 끝낸 것은 옮기지 않는다', () {
      expect(lateFinishes(_kept, _lib([_book('b', status: ReadStatus.read)], rounds: [done('b', '2027-01-02')])), isNull);
    });
  });

  group('안내', () {
    YearNotice? at(DateTime t, {bool books = true, List<int> kept = const []}) => yearNoticeAt(t, hasBooks: books, keptYears: kept);
    test('12월 25일부터 곧 남는다는 안내, 책이 없으면 없다', () {
      expect(at(DateTime(2026, 12, 24, 23)), isNull);
      expect(at(DateTime(2026, 12, 25))!.id, 'soon-2026');
      expect(at(DateTime(2026, 12, 31, 23))!.action, isNull);
      expect(at(DateTime(2026, 12, 28), books: false), isNull);
    });
    test('1월에는 남긴 책장으로 가는 안내, 8일부터는 고칠 수 있다고 하지 않는다', () {
      expect(at(DateTime(2027)), isNull); // 아직 남기지 않았다
      final n = at(DateTime(2027), kept: [2026])!;
      expect((n.id, n.action), ('kept-2026', '2026년 책장으로 가기'));
      expect(n.body, contains('1월 7일까지'));
      expect(at(DateTime(2027, 1, 8), kept: [2026])!.body, isNot(contains('고칠 수')));
      expect(at(DateTime(2027, 2), kept: [2026]), isNull);
    });
    test('산 선반이 있으면 새해 책장에는 열리지 않는 것을 미리 알린다', () {
      String body(DateTime t, int n) => yearNoticeAt(t, hasBooks: true, keptYears: const [2026], shelves: (y) => y == 2026 ? n : 0)!.body;
      expect(body(DateTime(2026, 12, 25), 2), allOf(contains('산 선반 2칸은 2026년 책장에 그대로'), contains('선반 3칸으로 시작')));
      expect(body(DateTime(2027, 1, 1), 2), contains('산 선반 2칸은 2026년 책장에 그대로'));
      expect(body(DateTime(2026, 12, 25), 0), isNot(contains('산 선반')));
      expect(body(DateTime(2027, 1, 20), 2), isNot(contains('산 선반')));
    });
    test('기기 알림: 앞으로 올 12월 25일과 1월 1일 오전 10시, 이미 본 것은 뺀다', () {
      List<String> ids(DateTime t, {Set<String> seen = const {}}) => [for (final r in yearReminders(t, hasBooks: true, seen: seen)) '${r.notice.id} ${r.at.month}/${r.at.day} ${r.at.hour}'];
      expect(ids(DateTime(2026, 12, 17)), ['soon-2026 12/25 10', 'kept-2026 1/1 10']);
      expect(ids(DateTime(2026, 12, 25, 9), seen: {'soon-2026'}), ['kept-2026 1/1 10']);
      expect(ids(DateTime(2027, 1, 1, 8)), ['kept-2026 1/1 10', 'soon-2027 12/25 10', 'kept-2027 1/1 10']);
      expect(yearReminders(DateTime(2026, 12, 17), hasBooks: false), isEmpty);
    });
  });

  group('화면', () {
    setUpAll(fakeDb);
    Future<GlobalKey<YearPagerState>> open(WidgetTester t) async {
      final key = GlobalKey<YearPagerState>();
      await t.pumpWidget(MaterialApp(
        home: YearPager(key: key, bookcases: const [_kept], blocked: true, onPinch: (_) {}, current: (_) => const Text('올해 책장'), page: (c) => Text('${c.year}년 쪽')),
      ));
      return key;
    }

    testWidgets('그해 책장으로 갈 때 모아 보기로 줄었다가 옮겨 가서 다시 커진다', (t) async {
      SettingsStore.instance.set({'reduceMotion': 'off'});
      final key = await open(t);
      var done = false;
      key.currentState!.travelTo(1).then((v) => done = v);
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      // 줄어든 동안 두 책장이 나란히 보인다
      expect(t.getCenter(find.text('2026년 쪽')).dx, inInclusiveRange(0, 800));
      expect(t.getCenter(find.text('올해 책장')).dx, inInclusiveRange(0, 800));
      expect(done, isFalse);
      for (var i = 0; i < 30; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(done, isTrue);
      expect(t.getTopLeft(find.text('2026년 쪽')), Offset.zero);
      expect(t.getTopLeft(find.text('올해 책장')).dx, greaterThanOrEqualTo(800));
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
    });

    testWidgets('지난해 책장이 꽉 찼으면: 그해에 쓸 수 있는 칸이 남았을 때만 선반을 열지 묻는다', (t) async {
      late BuildContext at;
      await t.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) {
        at = c;
        return const SizedBox();
      }))));
      final left = _Full(2), all = _Full(3);
      bool? got;
      // 남은 칸이 없으면 묻지 않고 자리가 없다고 한다
      expect(await placeInYear(at, all, 2026, 'a'), isFalse);
      expect(all.opened, 0);
      // 한 칸 남았으면 묻는다: 열면 꽂힌다
      placeInYear(at, left, 2026, 'a').then((v) => got = v);
      await t.pumpAndSettle();
      expect(find.textContaining('지금 열 수 있는 선반은'), findsOneWidget);
      await t.tap(find.text('선반 열고 진열하기'));
      await t.pumpAndSettle();
      expect(got, isTrue);
      expect(left.opened, 1);
      // 열지 않기로 하면 그대로 둔다
      final keep = _Full(2);
      var done = false;
      placeInYear(at, keep, 2026, 'a').then((v) {
        done = true;
        got = v;
      });
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      await t.tap(find.text('보관만 하기'));
      await t.pumpAndSettle();
      expect(done, isTrue);
      expect(got, isNull);
      expect(keep.opened, 0);
    });

    testWidgets('고칠 수 있는 동안만 꾸미기 · 책장에 꽂기가 보인다', (t) async {
      final h = t.ensureSemantics();
      Future<void> show(bool editable) => t.pumpWidget(MaterialApp(home: Align(alignment: Alignment.topCenter, child: YearHeader(year: 2026, editable: editable))));
      await show(true);
      expect(find.bySemanticsLabel('꾸미기'), findsOneWidget);
      expect(find.bySemanticsLabel('책장에 꽂기'), findsOneWidget);
      expect(find.bySemanticsLabel('2026년 책장 공유'), findsOneWidget);
      // 새긴 해는 왼쪽, 아이콘은 모두 오른쪽(꾸미기 · 책장에 꽂기 · 공유). 공유만 남으면 해는 가운데(2026-12-25 사용자)
      double x(String label) => t.getCenter(find.bySemanticsLabel(label)).dx;
      final mid = t.getCenter(find.byType(YearHeader)).dx, year = t.getCenter(find.byType(EngravedYear)).dx, share = x('2026년 책장 공유');
      expect(year, lessThan(mid));
      expect(x('꾸미기'), greaterThan(mid));
      expect(x('꾸미기'), lessThan(x('책장에 꽂기')));
      expect(x('책장에 꽂기'), lessThan(share));
      await show(false);
      expect(t.getCenter(find.byType(EngravedYear)).dx, moreOrLessEquals(mid));
      expect(x('2026년 책장 공유'), share);
      expect(find.bySemanticsLabel('꾸미기'), findsNothing);
      expect(find.bySemanticsLabel('2026년 책장 공유'), findsOneWidget);
      h.dispose();
    });
  });
}
