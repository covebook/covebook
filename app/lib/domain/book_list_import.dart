// 책 목록 파일 가져오기(2026-11-15 사용자 'CSV·엑셀 가져오기 다 넣어', 페르소나 QA 장서가 F2 '400권을 한 권씩'):
// CSV·TSV·엑셀(.xlsx) 파일을 읽어 머리줄에서 ISBN·제목·저자·출판사·읽기 상태·완독일·별점 열을 찾고, 줄마다 찾을 검색어를 만든다.
// 완독일·별점은 2026-12-17 사용자('파일의 완독일·별점을 읽게 할지' → '하자'): 전에는 읽은 책이 모두 오늘 완독으로 들어갔다.
// 북적북적·엑셀 독서 기록처럼 머리 이름이 제각각이라 이름을 넓게 맞춘다(한국어·영어). 머리줄이 없으면 내용으로 ISBN·제목 열을 짐작한다.
// 화면·검색과 떨어진 순수 계산(시험용). ISBN 검사는 바코드 스캔도 같이 쓴다
library;

import 'dart:convert';

import 'package:csv/csv.dart';
import 'package:excel/excel.dart';

import 'library.dart' show ReadStatus;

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

/// 파일 한 줄(가져올 책 하나)
class ImportRow {
  const ImportRow({required this.line, this.isbn, this.title = '', this.author = '', this.publisher = '', this.status, this.finishedAt, this.rating});

  /// 파일에서 몇째 줄인지(사람이 보는 1부터)
  final int line;
  final String? isbn;
  final String title, author, publisher;
  final ReadStatus? status;

  /// 완독일 'YYYY-MM-DD'(완독한 책만, 없거나 읽지 못하면 null)
  final String? finishedAt;

  /// 별점(앱 값 0.5 ~ 5, 반 개 단위. 없으면 null)
  final num? rating;

  /// 검색어: ISBN이 있으면 그것만(판이 정확하다), 없으면 제목 + 저자
  String get query => isbn ?? [title, author].where((s) => s.isNotEmpty).join(' ');

  /// 목록에 보일 이름
  String get label => title.isNotEmpty ? (author.isNotEmpty ? '$title | $author' : title) : (isbn ?? '');
}

/// 읽은 결과: 줄들 + 찾은 열(머리 이름, 없으면 null) + 실패 사유(encoding · empty · format)
class ImportParse {
  const ImportParse({this.rows = const [], this.columns = const {}, this.duplicates = 0, this.skipped = 0, this.guessed = false, this.error});
  final List<ImportRow> rows;
  final Map<String, String> columns;

  /// 머리줄도 ISBN 열도 없이 글자가 많은 열을 제목으로 짐작했는지(글자 메모 등. 이때만 AI로 읽기를 권한다)
  final bool guessed;

  /// 같은 ISBN이 두 번 이상 나와 뺀 줄 수
  final int duplicates;

  /// ISBN 칸에 값이 있지만 읽을 수 없고 제목도 없어 뺀 줄 수
  final int skipped;
  final String? error;
}

String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s_\-.()\[\]/·:]'), '');

// 머리 이름(정규화한 값에 들어 있으면 그 열). 앞쪽이 더 확실한 이름
const _isbnNames = ['isbn13', 'isbn', '국제표준도서번호', '바코드'];
const _titleNames = ['책제목', '도서제목', '도서명', '책이름', '제목', '서명', 'booktitle', 'title', '책'];
// 'author'가 'authors'보다 먼저: 굿리즈의 'Additional Authors'보다 앞 열 'Author'를 잡는다
const _authorNames = ['저자', '지은이', '작가', '글쓴이', 'author', 'writer'];
const _publisherNames = ['출판사', '펴낸곳', '발행처', 'publisher'];
const _statusNames = ['읽기상태', '독서상태', '상태', 'status', 'shelf', 'exclusiveshelf'];
// 'Date Added'(담은 날)는 어느 이름에도 들지 않는다
const _finishedNames = ['완독일', '완독날짜', '다읽은날', '독서종료일', '종료일', '완료일', '끝낸날', '읽은날', 'dateread', 'datefinished', 'finisheddate', 'finishdate', 'finishedat', 'enddate'];
final _notFinished = RegExp('예정|목표|반납|대여|대출|구독|goal|target|due');
final _ratingName = RegExp(r'별점|평점|rating|^점수|^평가$|평가점수|^score$');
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
  if (RegExp('읽는중|독서중|읽기중|읽고있|reading|current').hasMatch(t)) return ReadStatus.reading;
  if (RegExp('읽고싶|찜|want|toread|wish|안읽|못읽|못다읽|읽지못|읽지않|아직|읽을|unread|미완|unfinished|notfinished|incomplete|(완독|읽기|독서|구매|구입)예정|^예정').hasMatch(t)) return ReadStatus.want;
  if (RegExp('멈춤|중단|쉬는|보류|포기|하차|paused|abandon|dnf').hasMatch(t)) return ReadStatus.paused;
  // '읽은 책'(가져오기 안내 · 예시 파일에 쓰는 말): 2026-11-19 '읽은'이 없어 예시 파일 첫 줄이 '읽기 전'으로 들어갔다
  if (RegExp(r'다읽|읽었|읽음|읽은|완독|완료|^read$|finished|done|complete').hasMatch(t)) return ReadStatus.read;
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

