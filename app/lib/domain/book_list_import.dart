// 책 목록 파일 가져오기(2026-11-15 사용자 'CSV·엑셀 가져오기 다 넣어', 페르소나 QA 장서가 F2 '400권을 한 권씩'):
// CSV·TSV·엑셀(.xlsx) 파일을 읽어 머리줄에서 ISBN·제목·저자·출판사·읽기 상태·완독일·별점 열을 찾고, 줄마다 찾을 검색어를 만든다.
// 완독일·별점은 2026-12-17 사용자('파일의 완독일·별점을 읽게 할지' → '하자'): 전에는 읽은 책이 모두 오늘 완독으로 들어갔다.
// 북적북적·엑셀 독서 기록처럼 머리 이름이 제각각이라 이름을 넓게 맞춘다(한국어·영어). 머리줄이 없으면 내용으로 ISBN·제목 열을 짐작한다.
// 감상 · 메모 · 태그 · 시작일 · 다시 읽은 날 · 읽던 쪽 · 적어 둔 문장은 2026-12-23 사용자 '독서기록들 다 가져올 수 있게'([ImportExtras]).
// 앱마다 따로 읽지 않고 열 이름의 뜻으로 맞춘다. 실제 열 이름을 보고 맞춘 것: 굿리즈 · 스토리그래프 · 라이브러리싱 · Openreads · BookWyrm · calibre · 북적북적 · 북모리 · Hardcover(test/import_apps_test.dart). 노션은 사람마다 열이 달라 흔한 이름(이름 · Name · Score /5)만
// 화면·검색과 떨어진 순수 계산(시험용). ISBN 검사는 바코드 스캔도 같이 쓴다
library;

import 'dart:convert';

import 'package:csv/csv.dart';
import 'package:excel/excel.dart';

import '../gen/cp949.g.dart';
import 'library.dart' show ReadStatus, tidyTag;

/// ISBN 정규화: 13자리(978·979, 검사 숫자 맞음)는 그대로, 10자리(검사 숫자 맞음)는 978을 붙여 13자리로. 아니면 null
String? isbn13Of(String raw) {
  // 하이픈·띄어쓰기·'ISBN' 글자·굿리즈식 ="978…" 따옴표를 뗀다
  final s = raw.toUpperCase().replaceAll(RegExp(r'[^0-9X]'), '');
  if (RegExp(r'^\d{13}$').hasMatch(s)) {
    if (!s.startsWith('978') && !s.startsWith('979')) return null;
    var sum = 0;
    for (var i = 0; i < 12; i++) {
      sum += int.parse(s[i]) * (i.isEven ? 1 : 3);
    }
    return (10 - sum % 10) % 10 == int.parse(s[12]) ? s : null;
  }
  if (RegExp(r'^\d{9}[\dX]$').hasMatch(s)) {
    var sum = 0;
    for (var i = 0; i < 10; i++) {
      final d = s[i] == 'X' ? 10 : int.parse(s[i]);
      sum += d * (10 - i);
    }
    if (sum % 11 != 0) return null;
    final body = '978${s.substring(0, 9)}';
    var t = 0;
    for (var i = 0; i < 12; i++) {
      t += int.parse(body[i]) * (i.isEven ? 1 : 3);
    }
    return '$body${(10 - t % 10) % 10}';
  }
  return null;
}

/// 읽은 날 한 번(둘 중 하나는 있다, 'YYYY-MM-DD')
typedef ReadSpan = ({String? start, String? finish});

/// 적어 둔 문장 하나와 그 쪽수(모르면 null)
typedef ImportQuote = ({String text, int? page});

/// 완독일 · 별점 말고 파일에서 함께 옮기는 기록
class ImportExtras {
  const ImportExtras({this.startedAt, this.note, this.essay, this.memo, this.tags = const [], this.quotes = const [], this.currentPage, this.past = const []});

  /// 시작일
  final String? startedAt;

  /// 한줄평([importNoteMax]자까지 한 줄) · 감상(긴 글) · 책 메모
  final String? note, essay, memo;
  final List<String> tags;

  /// 적어 둔 문장과 쪽수(갈피가 된다)
  final List<ImportQuote> quotes;

  /// 읽던 쪽(읽는 중 · 보류인 책만)
  final int? currentPage;

  /// 이번 말고 완독한 때(다시 읽은 책). 끝난 날이 모두 있다
  final List<ReadSpan> past;

  bool get isEmpty => startedAt == null && note == null && essay == null && memo == null && tags.isEmpty && quotes.isEmpty && currentPage == null && past.isEmpty;

  /// 같은 책의 다른 줄을 합친다(문장마다 한 줄이거나 다시 읽을 때마다 한 줄인 파일). [finishedAt]은 그 줄의 완독일, [main]은 앞줄의 완독일
  ImportExtras merge(ImportExtras o, {String? finishedAt, String? main}) {
    final finishes = {?main, for (final p in past) p.finish};
    return ImportExtras(
      startedAt: startedAt ?? (finishedAt == null || finishedAt == main ? o.startedAt : null),
      note: note ?? o.note,
      essay: _joined([essay, o.essay, if (note != null && o.note != note) o.note]),
      memo: _joined([memo, o.memo]),
      tags: {...tags, ...o.tags}.toList(),
      quotes: _uniqueQuotes([...quotes, ...o.quotes]),
      currentPage: currentPage ?? o.currentPage,
      past: [
        ...past,
        for (final p in [...o.past, if (finishedAt != null) (start: o.startedAt, finish: finishedAt)])
          if (finishes.add(p.finish)) p,
      ],
    );
  }
}

/// 한줄평 글자 한도(책 정보의 한줄평 칸과 같다). 넘거나 여러 줄이면 감상으로 간다
const importNoteMax = 140;

/// 글들을 빈 줄로 이어 붙인다(같은 글은 한 번). 없으면 null
String? _joined(Iterable<String?> parts) {
  final out = {for (final p in parts) if (p != null && p.isNotEmpty) p};
  return out.isEmpty ? null : out.join('\n\n');
}

/// 파일 한 줄(가져올 책 하나)
class ImportRow {
  const ImportRow({required this.line, this.isbn, this.title = '', this.author = '', this.publisher = '', this.status, this.finishedAt, this.rating, this.extras = const ImportExtras()});

  /// 파일에서 몇째 줄인지(사람이 보는 1부터)
  final int line;
  final String? isbn;
  final String title, author, publisher;
  final ReadStatus? status;

  /// 완독일 'YYYY-MM-DD'(완독한 책만, 없거나 읽지 못하면 null)
  final String? finishedAt;

  /// 별점(앱 값 0.5 ~ 5, 반 개 단위. 없으면 null)
  final num? rating;
  final ImportExtras extras;

