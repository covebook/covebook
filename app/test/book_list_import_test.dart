import 'dart:convert';

import 'package:chaekjang/domain/book_list_import.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/features/book/book_match.dart';
import 'package:chaekjang/services/book_search.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

BookCandidate _c(String title, {String? isbn, List<String> authors = const [], String? publisher, String? publishedAt}) =>
    BookCandidate(key: 'k:$title:$isbn', title: title, authors: authors, sourceName: 'YES24', isbn13: isbn, publisher: publisher, publishedAt: publishedAt);

void main() {
  group('ISBN', () {
    test('13자리는 검사 숫자가 맞을 때만, 10자리는 978을 붙여 13자리로', () {
      expect(isbn13Of('9788936434120'), '9788936434120');
      expect(isbn13Of('978-89-364-3412-0'), '9788936434120');
      expect(isbn13Of('ISBN 9788936434120'), '9788936434120');
      expect(isbn13Of('="9781984822178"'), '9781984822178'); // 굿리즈 내보내기 모양
      expect(isbn13Of('9788936434121'), isNull); // 검사 숫자 틀림
      expect(isbn13Of('8801234567893'), isNull); // 책(978·979)이 아닌 바코드
      expect(isbn13Of('8936434128'), '9788936434120');
      expect(isbn13Of('1984'), isNull);
      expect(isbn13Of(''), isNull);
    });
  });

  group('목록 표 읽기', () {
    test('한국어 머리 이름: 제목·저자·출판사·ISBN·상태', () {
      final p = parseTable([
        ['번호', '책 제목', '지은이', '출판사', 'ISBN', '읽기 상태'],
        ['1', '소년이 온다', '한강', '창비', '9788936434120', '다 읽음'],
        ['2', '데미안', '헤르만 헤세', '민음사', '', '읽고 싶은 책'],
        ['', '', '', '', '', ''],
        ['3', '작별하지 않는다', '한강', '문학동네', '', '읽는 중'],
      ]);
      expect(p.error, isNull);
      expect(p.columns, {'isbn': 'ISBN', 'title': '책 제목', 'author': '지은이', 'publisher': '출판사', 'status': '읽기 상태'});
      expect(p.rows.length, 3);
      expect(p.rows[0].isbn, '9788936434120');
      expect(p.rows[0].query, '9788936434120');
      expect(p.rows[0].status, ReadStatus.read);
      expect(p.rows[1].query, '데미안 헤르만 헤세');
      expect(p.rows[1].status, ReadStatus.want);
      expect(p.rows[2].status, ReadStatus.reading);
      expect(p.rows[2].line, 5);
    });

    test('영어 머리(굿리즈 모양)와 같은 ISBN 거르기', () {
      final p = parseTable([
        ['Book Id', 'Title', 'Author', 'ISBN13', 'Exclusive Shelf'],
        ['1', 'Normal People', 'Sally Rooney', '="9781984822178"', 'read'],
        ['2', 'Normal People', 'Sally Rooney', '="9781984822178"', 'to-read'],
        ['3', 'Klara and the Sun', 'Kazuo Ishiguro', '=""', 'currently-reading'],
      ]);
      expect(p.rows.length, 2);
      expect(p.duplicates, 1);
      expect(p.rows[0].status, ReadStatus.read);
      expect(p.rows[1].isbn, isNull);
      expect(p.rows[1].status, ReadStatus.reading);
    });

    test('머리줄이 없으면 내용으로 ISBN·제목 열을 짐작한다', () {
      final p = parseTable([
        ['9788936434120', '소년이 온다'],
        ['9788937460449', '데미안'],
      ]);
      expect(p.rows.map((r) => r.isbn), ['9788936434120', '9788937460449']);
      expect(p.rows.map((r) => r.title), ['소년이 온다', '데미안']);
    });

    test('CSV(UTF-8 BOM·따옴표·쉼표)와 TSV, 읽지 못하는 글자', () {
      final csv = utf8.encode('﻿제목,저자\n"채식주의자, 개정판",한강\n아몬드,손원평\n');
      final p = parseBookList(csv, 'list.csv');
      expect(p.rows.map((r) => r.title), ['채식주의자, 개정판', '아몬드']);
      final tsv = utf8.encode('title\tauthor\nIntermezzo\tSally Rooney\n');
      expect(parseBookList(tsv, 'list.tsv').rows.single.author, 'Sally Rooney');
      // UTF-8도 CP949도 아닌 파일(CP949는 import_apps_test.dart)
      expect(parseBookList([0xFF, 0xFF, 0xB8, 0xF1, 0x0A], 'old.csv').error, 'encoding');
      expect(parseBookList(utf8.encode('x'), 'list.pdf').error, 'format');
      expect(parseBookList(utf8.encode('제목\n\n'), 'empty.csv').error, 'empty');
    });

    test('엑셀(.xlsx): 숫자로 저장된 ISBN도 소수점 없이', () {
      final x = Excel.createExcel();
      final sheet = x.getDefaultSheet()!;
      x.appendRow(sheet, [TextCellValue('도서명'), TextCellValue('저자'), TextCellValue('ISBN')]);
      x.appendRow(sheet, [TextCellValue('소년이 온다'), TextCellValue('한강'), IntCellValue(9788936434120)]);
      x.appendRow(sheet, [TextCellValue('데미안'), TextCellValue('헤르만 헤세'), DoubleCellValue(9788937460449)]);
      final p = parseBookList(x.encode()!, '내 책.xlsx');
      expect(p.error, isNull);
      expect(p.rows.map((r) => r.isbn), ['9788936434120', '9788937460449']);
      expect(p.rows.map((r) => r.title), ['소년이 온다', '데미안']);
    });
  });

  test('같은 제목이 둘 넘게 나온 책만 출판사 · 연도를 보인다', () {
    BookCandidate c(String t) => BookCandidate(key: t, title: t, authors: const ['헤르만 헤세'], publisher: '민음사', publishedAt: '2000-12-20', sourceName: 'YES24');
    expect(repeatedTitles([c('데미안'), c('데미안 (양장)'), c('싯다르타')]), {normTitle('데미안')});
    expect(repeatedTitles([c('데미안'), c('싯다르타')]), isEmpty);
    expect(publisherLine(c('데미안')), '민음사 | 2000');
  });

  group('검색 결과 고르기', () {
    test('ISBN 줄은 같은 ISBN만(결과가 한 권뿐이면 그 책)', () {
      const row = ImportRow(line: 2, isbn: '9788936434120');
      final a = _c('다른 책', isbn: '9788937460449'), b = _c('소년이 온다', isbn: '9788936434120');
      expect(matchCandidate(row, [a, b]), b);
      expect(matchCandidate(row, [a]), a);
      expect(matchCandidate(row, [a, _c('또 다른 책', isbn: '9788932917245')]), isNull);
    });

    test('제목 줄은 제목이 같거나 겹치는 책 중 저자·출판사가 맞는 쪽', () {
      const row = ImportRow(line: 3, title: '데미안', author: '헤르만 헤세', publisher: '민음사');
      final other = _c('데미안', authors: ['Hermann Hesse'], publisher: '문학동네');
      final right = _c('데미안 (세계문학전집 44)', authors: ['헤르만 헤세'], publisher: '민음사');
      expect(matchCandidate(row, [other, right]), right);
      // 괄호 속까지 같은 판이 먼저(2026-12-17 QA: '아몬드'에 청소년판이 골라졌다)
      final teen = _c('아몬드 (청소년판)', authors: ['손원평']), plain = _c('아몬드', authors: ['손원평']);
      expect(matchCandidate(const ImportRow(line: 5, title: '아몬드', author: '손원평'), [teen, plain]), plain);
      expect(matchCandidate(const ImportRow(line: 5, title: '아몬드(청소년판)'), [plain, teen]), teen);
      expect(matchCandidate(const ImportRow(line: 4, title: '없는 책'), [other]), isNull);
    });

    test('내 서재에 있는 책: ISBN이 같거나, ISBN이 없으면 제목·첫 저자가 같은 책(숨긴 책은 빼고)', () {
      final lib = Library();
      const t = '2026-11-15T00:00:00Z';
      lib.editions['e1'] = Edition(id: 'e1', title: '소년이 온다', authors: const ['한강'], source: 'search', createdAt: t, updatedAt: t, isbn13: '9788936434120');
      lib.books['b1'] = MyBook(id: 'b1', editionId: 'e1', status: ReadStatus.want, createdAt: t, updatedAt: t);
      lib.editions['e2'] = Edition(id: 'e2', title: '데미안', authors: const ['헤르만 헤세'], source: 'manual', createdAt: t, updatedAt: t);
      lib.books['b2'] = MyBook(id: 'b2', editionId: 'e2', status: ReadStatus.want, createdAt: t, updatedAt: t, hiddenAt: t);
      expect(ownedBookId(lib, _c('소년이 온다', isbn: '9788936434120')), 'b1');
      expect(ownedBookId(lib, _c('소년이 온다', isbn: '9788954651134')), isNull); // 다른 판
      expect(ownedBookId(lib, _c('소년이 온다', authors: ['한강'])), 'b1');
      expect(ownedBookId(lib, _c('데미안', authors: ['헤르만 헤세'])), isNull); // 숨긴 책
    });

    test('ISBN 없이 넣은 책은 ISBN이 있는 검색 결과와도 제목 · 첫 저자로 견준다(2026-11-20 QA: 예시 CSV 세 권이 또 들어갔다)', () {
      final lib = Library();
      const t = '2026-11-15T00:00:00Z';
      lib.editions['e1'] = Edition(id: 'e1', title: '소년이 온다', authors: const ['한강'], source: 'photo', createdAt: t, updatedAt: t);
      lib.books['b1'] = MyBook(id: 'b1', editionId: 'e1', status: ReadStatus.read, createdAt: t, updatedAt: t);
      lib.editions['e2'] = Edition(id: 'e2', title: '데미안', authors: const ['헤르만 헤세'], source: 'manual', createdAt: t, updatedAt: t);
      lib.books['b2'] = MyBook(id: 'b2', editionId: 'e2', status: ReadStatus.reading, createdAt: t, updatedAt: t);
      lib.editions['e3'] = Edition(id: 'e3', title: '모순', authors: const ['양귀자'], source: 'manual', createdAt: t, updatedAt: t);
      lib.books['b3'] = MyBook(id: 'b3', editionId: 'e3', status: ReadStatus.want, createdAt: t, updatedAt: t);
      // 검색 결과(서버 YES24)는 ISBN · 부제 괄호가 붙어 온다
      expect(ownedBookId(lib, _c('소년이 온다', authors: ['한강'], isbn: '9788936434120')), 'b1');
      expect(ownedBookId(lib, _c('데미안 (세계문학전집 44)', authors: ['헤르만 헤세', '전영애'], isbn: '9788937460449')), 'b2');
      expect(ownedBookId(lib, _c('모순', authors: ['양귀자'], isbn: '9788998441012')), 'b3');
      // 제목은 같아도 저자가 다르면 다른 책
      expect(ownedBookId(lib, _c('모순', authors: ['다른 작가'], isbn: '9788998441012')), isNull);
    });

    test('둘 다 ISBN이 있으면 ISBN만 본다: 다른 판은 다른 책, 같은 ISBN 책이 제목만 같은 책보다 먼저', () {
      final lib = Library();
      const t = '2026-11-15T00:00:00Z';
      lib.editions['e1'] = Edition(id: 'e1', title: '소년이 온다', authors: const ['한강'], source: 'photo', createdAt: t, updatedAt: t);
      lib.books['b1'] = MyBook(id: 'b1', editionId: 'e1', status: ReadStatus.want, createdAt: t, updatedAt: t);
      lib.editions['e2'] = Edition(id: 'e2', title: '소년이 온다', authors: const ['한강'], source: 'search', createdAt: t, updatedAt: t, isbn13: '9788936434120');
      lib.books['b2'] = MyBook(id: 'b2', editionId: 'e2', status: ReadStatus.want, createdAt: t, updatedAt: t);
      expect(ownedBookId(lib, _c('소년이 온다', authors: ['한강'], isbn: '9788936434120')), 'b2');
      // 다른 ISBN: ISBN이 있는 b2와는 다른 판이지만 ISBN 없이 넣은 b1과는 같은 책으로 본다
      expect(ownedBookId(lib, _c('소년이 온다', authors: ['한강'], isbn: '9788954651134')), 'b1');
      lib.books.remove('b1');
      expect(ownedBookId(lib, _c('소년이 온다', authors: ['한강'], isbn: '9788954651134')), isNull);
    });

    test('결과 줄 출판사 · 연도', () {
      expect(publisherLine(_c('a', publisher: '창비', publishedAt: '2014-05-19')), '창비 | 2014');
      expect(publisherLine(_c('a', publishedAt: '2014')), '2014');
      expect(publisherLine(_c('a')), isNull);
    });
  });

  group('읽기 상태 글자(2026-11-19: 예시 파일 첫 줄 \'읽은 책\'이 읽기 전으로 들어갔다)', () {
    test('읽은 책 · 읽은책 · 읽음은 완독', () {
      expect(statusOf('읽은 책'), ReadStatus.read);
      expect(statusOf('읽은책'), ReadStatus.read);
      expect(statusOf('읽음'), ReadStatus.read);
      expect(statusOf('완독'), ReadStatus.read);
    });
    test('안 읽은 책 · 아직 안 읽음 · unread는 읽기 전', () {
      expect(statusOf('안 읽은 책'), ReadStatus.want);
      expect(statusOf('아직 안 읽음'), ReadStatus.want);
      expect(statusOf('unread'), ReadStatus.want);
      expect(statusOf('읽고 싶은'), ReadStatus.want);
      expect(statusOf('읽는 중'), ReadStatus.reading);
    });
    test('예시 CSV 세 줄은 완독 · 읽는 중 · 읽기 전', () {
      final rows = parseTable([
        ['제목', '저자', 'ISBN', '읽기 상태'],
        ['소년이 온다', '한강', '9788936434120', '읽은 책'],
        ['데미안', '헤르만 헤세', '', '읽는 중'],
        ['모순', '양귀자', '', '읽고 싶은'],
      ]).rows;
      expect([for (final r in rows) r.status], [ReadStatus.read, ReadStatus.reading, ReadStatus.want]);
    });
  });
}
