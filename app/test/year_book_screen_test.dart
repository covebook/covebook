// 지난 책장에서 연 책 정보 · 갈피 · 감상(2026-12-24 사용자 '2026 기준으로'): 그해 값과 그해까지의 기록만, 고치는 단추 없이
import 'package:chaekjang/domain/bookcase.dart';
import 'package:chaekjang/domain/layout.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/features/book/book_screen.dart';
import 'package:chaekjang/features/bookmark/bookmark_detail_screen.dart';
import 'package:chaekjang/features/record/essay_screens.dart';
import 'package:chaekjang/store/bookcase_store.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/ui/kit.dart' show IconBtn, TagChip;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

String _day(int y, int m, int d) => DateTime(y, m, d, 12).toUtc().toIso8601String();

const _layout = ShelfLayout([Shelf('s1', 0)], [BookPlacement(bookId: 'bk1', shelfId: 's1', order: 0)], []);

/// 2026년에 다 읽고 2027년에 다시 읽기 시작한 책: 메모 · 태그 · 별점을 새해에 고쳤다
void _seed({BookcaseBook? kept, int sessions = 1, String? hiddenAt}) {
  final at = _day(2026, 12, 10), late = _day(2027, 2, 1);
  Session session(String id, String t, int min) => Session(id: id, myBookId: 'bk1', roundId: 'r1', startedAt: t, endedAt: t, durationMs: min * 60000, createdAt: t, updatedAt: t);
  Bookmark mark(String id, String t) => Bookmark(id: id, myBookId: 'bk1', text: id, page: 10, createdAt: t, updatedAt: t);
  Essay essay(String id, String t) => Essay(id: id, myBookId: 'bk1', title: id, body: '본문', createdAt: t, updatedAt: t);
  final model = LibraryModel.instance;
  model.lib = Library(
    editions: {'ed1': Edition(id: 'ed1', title: '아몬드', authors: const ['손원평'], source: 'photo', pageCount: 314, createdAt: at, updatedAt: at)},
    books: {
      'bk1': MyBook(id: 'bk1', editionId: 'ed1', status: ReadStatus.reading, rating: 2, note: '새해 한줄평', memo: '새해 메모', tags: const ['다시'], currentPage: 20, hiddenAt: hiddenAt, createdAt: at, updatedAt: late),
    },
    rounds: {
      'r1': Round(id: 'r1', myBookId: 'bk1', index: 1, startedAt: '2026-12-01', finishedAt: '2026-12-14', createdAt: at, updatedAt: at),
      'r2': Round(id: 'r2', myBookId: 'bk1', index: 2, startedAt: '2027-02-01', createdAt: late, updatedAt: late),
    },
    sessions: {
      for (var i = 1; i <= sessions; i++) 's$i': session('s$i', _day(2026, 12, i), 51),
      'late': session('late', late, 7),
    },
    bookmarks: {'그해 갈피': mark('그해 갈피', at), '새해 갈피': mark('새해 갈피', late)},
    essays: {'그해 감상': essay('그해 감상', at), '새해 감상': essay('새해 감상', late)},
  );
  model.loaded = true;
  final made = _day(2027, 1, 1);
  BookcaseStore.instance.bookcases = [
    Bookcase(id: 'bc-2026', year: 2026, createdAt: made, updatedAt: made, layout: _layout, books: [
      kept ?? const BookcaseBook(bookId: 'bk1', status: ReadStatus.read, rating: 4.5, note: '그해 한줄평', currentPage: 314, memo: '그해 메모', tags: ['소설']),
    ]),
  ];
}

Future<void> _pump(WidgetTester t, Widget screen) async {
  t.view.physicalSize = const Size(1080, 6000); // 한 화면에 다 보이게
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  addTearDown(() => BookcaseStore.instance.bookcases = const []);
  await t.pumpWidget(MaterialApp(home: screen));
  await t.pump(const Duration(milliseconds: 300));
}

Finder _icon(String label) => find.byWidgetPredicate((w) => w is IconBtn && w.label == label);