  /// 검색어: ISBN이 있으면 그것만(판이 정확하다), 없으면 제목 + 첫 저자(스토리그래프는 옮긴이까지 한 칸에 쉼표로 잇는다)
  /// 북적북적은 '한강 저/데보라 스미스 역'처럼 맡은 일까지 적는다
  String get query => isbn ?? [title, author.split(RegExp(r'[,;/]')).first.replaceFirst(_role, '').trim()].where((s) => s.isNotEmpty).join(' ');

  /// 목록에 보일 이름
  String get label => title.isNotEmpty ? (author.isNotEmpty ? '$title | $author' : title) : (isbn ?? '');
}

final _role = RegExp(r'(?:\s+|\s*[(\[])(?:저|지음|지은이|저자|글|그림|글그림|역|옮김|옮긴이|편|엮음|엮은이|원작)[)\]]?\s*$');

/// 읽은 결과: 줄들 + 찾은 열(머리 이름, 없으면 null) + 실패 사유(encoding · empty · format)
class ImportParse {
  const ImportParse({this.rows = const [], this.columns = const {}, this.duplicates = 0, this.skipped = 0, this.guessed = false, this.error, this.lostNotes = 0});
  final List<ImportRow> rows;
  final Map<String, String> columns;

  /// 머리줄도 ISBN 열도 없이 글자가 많은 열을 제목으로 짐작했는지(글자 메모 등. 이때만 AI로 읽기를 권한다)
  final bool guessed;

  /// 같은 ISBN이 두 번 이상 나와 뺀 줄 수
  final int duplicates;

  /// ISBN 칸에 값이 있지만 읽을 수 없고 제목도 없어 뺀 줄 수
  final int skipped;

  /// 어느 책의 것인지 정할 수 없어 붙이지 못한 문장 · 메모 수(북모리 엑셀의 문장 시트)
  final int lostNotes;
  final String? error;
}

String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s_\-.()\[\]/·:]'), '');

/// 같은 문장은 한 번. 쪽수가 있는 쪽을 남긴다
List<ImportQuote> _uniqueQuotes(Iterable<ImportQuote> all) {
  final out = <String, int?>{};
  for (final q in all) {
    out[q.text] = out[q.text] ?? q.page;
  }
  return [for (final MapEntry(:key, :value) in out.entries) (text: key, page: value)];
}

// 머리 이름(정규화한 값에 들어 있으면 그 열). 앞쪽이 더 확실한 이름
const _isbnNames = ['isbn13', 'isbn', '국제표준도서번호', '바코드'];
const _titleNames = ['책제목', '도서제목', '도서명', '책이름', '제목', '서명', 'booktitle', 'title', '책'];
// 'author'가 'authors'보다 먼저: 굿리즈의 'Additional Authors'보다 앞 열 'Author'를 잡는다
// 노션 표는 제목 열 이름이 '이름'(영어는 'Name')이다. 사람 이름표일 수도 있어 책 기록에 쓰는 다른 열이 있을 때만 제목으로 본다
const _nameCols = {'이름', 'name'};
const _authorNames = ['저자', '지은이', '작가', '글쓴이', 'author', 'writer'];
const _publisherNames = ['출판사', '펴낸곳', '발행처', 'publisher'];
const _statusNames = ['읽기상태', '독서상태', '상태', 'status', 'shelf', 'exclusiveshelf'];
// 'Date Added'(담은 날)는 어느 이름에도 들지 않는다
const _finishedNames = ['완독일', '완독날짜', '다읽은날', '독서종료일', '종료일', '완료일', '끝낸날', '읽은날', 'dateread', 'datefinished', 'finisheddate', 'finishdate', 'finishedat', 'enddate', 'finished', '완독', '종료'];
const _startedNames = ['시작일', '시작날짜', '시작한날', '읽기시작', 'datestarted', 'startdate', 'starteddate', 'startedat', 'started', '시작'];
// 시작과 끝이 한 칸에 있는 열. '독서 기간'이 '3일'처럼 날짜가 아니면 읽을 것이 없다
const _periodNames = ['datesread', '독서기간', '읽은기간', '독서일자', 'readings', 'readperiod'];
final _notFinished = RegExp('예정|목표|반납|대여|대출|구독|goal|target|due');
// 아래는 이름이 똑같을 때만 잡는다. 굿리즈 'Average Rating'처럼 이름은 비슷해도 내 기록이 아닌 열이 많다:
// calibre 'comments'와 Openreads 'description'은 책 소개글, BookWyrm 'review_published'는 올린 날
const _noteCols = {'한줄평', '한줄감상', '한줄리뷰', '한줄기록'};
const _reviewCols = {'감상', '감상평', '감상문', '리뷰', '내리뷰', '나의리뷰', '서평', '독후감', '후기', '소감', '느낀점', '평가내용', '리뷰내용', 'myreview', 'review', 'reviewname', 'reviewcontent'};
const _memoCols = {'메모', '책메모', '독서메모', '내메모', '노트', '독서노트', '기록', '비고', '기대평', 'memo', 'note', 'notes', 'mynotes', 'privatenotes', 'comment', 'privatecomment'};
const _tagCols = {'태그', '내태그', '책꽂이', '책장', 'tag', 'tags', 'tagsinuse', 'bookshelves', 'shelves'};
const _quoteCols = {'인상깊은구절', '인상깊은문장', '인상적인구절', '기억에남는구절', '기억에남는문장', '밑줄', '밑줄긋기', '구절', '문장', '인용', '인용구', '발췌', '필사', '하이라이트', 'quote', 'quotes', 'highlight', 'highlights'};
const _pageCols = {'현재쪽', '현재페이지', '읽은쪽', '읽은쪽수', '읽은페이지', '진행페이지', '마지막페이지', 'currentpage'};
// 문장의 쪽수(2026-12-24 사용자 '문장 가져오는 것도 있나 페이지랑'). 앞의 것은 이름만으로 문장 쪽수이고,
// '쪽' · '페이지'만 적힌 열은 책 전체 쪽수일 수도 있어 [_quotePageCol]이 가린다. '쪽수' · '페이지수'는 책 전체 쪽수라 넣지 않는다
const _quotePageCols = {'구절쪽', '구절쪽수', '구절페이지', '문장쪽', '문장쪽수', '문장페이지', '밑줄쪽', '밑줄페이지', '인용쪽', '인용페이지', '발췌쪽', '발췌페이지', '인상깊은구절쪽', '인상깊은구절쪽수', '인상깊은구절페이지', '하이라이트페이지', 'quotepage', 'highlightpage'};
const _maybePageCols = {'쪽', '페이지', '쪽번호', '페이지번호', 'p', 'pg', 'page', 'pageno', 'pagenumber'};
final _ratingName = RegExp(r'별점|평점|rating|^점수|^평가$|평가점수|^score(5|10|100)?$');
// 남들이 준 점수(굿리즈 'Average Rating' · '평균 평점')와 개수는 내 별점이 아니다
final _notRating = RegExp('average|avg|mean|평균|전체|독자|네티즌|count|votes|개수|인원|참여');
final _myRating = RegExp('^(my|내|나의)');

