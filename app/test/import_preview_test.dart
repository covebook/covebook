// 책 목록 가져오기 화면(2026-12-17 사용자 '폰에서 어떻게 가져왔는지 보여주고 수정 버튼 누르면 수정할 수 있게 하고 x하면 빠지게'):
// 미리 보기 · 빼기와 다시 넣기 · 수정 시트 · AI로 읽기(알리고 눌렀을 때만 보낸다) · 큰 글씨
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:chaekjang/db/library_write.dart' show applyLocalChanges;
import 'package:chaekjang/domain/book_list_import.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/features/book/import_list_screen.dart';
import 'package:chaekjang/services/api_error.dart';
import 'package:chaekjang/services/book_list_ai.dart';
import 'package:chaekjang/services/book_search.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/ui/draft_guard.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:chaekjang/ui/tap_settle.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';

import 'sentence_pick_test.dart' show fakeDb;

const t0 = '2026-12-01T01:00:00.000Z';

BookCandidate _c(String title, String author) => BookCandidate(key: title, title: title, authors: [author], sourceName: 'YES24', publisher: '출판사', publishedAt: '2020-01-01');

final _shelf = [_c('소년이 온다', '한강'), _c('데미안', '헤르만 헤세'), _c('모순', '양귀자'), _c('아몬드', '손원평'), _c('아주아주 긴 제목을 가진 책은 줄임표로 줄어들어야 하고 화면 밖으로 넘치면 안 된다', '이름이 아주 긴 지은이')];

Future<SearchResult> _search(String q) async =>
    (ok: true, items: [for (final c in _shelf) if (q.contains(c.title) || c.title.contains(q)) c], provider: 'YES24', reason: null, message: null, diag: null);

const _csv = '제목,저자,상태,완독일,별점\n'
    '소년이 온다,한강,완독,2025-03-05,4.5\n'
    '데미안,헤르만 헤세,완독,,\n'
    '모순,양귀자,읽는 중,,\n'
    '아몬드,손원평,,,\n'
    '없는 책,아무개,,,\n';

Future<void> _open(WidgetTester t, ImportDeps deps, {Size size = const Size(390, 844), double text = 1}) async {
  t.view.physicalSize = size * 3;
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(text)), child: child!),
    home: ImportListScreen(deps: deps),
  ));
  await _tap(t, find.text('파일 고르기'));
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
  await t.pumpAndSettle();
}

ImportDeps _deps(String name, List<int> bytes, {bool ai = false, Future<AiBookList> Function(List<int>)? read}) =>
    ImportDeps(pick: () async => (name: name, bytes: bytes), search: _search, aiReady: () async => ai, aiRead: read ?? (_) async => throw StateError('보내면 안 된다'));

