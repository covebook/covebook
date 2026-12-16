// 2026-12-17 전체 QA(코드 검토 · 페르소나)에서 찾은 화면 쪽 버그가 다시 나오지 않게 하는 시험
import 'dart:async';
import 'dart:io';

import 'package:chaekjang/domain/book_list_import.dart';
import 'package:chaekjang/domain/layout.dart' show ShelfLayout;
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/session_edit.dart';
import 'package:chaekjang/domain/types.dart' show Book;
import 'package:chaekjang/features/book/all_books.dart';
import 'package:chaekjang/features/book/book_match.dart' show sameBookKey;
import 'package:chaekjang/features/book/book_screen.dart';
import 'package:chaekjang/features/book/book_share.dart' show readPeriod;
import 'package:chaekjang/features/book/book_widgets.dart' show isbnError, publishedError;
import 'package:chaekjang/features/book/tag_sheet.dart';
import 'package:chaekjang/features/bookmark/paper_grain.dart';
import 'package:chaekjang/features/share/mark_scene.dart' show breakLines, fitWords;
import 'package:chaekjang/features/share/share_scene.dart';
import 'package:chaekjang/services/book_search.dart' show SearchResult, noneFound;
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/ui/draft_guard.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_test/flutter_test.dart';

import 'sentence_pick_test.dart' show fakeDb;

const t1 = '2026-12-01T00:00:00.000Z', t2 = '2026-12-02T00:00:00.000Z';

Library _lib({List<String> tags = const []}) => Library(
      editions: {
        'e1': Edition(id: 'e1', title: '소년이 온다', authors: ['한강'], isbn13: '9788936434120', source: 'search', pageCount: 216, createdAt: t1, updatedAt: t1),
        'e2': Edition(id: 'e2', title: '소년이 온다', authors: ['한강'], isbn13: '8936434128', source: 'search', createdAt: t2, updatedAt: t2),
        'e3': Edition(id: 'e3', title: 'Normal People', authors: ['Sally Rooney', '김하나'], source: 'photo', createdAt: t1, updatedAt: t1),
      },
      books: {
        'b1': MyBook(id: 'b1', editionId: 'e1', status: ReadStatus.reading, tags: tags, createdAt: t1, updatedAt: t1),
        'b2': MyBook(id: 'b2', editionId: 'e2', status: ReadStatus.want, createdAt: t2, updatedAt: t2),
        'b3': MyBook(id: 'b3', editionId: 'e3', status: ReadStatus.want, createdAt: t1, updatedAt: t1),
      },
    );