int? _find(List<String> head, List<String> names, Set<int> taken) {
  for (final n in names) {
    for (var i = 0; i < head.length; i++) {
      if (taken.contains(i)) continue;
      final h = _norm(head[i]);
      // '책'처럼 짧은 이름은 같을 때만(‘책 정보 링크’ 같은 열을 제목으로 잡지 않게)
      if (n.length <= 2 ? h == n : h.contains(n)) return i;
    }
  }
  return null;
}

/// 읽기 상태 글자 → 상태(모르면 null: 가져올 때 '읽기 전'으로)
ReadStatus? statusOf(String s) {
  final t = _norm(s);
  if (t.isEmpty) return null;
  // 'reading'·'to-read'가 'read'에 걸리지 않게 읽는 중·읽고 싶은을 먼저.
  // '안 읽은 책'·'아직 안 읽음'·'unread'가 '읽은'·'읽음'에 걸리지 않게 아직 안 읽은 것도 먼저
  // '미완독' · '완독 예정' · 'unfinished'가 '완독' · 'finished'에 걸리지 않게(2026-12-17 QA: 오늘 완독한 책으로 들어갔다)
  // 스토리그래프 'did-not-finish' · BookWyrm 'stopped-reading'이 '읽는 중'에 걸리지 않게 먼저
  // 북모리 '그만 읽었어요' · 북트리 '읽다가 멈춘 책'이 '읽었' · '읽은'에 걸리지 않게
  if (RegExp('didnotfinish|stoppedreading|stopped|그만읽|읽다가|읽다만|읽다말|gaveup|giveup|onhold|^pause').hasMatch(t)) return ReadStatus.paused;
  if (RegExp('읽는중|독서중|읽기중|읽고있|reading|current|inprogress').hasMatch(t)) return ReadStatus.reading;
  if (RegExp('읽고싶|찜|want|toread|wish|planned|notstarted|안읽|못읽|못다읽|읽지못|읽지않|아직|읽을|unread|미완|unfinished|notfinished|incomplete|(완독|읽기|독서|구매|구입)예정|^예정').hasMatch(t)) return ReadStatus.want;
  if (RegExp('멈춤|중단|쉬는|보류|포기|하차|paused|abandon|dnf').hasMatch(t)) return ReadStatus.paused;
  // '읽은 책'(가져오기 안내 · 예시 파일에 쓰는 말): 2026-11-19 '읽은'이 없어 예시 파일 첫 줄이 '읽기 전'으로 들어갔다
  if (RegExp(r'다읽|읽었|읽음|읽은|완독|완료|^read$|readitall|finished|done|complete').hasMatch(t)) return ReadStatus.read;
  return null;
}

/// 이보다 앞선 완독일은 날짜가 아닌 것으로 본다(다섯 자리 숫자가 1933년 같은 날짜로 읽힌다)
const _firstYear = 1950;

/// 완독일 글자 → 'YYYY-MM-DD'. 2026-03-05 · 2026/3/5 · 2026.3.5 · 2026년 3월 5일 · 20260305 · 엑셀 일련번호(46086)를 읽는다(뒤에 시각이 붙어도).
/// 한 칸에 날짜가 둘이면(시작 ~ 끝) 뒤의 것. 해가 없거나 없는 날짜 · 미래 날짜면 null
String? finishedOf(String raw, {DateTime? now}) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  DateTime? d;
  final m = RegExp(r'(?<!\d)(\d{4})\s*[-/.년]\s*(\d{1,2})\s*[-/.월]\s*(\d{1,2})(?!\d)').allMatches(s).lastOrNull ?? RegExp(r'^(\d{4})(\d{2})(\d{2})$').firstMatch(s);
  if (m != null) {
    final y = int.parse(m[1]!), mo = int.parse(m[2]!), day = int.parse(m[3]!);
    final t = DateTime(y, mo, day);
    // 2월 30일처럼 없는 날짜는 다음 달로 넘어간다
    if (t.year != y || t.month != mo || t.day != day) return null;
    d = t;
  } else if (RegExp(r'^\d{5}(\.\d+)?$').hasMatch(s)) {
    // 엑셀 날짜를 숫자로 저장한 칸: 1899-12-30부터 센 날 수
    d = DateTime(1899, 12, 30 + double.parse(s).floor());
  }
  if (d == null || d.year < _firstYear || d.isAfter(now ?? DateTime.now())) return null;
  String two(int n) => '$n'.padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)}';
}

const _months = {'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6, 'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12};
final _slashDay = RegExp(r'(?<![\d./-])(\d{1,2})\s*[/.-]\s*(\d{1,2})\s*[/.-]\s*(\d{4})(?!\d)');
// 해를 두 자리로 적은 날짜(25.03.09 · 25년 3월 9일)
final _shortDay = RegExp(r'(?<!\d)(\d{2})\s*[-/.년]\s*(0?[1-9]|1[0-2])\s*[-/.월]\s*(0?[1-9]|[12]\d|3[01])(?!\d)');
final _nameDay = RegExp(r'\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})(?!\d)', caseSensitive: false);

/// 해가 뒤에 오는 날짜(1/14/2021 · 14.1.2021 · Jan 14, 2021)를 '2021-1-14'로 바꾸는 함수. 월과 일의 차례는 [cells] 전체를 보고 정한다:
/// 앞의 수가 12를 넘는 칸이 있으면 일/월, 아니면 월/일(영어 파일). [korean]이면 두 자리 해를 앞에 적은 날짜도 읽는다(다른 말의 파일은 09.03.25처럼 해가 뒤일 수 있다)
String Function(String) _yearFirst(Iterable<String> cells, {bool korean = false}) {
  final days = [for (final c in cells) ..._slashDay.allMatches(c)];
  final dayFirst = days.any((m) => int.parse(m[1]!) > 12) && !days.any((m) => int.parse(m[2]!) > 12);
  return (s) => (korean ? s.replaceAllMapped(_shortDay, (m) => '20${m[1]}-${m[2]}-${m[3]}') : s)
      .replaceAllMapped(_nameDay, (m) => '${m[3]}-${_months[m[1]!.toLowerCase()]}-${m[2]}')
      .replaceAllMapped(_slashDay, (m) => dayFirst ? '${m[3]}-${m[2]}-${m[1]}' : '${m[3]}-${m[1]}-${m[2]}');
}

final _day = RegExp(r'(?<!\d)\d{4}\s*[-/.년]\s*\d{1,2}\s*[-/.월]\s*\d{1,2}(?!\d)');

