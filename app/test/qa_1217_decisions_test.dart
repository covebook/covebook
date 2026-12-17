// 2026-12-17 사용자가 정한 것: 잘못 누른 완독을 되돌리는 길 · 알림의 ▶는 시간 · 꾸미기 되돌리기는 이번 꾸미기만 · 지난해 책장 고치기는 올해 책장을 건드리지 않는다
import 'package:chaekjang/db/library_write.dart' show applyLocalChanges;
import 'package:chaekjang/domain/layout.dart';
import 'package:chaekjang/domain/library.dart' as d;
import 'package:chaekjang/domain/reading.dart';
import 'package:chaekjang/domain/types.dart' show Book, BookDims;
import 'package:chaekjang/features/book/book_screen.dart';
import 'package:chaekjang/services/ambient.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/store/library_store.dart' show Library;
import 'package:chaekjang/store/placement_store.dart';
import 'package:chaekjang/ui/keep_all.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sentence_pick_test.dart' show fakeDb;

const t1 = '2026-11-16T01:00:00.000Z', t2 = '2026-12-17T01:00:00.000Z';

d.Library _lib({d.ReadStatus status = d.ReadStatus.reading, num? page = 80, String? finishedAt}) => d.Library(
      editions: {'ed1': d.Edition(id: 'ed1', title: '소년이 온다', authors: const ['한강'], source: 'photo', pageCount: 216, createdAt: t1, updatedAt: t1)},
      books: {'bk1': d.MyBook(id: 'bk1', editionId: 'ed1', status: status, currentPage: page, createdAt: t1, updatedAt: t1)},
      rounds: {'r1': d.Round(id: 'r1', myBookId: 'bk1', index: 1, createdAt: t1, updatedAt: t1, startedAt: '2026-11-16', finishedAt: finishedAt)},
    );

Book _b(String id) => Book(id: id, title: id, dims: BookDims(150, 28, 100));

void main() {
  group('알림의 ▶', () {
    test('멈춘 독서가 있으면 누른 ▶는 늘 시간을 잇고, 저절로 온 재생은 밖에서 멈춘 것만', () {
      expect(outsidePlay(pressed: true, paused: true, pausedOutside: false), OutsidePlay.resume);
      expect(outsidePlay(pressed: true, paused: true, pausedOutside: true), OutsidePlay.resume);
      expect(outsidePlay(pressed: false, paused: true, pausedOutside: true), OutsidePlay.resume);
      expect(outsidePlay(pressed: false, paused: true, pausedOutside: false), OutsidePlay.ignore);
      expect(outsidePlay(pressed: true, paused: false, pausedOutside: false), OutsidePlay.sound);
    });
  });

  group('완독 되돌리기', () {
    test('완독 취소: 완독일만 지우고 그 회차를 잇는다', () {
      final r = unfinish(_lib(status: d.ReadStatus.read, page: 216, finishedAt: '2026-12-17'), 'bk1', d.ReadStatus.reading, t2);
      expect(r.books['bk1']!.status, d.ReadStatus.reading);
      expect(r.books['bk1']!.currentPage, 216);
      expect((r.rounds['r1']!.finishedAt, r.rounds['r1']!.startedAt), (null, '2026-11-16'));
    });
    test('읽기 전으로 되돌리면 기록 없는 회차는 지운다(완독 수에 남지 않게)', () {
      expect(unfinish(_lib(status: d.ReadStatus.read, finishedAt: '2026-12-17'), 'bk1', d.ReadStatus.want, t2).rounds, isEmpty);
    });
    test('토스트 되돌리기: 쪽 · 회차까지 완독 전 그대로', () {
      final was = _lib();
      final done = applyStatus(was, 'bk1', d.ReadStatus.read, t2);
      expect(done.rounds['r1']!.finishedAt, isNotNull);
      final r = restoreBeforeFinish(done, was.books['bk1']!, was.rounds['r1'], t2);
      expect((r.books['bk1']!.status, r.books['bk1']!.currentPage, r.rounds['r1']!.finishedAt), (d.ReadStatus.reading, 80, null));
    });
  });

  group('책 정보', () {
    setUp(fakeDb);
    Future<void> open(WidgetTester t, d.Library lib) async {
      final m = LibraryModel.instance;
      m
        ..useForTest(lib)
        ..writeChanges = (_) async {};
      addTearDown(() => m.writeChanges = applyLocalChanges);
      t.view
        ..physicalSize = const Size(1080, 2400)
        ..devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: BookScreen(id: 'bk1', onRead: (_) {})));
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('내 기록'));
      await t.pumpAndSettle();
    }

    // 토스트는 다 보여 줄 때까지 시계가 가서 pumpAndSettle이면 사라진 뒤다
    Future<void> wait(WidgetTester t) async {
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> pick(WidgetTester t, String status) async {
      await t.tap(find.bySemanticsLabel(RegExp('^읽기 상태')));
      await t.pumpAndSettle();
      await t.tap(find.text(status).last);
      await wait(t);
    }

    testWidgets('완독으로 바꾸면 되돌리기가 뜨고, 누르면 읽던 상태로 돌아간다', (t) async {
      await open(t, _lib());
      await pick(t, '완독');
      expect(find.textContaining(keepAll('완독으로 바꿨어요.'), findRichText: true), findsOneWidget);
      await t.tap(find.text('되돌리기'));
      await t.pumpAndSettle();
      final lib = LibraryModel.instance.lib;
      expect((lib.books['bk1']!.status, lib.books['bk1']!.currentPage), (d.ReadStatus.reading, 80));
      expect(lib.rounds['r1']!.finishedAt, isNull);
      expect(find.text('독서 기록'), findsOneWidget, reason: '내 기록 칸으로 돌아온다');
    });

    testWidgets('완독한 책을 읽는 중으로 바꾸면 완독 취소를 고를 수 있다', (t) async {
      await open(t, _lib(status: d.ReadStatus.read, page: 216, finishedAt: '2026-12-10'));
      await pick(t, '읽는 중');
      expect(find.text('다시 읽기를 시작할까요?'), findsOneWidget);
      await t.tap(find.text('완독 취소'));
      await t.pumpAndSettle();
      final lib = LibraryModel.instance.lib;
      expect(lib.books['bk1']!.status, d.ReadStatus.reading);
      expect([for (final r in lib.rounds.values) r.finishedAt], [null]);
    });
  });

  group('책장', () {
    late ShelfLayout saved;
    PlacementStore store() {
      saved = ensureShelves(const ShelfLayout([], []));
      return PlacementStore.of(read: () async => Library([_b('a'), _b('b')], saved), writeLayout: (_, next) async => saved = next);
    }

    test('꾸미기를 시작하면 앞서 넣은 것은 되돌리지 않는다. 뺀 책은 제자리로 돌린다', () async {
      final s = store();
      await s.ensure();
      expect(await s.placeOnShelf('a'), isTrue);
      expect(s.canUndo, isTrue);
      s.clearUndo();
      expect(s.canUndo, isFalse);
      expect(saved.placements.single.bookId, 'a');
    });

    test('지난해 책장에 꽂아도 올해 책장은 그대로다', () async {
      final now = PlacementStore.instance;
      final before = now.layout;
      final s = store();
      await s.ensure();
      expect(await s.placeOnShelf('a'), isTrue);
      expect(await s.placeOnShelf('b'), isTrue);
      expect(saved.placements.length, 2);
      expect(identical(now.layout, before), isTrue);
      expect(now.canUndo, isFalse);
    });
  });
}