void main() {
  testWidgets('내 기록: 그해 상태 · 쪽 · 태그 · 기록 · 갈피만, 고치는 단추가 없다', (t) async {
    _seed();
    await _pump(t, const BookScreen(id: 'bk1', year: 2026));
    expect(find.text('2026년 기록'), findsOneWidget);
    expect(find.text('314 / 314쪽', findRichText: true), findsOneWidget);
    expect(find.text('#소설', findRichText: true), findsOneWidget);
    expect(find.text('1회, 총 51분, 완독 1회'), findsOneWidget);
    expect(find.text('그해 갈피'), findsOneWidget);
    for (final x in ['새해 갈피', '갈피 남기기', '다시 읽기', '이어서 읽기', '책 꾸미기', '수정', '전체 보기']) {
      expect(find.text(x), findsNothing, reason: x);
    }
    expect(find.text('#다시', findRichText: true), findsNothing);
    expect(find.byWidgetPredicate((w) => w is TagChip && (w.add || w.onPress != null)), findsNothing);
    expect([_icon('책 공유'), _icon('더 보기')].every((f) => f.evaluate().isEmpty), isTrue);
    expect(find.bySemanticsLabel(RegExp('바꾸기|수정|추가')), findsNothing);
    // 상태 · 쪽수를 눌러도 고르는 시트 · 입력칸이 열리지 않는다
    await t.tap(find.text('314 / 314쪽', findRichText: true), warnIfMissed: false);
    await t.tap(find.text('완독').first, warnIfMissed: false);
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byType(TextField), findsNothing);
    expect(find.text('읽기 상태'), findsNothing);
  });

  testWidgets('평가: 그해 별점 · 한줄평 · 감상 · 책 메모만', (t) async {
    _seed();
    await _pump(t, const BookScreen(id: 'bk1', year: 2026, view: 'rate'));
    for (final x in ['그해 한줄평', '그해 메모', '그해 감상']) {
      expect(find.text(x), findsOneWidget, reason: x);
    }
    for (final x in ['새해 한줄평', '새해 메모', '새해 감상', '수정', '쓰기']) {
      expect(find.text(x), findsNothing, reason: x);
    }
    expect(find.bySemanticsLabel('별점 4.5점'), findsOneWidget);
  });

  testWidgets('평가를 남기지 않은 해는 그렇다고 한 줄', (t) async {
    _seed(kept: const BookcaseBook(bookId: 'bk1', status: ReadStatus.want, memo: '', tags: []));
    LibraryModel.instance.lib.essays.clear();
    await _pump(t, const BookScreen(id: 'bk1', year: 2026, view: 'rate'));
    expect(find.text('2026년에 남긴 평가가 없어요'), findsOneWidget);
    expect(find.text('책 메모'), findsNothing);
  });

  testWidgets('그해 기록이 많으면 그 자리에서 모두 편다', (t) async {
    _seed(sessions: 8);
    await _pump(t, const BookScreen(id: 'bk1', year: 2026));
    expect(find.text('51분'), findsNWidgets(5));
    await t.tap(find.text('전체 보기'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('51분'), findsNWidgets(8));
    await t.tap(find.text('접기'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('51분'), findsNWidgets(5));
  });

  testWidgets('지금 서재에서 숨긴 책도 그해 기록은 열린다', (t) async {
    _seed(hiddenAt: _day(2027, 3, 1));
    await _pump(t, const BookScreen(id: 'bk1', year: 2026));
    expect(find.text('아몬드'), findsWidgets);
    expect(find.textContaining('숨긴 책이라'), findsNothing);
  });

  testWidgets('지금 책 정보는 그대로 지금 값이고 고칠 수 있다', (t) async {
    _seed();
    await _pump(t, BookScreen(id: 'bk1', onRead: (_) {}));
    expect(find.text('20 / 314쪽', findRichText: true), findsOneWidget);
    expect(find.text('2회, 총 58분, 완독 1회'), findsOneWidget);
    expect(find.text('갈피 남기기'), findsOneWidget);
    expect(find.text('책 꾸미기'), findsOneWidget);
    expect(_icon('더 보기'), findsOneWidget);
  });

  testWidgets('갈피 · 감상도 보기만: 수정 · 더 보기가 없고, 갈피는 그해 것만 넘겨 본다', (t) async {
    _seed();
    await _pump(t, const BookmarkDetailScreen(id: '그해 갈피', year: 2026));
    expect(_icon('더 보기'), findsNothing);
    expect(find.text('수정'), findsNothing);
    expect(find.text('공유'), findsOneWidget);
    expect(find.text('갈피 2개'), findsNothing);
    await _pump(t, const EssayScreen(id: '그해 감상', year: 2026));
    expect(find.text('본문'), findsOneWidget);
    expect([_icon('감상 수정'), _icon('더 보기')].every((f) => f.evaluate().isEmpty), isTrue);
  });
}