/// 읽은 날들 한 칸 → 한 번씩. '2021/05/01-2021/05/10, 2023/01/02-2023/01/09'(스토리그래프) · '2024-01-01|2024-02-01|;…'(Openreads) · '2026.3.1 ~ 2026.3.5'.
/// 한 번에 날짜가 하나뿐이면 끝난 날. 뒤에 이음표만 남았으면('2021/05/01-') 시작한 날
List<ReadSpan> spansOf(String raw, {DateTime? now}) {
  final out = <ReadSpan>[];
  for (final part in raw.split(RegExp(r'[,;\n]'))) {
    final s = part.trim();
    final days = [for (final m in _day.allMatches(s)) ?finishedOf(m[0]!, now: now)];
    if (days.isEmpty) continue;
    if (days.length > 1) {
      final a = days.first, b = days.last;
      out.add((start: a.compareTo(b) <= 0 ? a : null, finish: b));
    } else {
      final open = RegExp(r'[-~–|]\s*$').hasMatch(s) && !RegExp(r'^[-~–|]').hasMatch(s);
      out.add(open ? (start: days.single, finish: null) : (start: null, finish: days.single));
    }
  }
  return out;
}

/// 감상 · 메모 한 칸 → 글. 굿리즈는 줄바꿈과 굵은 글씨를 HTML로 내보낸다
String plainOf(String raw) {
  if (!RegExp(r'<(br|p|div|b|i|em|strong|a|span|blockquote|spoiler|u|s)\b|&(amp|lt|gt|quot|#39|nbsp);', caseSensitive: false).hasMatch(raw)) return raw.trim();
  return raw
      .replaceAll(RegExp(r'<br\s*/?>|</(p|div|blockquote)>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</?(p|div|b|i|em|strong|a|span|blockquote|spoiler|u|s)\b[^>]*>', caseSensitive: false), '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

// 문장 끝의 쪽수: '(p.123)' · '- 123쪽' · 'p.123'. 괄호나 줄표 없이 '123쪽'이면 문장이 끝난 뒤(마침표 · 따옴표 · 새 줄)에 있을 때만: '내가 멈춘 곳은 123쪽'은 문장이다
const _pageNo = r'(?:(?:pages?|p{1,2})\s*\.?\s*(\d{1,4})(?:\s*[-~–]\s*\d{1,4})?|(\d{1,4})(?:\s*[-~–]\s*\d{1,4})?\s*(?:쪽|페이지|p\b\.?))';
final _tailPage = RegExp('(?:' r'\s*[(\[（]\s*' '$_pageNo' r'\s*[)\]）]' // (p.123)
    r'|(?<![\d\s])\s*[-–—,|/]\s*' '$_pageNo' // - 123쪽. '12 - 13쪽'의 줄표는 범위다
    r'|(?<=[.!?…"\x27”’」』)\n])\s*' '$_pageNo' // 끝났다. 123쪽
    r'|\s+(?=p{1,2}\s*\.)' '$_pageNo' // 끝 p.123
    r')\s*$', caseSensitive: false);
// 문장 앞의 쪽수: '[p.123] …' · 'p.123 …' · '123쪽: …'
final _headPage = RegExp(r'^\s*(?:[(\[（]\s*' '$_pageNo' r'\s*[)\]）]\s*'
    r'|(?=p{1,2}\s*\.)' '$_pageNo' r'(?:\s*[:,|]\s*|\s+)'
    r'|' '$_pageNo' r'\s*[:|]\s*)', caseSensitive: false);

int? _pageOf(Match m) {
  for (var i = 1; i <= m.groupCount; i++) {
    final n = int.tryParse(m[i] ?? '');
    if (n != null) return n > 0 ? n : null;
  }
  return null;
}

/// 문장 하나: 앞이나 끝에 적힌 쪽수를 떼어 낸다. 쪽수만 적혀 있으면 문장이 아니라 그대로 둔다
ImportQuote quoteOf(String raw) {
  final s = raw.trim();
  final m = _tailPage.firstMatch(s) ?? _headPage.firstMatch(s);
  final page = m == null ? null : _pageOf(m);
  final text = m == null ? s : (m.start == 0 ? s.substring(m.end) : s.substring(0, m.start)).trim();
  return page == null || text.isEmpty ? (text: s, page: null) : (text: text, page: page);
}

/// 구절 한 칸 → 문장들. 쪽수가 적힌 줄이 둘 이상이면 문장이 여럿인 칸이라 쪽수마다 나눈다. [column]은 쪽수 열에 적힌 쪽(문장이 하나일 때만 쓴다)
List<ImportQuote> quotesOf(String cell, {int? column}) {
  final s = cell.trim();
  if (s.isEmpty) return const [];
  final lines = s.split('\n');
  final tails = lines.where((l) => quoteOf(l).page != null && _tailPage.hasMatch(l)).length;
  final heads = lines.where((l) => quoteOf(l).page != null && !_tailPage.hasMatch(l)).length;
  if (tails > 1 || heads > 1) {
    final groups = <List<String>>[[]];
    for (final l in lines) {
      final marked = quoteOf(l).page != null;
      if (tails <= 1 && marked && groups.last.isNotEmpty) groups.add([]);
      groups.last.add(l);
      if (tails > 1 && marked && _tailPage.hasMatch(l)) groups.add([]);
    }
    return [for (final g in groups) if (quoteOf(g.join('\n')) case final q when q.text.isNotEmpty) q];
  }
  final q = quoteOf(s);
  // 열과 글에 쪽수가 다르게 적혀 있으면 열을 쓰고 글은 그대로 둔다
  return [column == null || column == q.page ? q : (text: s, page: column)];
}

/// 문장 쪽수 열. 이름이 '쪽' · '페이지'뿐이면 책 전체 쪽수일 수 있다: 같은 책의 문장마다 쪽이 다르면 문장 쪽수, 같으면 전체 쪽수.
/// 책마다 한 줄이라 견줄 수 없으면 구절 열 바로 옆에 있고 구절이 없는 줄에는 비어 있을 때만 문장 쪽수로 본다
int? _quotePageCol(List<String> names, Iterable<List<String>> body, List<int> quotes, String Function(List<String>) bookOf) {
  if (quotes.isEmpty) return null;
  final sure = names.indexWhere(_quotePageCols.contains);
  if (sure >= 0) return sure;
  for (final (c, name) in names.indexed) {
    if (!_maybePageCols.contains(name)) continue;
    final pages = <String, List<int>>{};
    var alone = false;
    for (final r in body) {
      final n = c < r.length ? _pageCell(r[c]) : null;
      if (n == null) continue;
      if (quotes.any((q) => q < r.length && r[q].trim().isNotEmpty)) {
        (pages[bookOf(r)] ??= []).add(n);
      } else {
        alone = true;
      }
    }
    final repeated = [for (final p in pages.values) if (p.length > 1) p];
    if (repeated.isEmpty ? !alone && quotes.any((q) => (q - c).abs() == 1) : repeated.any((p) => p.toSet().length > 1)) return c;
  }
  return null;
}

/// 쪽수 한 칸: '123' · 'p.123' · '123쪽' · '12-13쪽'(앞쪽). 그 밖의 글은 null
int? _pageCell(String raw) {
  final m = RegExp(r'^(?:(?:pages?|p{1,2})\s*\.?\s*)?(\d{1,4})\s*(?:쪽|페이지|p\.?)?(?:\s*[-~–]\s*(?:p{1,2}\s*\.?\s*)?\d{1,4}\s*(?:쪽|페이지|p\.?)?)?$', caseSensitive: false).firstMatch(raw.trim());
  final n = int.tryParse(m?[1] ?? '');
  return n != null && n > 0 ? n : null;
}

/// 태그 한 칸 → 태그들. 쉼표 · 세미콜론 · '|||||'(Openreads) · '#'으로 나눈다. 'read' · 'to-read' 같은 읽기 상태 서재는 태그가 아니다
List<String> tagsOf(String raw) => {
      for (final t in raw.split(RegExp(r'[,;|\n]+|\s+(?=#)')))
        if (tidyTag(t) case final x? when !_shelfStates.contains(_norm(x))) x,
    }.toList();
const _shelfStates = {'read', 'toread', 'currentlyreading', 'reading', 'didnotfinish', 'dnf', 'wanttoread', 'yourlibrary', '읽은책', '읽는중', '읽고싶은책', '읽고싶은'};

/// 별점 한 칸: 값과 만점(칸에 적혀 있을 때만: '★★★★☆' · '4/5' · '10점 만점에 8점'). 숫자만 있으면 만점은 null
({double value, double? max})? _ratingCell(String raw) {
  final s = raw.replaceAll(RegExp(r'[\s\uFE0F]'), '');
  if (s.isEmpty) return null;
  final stars = RegExp('[★⭐🌟]', unicode: true).allMatches(s).length, half = RegExp('[½⯨]').allMatches(s).length, empty = '☆'.allMatches(s).length;
  if (stars + half + empty > 0) {
    // '★4.5' · '⭐ 4'처럼 별 하나 뒤 숫자는 숫자가 값이다
    final n = stars == 1 && half == 0 && empty == 0 ? RegExp(r'\d+(?:\.\d+)?').firstMatch(s) : null;
    if (n != null) return _ratingCell(s.replaceAll(RegExp('[★⭐🌟]', unicode: true), ''));
    final total = stars + half + empty;
    return (value: stars + half * 0.5, max: total > 5 ? 10 : 5);
  }
  final of = RegExp(r'^(\d+)점만점에?(\d+(?:\.\d+)?)점?$').firstMatch(s);
  if (of != null) return (value: double.parse(of[2]!), max: double.parse(of[1]!));
  final m = RegExp(r'^(\d+(?:\.\d+)?)점?(?:/(\d+)점?)?$').firstMatch(s);
  if (m == null) return null;
  return (value: double.parse(m[1]!), max: m[2] == null ? null : double.parse(m[2]!));
}

/// 별점 열 → 앱 별점(0.5 ~ 5, 반 개 단위). 만점은 칸에 적힌 것 → 열 이름('별점(10점 만점)') → 열에서 가장 큰 값(5 이하면 5점, 10 이하면 10점, 100 이하면 100점 만점).
/// 0(안 매김) · 만점을 넘는 값 · 읽지 못한 칸은 null
List<num?> ratingsOf(List<String> cells, {String header = ''}) {
  final read = [for (final c in cells) _ratingCell(c)];
  final h = RegExp(r'(?<!\d)(5|10|100)점|/\s*(5|10|100)(?!\d)|out\s*of\s*(5|10|100)(?!\d)', caseSensitive: false).firstMatch(header);
  final top = read.where((r) => r != null && r.max == null).fold<double>(0, (m, r) => r!.value > m ? r.value : m);
  final column = h != null ? double.parse(h[1] ?? h[2] ?? h[3]!) : (top <= 5 ? 5.0 : top <= 10 ? 10.0 : top <= 100 ? 100.0 : null);
  return [
    for (final r in read)
      if (r == null || r.value <= 0 || (r.max ?? column) == null || r.max == 0 || r.value > (r.max ?? column)!) null else _halves(r.value / (r.max ?? column)! * 5),
  ];
}

/// 반 개 단위로(가장 작은 값은 반 개). 딱 떨어지면 정수
num _halves(double v) {
  final n = (v * 2).round().clamp(1, 10);
  return n.isEven ? n ~/ 2 : n / 2;
}

int? _findFinished(List<String> head, Set<int> taken) {
  final skip = {...taken, for (final (i, h) in head.indexed) if (_notFinished.hasMatch(_norm(h))) i};
  return _find(head, _finishedNames, skip);
}

int? _findRating(List<String> head, Set<int> taken) {
  final hits = [for (final (i, h) in head.indexed) if (!taken.contains(i) && _ratingName.hasMatch(_norm(h)) && !_notRating.hasMatch(_norm(h))) i];
  return hits.where((i) => _myRating.hasMatch(_norm(head[i]))).firstOrNull ?? hits.firstOrNull;
}

/// 엑셀 칸 → 글자. 숫자로 저장된 ISBN(9788936434120.0)은 소수점 없이
String _cell(Data? d) {
  final v = d?.value;
  return switch (v) {
    null => '',
    IntCellValue(:final value) => '$value',
    DoubleCellValue(:final value) => value == value.roundToDouble() && value.abs() < 1e15 ? value.toStringAsFixed(0) : '$value',
    TextCellValue() => v.value.toString(),
    DateCellValue(:final year, :final month, :final day) || DateTimeCellValue(:final year, :final month, :final day) => '$year-$month-$day',
    _ => v.toString(),
  }
      .trim();
}

/// CP949(EUC-KR) → 글자. 한국어 엑셀의 'CSV(쉼표로 분리)'가 이것으로 저장된다. 이 인코딩에 없는 바이트가 있으면 null
String? decodeCp949(List<int> bytes) {
  final out = StringBuffer();
  for (var i = 0; i < bytes.length; i++) {
    final a = bytes[i];
    if (a < 0x80) {
      out.writeCharCode(a);
      continue;
    }
    if (a < 0x81 || a > 0xFE || i + 1 >= bytes.length) return null;
    final row = cp949Rows[a - 0x81], b = bytes[++i] - 0x41;
    if (b < 0 || b >= row.length) return null;
    final c = row.codeUnitAt(b);
    if (c == 0xFFFD) return null;
    out.writeCharCode(c);
  }
  return out.toString();
}

/// 파일 내용(바이트)과 이름으로 표를 읽는다. CSV는 UTF-8 · UTF-16, 아니면 CP949. 읽지 못하면 null(encoding 오류)
List<List<String>>? readTable(List<int> bytes, String fileName) {
  final ext = fileName.toLowerCase().split('.').last;
  if (ext == 'xlsx' || ext == 'xlsm') {
    final book = Excel.decodeBytes(bytes);
    for (final sheet in book.tables.values) {
      final rows = [for (final r in sheet.rows) r.map(_cell).toList()];
      if (rows.any((r) => r.any((c) => c.isNotEmpty))) return rows;
    }
    return const [];
  }
  String text;
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    text = String.fromCharCodes([for (var i = 2; i + 1 < bytes.length; i += 2) bytes[i] | (bytes[i + 1] << 8)]);
  } else if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    text = String.fromCharCodes([for (var i = 2; i + 1 < bytes.length; i += 2) (bytes[i] << 8) | bytes[i + 1]]);
  } else {
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      // 다른 나라 인코딩도 CP949로 '읽히는' 일이 있다: 열 이름을 알아볼 때만 믿는다
      final old = decodeCp949(bytes);
      if (old == null) return null;
      final table = _split(old, ext);
      return table.take(5).any((r) => _find(r, _isbnNames, const {}) != null || _find(r, _titleNames, const {}) != null) ? table : null;
    }
  }
  if (text.startsWith('﻿')) text = text.substring(1);
  return _split(text, ext);
}