/// 파일 내용(바이트)과 이름으로 표를 읽는다. CSV는 UTF-8(엑셀 'CSV UTF-8')·UTF-16만 읽는다(EUC-KR이면 encoding 오류)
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
      return null;
    }
  }
  if (text.startsWith('﻿')) text = text.substring(1);
  final table = Csv(fieldDelimiter: ext == 'tsv' ? '\t' : ',', autoDetect: ext != 'tsv').decode(text);
  return [for (final r in table) r.map((c) => '${c ?? ''}'.trim()).toList()];
}

/// 표 → 가져올 줄들. [now]는 미래 날짜를 가리는 기준(시험용).
/// [text]는 글자 파일(.txt): 첫 줄 '읽은 책 제목 모음'이 머리줄로 잡힐 수 있어, 저자 열이 없으면 짐작한 것으로 본다
ImportParse parseTable(List<List<String>> table, {DateTime? now, bool text = false}) {
  final rows = [for (final r in table) if (r.any((c) => c.isNotEmpty)) r];
  if (rows.isEmpty) return const ImportParse(error: 'empty');
  // 머리줄: 앞 다섯 줄 중 제목·ISBN 머리 이름이 처음 나오는 줄
  var headAt = -1;
  int? ci, ct, ca, cp, cs, cf, cr;
  for (var r = 0; r < rows.length && r < 5; r++) {
    final taken = <int>{};
    final i = _find(rows[r], _isbnNames, taken);
    if (i != null) taken.add(i);
    final t = _find(rows[r], _titleNames, taken);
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
  String at(List<String> r, int? c) => c != null && c < r.length ? r[c] : '';
  final ratings = cr == null ? const <num?>[] : ratingsOf([for (final r in rows.skip(headAt + 1)) at(r, cr)], header: rows[headAt][cr]);
  final out = <ImportRow>[];
  final seen = <String>{};
  var dup = 0, skipped = 0;
  for (var r = headAt + 1; r < rows.length; r++) {
    final row = rows[r];
    final isbn = isbn13Of(at(row, ci));
    final title = at(row, ct);
    if (isbn == null && title.isEmpty) {
      if (at(row, ci).isNotEmpty) skipped++;
      continue;
    }
    if (isbn != null && !seen.add(isbn)) {
      dup++;
      continue;
    }
    // 완독일이 있고 상태가 비었으면 완독. 다 읽지 않은 책(읽는 중 · 읽기 전 · 보류)에 적힌 날짜는 쓰지 않는다
    final finished = finishedOf(at(row, cf), now: now);
    final status = statusOf(at(row, cs)) ?? (finished == null ? null : ReadStatus.read);
    out.add(ImportRow(
      line: table.indexOf(row) + 1,
      isbn: isbn,
      title: title,
      author: at(row, ca),
      publisher: at(row, cp),
      status: status,
      finishedAt: status == ReadStatus.read ? finished : null,
      rating: cr == null ? null : ratings[r - headAt - 1],
    ));
  }
  return ImportParse(rows: out, columns: columns, duplicates: dup, skipped: skipped, guessed: out.isNotEmpty && ci == null && (headAt < 0 || (text && ca == null)), error: out.isEmpty ? 'empty' : null);
}

/// 파일 바이트 → 가져올 줄들(읽지 못하면 error: encoding · empty · format)
ImportParse parseBookList(List<int> bytes, String fileName) {
  final ext = fileName.toLowerCase().split('.').last;
  if (!const ['csv', 'tsv', 'txt', 'xlsx', 'xlsm'].contains(ext)) return const ImportParse(error: 'format');
  List<List<String>>? table;
  try {
    table = readTable(bytes, fileName);
  } catch (_) {
    return const ImportParse(error: 'format');
  }
  if (table == null) return const ImportParse(error: 'encoding');
  return parseTable(table, text: ext == 'txt');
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
