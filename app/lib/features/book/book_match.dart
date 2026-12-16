// 검색 결과 고르기·내 서재에 있는지(순수 계산, 시험용). 목록 가져오기·바코드·검색 결과 줄이 같이 쓴다
library;

import '../../domain/book_list_import.dart' show ImportRow, isbn13Of;
import '../../domain/library.dart' show Library;
import '../../services/book_search.dart' show BookCandidate;

/// 제목 비교용: 괄호 속 부제·띄어쓰기·문장 부호를 뺀 소문자
String normTitle(String s) => s.toLowerCase().replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), '').replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');

String _normName(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');

/// 같은 책으로 볼 서재 책 id(숨긴 책은 빼고): 둘 다 ISBN이 있으면 ISBN이 같은 책(다른 ISBN은 다른 판),
/// 어느 한쪽이라도 ISBN이 없으면 제목·첫 저자가 같은 책. 2026-11-20 QA: ISBN 없이 넣은 책(사진 · 직접 입력)이 ISBN이 있는 검색 결과와
/// 견줘지지 않아 목록 가져오기 · 검색이 같은 책을 또 넣었다(예시 CSV의 소년이 온다 · 데미안 · 모순이 '찾은 책 3권')
String? ownedBookId(Library lib, BookCandidate c) {
  final code = c.isbn13 == null ? null : isbn13Of(c.isbn13!);
  final title = normTitle(c.title);
  final author = c.authors.isEmpty ? '' : _normName(c.authors.first);
  String? byTitle;
  for (final b in lib.books.values) {
    if (b.hiddenAt != null) continue;
    final e = lib.editions[b.editionId];
    if (e == null) continue;
    final own = e.isbn13 == null ? null : isbn13Of(e.isbn13!);
    if (code != null && own != null) {
      if (own == code) return b.id;
      continue;
    }
    // ISBN이 같은 책이 뒤에 있으면 그 책이 먼저다
    if (byTitle == null && title.isNotEmpty && normTitle(e.title) == title && (author.isEmpty || (e.authors.isNotEmpty && _normName(e.authors.first) == author))) {
      if (code == null) return b.id;
      byTitle = b.id;
    }
  }
  return byTitle;
}

/// 같은 책인지 견주는 이름(ISBN, 없으면 제목 + 첫 저자). 괄호 속은 남긴다: '토지 (1)'과 '토지 (2)'는 다른 책이다
String sameBookKey(String? isbn, String title, List<String> authors) =>
    (isbn == null ? null : isbn13Of(isbn)) ?? '${_normName(title)}|${authors.isEmpty ? '' : _normName(authors.first)}';

/// 가져오기 한 줄에 맞는 검색 결과: ISBN이 있으면 같은 ISBN(검색 결과가 한 권뿐이면 그 책), 없으면 제목이 같거나 겹치는 책 중 저자·출판사가 맞는 쪽
BookCandidate? matchCandidate(ImportRow row, List<BookCandidate> items) {
  if (items.isEmpty) return null;
  if (row.isbn != null) {
    for (final c in items) {
      if (c.isbn13 != null && isbn13Of(c.isbn13!) == row.isbn) return c;
    }
    return items.length == 1 ? items.first : null;
  }
  final t = normTitle(row.title), full = _normName(row.title);
  if (t.isEmpty) return null;
  final a = _normName(row.author);
  final p = _normName(row.publisher);
  BookCandidate? best;
  var bestScore = 0;
  for (final c in items) {
    final ct = normTitle(c.title);
    var score = ct == t ? 3 : (ct.isNotEmpty && (ct.contains(t) || t.contains(ct)) ? 2 : 0);
    if (score == 0) continue;
    if (a.isNotEmpty && c.authors.any((x) => _normName(x).contains(a) || a.contains(_normName(x)))) score += 2;
    if (p.isNotEmpty && c.publisher != null && _normName(c.publisher!).contains(p)) score += 1;
    // 괄호 속까지 같은 판이 먼저(2026-12-17 QA: '아몬드'를 찾으면 '아몬드 (청소년판)'이 골라졌다)
    score = score * 2 + (_normName(c.title) == full ? 1 : 0);
    if (score > bestScore) (best, bestScore) = (c, score);
  }
  return best;
}

/// 결과 줄의 출판사 · 연도(둘 다 없으면 null)
String? publisherLine(BookCandidate c) {
  final year = RegExp(r'\d{4}').firstMatch(c.publishedAt ?? '')?.group(0);
  final parts = [if (c.publisher != null && c.publisher!.trim().isNotEmpty) c.publisher!.trim(), ?year];
  return parts.isEmpty ? null : parts.join(' | ');
}

/// 결과에 둘 넘게 나온 제목(괄호 · 띄어쓰기는 빼고 견준다, [normTitle]). 이런 책만 출판사 · 연도를 보여 판을 가린다
Set<String> repeatedTitles(Iterable<BookCandidate> items) {
  final seen = <String>{};
  return {for (final c in items) if (!seen.add(normTitle(c.title))) normTitle(c.title)};
}