List<List<String>> _split(String text, String ext) => [
      for (final r in Csv(fieldDelimiter: ext == 'tsv' ? '\t' : ',', autoDetect: ext != 'tsv').decode(text)) r.map((c) => '${c ?? ''}'.trim()).toList(),
    ];

/// 북모리: 회차마다 [기간, 별점, 한 줄 평, 읽은 시간] 네 열이 되풀이된다. 열 이름 위에 'Reading log 1' 줄이 따로 있거나 'Reading log 1 - Read period'처럼 붙어 있다.
/// 이름 하나에 열 하나로 읽는 [parseTable]에 맞게 기간은 한 칸에 모으고, 별점은 마지막에 매긴 것, 평은 새것부터 감상 열로 뒤에 붙인다. 줄 수는 그대로 둔다.
/// 북모리가 아니면 null
List<List<String>>? _bookmory(List<List<String>> table) {
  bool period(String h) => RegExp(r'(readperiod|독서기간)$').hasMatch(_norm(h));
  final at = table.take(5).toList().indexWhere((r) => _find(r, _titleNames, const {}) != null && r.any(period));
  if (at < 0) return null;
  final head = table[at], width = head.length;
  final starts = [for (final (i, h) in head.indexed) if (period(h)) i];
  final logs = [...head, if (at > 0) ...table[at - 1]].any((h) => _norm(h).startsWith('readinglog'));
  if (!logs && starts.length < 2) return null;
  final rounds = <({int period, int? star, int? comment})>[];
  for (final (n, s) in starts.indexed) {
    final end = [s + 4, width, if (n + 1 < starts.length) starts[n + 1]].reduce((a, b) => a < b ? a : b);
    int? named(RegExp name) => [for (var i = s + 1; i < end; i++) if (name.hasMatch(_norm(head[i]))) i].firstOrNull;
    rounds.add((period: s, star: named(RegExp(r'(starratings?|별점|평점)$')), comment: named(RegExp(r'(comments?|한줄평|감상)$'))));
  }
  final used = {for (final r in rounds) ...[r.period, ?r.star, ?r.comment]};
  List<String> flat(List<String> row, List<String> tail) => [for (var i = 0; i < width; i++) used.contains(i) || i >= row.length ? '' : row[i], ...tail];
  return [
    for (final (i, row) in table.indexed)
      if (i < at)
        const <String>[]
      else if (i == at)
        flat(row, ['Read period', 'Star ratings', for (final _ in rounds) 'Review'])
      else if (row.every((c) => c.isEmpty))
        row
      else
        () {
          String cell(int? c) => c != null && c < row.length ? row[c] : '';
          return flat(row, [
            [for (final r in rounds) cell(r.period)].where((c) => c.isNotEmpty).join('; '),
            [for (final r in rounds.reversed) cell(r.star)].firstWhere((c) => (double.tryParse(c) ?? 0) > 0, orElse: () => ''),
            for (final r in rounds.reversed) cell(r.comment),
          ]);
        }(),
  ];
}