void main() {
  group('숫자 칸', () {
    String type(LeadingDigits f, String old, String now) => f.formatEditUpdate(TextEditingValue(text: old), TextEditingValue(text: now)).text;
    test('쪽수에 12-15를 붙여 넣으면 12, ISBN은 받지 않는다', () {
      const f = LeadingDigits(pageDigits);
      expect(type(f, '', '12-15'), '12');
      expect(type(f, '', '9788936434120'), '');
      expect(type(f, '120', '9788936434120'), '120');
      expect(type(f, '12', '12.'), '12');
      expect(type(f, '12345', '123456'), '12345');
      expect(type(f, '12345', '1234'), '1234');
      expect(type(f, '', 'p.216'), '216');
    });

    test('ISBN 칸: 다 적은 뒤 틀렸을 때만 알린다', () {
      expect(isbnError(''), isNull);
      expect(isbnError('9788936434120'), isNull);
      expect(isbnError('8936434128'), isNull, reason: '10자리');
      expect(isbnError('97889', typing: true), isNull);
      expect(isbnError('97889'), isNotNull);
      expect(isbnError('9788936434121', typing: true), isNotNull, reason: '확인 숫자가 틀림');
      expect(isbnError('옛 값', was: '옛 값'), isNull, reason: '전부터 있던 값은 막지 않는다');
    });

    test('출간일은 연도 · 연월 · 날짜만, 없는 달과 날은 막는다', () {
      for (final s in ['', '1999', '2024-03', '2024-3', '2024.03.15', '2024-02-29', ' 2024 ']) {
        expect(publishedError(s), isNull, reason: s);
      }
      for (final s in ['2026-13-45', '2026-02-30', '24', '작년', '2024-']) {
        expect(publishedError(s), isNotNull, reason: s);
      }
      expect(publishedError('초판', was: '초판'), isNull, reason: '전부터 있던 값은 막지 않는다');
    });
  });

  group('책 목록 가져오기', () {
    test('미완독 · 완독 예정은 읽기 전, 완료는 완독', () {
      for (final s in ['미완독', '완독 예정', 'unfinished', '읽을 책', '미완료', '읽기 예정', 'Incomplete', '다 읽지 못함', '못 다 읽음']) {
        expect(statusOf(s), ReadStatus.want, reason: s);
      }
      for (final s in ['완료', '읽기 완료', '독서 완료', '완독', '읽은 책', 'Finished', 'Completed', '완독(재독 예정)']) {
        expect(statusOf(s), ReadStatus.read, reason: s);
      }
      for (final s in ['포기', '중단', 'DNF']) {
        expect(statusOf(s), ReadStatus.paused, reason: s);
      }
      for (final s in ['읽는 중', '읽기 중', '독서 중', 'Currently Reading']) {
        expect(statusOf(s), ReadStatus.reading, reason: s);
      }
    });

    test('ISBN을 읽지 못해 뺀 줄 수를 센다', () {
      final p = parseTable([
        ['ISBN'],
        ['9788936434120'],
        ['9788936434129'],
        ['없음'],
      ]);
      expect((p.rows.length, p.skipped), (1, 2));
    });

    test('같은 책 열쇠: 10자리와 13자리 ISBN, ISBN이 없으면 제목 + 첫 저자', () {
      expect(sameBookKey('8936434128', '다른 제목', const []), sameBookKey('9788936434120', '소년이 온다', const ['한강']));
      expect(sameBookKey(null, '소년이 온다', const ['한 강']), sameBookKey(null, '소년이온다', const ['한강']));
      expect(sameBookKey(null, '토지 (1)', const ['박경리']), isNot(sameBookKey(null, '토지 (2)', const ['박경리'])));
      expect(sameBookKey(null, '데미안', const ['헤세']), isNot(sameBookKey(null, '데미안', const ['다른 사람'])));
    });
  });

  test('검색: 우리 서버가 고장이면 0건이 아니라 실패, 서버가 정상 0건이면 0건', () {
    const SearchResult down = (ok: false, items: [], provider: null, reason: 'unknown', message: 'x', diag: 'server 502');
    const SearchResult none = (ok: true, items: [], provider: '서버', reason: null, message: null, diag: null);
    expect(noneFound(down).ok, isFalse);
    expect(noneFound(none).ok, isTrue);
    // 인터넷은 되는데 서버에만 닿지 않았으면 '인터넷 연결'이라 하지 않는다
    const SearchResult far = (ok: false, items: [], provider: null, reason: 'network', message: 'x', diag: 'server network');
    expect(noneFound(far).reason, 'unknown');
  });

  group('내 책', () {
    final lib = _lib();
    final books = {for (final id in lib.books.keys) id: Book(id: id, title: lib.editions[lib.books[id]!.editionId]!.title, author: lib.editions[lib.books[id]!.editionId]!.authors.first)};
    List<String> find(String q) => [for (final r in listAllBooks(lib, books, const ShelfLayout([], [], []), q: q)) r.book.id];
    test('띄어쓰기가 달라도, 함께 쓴 사람 이름으로도 찾는다', () {
      expect(find('소년이온다').toSet(), {'b1', 'b2'});
      expect(find('normalpeople'), ['b3']);
      expect(find('김하나'), ['b3']);
      expect(find('  '), hasLength(3));
      expect(find('없는 책'), isEmpty);
    });
    test('같은 책을 두 번 넣으면 넣은 차례로 소장본 번호', () {
      expect(copyLabels(lib), {'b1': '소장본 1', 'b2': '소장본 2'});
    });
  });

  group('공유 그림', () {
    test('하루에 다 읽은 책은 날짜 하나', () => expect(readPeriod('2026-12-17', '2026-12-17'), '2026.12.17'));

    test('띄어쓰기 없는 긴 글은 줄 폭에 맞게 쪼갠다', () {
      double w(String s) => s.length * 10;
      final parts = fitWords(['가나다라마바사아자차카타파하', '짧은'], w, 50);
      expect(parts.every((p) => w(p) <= 50), isTrue);
      expect(parts.join(), '가나다라마바사아자차카타파하짧은');
    });

    test('아주 긴 글도 곧바로 줄을 나눈다(앱이 멈췄다)', () {
      final words = [for (var i = 0; i < 1200; i++) '낱말$i'];
      final at = Stopwatch()..start();
      final lines = breakLines(words, (s) => s.length * 10.0, 400);
      expect(lines.join(' '), words.join(' '));
      expect(at.elapsedMilliseconds, lessThan(4000));
    });

    testWidgets('별점 · 시간 · 해를 넘긴 기간을 다 켜도 카드 안에 든다', (t) async {
      await t.runAsync(() => (FontLoader('PretendardRegular')..addFont(Future.value(ByteData.sublistView(File('assets/fonts/Pretendard-Regular.otf').readAsBytesSync())))).load());
      final l = layoutShareScene(const ShareSceneInput(title: '책', author: '저자', rating: 4.5, coverAspect: .68, coverColor: 0x888888, extra: ['123시간 45분', '2025.12.28 — 2026.01.03']));
      expect(l.meta!.maxIntrinsicWidth, lessThanOrEqualTo(760 - 233 + 1));
    });
  });

  test('종이 무늬는 몇 가지를 돌려쓴다(갈피가 많은 보드에서 매번 다시 구웠다)', () {
    final kinds = {for (var i = 0; i < 300; i++) grainOf('bm_$i-front')};
    expect(kinds.length, grainKinds);
    expect(grainOf('a'), grainOf('a'));
  });

  test('다른 날 기록에 도달한 쪽을 새로 적으면 현재 쪽은 앞으로만 간다', () {
    Library at(num? page) {
      final l = _lib();
      return l.copy(
        books: {...l.books, 'b1': l.books['b1']!.patch(currentPage: page, updatedAt: t1)},
        sessions: {'s': Session(id: 's', myBookId: 'b1', startedAt: t1, endedAt: t1, durationMs: 60000, createdAt: t1, updatedAt: t1)},
      );
    }

    expect(updateSessionIn(at(null), 's', {'pagesRead': 80}, t2).books['b1']!.currentPage, 80);
    expect(updateSessionIn(at(50), 's', {'pagesRead': 80}, t2).books['b1']!.currentPage, 80);
    expect(updateSessionIn(at(120), 's', {'pagesRead': 80}, t2).books['b1']!.currentPage, 120);
  });

  group('다른 기기에서 지운 것을 고치면 되살린다', () {
    setUp(() {
      fakeDb();
      LibraryModel.instance
        ..useForTest(_lib())
        ..writeChanges = (_) async {};
    });
    test('갈피 · 감상', () async {
      final m = Bookmark(id: 'm', myBookId: 'b1', text: '전', createdAt: t1, updatedAt: t1);
      await LibraryModel.instance.updateBookmark('m', text: '고침', was: m);
      expect(LibraryModel.instance.lib.bookmarks['m']!.text, '고침');
      final e = Essay(id: 'es', myBookId: 'b1', body: '전', createdAt: t1, updatedAt: t1);
      await LibraryModel.instance.updateEssay('es', body: '고침', was: e);
      expect(LibraryModel.instance.lib.essays['es']!.body, '고침');
      // 책까지 지워졌으면 알린다(저장된 척하지 않는다)
      final gone = Bookmark(id: 'm2', myBookId: '없는 책', text: '전', createdAt: t1, updatedAt: t1);
      expect(() => LibraryModel.instance.updateBookmark('m2', text: '고침', was: gone), throwsStateError);
    });
  });

  group('책 정보의 책 메모', () {
    final m = LibraryModel.instance;
    setUp(() {
      fakeDb();
      final l = _lib();
      m
        ..useForTest(l.copy(books: {...l.books, 'b1': l.books['b1']!.patch(memo: '옛 메모', updatedAt: t1)}))
        ..writeChanges = (_) async {};
    });
    Future<void> openMemo(WidgetTester t) async {
      t.view
        ..physicalSize = const Size(1080, 5400)
        ..devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: BookScreen(id: 'b1', onRead: (_) {})));
      await t.pump();
      await t.tap(find.text('평가'));
      await t.pump(const Duration(milliseconds: 400));
      final edit = find.text('수정').last;
      await t.ensureVisible(edit);
      await t.tap(edit);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.widgetWithText(TextField, '옛 메모'), findsOneWidget);
    }

    testWidgets('칸만 열어 두고 나가면 그사이 다른 기기에서 고친 메모를 덮지 않는다', (t) async {
      await openMemo(t);
      unawaited(m.commitLib(m.lib.copy(books: {...m.lib.books, 'b1': m.lib.books['b1']!.patch(memo: '태블릿에서 고친 메모', updatedAt: t2)})));
      await t.pump();
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
      expect(m.lib.books['b1']!.memo, '태블릿에서 고친 메모');
    });

    testWidgets('고쳤다가 처음 글로 되돌려 적어도 처음 글이 남는다', (t) async {
      await openMemo(t);
      await t.enterText(find.widgetWithText(TextField, '옛 메모'), '새 메모');
      await t.pump(const Duration(seconds: 1));
      expect(m.lib.books['b1']!.memo, '새 메모');
      await t.enterText(find.widgetWithText(TextField, '새 메모'), '옛 메모');
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
      expect(m.lib.books['b1']!.memo, '옛 메모');
    });
  });

  group('태그 시트', () {
    setUp(() {
      fakeDb();
      LibraryModel.instance
        ..useForTest(_lib())
        ..writeChanges = (_) async {};
    });
    Future<void> open(WidgetTester t) async {
      await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => Scaffold(body: Center(child: TextButton(onPressed: () => showTagSheet(c, 'b1'), child: const Text('열기')))))));
      await t.tap(find.text('열기'));
      await t.pumpAndSettle();
    }

    testWidgets("적고 바로 '완료'를 눌러도 태그가 붙는다", (t) async {
      await open(t);
      await t.enterText(find.byType(TextField), '겨울에 읽기');
      await t.pump();
      await t.tap(find.text('완료'));
      await t.pumpAndSettle();
      expect(LibraryModel.instance.lib.books['b1']!.tags, ['겨울에 읽기']);
      expect(find.text('완료'), findsNothing);
    });

    testWidgets('스무 자를 넘으면 자르지 않고 알린다', (t) async {
      await open(t);
      await t.enterText(find.byType(TextField), '가' * 26);
      await t.pump();
      expect(find.textContaining('20자까지 적을 수 있어요'), findsOneWidget);
      await t.tap(find.text('완료'));
      await t.pumpAndSettle();
      expect(LibraryModel.instance.lib.books['b1']!.tags, isEmpty);
      expect(find.text('완료'), findsOneWidget, reason: '적은 글을 두고 닫지 않는다');
    });
  });

  testWidgets('저장하는 동안 뒤로를 눌러도 화면이 닫히지 않는다', (t) async {
    var saving = true;
    late StateSetter set;
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.push(
              c,
              MaterialPageRoute<void>(
                builder: (_) => StatefulBuilder(builder: (_, s) {
                  set = s;
                  return DraftGuard(dirty: () => true, saving: saving, child: const Scaffold(body: Text('쓰기 화면')));
                }),
              ),
            ),
            child: const Text('열기'),
          ),
        ),
      ),
    ));
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('쓰기 화면'), findsOneWidget);
    expect(find.text('나가기'), findsNothing, reason: '저장 중에는 묻지도 않는다');
    set(() => saving = false);
    await t.pump();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('쓰기 화면'), findsOneWidget, reason: '쓴 글이 있으면 묻는다');
  });

  testWidgets('여러 줄 칸의 엔터는 줄바꿈, 한 줄 칸은 완료', (t) async {
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          Field(label: '문장', value: '', multiline: true, onChange: (_) {}),
          Field(label: '제목', value: '', onChange: (_) {}),
        ]),
      ),
    ));
    final f = t.widgetList<TextField>(find.byType(TextField)).toList();
    expect([f[0].textInputAction, f[1].textInputAction], [TextInputAction.newline, TextInputAction.done]);
  });
}
