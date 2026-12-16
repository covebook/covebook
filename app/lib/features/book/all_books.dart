// 전체 책 목록(지금 앱 features/book/all-books.ts): 등록한 모든 책(책장에 놓인 책 + 책장에 없는 책)을 검색·읽기 상태·책장에 없는 책·완독한 해로
// 거르고 정렬한다. 책 정보는 서재 한 곳에만 있고, 책장 배치는 같은 책 ID로 따로 본다. 숨긴 책(연도 책장에 남긴 책)은 목록에 없다
library;

import '../../domain/title_layout.dart' show compareKoTitle;
import '../../domain/layout.dart';
import '../../domain/layout_engine.dart' show BookMap;
import '../../domain/library.dart';
import '../../domain/reading.dart' show withJosa;
import '../../domain/types.dart';
import 'book_match.dart' show sameBookKey;

enum AllBooksSort { recent, title }

const sortLabel = {AllBooksSort.recent: '최신순', AllBooksSort.title: '제목순'};

typedef AllBooksRow = ({Book book, bool onShelf});

/// 숨긴 책을 되돌리는 곳(삭제 · 숨기기 확인 시트 · 숨긴 책의 책 정보가 같은 글, 단추 이름 '다시 보이기'와 같은 말)
const hiddenWhere = '내 책 › 필터 › 숨긴 책 보기에서 다시 보이게 할 수 있어요.';

/// 필터 시트에서 건 조건 이름(걸린 것만). 기본(모든 책·최근순)이면 빈 목록: 조건 줄을 보이지 않는다(2026-11-16 메뉴 개편 지시)
List<String> filterConditions({bool offShelfOnly = false, int? year, AllBooksSort sort = AllBooksSort.recent, Set<String> tags = const {}}) => [
      if (offShelfOnly) '책장에 없는 책',
      if (year != null) '$year년 완독',
      for (final t in tags) '#$t',
      if (sort != AllBooksSort.recent) sortLabel[sort]!,
    ];

/// 화면에 보이는 책(숨긴 책 빼고)
Iterable<MyBook> shownBooks(Library lib) => lib.books.values.where((b) => b.hiddenAt == null);

/// 찾을 때 견주는 글: 띄어쓰기를 뺀 소문자
String _plain(String s) => s.toLowerCase().replaceAll(RegExp(r'\s'), '');

List<AllBooksRow> listAllBooks(Library lib, BookMap books, ShelfLayout layout,
    {String q = '', ReadStatus? status, bool offShelfOnly = false, AllBooksSort sort = AllBooksSort.recent, int? year, Set<String> tags = const {}}) {
  final t = _plain(q);
  final rows = <AllBooksRow>[];
  for (final b in shownBooks(lib)) {
    final book = books[b.id];
    if (book == null) continue;
    final onShelf = placementOf(layout, b.id) != null;
    if (offShelfOnly && onShelf) continue;
    if (status != null && b.status != status) continue;
    if (year != null && finishedYear(lib, b.id) != year) continue;
    // 태그(2026-11-30 사용자 '필터에서 선택(복수선택 가능)'): 고른 태그 중 하나라도 붙은 책
    if (tags.isNotEmpty && !b.tags.any(tags.contains)) continue;
    // 띄어쓰기가 달라도 찾고('소년이온다'), 저자는 함께 쓴 사람 · 옮긴이까지(첫 저자만 봤다, 2026-12-17 QA)
    final authors = lib.editions[b.editionId]?.authors ?? [?book.author];
    if (t.isNotEmpty && !_plain([book.title, ...authors].join(' ')).contains(t)) continue;
    rows.add((book: book, onShelf: onShelf));
  }
  if (sort == AllBooksSort.title) {
    rows.sort((a, b) => compareKoTitle(a.book.title, b.book.title));
  } else {
    rows.sort((a, b) {
      final c = lib.books[b.book.id]!.createdAt.compareTo(lib.books[a.book.id]!.createdAt);
      return c != 0 ? c : compareKoTitle(a.book.title, b.book.title);
    });
  }
  return rows;
}

/// 책마다 남긴 메모(독서 기록·갈피의 메모, 최근 순)
typedef BookMemo = ({String id, String text, String at, MemoKind kind});

/// 책 메모(평가 칸의 글) · 독서 기록에 적은 메모 · 갈피 메모. 앞 둘은 책에 대한 메모로 함께 보인다
enum MemoKind { book, session, mark }