/// 북모리 엑셀에서 책마다 따로 있는 문장 · 메모 시트. 이름은 'Notes (제목)'(앱 언어), 앞 두 줄은 머리이고 그 아래 한 줄에 하나.
/// 내보낼 때 고른 항목에 따라 열이 달라 내용으로 가린다: 'p. 72'는 쪽, '책 속 문장'은 종류, 마지막 글이 본문
typedef NoteSheet = ({String title, List<ImportQuote> quotes, List<String> memos});

const _quoteKinds = {'bookcontent', '책속문장', '本の内容', '书中原文', '書中原文'};

/// 책 목록이 북모리 것이 아니면 빈 목록
List<NoteSheet> noteSheetsOf(List<int> bytes, String fileName) {
  if (!RegExp(r'\.xls[xm]$').hasMatch(fileName.toLowerCase())) return const [];
  final sheets = Excel.decodeBytes(bytes).tables.entries.toList();
  if (sheets.length < 2 || _bookmory([for (final r in sheets.first.value.rows.take(5)) r.map(_cell).toList()]) == null) return const [];
  final page = RegExp(r'^p\.\s*(\d{1,4})', caseSensitive: false), date = RegExp(r'\d{1,4}\s*[./-]\s*\d{1,2}\s*[./-]\s*\d{1,4}');
  final out = <NoteSheet>[];
  for (final MapEntry(key: name, value: sheet) in sheets.skip(1)) {
    // 시트 이름은 31자까지라 닫는 괄호가 잘려 있을 수 있다
    final title = RegExp(r'^[^(]*\((.+?)\)?\s*$').firstMatch(name)?[1]?.trim() ?? '';
    if (title.isEmpty) continue;
    final quotes = <ImportQuote>[], memos = <String>[];
    for (final row in sheet.rows.skip(2)) {
      final cells = [for (final c in row) if (_cell(c) case final t when t.isNotEmpty) t];
      if (cells.isEmpty) continue;
      final text = cells.removeLast();
      if (page.hasMatch(text) && text.length < 8) continue; // 쪽만 적힌 줄
      final p = [for (final c in cells) ?int.tryParse(page.firstMatch(c)?[1] ?? '')].firstOrNull;
      final kind = cells.where((c) => !page.hasMatch(c) && !date.hasMatch(c)).firstOrNull;
      if (kind == null || _quoteKinds.contains(_norm(kind))) {
        quotes.add((text: text, page: p));
      } else {
        memos.add(p == null ? text : '$text (p.$p)');
      }
    }
    if (quotes.isNotEmpty || memos.isNotEmpty) out.add((title: title, quotes: quotes, memos: memos));
  }
  return out;
}