void main() {
  setUp(() {
    fakeDb();
    TapSettle.reset();
    LibraryModel.instance
      ..useForTest(Library(
        editions: {'ed1': Edition(id: 'ed1', title: '아몬드', authors: const ['손원평'], source: 'photo', createdAt: t0, updatedAt: t0)},
        books: {'bk1': MyBook(id: 'bk1', editionId: 'ed1', status: ReadStatus.paused, createdAt: t0, updatedAt: t0)},
      ))
      ..writeChanges = (_) async {};
  });
  tearDown(() => LibraryModel.instance.writeChanges = applyLocalChanges);

  for (final (size, text) in [(const Size(390, 844), 1.0), (const Size(320, 700), 2.0)]) {
    testWidgets('감상 · 태그 · 지난 회차도 옮긴다고 먼저 보인다(폭 ${size.width} · 글자 $text배)', (t) async {
      await _open(
          t,
          _deps(
              'a.csv',
              utf8.encode('제목,저자,상태,시작일,완독일,감상,태그,인상 깊은 구절\n'
                  '소년이 온다,한강,완독,2025-03-01,2025-03-05,오래 남는다,"소설, 한국",첫 문장\n'
                  '소년이 온다,한강,완독,,2024-01-02,,,둘째 문장\n')),
          size: size,
          text: text);
      expect(t.takeException(), isNull);
      expect(find.bySemanticsLabel(RegExp(r'^소년이 온다, 한강, .*한줄평, 태그\s2개, 갈피\s2개, 지난\s완독\s1번$')), findsOneWidget);
      await _tap(t, find.bySemanticsLabel('‘소년이 온다’ 수정').first);
      expect(find.bySemanticsLabel(RegExp('2025년 3월 1일 시작')), findsOneWidget);
      expect(t.takeException(), isNull);
      if (Platform.environment['IMPORT_SHOT'] case final dir?) {
        final b = t.renderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary).first);
        await t.runAsync(() async {
          final img = await b.toImage(pixelRatio: 2);
          await File('$dir/import-$text.png').writeAsBytes((await img.toByteData(format: ImageByteFormat.png))!.buffer.asUint8List());
        });
      }
    });
  }

  for (final (size, text) in [(const Size(390, 844), 1.0), (const Size(320, 700), 2.0)]) {
    testWidgets('수정 시트에 갈피로 들어갈 문장과 쪽수가 보인다(폭 ${size.width} · 글자 $text배)', (t) async {
      await _open(
          t,
          _deps('a.csv', utf8.encode('제목,저자,상태,문장,페이지\n소년이 온다,한강,완독,첫 문장,12\n소년이 온다,한강,완독,둘째 문장 (p.30),\n소년이 온다,한강,완독,셋째 문장,\n소년이 온다,한강,완독,넷째 문장,77\n소년이 온다,한강,완독,다섯째 문장,80\n모순,양귀자,읽는 중,,\n')),
          size: size,
          text: text);
      await _tap(t, find.bySemanticsLabel('‘소년이 온다’ 수정').first);
      expect(find.bySemanticsLabel('갈피 5개'), findsOneWidget);
      for (final s in ['첫 문장, 12쪽', '둘째 문장, 30쪽', '셋째 문장']) {
        expect(find.bySemanticsLabel(s), findsOneWidget, reason: s);
      }
      expect(find.bySemanticsLabel('넷째 문장, 77쪽'), findsNothing);
      await _tap(t, find.text('더 보기'));
      expect(find.bySemanticsLabel('넷째 문장, 77쪽'), findsOneWidget);
      expect(find.text('더 보기'), findsNothing);
      expect(t.takeException(), isNull);
      // 문장이 없는 책에는 구역이 없다
      Navigator.of(t.element(find.text('가져올 책 수정'))).pop();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      await _tap(t, find.bySemanticsLabel('‘모순’ 수정').first);
      expect(find.bySemanticsLabel(RegExp('^갈피')), findsNothing);
    });
  }

  testWidgets('가져온 것을 먼저 보인다: 상태 · 완독일 · 별점, 오늘 완독으로 들어갈 책 수, 빼기 · 다시 넣기', (t) async {
    await _open(t, _deps('a.csv', utf8.encode(_csv)));
    expect(find.textContaining('찾은 책', findRichText: true), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^소년이 온다, 한강, .*완독, 2025년 3월 5일, 별점\s4\.5$')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^데미안, .*완독, 오늘$')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^모순, .*읽는 중$')), findsOneWidget);
    expect(find.text('완독일이 없는 1권은 오늘 완독으로 넣어요'), findsOneWidget);
    expect(find.text('3권 추가'), findsOneWidget);
    expect(find.textContaining('이미 내 책에 있는 책', findRichText: true), findsOneWidget);
    expect(find.textContaining('찾지 못한 책', findRichText: true), findsOneWidget);
    // ×로 빼면 '뺀 책'으로, 오늘 완독 안내도 함께 준다
    await _tap(t, find.bySemanticsLabel('‘데미안’ 빼기'));
    expect(find.text('2권 추가'), findsOneWidget);
    expect(find.textContaining('뺀 책', findRichText: true), findsOneWidget);
    expect(find.textContaining('오늘 완독으로'), findsNothing);
    await t.pump(const Duration(seconds: 1));
    await _tap(t, find.bySemanticsLabel('‘데미안’ 다시 넣기'));
    expect(find.text('3권 추가'), findsOneWidget);
    // 모두 빼기 · 모두 넣기
    await _tap(t, find.text('모두 빼기'));
    expect(find.text('모두 뺐어요. 넣을 책을 ‘뺀 책’에서 다시 넣어 주세요.'), findsOneWidget);
    expect(find.text('모두 빼기'), findsNothing);
    await t.pump(const Duration(seconds: 1));
    await _tap(t, find.text('모두 넣기'));
    expect(find.text('3권 추가'), findsOneWidget);
    expect(find.text('모두 넣기'), findsNothing);
  });

  testWidgets('하나를 빼고 나머지를 추가하면: 다 추가했다고 알리고, 뺀 책이 남아 있어도 묻지 않고 나간다', (t) async {
    final got = <String>[];
    await _open(
        t,
        ImportDeps(
          pick: () async => (name: 'a.csv', bytes: utf8.encode('제목,저자,상태\n소년이 온다,한강,읽고 싶음\n데미안,헤르만 헤세,읽고 싶음\n')),
          search: _search,
          aiReady: () async => false,
          add: (_, picks, {marks = const {}}) async {
            got.addAll(picks.map((p) => p.book.title));
            return (ids: ['bk9'], added: {0}, left: 0, placed: 1, kept: 0, full: false, failed: <String>[], error: null);
          },
        ));
    await _tap(t, find.bySemanticsLabel('‘데미안’ 빼기'));
    await _tap(t, find.text('1권 추가'));
    expect(got, ['소년이 온다']);
    await _tap(t, find.text('계속 추가'));
    expect(find.text('고른 책을 모두 추가했어요.'), findsOneWidget);
    expect(find.textContaining('모두 뺐어요'), findsNothing);
    final d = t.widget<DraftGuard>(find.byType(DraftGuard));
    expect(d.dirty(), isFalse, reason: '안 넣기로 한 책만 남았다');
    // 뺀 책을 다시 넣으면 남은 책이 되어 묻는다. 이미 넣은 책은 그대로라고 알린다
    await t.pump(const Duration(seconds: 1));
    await _tap(t, find.bySemanticsLabel('‘데미안’ 다시 넣기'));
    expect(t.widget<DraftGuard>(find.byType(DraftGuard)).dirty(), isTrue);
    expect(t.widget<DraftGuard>(find.byType(DraftGuard)).body, '추가한 책은 그대로 있고, 남은 책은 추가되지 않아요.');
  });

  testWidgets('수정: 상태 · 별점 · 다른 책으로 바꾸기, 이미 있는 책으로 바꾸면 넣지 않는다', (t) async {
    await _open(t, _deps('a.csv', utf8.encode(_csv)));
    await _tap(t, find.bySemanticsLabel('‘모순’ 수정'));
    expect(find.text('가져올 책 수정'), findsOneWidget);
    expect(find.text('완독일'), findsNothing);
    await _tap(t, find.text('완독'));
    expect(find.text('완독일'), findsOneWidget);
    expect(find.text('오늘'), findsWidgets);
    final star = t.getRect(find.bySemanticsLabel('별점 4점'));
    await t.tapAt(star.center - const Offset(6, 0));
    await t.pumpAndSettle();
    // 다시 찾기: 파일의 제목 · 저자로 찾아 두고, 다른 말로 찾아 고른다
    await _tap(t, find.text('책 다시 찾기'));
    expect(find.text('YES24 제공'), findsOneWidget);
    await t.enterText(find.byType(TextField), '데미');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    // 알림은 저절로 걷히므로 다 멎을 때까지 기다리지 않는다
    await t.tap(find.bySemanticsLabel(RegExp(r'^데미안, .*이 책으로 바꾸기$')));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    // 앞줄에 데미안이 이미 있다: 시트를 닫고 알린다
    expect(find.text('가져올 책 수정'), findsNothing);
    expect(find.text('목록에 이미 있는 책이에요.'), findsOneWidget);
    expect(find.text('2권 추가'), findsOneWidget);
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
  });

  testWidgets('수정한 상태와 별점이 줄에 보인다', (t) async {
    await _open(t, _deps('a.csv', utf8.encode(_csv)));
    await _tap(t, find.bySemanticsLabel(RegExp(r'^모순, .*읽는 중$')));
    await _tap(t, find.text('완독'));
    await t.tapAt(t.getRect(find.bySemanticsLabel('별점 4점')).center - const Offset(6, 0));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(195, 20));
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp(r'^모순, .*완독, 오늘, 별점\s3\.5$')), findsOneWidget);
    expect(find.text('완독일이 없는 2권은 오늘 완독으로 넣어요'), findsOneWidget);
  });

  testWidgets('작은 화면 · 글자 2배 · 긴 제목에서도 넘치지 않는다(목록 · 수정 · 다시 찾기)', (t) async {
    final long = _shelf.last.title;
    await _open(t, _deps('a.csv', utf8.encode('$_csv$long,이름이 아주 긴 지은이,완독,2025-03-05,4.5\n')), size: const Size(320, 568), text: 2);
    await _tap(t, find.bySemanticsLabel('‘$long’ 수정'));
    expect(find.text('가져올 책 수정'), findsOneWidget);
    await _tap(t, find.text('책 다시 찾기'));
    expect(t.takeException(), isNull);
  });

  group('AI로 읽기', () {
    final memo = utf8.encode('올해 읽은 것들\n소년이 온다 한강 좋았다\n데미안 헤세\n');
    final found = (
      parse: parseAiRows(const [
        (line: 2, title: '소년이 온다', author: '한강', publisher: '', isbn: '', status: 'read', finished: '', rating: ''),
        (line: 3, title: '데미안', author: '헤세', publisher: '', isbn: '', status: 'read', finished: '', rating: ''),
      ]),
      unread: 2,
    );

    testWidgets('알림을 보고 눌러야만 보낸다, 받은 줄은 같은 미리 보기로', (t) async {
      final sent = <List<int>>[];
      await _open(t, _deps('메모.txt', memo, ai: true, read: (b) async {
        sent.add(b);
        return found;
      }));
      expect(find.text('‘제목’, ‘저자’ 같은 열 이름이 없어요. AI로 읽으면 더 정확하게 찾아요.'), findsOneWidget);
      expect(find.text('이대로 찾기'), findsOneWidget);
      await _tap(t, find.text('AI로 읽기'));
      expect(find.textContaining('Google(미국)의 AI로 보내'), findsOneWidget);
      await _tap(t, find.text('취소'));
      expect(sent, isEmpty);
      await _tap(t, find.text('AI로 읽기'));
      await _tap(t, find.text('AI로 읽기').last);
      expect(sent, [memo]);
      expect(find.text('2권 추가'), findsOneWidget);
      expect(find.text('AI가 잘못 읽은 책이 있을 수 있어요. 넣기 전에 확인해 주세요. 파일의 2줄은 읽지 못했어요.'), findsOneWidget);
    });

    testWidgets('이대로 찾기는 보내지 않고 앱이 짐작한 대로', (t) async {
      await _open(t, _deps('메모.txt', utf8.encode('소년이 온다\n데미안\n'), ai: true));
      await _tap(t, find.text('이대로 찾기'));
      expect(find.text('2권 추가'), findsOneWidget);
      expect(find.textContaining('AI가'), findsNothing);
    });

    testWidgets('서버에 AI가 없으면 단추 없이 지금 안내', (t) async {
      await _open(t, _deps('old.csv', const [0xFF, 0xFF, 0xB8, 0xF1, 0x0A]));
      expect(find.text('AI로 읽기'), findsNothing);
      expect(find.textContaining('파일의 글자를 읽지 못했어요.'), findsOneWidget);
    });

    testWidgets('책 목록이 아니면 알리고 단추를 거둔다, 다른 실패는 다시 누를 수 있게 남긴다', (t) async {
      var fail = ApiError(429, 'import_limit', '오늘은 AI로 더 읽을 수 없어요. 내일 다시 시도해 주세요');
      await _open(t, _deps('note.md', utf8.encode('회의록'), ai: true, read: (_) async => throw fail));
      expect(find.text('이대로 찾기'), findsNothing);
      await _tap(t, find.text('AI로 읽기'));
      await _tap(t, find.text('AI로 읽기').last);
      expect(find.text('오늘은 AI로 더 읽을 수 없어요. 내일 다시 시도해 주세요.'), findsOneWidget);
      fail = ApiError(422, 'not_book_list', '파일에서 책 목록을 찾지 못했어요');
      await _tap(t, find.text('AI로 읽기'));
      await _tap(t, find.text('AI로 읽기').last);
      expect(find.text('파일에서 책 목록을 찾지 못했어요.'), findsOneWidget);
      expect(find.text('AI로 읽기'), findsNothing);
    });

    testWidgets('읽는 사이 서버의 AI가 꺼지면 평소대로: 짐작해 읽은 것으로 바로 찾고, 짐작한 것이 없으면 읽지 못했다고 알린다', (t) async {
      Future<AiBookList> off(List<int> _) async => throw ApiError(503, 'ai_off', '지금은 AI로 읽을 수 없어요');
      await _open(t, _deps('메모.txt', utf8.encode('소년이 온다\n데미안\n'), ai: true, read: off));
      await _tap(t, find.text('AI로 읽기'));
      // 토스트는 기다리면 저절로 걷혀서 한 걸음씩 본다
      await t.tap(find.text('AI로 읽기').last);
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      expect(find.byWidgetPredicate((w) => w is Text && (w.data ?? w.textSpan?.toPlainText() ?? '').replaceAll('\u2060', '') == '지금은 AI를 쓸 수 없어 파일에 적힌 대로 찾아요.'), findsOneWidget);
      await t.pumpAndSettle();
      expect(find.text('2권 추가'), findsOneWidget);
      await t.pumpWidget(const SizedBox());

      await _open(t, _deps('note.md', utf8.encode('회의록'), ai: true, read: off));
      await _tap(t, find.text('AI로 읽기'));
      await _tap(t, find.text('AI로 읽기').last);
      expect(find.text('CSV, 엑셀(.xlsx) 파일만 읽을 수 있어요.'), findsOneWidget);
      expect(find.text('AI로 읽기'), findsNothing);
    });

    testWidgets('깨끗한 표는 AI를 묻지 않는다', (t) async {
      await _open(t, _deps('a.csv', utf8.encode(_csv), ai: true));
      expect(find.text('3권 추가'), findsOneWidget);
      expect(find.byType(IconRow), findsNWidgets(3));
    });
  });
}
