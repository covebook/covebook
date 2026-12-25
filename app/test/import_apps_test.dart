// 다른 독서 앱에서 내보낸 파일 가져오기(2026-12-23 사용자 '다른어플들 … 독서기록들 다 가져올 수 있게').
// 머리줄은 앱이 실제로 내보내는 것 그대로다(BookWyrm 저장소의 가져오기 시험 파일에서 확인). 내용은 지어낸 것
import 'dart:convert';

import 'package:chaekjang/db/library_write.dart' show applyLocalChanges;
import 'package:chaekjang/domain/book_list_import.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sentence_pick_test.dart' show fakeDb;

final _now = DateTime(2026, 12, 23, 9);

/// 머리줄 + {열 이름: 값} 줄들 → CSV 글
String _file(String head, List<Map<String, String>> rows, {String by = ','}) {
  final names = head.split(by);
  String q(String s) => '"${s.replaceAll('"', '""')}"';
  for (final r in rows) {
    expect(names, containsAll(r.keys));
  }
  return [head, for (final r in rows) names.map((n) => q(r[n] ?? '')).join(by)].join('\n');
}

ImportParse _read(String text, {String name = 'a.csv'}) => parseTable(readTable(utf8.encode(text), name)!, now: _now);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('굿리즈: 감상(HTML) · 비공개 메모 · 서재 이름은 태그로, 읽기 상태 서재와 평균 별점은 빼고', () {
    final p = _read(_file(
        'Book Id,Title,Author,Author l-f,Additional Authors,ISBN,ISBN13,My Rating,Average Rating,Publisher,Binding,Number of Pages,Year Published,Original Publication Year,Date Read,Date Added,Bookshelves,Bookshelves with positions,Exclusive Shelf,My Review,Spoiler,Private Notes,Read Count,Recommended For,Recommended By,Owned Copies,Original Purchase Date,Original Purchase Location,Condition,Condition Description,BCID',
        [
          {'Title': 'Normal People', 'Author': 'Sally Rooney', 'ISBN13': '="9781984822178"', 'My Rating': '4', 'Average Rating': '3.81', 'Date Read': '2026/03/05', 'Date Added': '2025/01/01', 'Bookshelves': 'favorites, book-club', 'Bookshelves with positions': 'favorites (#1)', 'Exclusive Shelf': 'read', 'My Review': '첫 줄<br/><br/><b>둘째</b> &amp; 셋째', 'Private Notes': '빌려줌'},
          {'Title': 'Klara and the Sun', 'Author': 'Kazuo Ishiguro', 'My Rating': '0', 'Bookshelves': 'to-read', 'Exclusive Shelf': 'to-read'},
          {'Title': 'Dune', 'Author': 'Frank Herbert', 'Exclusive Shelf': 'did-not-finish'},
        ]));
    final a = p.rows[0];
    expect((a.isbn, a.status, a.finishedAt, a.rating), ('9781984822178', ReadStatus.read, '2026-03-05', 4));
    expect((a.extras.note, a.extras.essay, a.extras.memo, a.extras.tags.join('/')), (null, '첫 줄\n\n둘째 & 셋째', '빌려줌', 'favorites/book-club'));
    expect((p.rows[1].status, p.rows[1].rating, p.rows[1].extras.isEmpty), (ReadStatus.want, null, true));
    expect(p.rows[2].status, ReadStatus.paused);
  });

  test('스토리그래프: 다시 읽은 날짜마다 회차, 반의 반 별점, 짧은 감상은 한줄평, 여러 저자면 첫 저자로 찾기', () {
    final p = _read(_file(
        'Title,Authors,Contributors,ISBN/UID,Format,Read Status,Date Added,Last Date Read,Dates Read,Read Count,Moods,Pace,Character- or Plot-Driven?,Strong Character Development?,Loveable Characters?,Diverse Characters?,Flawed Characters?,Star Rating,Review,Content Warnings,Content Warning Description,Tags,Owned?',
        [
          {'Title': 'Always Coming Home', 'Authors': 'Ursula K. Le Guin, Todd Barton', 'Read Status': 'read', 'Date Added': '2021/05/10', 'Last Date Read': '2023/01/09', 'Dates Read': '2021/05/01-2021/05/10, 2023/01/02-2023/01/09', 'Read Count': '2', 'Moods': 'calm', 'Star Rating': '4.25', 'Review': '<div>좋았다</div>', 'Tags': 'sf, 다시 읽기'},
          {'Title': 'Subprime', 'Authors': 'Tim Hwang', 'ISBN/UID': '9780374538651', 'Read Status': 'did-not-finish', 'Star Rating': ''},
          {'Title': 'Now', 'Authors': 'Someone', 'Read Status': 'currently-reading', 'Dates Read': '2020/01/01-2020/01/05, 2026/12/01-'},
        ]));
    final a = p.rows[0];
    expect(a.query, 'Always Coming Home Ursula K. Le Guin');
    expect((a.status, a.finishedAt, a.rating, a.extras.startedAt), (ReadStatus.read, '2023-01-09', 4.5, '2023-01-02'));
    expect(a.extras.past, [(start: '2021-05-01', finish: '2021-05-10')]);
    expect((a.extras.note, a.extras.essay, a.extras.tags.join('/')), ('좋았다', null, 'sf/다시 읽기'));
    expect(p.rows[1].status, ReadStatus.paused);
    expect((p.rows[2].status, p.rows[2].finishedAt, p.rows[2].extras.startedAt), (ReadStatus.reading, null, '2026-12-01'));
    expect(p.rows[2].extras.past, [(start: '2020-01-01', finish: '2020-01-05')]);
  });

  // 북적북적 · 북모리 · Hardcover의 열 이름과 상태 글자는 그 파일을 읽는 공개 저장소들의 코드와 시험에서 확인했다(2026-12-24)
  test('북적북적: 맡은 일이 붙은 저자, 0.0은 안 매긴 별점, 기대평은 메모, 상태 넷', () {
    final p = _read(_file('인덱스,제목,저자,출판사,독서상태,시작일,읽은 날짜,중단일,평점,한줄평,기대평', [
      {'인덱스': '1', '제목': '채식주의자', '저자': '한강 저/데보라 스미스 역', '출판사': '창비', '독서상태': '읽은 책', '시작일': '2026-11-01', '읽은 날짜': '2026-11-05', '평점': '4.5', '한줄평': '오래 남는다', '기대평': '선물 받음'},
      {'제목': '펀치', '저자': '서미애,송시우 저', '독서상태': '중단한 책', '시작일': '2026-10-01', '중단일': '2026-10-03', '평점': '0.0'},
      {'제목': '소년이 온다', '저자': '한강 저', '독서상태': '읽고 있는 책', '시작일': '2026-12-01'},
      {'제목': '흰', '저자': '한강', '독서상태': '읽고 싶은 책', '기대평': '궁금하다'},
    ]));
    final a = p.rows[0];
    expect(a.query, '채식주의자 한강');
    expect((a.status, a.finishedAt, a.rating, a.extras.startedAt, a.extras.note, a.extras.memo), (ReadStatus.read, '2026-11-05', 4.5, '2026-11-01', '오래 남는다', '선물 받음'));
    expect([for (final r in p.rows) r.status], [ReadStatus.read, ReadStatus.paused, ReadStatus.reading, ReadStatus.want]);
    expect((p.rows[1].query, p.rows[1].finishedAt, p.rows[1].rating), ('펀치 서미애', null, null));
    expect((p.rows[2].query, p.rows[2].extras.startedAt, p.rows[3].extras.memo), ('소년이 온다 한강', '2026-12-01', '궁금하다'));
  });

  test('저자 이름의 끝 글자는 맡은 일로 잘못 떼지 않는다', () {
    String q(String author) => ImportRow(line: 1, title: '책', author: author).query;
    expect(q('김영하 (지은이), 누구 (그림)'), '책 김영하');
    expect(q('김글'), '책 김글');
    expect(q('저'), '책 저');
  });

  const log = ['Read period', 'Star ratings', 'Comment', 'Read time'];
  const info = ['Title', 'Authors', 'Translators', 'Illustrators', 'Narrators', 'Publisher', 'Publication date', 'Language', 'ISBN', 'Book type', 'Total pages', 'Tags in use', 'Collections', 'Wishlist', 'Read status'];
  final groups = ['Book information', for (var i = 1; i < info.length; i++) '', 'Reading log 1', '', '', '', 'Reading log 2', '', '', ''];
  final names = [...info, ...log, ...log];
  List<String> book(String title, String status, List<String> logs, {String isbn = '', String tags = ''}) =>
      [title, 'Someone', '', '', '', '', '', '', isbn, '', '', tags, '', '', status, ...logs, for (var i = logs.length; i < 8; i++) ''];
  final shelf = [
    groups,
    names,
    book('Twice', "I've read it all!", ['1/11/2021 ~ 1/14/2021', '3', '처음엔 별로', '1h', '11/3/2026 ~ 11/5/2026', '4.75', '다시 읽으니 좋다', ''], tags: '#Fiction #Self Help'),
    book('Now', 'Reading', ['12/1/2026 ~ ', '0']),
    book('Quit', 'Gave up', ['2/1/2026 ~ 2/3/2026']),
    book('Rest', 'Pause', const []),
    book('Later', 'To read', const []),
  ];

  void checkShelf(ImportParse p) {
    final a = p.rows[0];
    expect((a.title, a.status, a.finishedAt, a.extras.startedAt, a.rating), ('Twice', ReadStatus.read, '2026-11-05', '2026-11-03', 5));
    expect(a.extras.past, [(start: '2021-01-11', finish: '2021-01-14')]);
    expect((a.extras.note, a.extras.essay, a.extras.memo, a.extras.tags.join('/')), ('다시 읽으니 좋다', '처음엔 별로', null, 'Fiction/Self Help'));
    expect([for (final r in p.rows) r.status], [ReadStatus.read, ReadStatus.reading, ReadStatus.paused, ReadStatus.paused, ReadStatus.want]);
    expect((p.rows[1].extras.startedAt, p.rows[1].finishedAt, p.rows[1].rating), ('2026-12-01', null, null));
    expect(p.rows[2].finishedAt, null);
  }

  test('북모리: 두 줄 머리글, 회차마다 기간 · 별점 · 평', () {
    final p = parseTable(shelf, now: _now);
    checkShelf(p);
    expect([for (final r in p.rows) r.line], [3, 4, 5, 6, 7]); // 파일의 줄 번호 그대로
  });

  test('북모리 CSV: 회차가 열 이름에 붙은 모양', () {
    checkShelf(parseTable([
      [...info, for (final n in log) 'Reading log 1 - $n', for (final n in log) 'Reading log 2 - $n'],
      ...shelf.skip(2),
    ], now: _now));
  });

  test('북모리 한국어: 회차가 하나, 연월일 날짜, 그만 읽었어요는 완독이 아니다', () {
    final p = parseTable([
      ['제목', '저자', '독서 상태', '독서 기간', '별점', '한줄평'],
      ['가', '나', '다 읽었어요!', '2026. 11. 3. ~ 2026. 11. 5.', '4', '좋다'],
      ['다', '라', '그만 읽었어요', '2026. 1. 1. ~ 2026. 1. 2.', '', ''],
      ['마', '바', '읽고있는 중', '2026. 12. 1. ~', '', ''],
      ['사', '아', '잠시 중단함', '', '', ''],
    ], now: _now);
    expect((p.rows[0].finishedAt, p.rows[0].extras.startedAt, p.rows[0].rating, p.rows[0].extras.note), ('2026-11-05', '2026-11-03', 4, '좋다'));
    expect([for (final r in p.rows) r.status], [ReadStatus.read, ReadStatus.paused, ReadStatus.reading, ReadStatus.paused]);
    expect((p.rows[1].finishedAt, p.rows[2].extras.startedAt), (null, '2026-12-01'));
  });

  test('해가 뒤에 오는 날짜: 월과 일의 차례는 파일 전체로 정하고, 영어 달 이름도 읽는다', () {
    List<String?> days(List<String> cells) => [
          for (final r in parseTable([
            ['Title', 'Status', 'Date Finished'],
            for (final (i, c) in cells.indexed) ['$i번', 'Read', c],
          ], now: _now).rows)
            r.finishedAt,
        ];
    expect(days(['3/5/2026', '1/14/2021']), ['2026-03-05', '2021-01-14']);
    expect(days(['3/5/2026', '14/1/2021']), ['2026-05-03', '2021-01-14']);
    expect(days(['Nov 3, 2026', 'September 9, 2025']), ['2026-11-03', '2025-09-09']);
    expect(days(['2026-03-05', '2026.3.5', '31/31/2026']), ['2026-03-05', '2026-03-05', null]);
  });

  test('노션 표: 제목 열이 이름 · Name이어도 읽고, 책 기록이 아닌 이름표는 제목으로 보지 않는다', () {
    final ko = parseTable([
      ['이름', '저자', '상태', '별점', '시작', '완독', '태그'],
      ['모순', '양귀자', '완독', '⭐️⭐️⭐️⭐️', '2025년 3월 1일', '2025년 3월 9일', '소설, 한국'],
    ], now: _now);
    final b = ko.rows.single;
    expect((b.query, b.status, b.rating, b.extras.startedAt, b.finishedAt), ('모순 양귀자', ReadStatus.read, 4, '2025-03-01', '2025-03-09'));
    expect((ko.guessed, b.extras.tags.length), (false, 2));
    final en = parseTable([
      ['Name', 'Author', 'Status', 'Score /5', 'Started', 'Finished'],
      ['모순', '양귀자', 'Finished', '⭐️⭐️⭐️⭐️⭐️', 'March 1, 2025', 'March 9, 2025'],
    ], now: _now).rows.single;
    expect((en.title, en.rating, en.extras.startedAt, en.finishedAt), ('모순', 5, '2025-03-01', '2025-03-09'));
    expect(parseTable([['이름', '전화번호'], ['가', '나']], now: _now).columns, isEmpty);
    // 제목 열이 따로 있으면 그것이 먼저다
    expect(parseTable([['이름', '책 제목', '저자'], ['가', '모순', '양귀자']], now: _now).rows.single.title, '모순');
  });

  test('해를 두 자리로 적은 날짜: 한국어 파일에서만 앞자리를 해로 읽는다', () {
    String? day(List<String> head, String c) => parseTable([head, ['모순', '완독', c]], now: _now).rows.single.finishedAt;
    const ko = ['제목', '상태', '완독일'];
    expect([for (final c in ['25.03.09', '25년 3월 9일', '25-3-9', '25.03.01-25.03.09', '2025.03.09', '3/9/2025', '25.13.40', '99.01.01']) day(ko, c)],
        ['2025-03-09', '2025-03-09', '2025-03-09', '2025-03-09', '2025-03-09', '2025-03-09', null, null]);
    expect(day(['Title', 'Status', 'Date Finished'], '09.03.25'), isNull);
  });

  test('북모리 엑셀: 책마다 있는 문장 시트는 그 책에, 어느 책인지 모르면 붙이지 않고 센다', () {
    const long = 'A Very Long Title That Does Not Fit';
    final x = Excel.createExcel();
    void sheet(String name, List<List<String>> rows) {
      for (final r in rows) {
        x[name].appendRow([for (final c in r) TextCellValue(c)]);
      }
    }

    sheet('Books', [...shelf, book(long, 'Reading', const []), book('Same', 'To read', const []), book('Same', 'To read', const [])]);
    x.delete('Sheet1');
    sheet('Notes (Twice)', [
      ['Twice'],
      ['Date', 'Page', 'Type', 'Note'],
      ['11/4/2026', 'p. 72', 'Book Content', '첫 문장'],
      ['11/4/2026', 'p. 80', 'My thoughts', '내 생각'],
      ['', '', 'Book Content', '쪽 없는 문장'],
    ]);
    sheet('Notes (A Very Long Title That D', [
      [long],
      ['Note'],
      ['잘린 이름의 책'],
    ]);
    sheet('Notes (Same)', [
      ['Same'],
      ['Note'],
      ['어느 책일까'],
    ]);
    final p = parseBookList(x.encode()!, 'bookmory.xlsx');
    final a = p.rows[0];
    expect(a.extras.quotes, [(text: '첫 문장', page: 72), (text: '쪽 없는 문장', page: null)]);
    expect(a.extras.memo, '내 생각 (p.80)');
    expect((a.finishedAt, a.extras.past.length), ('2026-11-05', 1));
    expect(p.rows.firstWhere((r) => r.title == long).extras.quotes, [(text: '잘린 이름의 책', page: null)]);
    expect((p.lostNotes, p.rows.where((r) => r.title == 'Same').every((r) => r.extras.isEmpty)), (1, true));
  });

  test('Hardcover: 비공개 메모 · 태그 · 옮긴이가 붙은 저자, 판 번호가 아닌 ISBN 13', () {
    final p = _read(_file(
        'Title,Author,Series,Status,Privacy,Hardcover Book ID,Hardcover Edition ID,ISBN 10,ISBN 13,ASIN,Media,Country Code,Language Code,Binding,Pages,Duration in Seconds,Publish Date,Publisher,Genres,Moods,Tags,Content Warnings,Lists,Date Added,Date Started,Date Finished,Rating,Review,Review Contains Spoilers,Sponsored Review,Review Date,Review URL,Review Media URL,Private Notes,Owned,Compilation,Review Slate',
        [
          {'Title': 'The Vegetarian', 'Author': 'Han Kang, Deborah Smith (Translator)', 'Status': 'Read', 'Privacy': 'Public', 'ISBN 13': '9781984822178', 'Pages': '188', 'Publish Date': '2016-02-02', 'Publisher': 'Hogarth', 'Genres': 'Fiction', 'Tags': 'korea', 'Date Added': '2025-01-01', 'Date Started': '2025-01-20', 'Date Finished': '2025-01-23', 'Rating': '4.5', 'Review': '강렬하다', 'Review Date': '2025-01-24', 'Private Notes': '빌린 책'},
          {'Title': 'Dune', 'Author': 'Frank Herbert', 'Status': 'Want to Read'},
          {'Title': 'Now', 'Author': 'Someone', 'Status': 'Currently Reading', 'Date Started': '2026-12-01'},
        ]));
    final a = p.rows[0];
    expect((a.isbn, a.publisher, a.status, a.finishedAt, a.rating), ('9781984822178', 'Hogarth', ReadStatus.read, '2025-01-23', 4.5));
    expect((a.extras.startedAt, a.extras.note, a.extras.memo, a.extras.tags.join('/')), ('2025-01-20', '강렬하다', '빌린 책', 'korea'));
    expect((p.rows[1].status, p.rows[2].status, p.rows[2].extras.startedAt), (ReadStatus.want, ReadStatus.reading, '2026-12-01'));
  });

  test('라이브러리싱(탭으로 나눈 파일): 대괄호 날짜 · ISBN', () {
    final p = _read(
        _file('Book Id\tTitle\tSort Character\tPrimary Author\tPrimary Author Role\tSecondary Author\tSecondary Author Roles\tPublication\tDate\tReview\tRating\tComment\tPrivate Comment\tSummary\tMedia\tPage Count\tAcquired\tDate Started\tDate Read\tBarcode\tBCID\tTags\tCollections\tISBN\tISBNs\tEntry Date', [
          {'Title': 'Marelle', 'Primary Author': 'Cortazar, Julio', 'Date': '1979', 'Review': "chef d'oeuvre", 'Rating': '4.5', 'Private Comment': '파리에서 삼', 'Date Started': '[2007-04-16]', 'Date Read': '[2007-05-08]', 'Tags': 'roman, espagnol', 'Collections': 'Your library', 'ISBN': '[2070291340]', 'ISBNs': '2070291340, 9782070291342', 'Entry Date': '[2006-08-09]'},
        ], by: '\t'),
        name: 'librarything.tsv');
    final a = p.rows.single;
    expect((a.isbn, a.author, a.status, a.finishedAt, a.rating), ('9782070291342', 'Cortazar, Julio', ReadStatus.read, '2007-05-08', 4.5));
    expect((a.extras.startedAt, a.extras.note, a.extras.memo, a.extras.tags.join('/')), ('2007-04-16', "chef d'oeuvre", '파리에서 삼', 'roman/espagnol'));
  });

  test('Openreads: 책 소개는 옮기지 않고, 지운 책은 빼고, 여러 번 읽은 날', () {
    final p = _read(_file('title,subtitle,author,description,status,favourite,deleted,rating,pages,publication_year,isbn,olid,tags,my_review,notes,book_format,readings,date_added,date_modified', [
      {'title': 'Wild', 'author': 'Alina', 'description': '책 소개글', 'status': 'finished', 'deleted': 'false', 'rating': '4.0', 'tags': 'a|||||Solarpunk', 'my_review': '재밌다', 'notes': '메모', 'readings': '2024-01-01|2024-02-01|;2025-01-01|2025-02-01|', 'date_added': '2023-03-01T13:01:12.937'},
      {'title': 'Gone', 'status': 'finished', 'deleted': 'true'},
      {'title': 'Later', 'status': 'planned', 'deleted': 'false'},
      {'title': 'Now', 'status': 'in_progress', 'deleted': 'false'},
    ]));
    expect([for (final r in p.rows) (r.title, r.status)], [('Wild', ReadStatus.read), ('Later', ReadStatus.want), ('Now', ReadStatus.reading)]);
    final a = p.rows[0];
    expect((a.finishedAt, a.extras.startedAt, a.extras.note, a.extras.essay, a.extras.memo, a.extras.tags.join('/')), ('2025-02-01', '2025-01-01', '재밌다', null, '메모', 'a/Solarpunk'));
    expect(a.extras.past, [(start: '2024-01-01', finish: '2024-02-01')]);
  });

  test('BookWyrm: 감상 제목과 글, 멈춘 책', () {
    final p = _read(_file('title,author_text,remote_id,isbn_10,isbn_13,oclc_number,start_date,finish_date,stopped_date,rating,review_name,review_cw,review_content,review_published,shelf,shelf_name,shelf_date', [
      {'title': 'Simple', 'author_text': 'Yotam', 'isbn_13': '9780449017036', 'start_date': '2022-08-10', 'finish_date': '2022-10-10', 'rating': '4', 'review_name': '제목', 'review_content': '글\n둘째 줄', 'review_published': '2022-11-10', 'shelf': 'read', 'shelf_date': '2024-08-10'},
      {'title': 'Stop', 'author_text': 'B', 'shelf': 'stopped-reading'},
    ]));
    final a = p.rows[0];
    expect((a.status, a.finishedAt, a.extras.startedAt, a.extras.note, a.extras.essay), (ReadStatus.read, '2022-10-10', '2022-08-10', '제목', '글\n둘째 줄'));
    expect(p.rows[1].status, ReadStatus.paused);
  });

  test('calibre: 책 소개(comments)와 분류(tags)는 내 기록이 아니다', () {
    final p = _read(_file('authors,author_sort,rating,library_name,timestamp,formats,size,isbn,identifiers,comments,tags,series,series_index,languages,title,cover,title_sort,publisher,pubdate,id,uuid', [
      {'authors': 'Seanan McGuire', 'rating': '5', 'library_name': 'B', 'isbn': '9780756411800', 'comments': '소개글', 'tags': 'Fantasy', 'title': "That Ain't Witchcraft", 'publisher': 'Daw'},
    ]));
    expect((p.rows.single.title, p.rows.single.rating, p.rows.single.extras.isEmpty), ("That Ain't Witchcraft", 5, true));
  });

  test('한국어 열: 기간 한 칸 · 읽던 쪽 · 구절, 같은 ISBN의 줄은 기록을 합친다', () {
    final p = _read(_file('제목,저자,ISBN,독서 상태,독서 기간,현재 페이지,한줄평,감상,메모,태그,인상 깊은 구절', [
      {'제목': '소년이 온다', '저자': '한강', 'ISBN': '9788936434120', '독서 상태': '완독', '독서 기간': '2026.3.1 ~ 2026.3.5', '한줄평': '오래 남는다', '감상': '긴 글', '메모': '도서관', '태그': '#소설 #한국문학', '인상 깊은 구절': '첫 문장'},
      {'제목': '소년이 온다', '저자': '한강', 'ISBN': '9788936434120', '독서 상태': '완독', '독서 기간': '2024.5.1 ~ 2024.5.9', '인상 깊은 구절': '둘째 문장'},
      {'제목': '데미안', '독서 상태': '읽는 중', '독서 기간': '3일', '현재 페이지': '120쪽'},
    ]));
    expect((p.rows.length, p.duplicates), (2, 1));
    final a = p.rows[0];
    expect((a.finishedAt, a.extras.startedAt, a.extras.note, a.extras.essay, a.extras.memo), ('2026-03-05', '2026-03-01', '오래 남는다', '긴 글', '도서관'));
    expect(a.extras.tags, ['소설', '한국문학']);
    expect(a.extras.quotes, [(text: '첫 문장', page: null), (text: '둘째 문장', page: null)]);
    expect(a.extras.past, [(start: '2024-05-01', finish: '2024-05-09')]);
    expect((p.rows[1].extras.currentPage, p.rows[1].extras.startedAt), (120, null));
  });

  group('문장의 쪽수(2026-12-24 사용자 \'문장 가져오는 것도 있나 페이지랑\')', () {
    ImportQuote q(String text, int? page) => (text: text, page: page);

    test('글에 적힌 쪽수는 떼어 낸다', () {
      for (final (raw, text, page) in [
        ('오래 남는다 (p.123)', '오래 남는다', 123),
        ('오래 남는다. (123쪽)', '오래 남는다.', 123),
        ('오래 남는다 [45페이지]', '오래 남는다', 45),
        ('오래 남는다 - 123쪽', '오래 남는다', 123),
        ('오래 남는다 p.45', '오래 남는다', 45),
        ('오래 남는다 pp. 12-13', '오래 남는다', 12),
        ('“오래 남는다” 12~13쪽', '“오래 남는다”', 12),
        ('오래 남는다.\n77p', '오래 남는다.', 77),
        ('It stays. page 9', 'It stays.', 9),
        ('p.30 오래 남는다', '오래 남는다', 30),
        ('[30쪽] 오래 남는다', '오래 남는다', 30),
        ('30쪽: 오래 남는다', '오래 남는다', 30),
      ]) {
        expect(quoteOf(raw), q(text, page), reason: raw);
      }
    });

    test('문장에 든 숫자는 건드리지 않는다', () {
      for (final raw in ['내가 멈춘 곳은 123쪽', '나는 12-13쪽', '1984', '그해 겨울 (2020)', '스물 p', '그는 page 12', '123쪽', 'p.12', '3쪽 분량의 편지', '100페이지를 넘겼다.']) {
        expect(quoteOf(raw), q(raw, null), reason: raw);
      }
    });

    test('한 칸에 여러 문장이면 쪽수마다 나눈다', () {
      expect(quotesOf('첫 문장\n이어진 줄 (p.12)\n둘째 문장 (p.30)\n쪽수 없는 문장'), [q('첫 문장\n이어진 줄', 12), q('둘째 문장', 30), q('쪽수 없는 문장', null)]);
      expect(quotesOf('p.12 첫 문장\n이어진 줄\np.30 둘째 문장'), [q('첫 문장\n이어진 줄', 12), q('둘째 문장', 30)]);
      expect(quotesOf('첫 줄\n둘째 줄 (p.12)'), [q('첫 줄\n둘째 줄', 12)]);
      expect(quotesOf(' '), isEmpty);
    });

    List<ImportQuote> read(String head, List<Map<String, String>> rows) => [for (final r in _read(_file(head, rows)).rows) ...r.extras.quotes];

    test('쪽수 열: 문장마다 한 줄이면 줄마다 쪽이 다르다', () {
      expect(read('제목,페이지,메모,문장', [
        {'제목': '모순', '페이지': '12', '문장': '하나'},
        {'제목': '모순', '페이지': 'p.30', '문장': '둘'},
        {'제목': '모순', '페이지': '', '문장': '셋 (45쪽)'},
      ]), [q('하나', 12), q('둘', 30), q('셋', 45)]);
      expect(read('제목,메모,구절 쪽수,인상 깊은 구절', [
        {'제목': '모순', '구절 쪽수': '12-13쪽', '인상 깊은 구절': '하나'},
      ]), [q('하나', 12)]);
    });

    test('쪽수 열: 책 전체 쪽수는 문장 쪽수가 아니다', () {
      // 같은 책의 문장마다 같은 수
      expect(read('제목,문장,페이지', [
        {'제목': '모순', '페이지': '308', '문장': '하나'},
        {'제목': '모순', '페이지': '308', '문장': '둘'},
      ]), [q('하나', null), q('둘', null)]);
      // 구절 없는 책에도 적혀 있다 · 구절 옆이 아니다 · 이름이 '쪽수'
      expect(read('제목,문장,페이지', [
        {'제목': '모순', '페이지': '308', '문장': '하나'},
        {'제목': '데미안', '페이지': '240'},
      ]), [q('하나', null)]);
      expect(read('제목,페이지,메모,문장', [
        {'제목': '모순', '페이지': '308', '문장': '하나'},
      ]), [q('하나', null)]);
      expect(read('제목,쪽수,문장', [
        {'제목': '모순', '쪽수': '308', '문장': '하나'},
      ]), [q('하나', null)]);
      // 책마다 한 줄이고 구절 바로 옆
      expect(read('제목,문장,쪽', [
        {'제목': '모순', '쪽': '30', '문장': '하나'},
        {'제목': '데미안'},
      ]), [q('하나', 30)]);
    });

    test('같은 문장은 한 번, 쪽수가 있는 쪽을 남긴다', () {
      const a = ImportExtras(quotes: [(text: '하나', page: null)]), b = ImportExtras(quotes: [(text: '하나', page: 12), (text: '둘', page: 3)]);
      expect(a.merge(b).quotes, [q('하나', 12), q('둘', 3)]);
    });
  });

  test('CP949: 한국어 엑셀의 CSV를 읽고, 열 이름을 알아보지 못하거나 깨진 바이트면 읽지 않는다', () {
    // '제목,저자\n뷁,한강\n' (뷁은 EUC-KR에 없고 CP949에만 있다)
    final p = parseBookList([0xC1, 0xA6, 0xB8, 0xF1, 0x2C, 0xC0, 0xFA, 0xC0, 0xDA, 0x0A, 0x94, 0xEE, 0x2C, 0xC7, 0xD1, 0xB0, 0xAD, 0x0A], 'old.csv');
    expect((p.error, p.rows.single.title, p.rows.single.author), (null, '뷁', '한강'));
    // 열 이름이 없는 다른 인코딩(일본어 Shift-JIS '本,著者')
    expect(parseBookList([0x96, 0x7B, 0x2C, 0x92, 0x98, 0x8E, 0xD2, 0x0A, 0x41, 0x0A], 'jp.csv').error, 'encoding');
    expect(decodeCp949([0xC1]), isNull);
    expect(decodeCp949([0xFF, 0x41]), isNull);
  });

  group('서재에 넣기', () {
    final m = LibraryModel.instance;
    setUp(() {
      fakeDb();
      m
        ..useForTest(Library())
        ..writeChanges = (_) async {};
    });
    tearDown(() => m.writeChanges = applyLocalChanges);
    Future<String> add(ReadStatus s, ImportExtras x, {String? day, num? pages}) =>
        m.addBook(title: '책', authors: const [], source: 'search', status: s, finishedAt: day, pageCount: pages, extras: x);

    test('감상 · 태그 · 갈피 · 회차가 한 번에 들어간다', () async {
      var writes = 0;
      m.writeChanges = (_) async => writes++;
      final id = await add(
          ReadStatus.read,
          const ImportExtras(startedAt: '2026-03-01', note: '한줄', essay: '긴 감상', memo: '메모', tags: ['a', 'b'], quotes: [(text: '문장 1', page: 12), (text: '문장 2', page: null)], past: [(start: null, finish: '2025-01-01'), (start: '2024-01-01', finish: '2024-02-01')]),
          day: '2026-03-05');
      expect(writes, 1);
      final b = m.lib.books[id]!;
      expect((b.note, b.memo, b.tags.join(',')), ('한줄', '메모', 'a,b'));
      expect(m.lib.essays.values.single.body, '긴 감상');
      expect({for (final q in m.lib.bookmarks.values) (q.text, q.page)}, {('문장 1', 12), ('문장 2', null)});
      expect([for (final r in roundsOf(m.lib, id)) (r.index, r.startedAt, r.finishedAt)], [(1, '2024-01-01', '2024-02-01'), (2, '2025-01-01', '2025-01-01'), (3, '2026-03-01', '2026-03-05')]);
      expect(currentRound(m.lib, id)!.finishedAt, '2026-03-05');
    });

    test('읽는 중: 시작일과 읽던 쪽, 마지막 쪽을 넘는 쪽은 쓰지 않는다', () async {
      final a = await add(ReadStatus.reading, const ImportExtras(startedAt: '2026-12-01', currentPage: 120, past: [(start: null, finish: '2020-01-05')]), pages: 300);
      expect((m.lib.books[a]!.status, m.lib.books[a]!.currentPage), (ReadStatus.reading, 120));
      expect((currentRound(m.lib, a)!.startedAt, currentRound(m.lib, a)!.finishedAt, currentRound(m.lib, a)!.index), ('2026-12-01', null, 2));
      final b = await add(ReadStatus.reading, const ImportExtras(currentPage: 500), pages: 300);
      expect((m.lib.books[b]!.status, m.lib.books[b]!.currentPage), (ReadStatus.reading, null));
    });

    test('한도를 넘는 글은 버리지 않고 나눠 담는다', () async {
      final id = await add(ReadStatus.want, ImportExtras(essay: '가' * (essayBodyMax + 1), memo: '나' * (bookMemoMax + 2), quotes: [(text: '다' * (markTextMax + 3), page: 7)]));
      expect(m.lib.books[id]!.memo!.length, bookMemoMax);
      expect([for (final e in m.lib.essays.values) e.body.length]..sort(), [1, 2, essayBodyMax]);
      expect([for (final q in m.lib.bookmarks.values) q.text.length]..sort(), [3, markTextMax]);
      expect({for (final q in m.lib.bookmarks.values) q.page}, {7});
      expect(roundsOf(m.lib, id), isEmpty);
    });
  });
}