/// 문장 시트를 제목이 같은 책에 붙인다. 시트 이름은 31자까지라 제목이 잘릴 수 있어 앞부분으로도 찾는다. 어느 책인지 하나로 정해지지 않으면 붙이지 않는다(남의 책에 넣지 않게)
ImportParse withNotes(ImportParse p, List<NoteSheet> sheets) {
  if (sheets.isEmpty) return p;
  // 시트 이름에 못 쓰는 글자가 빠지거나 바뀌어도 맞게 글자와 숫자만 본다
  String key(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');
  final rows = [...p.rows];
  var lost = 0;
  for (final s in sheets) {
    final k = key(s.title);
    List<int> hits(bool Function(String) ok) => [for (final (i, r) in rows.indexed) if (ok(key(r.title))) i];
    final same = hits((t) => t == k), found = same.isNotEmpty || s.title.length < 15 ? same : hits((t) => t.startsWith(k));
    if (k.isEmpty || found.length != 1) {
      lost += s.quotes.length + s.memos.length;
      continue;
    }
    final r = rows[found.single];
    rows[found.single] = ImportRow(
      line: r.line,
      isbn: r.isbn,
      title: r.title,
      author: r.author,
      publisher: r.publisher,
      status: r.status,
      finishedAt: r.finishedAt,
      rating: r.rating,
      extras: r.extras.merge(ImportExtras(quotes: _uniqueQuotes(s.quotes), memo: _joined(s.memos))),
    );
  }
  return ImportParse(rows: rows, columns: p.columns, duplicates: p.duplicates, skipped: p.skipped, guessed: p.guessed, error: p.error, lostNotes: lost);
}

/// 표 → 가져올 줄들. [now]는 미래 날짜를 가리는 기준(시험용).
/// [text]는 글자 파일(.txt): 첫 줄 '읽은 책 제목 모음'이 머리줄로 잡힐 수 있어, 저자 열이 없으면 짐작한 것으로 본다
ImportParse parseTable(List<List<String>> table, {DateTime? now, bool text = false}) {
  table = _bookmory(table) ?? table;
  final rows = [for (final r in table) if (r.any((c) => c.isNotEmpty)) r];
  if (rows.isEmpty) return const ImportParse(error: 'empty');
  // 머리줄: 앞 다섯 줄 중 제목·ISBN 머리 이름이 처음 나오는 줄
  var headAt = -1;
  int? ci, ct, ca, cp, cs, cf, cr, cd, cw;
  for (var r = 0; r < rows.length && r < 5; r++) {
    final taken = <int>{};
    final i = _find(rows[r], _isbnNames, taken);
    if (i != null) taken.add(i);
    var t = _find(rows[r], _titleNames, taken);
    if (t == null && (_find(rows[r], _authorNames, taken) ?? _findFinished(rows[r], taken) ?? _findRating(rows[r], taken)) != null) {
      final n = rows[r].indexWhere((c) => _nameCols.contains(_norm(c)));
      if (n >= 0 && n != i) t = n;
    }
    if (i == null && t == null) continue;
    if (t != null) taken.add(t);
    final a = _find(rows[r], _authorNames, taken);
    if (a != null) taken.add(a);
    final p = _find(rows[r], _publisherNames, taken);
    if (p != null) taken.add(p);
    final s = _find(rows[r], _statusNames, taken);
    if (s != null) taken.add(s);
    final f = _findFinished(rows[r], taken);
    if (f != null) taken.add(f);
    final d = _find(rows[r], _startedNames, {...taken, for (final (i, h) in rows[r].indexed) if (_notFinished.hasMatch(_norm(h))) i});
    if (d != null) taken.add(d);
    final w = _find(rows[r], _periodNames, taken);
    if (w != null) taken.add(w);
    (cd, cw) = (d, w);
    headAt = r;
    (ci, ct, ca, cp, cs, cf, cr) = (i, t, a, p, s, f, _findRating(rows[r], taken));
    break;
  }
  final columns = <String, String>{};
  if (headAt < 0) {
    // 머리줄이 없으면 내용으로: 칸 대부분이 ISBN인 열 = ISBN, 그 밖에 글자가 가장 많은 열 = 제목
    final width = rows.fold<int>(0, (m, r) => r.length > m ? r.length : m);
    for (var c = 0; c < width; c++) {
      final cells = [for (final r in rows) if (c < r.length && r[c].isNotEmpty) r[c]];
      if (cells.isNotEmpty && cells.where((x) => isbn13Of(x) != null).length >= cells.length * 0.6) {
        ci = c;
        break;
      }
    }
    var best = 0;
    for (var c = 0; c < width; c++) {
      if (c == ci) continue;
      final n = [for (final r in rows) if (c < r.length && r[c].isNotEmpty && isbn13Of(r[c]) == null && double.tryParse(r[c]) == null) 1].length;
      if (n > best) (best, ct) = (n, c);
    }
    if (ci == null && ct == null) return const ImportParse(error: 'format');
  } else {
    final h = rows[headAt];
    if (ci != null) columns['isbn'] = h[ci];
    if (ct != null) columns['title'] = h[ct];
    if (ca != null) columns['author'] = h[ca];
    if (cp != null) columns['publisher'] = h[cp];
    if (cs != null) columns['status'] = h[cs];
    if (cf != null) columns['finished'] = h[cf];
    if (cr != null) columns['rating'] = h[cr];
  }
  // 이름이 똑같은 열만(여럿이면 다)
  final names = headAt < 0 ? const <String>[] : [for (final h in rows[headAt]) _norm(h)];
  final known = {ci, ct, ca, cp, cs, cf, cr, cd, cw};
  List<int> cols(Set<String> of) => [for (final (i, h) in names.indexed) if (!known.contains(i) && of.contains(h)) i];
  final notes = cols(_noteCols), reviews = cols(_reviewCols), memos = cols(_memoCols), quotes = cols(_quoteCols), pages = cols(_pageCols), deleted = cols(const {'deleted'});
  // calibre의 태그는 책 분류라 옮기지 않는다
  final tags = names.contains('libraryname') ? const <int>[] : cols(_tagCols);
  if (cd != null) columns['started'] = rows[headAt][cd];
  if (cw != null) columns['period'] = rows[headAt][cw];
  String at(List<String> r, int? c) => c != null && c < r.length ? r[c] : '';
  final cq = _quotePageCol(names, rows.skip(headAt + 1), quotes, (r) => isbn13Of(at(r, ci)) ?? '${at(r, ct)}|${at(r, ca)}');
  for (final (key, list) in [('note', [...notes, ...reviews]), ('memo', memos), ('tags', tags), ('quotes', quotes), ('quotePage', [?cq]), ('page', pages)]) {
    if (list.isNotEmpty) columns[key] = list.map((i) => rows[headAt][i]).join(', ');
  }
  final ratings = cr == null ? const <num?>[] : ratingsOf([for (final r in rows.skip(headAt + 1)) at(r, cr)], header: rows[headAt][cr]);
  final dated = _yearFirst([for (final r in rows.skip(headAt + 1)) for (final c in [cf, cd, cw]) at(r, c)], korean: headAt >= 0 && rows[headAt].any((h) => RegExp('[가-힣]').hasMatch(h)));
  final out = <ImportRow>[];
  final seen = <String, int>{};
  var dup = 0, skipped = 0;
  for (var r = headAt + 1; r < rows.length; r++) {
    final row = rows[r];
    final isbn = isbn13Of(at(row, ci));
    final title = at(row, ct);
    if (isbn == null && title.isEmpty) {
      if (at(row, ci).isNotEmpty) skipped++;
      continue;
    }
    // Openreads는 지운 책도 내보낸다
    if (deleted.any((c) => at(row, c).toLowerCase() == 'true')) continue;
    // 완독일이 있고 상태가 비었으면 완독. 다 읽지 않은 책(읽는 중 · 읽기 전 · 보류)에 적힌 날짜는 쓰지 않는다
    final period = spansOf(dated(at(row, cw)), now: now);
    final spans = [...period, ...spansOf(dated(at(row, cf)), now: now)];
    final last = [for (final s in spans) ?s.finish].fold<String?>(null, (m, d) => m == null || d.compareTo(m) > 0 ? d : m);
    final finished = finishedOf(dated(at(row, cf)), now: now) ?? last;
    final status = statusOf(at(row, cs)) ?? (finished == null ? null : ReadStatus.read);
    final read = status == ReadStatus.read;
    // 시작일: 시작 열, 없으면 이번 회차 칸의 앞 날짜. 완독일보다 늦으면 잘못 적힌 것이라 쓰지 않는다
    final started = finishedOf(dated(at(row, cd)), now: now) ??
        (read ? spans.where((s) => s.finish == finished && s.start != null).firstOrNull : spans.where((s) => s.finish == null).lastOrNull)?.start;
    final short = [for (final c in notes) plainOf(at(row, c))], long = [for (final c in reviews) plainOf(at(row, c))], kept = [for (final c in memos) plainOf(at(row, c))];
    final note = [...short, ...long].where((t) => t.isNotEmpty && t.runes.length <= importNoteMax && !t.contains('\n')).firstOrNull;
    final page = int.tryParse(at(row, pages.firstOrNull).replaceAll(RegExp(r'[^0-9]'), ''));
    final dates = <String?>{if (read) finished};
    final extras = ImportExtras(
      startedAt: status == null || status == ReadStatus.want || (read && finished != null && started != null && started.compareTo(finished) > 0) ? null : started,
      note: note,
      essay: _joined([...short, ...long].where((t) => t != note)),
      memo: _joined(kept),
      tags: {for (final c in tags) ...tagsOf(at(row, c))}.toList(),
      quotes: _uniqueQuotes([for (final c in quotes) ...quotesOf(plainOf(at(row, c)), column: _pageCell(at(row, cq)))]),
      currentPage: page != null && page > 0 && (status == ReadStatus.reading || status == ReadStatus.paused) ? page : null,
      // 읽는 중인 책의 기간 칸에 적힌 끝난 날은 지난 회차다. 읽기 전인 책의 날짜는 쓰지 않는다
      past: status == null || status == ReadStatus.want
          ? const []
          : [for (final s in read ? spans : period) if (s.finish != null && (!read || s.finish != finished) && dates.add(s.finish)) s],
    );
    final next = ImportRow(
      line: table.indexOf(row) + 1,
      isbn: isbn,
      title: title,
      author: at(row, ca),
      publisher: at(row, cp),
      status: status,
      finishedAt: read ? finished : null,
      rating: cr == null ? null : ratings[r - headAt - 1],
      extras: extras,
    );
    // 같은 ISBN이 또 나오면(다시 읽을 때마다 · 문장마다 한 줄) 첫 줄에 기록을 합친다
    final first = isbn == null ? null : seen[isbn];
    if (first != null) {
      dup++;
      out[first] = mergeRow(out[first], next);
      continue;
    }
    if (isbn != null) seen[isbn] = out.length;
    out.add(next);
  }
  return ImportParse(rows: out, columns: columns, duplicates: dup, skipped: skipped, guessed: out.isNotEmpty && ci == null && (headAt < 0 || (text && ca == null)), error: out.isEmpty ? 'empty' : null);
}

/// 같은 책의 두 줄 → 한 줄. 상태는 앞줄 것, 비어 있던 완독일 · 별점은 뒷줄 것
ImportRow mergeRow(ImportRow a, ImportRow b) {
  final finished = a.finishedAt ?? (a.status == ReadStatus.read ? b.finishedAt : null);
  return ImportRow(
    line: a.line,
    isbn: a.isbn,
    title: a.title,
    author: a.author,
    publisher: a.publisher,
    status: a.status,
    finishedAt: finished,
    rating: a.rating ?? b.rating,
    extras: a.extras.merge(b.extras, finishedAt: a.status == ReadStatus.want || a.status == null ? null : b.finishedAt, main: finished),
  );
}

/// 글자 한도에 맞춰 나눈 글(버리지 않는다)
List<String> chunksOf(String s, int max) {
  final r = s.runes.toList();
  return [for (var i = 0; i < r.length; i += max) String.fromCharCodes(r.skip(i).take(max))];
}

/// 파일 바이트 → 가져올 줄들(읽지 못하면 error: encoding · empty · format)
ImportParse parseBookList(List<int> bytes, String fileName) {
  final ext = fileName.toLowerCase().split('.').last;
  if (!const ['csv', 'tsv', 'txt', 'xlsx', 'xlsm'].contains(ext)) return const ImportParse(error: 'format');
  List<List<String>>? table;
  var notes = const <NoteSheet>[];
  try {
    table = readTable(bytes, fileName);
    notes = noteSheetsOf(bytes, fileName);
  } catch (_) {
    return const ImportParse(error: 'format');
  }
  if (table == null) return const ImportParse(error: 'encoding');
  return withNotes(parseTable(table, text: ext == 'txt'), notes);
}

/// AI가 읽은 한 줄(서버가 파일에 있는 글자인지 확인해 돌려준 것)
typedef AiRow = ({int line, String title, String author, String publisher, String isbn, String status, String finished, String rating});

/// AI가 읽은 줄을 파일의 표와 똑같이 읽는다(날짜 · 별점의 만점 판단 · 같은 ISBN 거르기가 한 곳). 줄 번호는 원래 파일의 것
ImportParse parseAiRows(List<AiRow> items, {DateTime? now}) {
  final p = parseTable([
    const ['제목', '저자', '출판사', 'ISBN', '읽기 상태', '완독일', '별점'],
    for (final x in items) [x.title, x.author, x.publisher, x.isbn, x.status, x.finished, x.rating],
  ], now: now);
  return ImportParse(
    rows: [
      for (final r in p.rows)
        ImportRow(line: items[r.line - 2].line, isbn: r.isbn, title: r.title, author: r.author, publisher: r.publisher, status: r.status, finishedAt: r.finishedAt, rating: r.rating),
    ],
    duplicates: p.duplicates,
    skipped: p.skipped,
    error: p.error,
  );
}