Map<String, List<BookMemo>> memosByBook(Library lib) {
  final out = <String, List<BookMemo>>{};
  void add(String? bookId, BookMemo m) {
    if (bookId == null || m.text.isEmpty) return;
    (out[bookId] ??= []).add(m);
  }

  for (final s in lib.sessions.values) {
    add(s.myBookId, (id: s.id, text: s.memo?.trim() ?? '', at: sessionDay(s), kind: MemoKind.session));
  }
  for (final m in lib.bookmarks.values) {
    add(m.myBookId, (id: m.id, text: m.memo?.trim() ?? '', at: m.createdAt, kind: MemoKind.mark));
  }
  for (final list in out.values) {
    list.sort((a, b) => b.at.compareTo(a.at));
  }
  // 책 메모는 책 하나에 하나이고 날짜가 없다: 맨 앞
  for (final b in lib.books.values) {
    final t = b.memo?.trim() ?? '';
    if (t.isNotEmpty) (out[b.id] ??= []).insert(0, (id: b.id, text: t, at: '', kind: MemoKind.book));
  }
  return out;
}

typedef DeleteSummary = ({int rounds, int marks, int essays, int notes, int memos, int sessions, num ms});

/// 책을 지우면 함께 지워지는 것(갈피·긴 감상·한줄평·책 메모·독서 회차)과 남는 것(독서 시간 ms: 책 연결만 비워 통계에 남는다)
DeleteSummary deleteSummary(Library lib, Iterable<String> ids) {
  final set = ids.toSet();
  final sessions = [for (final s in lib.sessions.values) if (s.myBookId != null && set.contains(s.myBookId)) s];
  return (
    rounds: set.fold(0, (a, id) => a + roundsOf(lib, id).length),
    marks: set.fold(0, (a, id) => a + bookmarksOf(lib, id).length),
    essays: lib.essays.values.where((e) => set.contains(e.myBookId)).length,
    notes: set.where((id) => (lib.books[id]?.note ?? '').trim().isNotEmpty).length,
    memos: set.where((id) => (lib.books[id]?.memo ?? '').trim().isNotEmpty).length,
    sessions: sessions.length,
    ms: sessions.fold<num>(0, (a, s) => a + s.durationMs),
  );
}

/// 받침이 있으면 '과', 없으면 '와'(갈피 2개와 · 감상 1편과)
String _wa(String word) {
  final c = word.isEmpty ? 0 : word.codeUnitAt(word.length - 1);
  return c >= 0xAC00 && c <= 0xD7A3 && (c - 0xAC00) % 28 != 0 ? '과' : '와';
}

/// 삭제 확인 문구: 한 줄에 한 문장(함께 지워지는 것 → 남는 것 → 되돌릴 수 없음). 0개인 것은 뺀다.
/// 남는 독서 시간은 얼마가 어떻게 남는지 쓴다(2026-11-16 QA 현우 F4: '읽은 기록 1회도 지워져요'와 '독서 시간은 통계에 남아요'가 함께 나와
/// 무엇이 남는지 헷갈렸다). 지워지는 회차는 '독서 회차'로(백업 숫자와 같은 말)
String deleteNote(DeleteSummary n) {
  final parts = [if (n.marks > 0) '갈피 ${n.marks}개', if (n.essays > 0) '감상 ${n.essays}편', if (n.notes > 0) n.notes == 1 ? '한줄평' : '한줄평 ${n.notes}개', if (n.memos > 0) n.memos == 1 ? '책 메모' : '책 메모 ${n.memos}개', if (n.rounds > 0) '독서 회차 ${n.rounds}회'];
  final gone = parts.length <= 1 ? parts.join() : '${parts.sublist(0, parts.length - 1).join(', ')}${_wa(parts[parts.length - 2])} ${parts.last}';
  final kept = formatDurationShort(n.ms);
  return [
    if (gone.isNotEmpty) '$gone도 삭제돼요.',
    if (n.sessions > 0) '독서 시간 ${withJosa(kept, '은', '는')} 책 없이 읽기 기록으로 통계에 남아요.',
    '되돌릴 수 없어요.',
  ].join('\n');
}

/// 같은 책(ISBN, 없으면 제목 + 첫 저자)을 두 권 이상 넣은 책: 책 id → '소장본 N'(넣은 차례). 한 권뿐인 판은 없다(2026-11-15 QA: 별도 소장본 두 권이 목록에서 같아 보였다)
Map<String, String> copyLabels(Library lib) {
  // 책을 넣을 때마다 판본 id가 새로 생겨 id로 묶으면 늘 한 권뿐이었다(2026-12-17 QA)
  final same = <String, List<MyBook>>{};
  for (final b in shownBooks(lib)) {
    final e = lib.editions[b.editionId];
    if (e != null) (same[sameBookKey(e.isbn13, e.title, e.authors)] ??= []).add(b);
  }
  final out = <String, String>{};
  for (final list in same.values) {
    if (list.length < 2) continue;
    list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    for (final (i, b) in list.indexed) {
      out[b.id] = '소장본 ${i + 1}';
    }
  }
  return out;
}
