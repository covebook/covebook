// 목록 파일의 완독일 · 별점(2026-12-17): 열 찾기, 날짜 모양, 별점 만점 맞추기, 서재에 넣기, AI가 읽은 줄도 같은 규칙
import 'dart:convert';

import 'package:chaekjang/db/library_write.dart' show applyLocalChanges;
import 'package:chaekjang/domain/book_list_import.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/services/book_list_ai.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sentence_pick_test.dart' show fakeDb;

final _now = DateTime(2026, 12, 17, 9);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('완독일: 여러 모양을 읽고, 미래 · 없는 날짜 · 해가 없는 날짜는 비운다', () {
    for (final s in ['2026-03-05', '2026/3/5', '2026.3.5', '2026. 3. 5.', '2026년 3월 5일', '20260305', '2026-03-05 21:30', '2026-03-05T00:00:00.000', '46086', '46086.75', '2026.2.27 ~ 2026.3.5']) {
      expect(finishedOf(s, now: _now), '2026-03-05', reason: s);
    }
    expect(finishedOf('2024-02-29', now: _now), '2024-02-29');
    expect(finishedOf('2026-12-17', now: _now), '2026-12-17');
    for (final s in ['', '2026-12-18', '2027.1.1', '2026-02-30', '2026-13-01', '3/5', '3월 5일', '2026년 3월', '완독', '12345', '99999', '1500-01-01', '9788936434120']) {
      expect(finishedOf(s, now: _now), isNull, reason: s);
    }
  });

  group('별점', () {
    test('한 칸의 모양: 별 · n/m · 만점 글', () {
      expect(ratingsOf(['★★★★☆', '★★★½', '⭐⭐⭐⭐⭐', '★4.5', '4/5', '8/10', '10점 만점에 7점', '4.5점', '☆☆☆☆☆', '좋음', '', '0']), [4, 3.5, 5, 4.5, 4, 4, 3.5, 4.5, null, null, null, null]);
    });
    test('숫자만 있으면 열에서 가장 큰 값으로 만점을 정한다', () {
      expect(ratingsOf(['4', '5', '3.5']), [4, 5, 3.5]);
      expect(ratingsOf(['9', '10', '7', '0']), [4.5, 5, 3.5, null]);
      expect(ratingsOf(['95', '80', '50', '1']), [5, 4, 2.5, 0.5]);
      expect(ratingsOf(['1200', '3']), [null, null]); // 별점이 아닌 열
    });
    test('열 이름에 만점이 적혀 있으면 그것으로(모두 5 이하여도)', () {
      expect(ratingsOf(['4', '5'], header: '별점(10점 만점)'), [2, 2.5]);
      expect(ratingsOf(['4', '5'], header: 'Rating (out of 10)'), [2, 2.5]);
      expect(ratingsOf(['4', '5'], header: '별점/5'), [4, 5]);
    });
  });

  test('한국어 열: 완독일이 있고 상태가 비면 완독, 읽는 중인 책의 날짜는 쓰지 않는다', () {
    final p = parseTable([
      ['제목', '저자', '상태', '반납 예정일', '완독일', '평균 평점', '내 별점'],
      ['소년이 온다', '한강', '', '2026-04-01', '2026.3.5', '9.8', '4'],
      ['데미안', '헤르만 헤세', '읽는 중', '', '2026.3.6', '9.1', ''],
      ['모순', '양귀자', '완독', '', '', '9.5', '4.5'],
      ['아몬드', '손원평', '', '', '2030-01-01', '8.8', '5'],
    ], now: _now);
    expect(p.columns['finished'], '완독일');
    expect(p.columns['rating'], '내 별점');
    expect([for (final r in p.rows) (r.status, r.finishedAt, r.rating)], [
      (ReadStatus.read, '2026-03-05', 4),
      (ReadStatus.reading, null, null),
      (ReadStatus.read, null, 4.5),
      (null, null, 5),
    ]);
    expect(p.guessed, isFalse);
  });

  test('굿리즈: My Rating · Date Read만, Average Rating · Date Added는 잡지 않는다', () {
    final p = parseTable([
      ['Book Id', 'Title', 'Author', 'ISBN13', 'My Rating', 'Average Rating', 'Publisher', 'Date Read', 'Date Added', 'Exclusive Shelf'],
      ['1', 'Normal People', 'Sally Rooney', '="9781984822178"', '4', '3.81', 'Hogarth', '2026/03/05', '2025/01/01', 'read'],
      ['2', 'Klara and the Sun', 'Kazuo Ishiguro', '', '0', '3.70', 'Faber', '', '2025/01/02', 'to-read'],
    ], now: _now);
    expect((p.columns['rating'], p.columns['finished']), ('My Rating', 'Date Read'));
    expect((p.rows[0].status, p.rows[0].finishedAt, p.rows[0].rating), (ReadStatus.read, '2026-03-05', 4));
    expect((p.rows[1].status, p.rows[1].finishedAt, p.rows[1].rating), (ReadStatus.want, null, null));
    // 그런 열만 있으면 없는 것으로
    final none = parseTable([
      ['Title', 'Average Rating', 'Date Added'],
      ['Normal People', '3.81', '2025/01/01'],
    ], now: _now);
    expect(none.columns.keys, ['title']);
    expect((none.rows.single.rating, none.rows.single.finishedAt, none.rows.single.status), (null, null, null));
  });

  test('엑셀: 날짜 칸과 일련번호', () {
    final x = Excel.createExcel();
    final sheet = x.getDefaultSheet()!;
    x.appendRow(sheet, [TextCellValue('제목'), TextCellValue('완독일'), TextCellValue('별점')]);
    x.appendRow(sheet, [TextCellValue('소년이 온다'), const DateCellValue(year: 2025, month: 3, day: 5), const IntCellValue(5)]);
    x.appendRow(sheet, [TextCellValue('데미안'), const IntCellValue(45721), const DoubleCellValue(3.5)]);
    final p = parseBookList(x.encode()!, '내 책.xlsx');
    expect([for (final r in p.rows) (r.finishedAt, r.rating, r.status)], [('2025-03-05', 5, ReadStatus.read), ('2025-03-05', 3.5, ReadStatus.read)]);
  });

  test('열 이름 없이 짐작했는지: 글자 메모만(ISBN 목록 · 머리줄 있는 표는 아니다)', () {
    expect(parseBookList(utf8.encode('소년이 온다 - 한강\n데미안 - 헤세\n'), '메모.txt').guessed, isTrue);
    expect(parseBookList(utf8.encode('내가 읽은 책 제목 모음\n소년이 온다\n데미안\n'), '메모.txt').guessed, isTrue);
    expect(parseBookList(utf8.encode('소년이 온다\n데미안\n'), 'a.csv').guessed, isTrue);
    expect(parseBookList(utf8.encode('9788936434120\n9788937460449\n'), 'a.txt').guessed, isFalse);
    expect(parseBookList(utf8.encode('제목,저자\n데미안,헤세\n'), 'a.txt').guessed, isFalse);
    expect(parseBookList(utf8.encode('제목\n데미안\n'), 'a.csv').guessed, isFalse);
  });

  group('AI로 읽기', () {
    test('서버 답을 파일의 표와 똑같이 읽는다(만점 · 미래 날짜 · 모르는 모양)', () {
      final r = aiListOf({
        'books': [
          {'line': 3, 'title': '소년이 온다', 'author': '한강', 'publisher': '창비', 'isbn': '9788936434120', 'status': 'read', 'finished': '2026-03-05', 'rating': '9'},
          {'line': 7, 'title': '데미안', 'author': '', 'isbn': '123', 'status': 'x', 'finished': '2030-01-01', 'rating': '10'},
          {'line': 8, 'title': '모순', 'status': 'want', 'rating': 7},
          {'line': 9, 'title': '  '},
          'x',
        ],
        'unread': 40,
      }, now: _now);
      expect(r.unread, 40);
      expect([for (final x in r.parse.rows) (x.line, x.title, x.isbn, x.status, x.finishedAt, x.rating)], [
        (3, '소년이 온다', '9788936434120', ReadStatus.read, '2026-03-05', 4.5),
        (7, '데미안', null, null, null, 5),
        (8, '모순', null, ReadStatus.want, null, null),
      ]);
      expect(aiListOf(null).parse.rows, isEmpty);
      expect(aiListOf({'books': 'no'}).parse.rows, isEmpty);
    });

    test('보낼 수 있는 파일: 글자 파일은 그대로, 엑셀은 글로, 그림 · PDF · 큰 파일은 보내지 않는다', () {
      final cp949 = [0xC1, 0xA6, 0xB8, 0xF1, 0x0A];
      expect(aiBytesOf(cp949, 'old.csv'), cp949);
      expect(aiBytesOf(utf8.encode('소년이 온다'), '메모'), isNotNull);
      expect(aiBytesOf(utf8.encode('%PDF-1.7 ...'), 'a.pdf'), isNull);
      expect(aiBytesOf([0xD0, 0xCF, 0x11, 0xE0, 1, 2], 'old.xls'), isNull);
      expect(aiBytesOf([1, 2, 0, 3], 'a.bin'), isNull);
      expect(aiBytesOf(const [], 'a.txt'), isNull);
      expect(aiBytesOf(List.filled(aiFileMax + 1, 0x61), 'a.txt'), isNull);
      final x = Excel.createExcel();
      final sheet = x.getDefaultSheet()!;
      x.appendRow(sheet, [TextCellValue('소년이 온다'), TextCellValue('한강')]);
      expect(utf8.decode(aiBytesOf(x.encode()!, 'a.xlsx')!), '소년이 온다\t한강');
      expect(aiBytesOf([0x50, 0x4B, 0x03, 0x04, 9], 'broken.xlsx'), isNull);
    });
  });

  group('서재에 넣기', () {
    setUp(() {
      fakeDb();
      LibraryModel.instance
        ..useForTest(Library())
        ..writeChanges = (_) async {};
    });
    tearDown(() => LibraryModel.instance.writeChanges = applyLocalChanges);
    final m = LibraryModel.instance;
    Future<String> add(ReadStatus s, {String? day, num? rating}) => m.addBook(title: '책', authors: const [], source: 'search', status: s, finishedAt: day, rating: rating);

    test('완독일과 별점을 그대로, 완독일이 없으면 오늘, 완독이 아니면 날짜를 쓰지 않는다', () async {
      final a = await add(ReadStatus.read, day: '2026-03-05', rating: 4.5);
      expect((m.lib.books[a]!.status, m.lib.books[a]!.rating), (ReadStatus.read, 4.5));
      final r = currentRound(m.lib, a)!;
      expect((r.startedAt, r.finishedAt), ('2026-03-05', '2026-03-05'));
      final b = await add(ReadStatus.read);
      expect(currentRound(m.lib, b)!.finishedAt, today(DateTime.now()));
      expect(m.lib.books[b]!.rating, isNull);
      final c = await add(ReadStatus.reading, day: '2026-03-05');
      expect(currentRound(m.lib, c)!.finishedAt, isNull);
      expect(currentRound(m.lib, c)!.startedAt, isNot('2026-03-05'));
      final d = await add(ReadStatus.want, day: '2026-03-05', rating: 3);
      expect((currentRound(m.lib, d), m.lib.books[d]!.rating), (null, 3));
    });
  });
}
