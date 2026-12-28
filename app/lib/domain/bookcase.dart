// 연도 책장(지금 앱 domain/bookcase.ts): 해가 바뀔 때 그해 책장을 한 벌 남긴다(2026-11-06 사용자 계획: 2026 → 2027이 되면 2026 책장을 고정).
// 남기는 것: 책장 구조(선반 순서, 책 자리·자세 그대로), 책마다 덮어쓰는 값(상태·별점·한 줄 감상·갈피 색·읽은 쪽·책 메모·태그)과 그때 장정(줄을 복사해 새 id로).
// 남기지 않는 것: 판본·회차·독서 기록·갈피·감상. 원래 표에서 그해 날짜로 고른다(bookcaseLibrary). 연도 책장에 있는 책을 지우면 숨긴다.
// 언제: 올해보다 앞선 해에 손댄 것이 있고 그해 책장이 아직 없을 때(yearToArchive). 연도는 기기 현지 시각으로 센다.
// 새해에 먼저 고쳤어도 남긴다(2026-12-17 QA: 새해 첫날 동기화 · 선반 닫기가 먼저 일어나면 지난해 책장이 영영 안 남았다). 새해에 추가한 책은 뺀다(addedAfter)
// 한 사용자에 한 해 한 벌: id는 해로 정한다(bookcaseIdOf)
// 남긴 책장은 다음 해 1월 7일까지 고칠 수 있다(2026-12-17 사용자 '1월 7일까지 수정 가능하게', bookcaseEditable). 그 뒤에는 보기만 한다
library;

import 'library.dart';
import 'layout.dart' show ShelfLayout;
import 'layout_json.dart' show layoutFromMap, placementToJson;
import 'types.dart';

/// 그해 책장을 고칠 수 있는 마지막 날(다음 해 1월 며칠). 서버 sync_bookcase.go bookcaseEditEnd와 같다
const bookcaseEditDays = 7;

/// 지금 그해 책장을 고칠 수 있는지(기기 날짜로 다음 해 1월 1일 ~ 7일)
bool bookcaseEditable(int year, DateTime now) => !now.isBefore(DateTime(year + 1)) && now.isBefore(DateTime(year + 1, 1, bookcaseEditDays + 1));

class BookcaseBook {
  const BookcaseBook({required this.bookId, required this.status, this.bindingId, this.rating, this.note, this.ribbonColor, this.currentPage, this.memo, this.tags});
  final String bookId;
  final String? bindingId; // 그해 장정(복사본) id
  final ReadStatus status;
  final num? rating, currentPage;
  final String? note, ribbonColor;

  /// 그해 책 메모 · 태그(2026-12-24). null은 남긴 적 없음(이 칸을 모르는 옛 앱이 남긴 책장: 지금 값을 보이다가 [fillNotes]가 채운다),
  /// 빈 글 · 빈 목록은 그해에 없었음
  final String? memo;
  final List<String>? tags;

  /// 비어 있는(남긴 적 없는) 메모 · 태그만 채운 사본
  BookcaseBook filled({String? memo, List<String>? tags}) => BookcaseBook(
        bookId: bookId,
        status: status,
        bindingId: bindingId,
        rating: rating,
        note: note,
        ribbonColor: ribbonColor,
        currentPage: currentPage,
        memo: this.memo ?? memo,
        tags: this.tags ?? tags,
      );

  @override
  bool operator ==(Object other) =>
      other is BookcaseBook &&
      other.bookId == bookId &&
      other.bindingId == bindingId &&
      other.status == status &&
      other.rating == rating &&
      other.note == note &&
      other.ribbonColor == ribbonColor &&
      other.currentPage == currentPage &&
      other.memo == memo &&
      _sameTags(other.tags, tags);

  @override
  int get hashCode => Object.hash(bookId, bindingId, status, rating, note, ribbonColor, currentPage, memo, tags == null ? null : Object.hashAll(tags!));

  @override
  String toString() => 'BookcaseBook($bookId, $bindingId, ${status.name}, $rating, $note, $ribbonColor, $currentPage, $memo, $tags)';

  static bool _sameTags(List<String>? a, List<String>? b) =>
      identical(a, b) || (a != null && b != null && a.length == b.length && [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((x) => x));
}

class Bookcase {
  const Bookcase({required this.id, required this.year, required this.createdAt, required this.updatedAt, required this.layout, required this.books});
  final String id;
  final int year;
  final String createdAt, updatedAt;
  final ShelfLayout layout;
  final List<BookcaseBook> books; // 그때 서재에 있던 책(선반·서랍 모두)

  /// 사람이 고친 것(updatedAt이 남긴 때보다 늦다)
  Bookcase edited(String at, {ShelfLayout? layout, List<BookcaseBook>? books}) =>
      Bookcase(id: id, year: year, createdAt: createdAt, updatedAt: at, layout: layout ?? this.layout, books: books ?? this.books);
}

String bookcaseIdOf(int year) => 'bc-$year';

/// 그해 장정 복사본 id: 해와 책으로 정한다(두 기기가 같은 해를 남겨도 줄이 늘지 않는다)
String archivedBindingId(String bookcaseId, String bookId) => '$bookcaseId-$bookId';

/// 서재를 마지막으로 손댄 해(기기 현지): 서재 항목과 배치의 시각 중 가장 늦은 것. 없으면 null.
/// 미래 시각(기기 시계가 틀렸던 기록)은 세지 않는다. past: 올해 것도 세지 않는다(올해보다 앞선 해 가운데 마지막으로 손댄 해)
int? lastActiveYear(Library lib, String? layoutAt, DateTime now, {bool past = false}) {
  int? latest;
  void see(String? iso) {
    final t = iso == null ? null : DateTime.tryParse(iso);
    if (t == null || t.isAfter(now)) return;
    final y = t.toLocal().year;
    if (past && y >= now.year) return;
    if (latest == null || y > latest!) latest = y;
  }

  see(layoutAt);
  for (final e in lib.editions.values) {
    see(e.updatedAt);
  }
  // 고친 때는 올해로 덮이니 만든 때도 본다
  for (final b in lib.books.values) {
    see(b.createdAt);
    see(b.updatedAt);
  }
  for (final r in lib.rounds.values) {
    see(r.createdAt);
    see(r.updatedAt);
  }
  for (final s in lib.sessions.values) {
    see(s.createdAt);
    see(s.updatedAt);
  }
  for (final m in lib.bookmarks.values) {
    see(m.createdAt);
    see(m.updatedAt);
  }
  for (final b in lib.bindings.values) {
    see(b.updatedAt);
  }
  return latest;
}

/// 그해가 지난 뒤에 추가한 책(그해 책장에 넣지 않는다)
bool addedAfter(MyBook b, int year) => (DateTime.tryParse(b.createdAt)?.toLocal().year ?? 0) > year;

/// 지금 남겨야 할 해: 올해보다 앞선 해 가운데 마지막으로 손댄 해. 그해 책장이 없고, 남길 책이 있을 때만(skip은 남기지 않을 책)
int? yearToArchive(Library lib, String? layoutAt, List<int> existingYears, DateTime now, [Set<String> skip = const {}]) {
  final year = lastActiveYear(lib, layoutAt, now, past: true);
  if (year == null || existingYears.contains(year)) return null;
  return lib.books.values.any((b) => b.hiddenAt == null && !addedAfter(b, year) && !skip.contains(b.id)) ? year : null;
}

/// 지금 서재·배치로 그해 책장을 만든다. skip: 남기지 않을 책(손대지 않은 예시 책 등). 숨긴 책은 넣지 않는다.
/// 배치에서 서재에 없는 책(표시 전용 예시)과 없는 선반의 자리는 뺀다. 장정 복사본의 시각은 원래 장정 시각 그대로
({Bookcase bookcase, List<Binding> bindings}) snapshotBookcase(Library lib, ShelfLayout layout, int year, String now, [Set<String> skip = const {}]) {
  final id = bookcaseIdOf(year);
  final mine = [for (final b in lib.books.values) if (b.hiddenAt == null && !skip.contains(b.id)) b]..sort((a, b) {
      final c = a.createdAt.compareTo(b.createdAt);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
  final bindings = <Binding>[];
  final books = <BookcaseBook>[];
  for (final b in mine) {
    final (:book, :binding) = _snapshotBook(lib, id, b);
    books.add(book);
    if (binding != null) bindings.add(binding);
  }
  final known = {for (final b in books) b.bookId};
  final shelves = {for (final s in layout.shelves) s.id};
  final placed = <String>{};
  final placements = <BookPlacement>[];
  for (final p in layout.placements) {
    if (!known.contains(p.bookId) || !shelves.contains(p.shelfId) || placed.contains(p.bookId)) continue;
    placed.add(p.bookId);
    placements.add(p);
  }
  final drawer = <String>[];
  for (final b in layout.drawer) {
    if (known.contains(b) && placed.add(b)) drawer.add(b);
  }
  return (
    bookcase: Bookcase(id: id, year: year, createdAt: now, updatedAt: now, layout: ShelfLayout([for (final s in layout.shelves) Shelf(s.id, s.position)], placements, drawer), books: books),
    bindings: bindings,
  );
}

/// 책 하나의 지금 값과 장정 복사본
({BookcaseBook book, Binding? binding}) _snapshotBook(Library lib, String bookcaseId, MyBook b) {
  final bd = b.bindingId == null ? null : lib.bindings[b.bindingId];
  final binding = bd?.copyAs(archivedBindingId(bookcaseId, b.id), b.id);
  final note = b.note;
  final ribbon = b.ribbonColor;
  return (
    book: BookcaseBook(
      bookId: b.id,
      status: b.status,
      bindingId: binding?.id,
      rating: b.rating,
      note: note == null || note.isEmpty ? null : note,
      ribbonColor: ribbon == null || ribbon.isEmpty ? null : ribbon,
      currentPage: b.currentPage,
      memo: b.memo?.trim() ?? '',
      tags: [...b.tags],
    ),
    binding: binding,
  );
}

/// 고친 배치를 그해 책장에 담는다(1월 7일까지). 그해 책장에 없던 책을 꽂았으면 지금 값으로 넣는다(빠뜨린 책).
/// 서랍에는 원래 그해 책장에 있던 책만 남긴다(고치려고 함께 읽은 지금 서재의 책은 넣지 않는다)
({Bookcase bookcase, List<Binding> bindings}) relayBookcase(Bookcase c, ShelfLayout next, Library lib, String at) {
  final had = {for (final b in c.books) b.bookId};
  final books = [...c.books];
  final bindings = <Binding>[];
  for (final p in next.placements) {
    final b = lib.books[p.bookId];
    if (b == null || !had.add(p.bookId)) continue;
    final s = _snapshotBook(lib, c.id, b);
    books.add(s.book);
    if (s.binding != null) bindings.add(s.binding!);
  }
  final known = {for (final b in books) b.bookId};
  return (
    bookcase: c.edited(at, layout: ShelfLayout(next.shelves, [for (final p in next.placements) if (known.contains(p.bookId)) p], [for (final id in next.drawer) if (known.contains(id)) id]), books: books),
    bindings: bindings,
  );
}

/// 새해에 뒤늦게 적은 지난해 완독을 그해 책장에 옮긴다(1월 7일까지): 그해에 끝낸 회차가 있는데 책장에는 아직 완독이 아니면 완독으로, 별점 · 한 줄 감상 · 책 메모 · 태그도 함께.
/// 새해에 다시 읽기 시작한 책은 상태만 완독으로 둔다. 바뀐 것이 없으면 null
List<BookcaseBook>? lateFinishes(Bookcase c, Library lib) {
  final done = {
    for (final r in lib.rounds.values)
      if (r.finishedAt case final f? when f.startsWith('${c.year}')) r.myBookId,
  };
  var changed = false;
  final books = [
    for (final e in c.books)
      if (lib.books[e.bookId] case final b? when e.status != ReadStatus.read && done.contains(e.bookId))
        () {
          changed = true;
          final note = b.note;
          return BookcaseBook(
            bookId: e.bookId,
            status: ReadStatus.read,
            bindingId: e.bindingId,
            rating: b.rating ?? e.rating,
            note: note == null || note.isEmpty ? e.note : note,
            ribbonColor: e.ribbonColor,
            currentPage: b.status == ReadStatus.read ? b.currentPage : e.currentPage,
            memo: (b.memo ?? '').trim().isEmpty ? e.memo : b.memo!.trim(),
            tags: b.tags.isEmpty ? e.tags : [...b.tags],
          );
        }()
      else
        e,
  ];
  return changed ? books : null;
}

/// 옛 앱이 남겨 책 메모 · 태그 칸이 빈 그해 책장을 지금 값으로 채운다(그 뒤에는 고쳐도 그해 책장은 그대로). 채울 것이 없으면 null.
/// 고친 것으로 치지 않는다: updatedAt은 그대로 둔다(다른 기기에서 고친 배치를 덮지 않게). 서버도 빈 칸만 채운다(sync_bookcase.go fillBookNotes)
Bookcase? fillNotes(Bookcase c, Library lib) => _fill(c, (id) {
      final b = lib.books[id];
      return b == null ? null : (memo: b.memo?.trim() ?? '', tags: [...b.tags]);
    });

/// 받은 책장에 메모 · 태그 칸이 없으면(이 칸을 모르는 옛 서버) 이 기기에 남긴 값을 지킨다
Bookcase keepNotes(Bookcase got, Bookcase? mine) {
  final had = {for (final b in mine?.books ?? const <BookcaseBook>[]) b.bookId: b};
  return _fill(got, (id) => had[id] == null ? null : (memo: had[id]!.memo, tags: had[id]!.tags)) ?? got;
}

Bookcase? _fill(Bookcase c, ({String? memo, List<String>? tags})? Function(String bookId) from) {
  var changed = false;
  final books = <BookcaseBook>[];
  for (final b in c.books) {
    final v = b.memo != null && b.tags != null ? null : from(b.bookId);
    final next = v == null ? b : b.filled(memo: v.memo, tags: v.tags);
    if (next != b) changed = true;
    books.add(next);
  }
  return changed ? c.edited(c.updatedAt, books: books) : null;
}

/// 그 책이 들어 있는 연도 책장의 해(오래된 순)
List<int> archivedYearsOf(List<Bookcase> bookcases, String bookId) =>
    [for (final c in bookcases) if (c.books.any((b) => b.bookId == bookId)) c.year]..sort();

/// 연도 책장을 볼 서재. full은 숨긴 책까지 든 서재.
/// 책은 그때 값(상태·별점·한 줄 감상·갈피 색·쪽·책 메모·태그·장정), 판본·장정 줄은 지금 서재에서, 회차·독서 기록·갈피·감상은 그해가 끝나기 전에 만든 것만.
/// 그해 뒤에 끝낸 회차는 끝나지 않은 것으로 본다(그때 상태와 맞게)
Library bookcaseLibrary(Library full, Bookcase c) {
  final end = DateTime(c.year + 1);
  final lastDay = '${c.year}-12-31';
  bool before(String? iso) {
    final t = iso == null ? null : DateTime.tryParse(iso);
    return t != null && t.isBefore(end);
  }

  final lib = Library();
  for (final e in c.books) {
    final base = full.books[e.bookId];
    if (base == null) continue;
    final b = base.asOf(status: e.status, rating: e.rating, note: e.note, ribbonColor: e.ribbonColor, currentPage: e.currentPage, bindingId: e.bindingId, memo: e.memo, tags: e.tags);
    lib.books[b.id] = b;
    final ed = full.editions[b.editionId];
    if (ed != null) lib.editions[ed.id] = ed;
    final bd = e.bindingId == null ? null : full.bindings[e.bindingId];
    if (bd != null) lib.bindings[bd.id] = bd;
  }
  for (final r in full.rounds.values) {
    final f = r.finishedAt;
    // 새해에 뒤늦게 적은 그해 완독도 센다(lateFinishes)
    if (!lib.books.containsKey(r.myBookId) || !(before(r.createdAt) || (f != null && f.startsWith('${c.year}')))) continue;
    lib.rounds[r.id] = f != null && f.compareTo(lastDay) > 0 ? r.copyWith(finishedAt: null, updatedAt: r.updatedAt) : r;
  }
  for (final s in full.sessions.values) {
    if (s.myBookId != null && lib.books.containsKey(s.myBookId) && before(s.startedAt)) lib.sessions[s.id] = s;
  }
  for (final m in full.bookmarks.values) {
    if (lib.books.containsKey(m.myBookId) && before(m.createdAt)) lib.bookmarks[m.id] = m;
  }
  for (final x in full.essays.values) {
    if (lib.books.containsKey(x.myBookId) && before(x.createdAt)) lib.essays[x.id] = x;
  }
  return lib;
}

// ---- 전송 형식(서버 sync_bookcase.go와 같은 모양, 지금 앱 bookcaseToWire·bookcaseFromWire) ----
Map<String, Object?> bookcaseToWire(Bookcase c) => {
      'id': c.id,
      'year': c.year,
      'createdAt': c.createdAt,
      'updatedAt': c.updatedAt,
      'shelves': [for (final s in c.layout.shelves) {'id': s.id, 'order': s.position}],
      'placements': [for (final p in c.layout.placements) placementToJson(p)],
      'drawer': c.layout.drawer,
      'books': [
        for (final b in c.books)
          {
            'bookId': b.bookId,
            'status': b.status.name,
            if (b.bindingId != null) 'bindingId': b.bindingId,
            if (b.rating != null) 'rating': b.rating,
            if (b.note != null) 'note': b.note,
            if (b.ribbonColor != null) 'ribbonColor': b.ribbonColor,
            if (b.currentPage != null) 'currentPage': b.currentPage,
            if (b.memo != null) 'memo': b.memo,
            if (b.tags != null) 'tags': b.tags,
          },
      ],
    };

/// 받은 값은 서버가 검사했지만 모양만 다시 확인한다(모르는 값은 버린다)
Bookcase? bookcaseFromWire(Object? raw) {
  if (raw is! Map) return null;
  final w = raw.cast<String, Object?>();
  final id = w['id'], year = w['year'], created = w['createdAt'];
  if (id is! String || id.isEmpty || year is! num || created is! String) return null;
  final books = <BookcaseBook>[];
  for (final x in (w['books'] as List?) ?? const []) {
    if (x is! Map || x['bookId'] is! String) continue;
    final status = ReadStatus.values.where((s) => s.name == x['status']).firstOrNull;
    if (status == null) continue;
    String? str(Object? v) => v is String && v.isNotEmpty ? v : null;
    books.add(BookcaseBook(
      bookId: x['bookId'] as String,
      status: status,
      bindingId: str(x['bindingId']),
      rating: x['rating'] is num ? x['rating'] as num : null,
      note: str(x['note']),
      ribbonColor: str(x['ribbonColor']),
      currentPage: x['currentPage'] is num ? x['currentPage'] as num : null,
      // 빈 글 · 빈 목록도 값이다(그해에 없었음). 칸이 없으면 남긴 적 없음
      memo: x['memo'] is String ? x['memo'] as String : null,
      tags: x['tags'] is List ? [for (final t in x['tags'] as List) if (t is String && t.isNotEmpty) t] : null,
    ));
  }
  return Bookcase(
    id: id,
    year: year.toInt(),
    createdAt: created,
    updatedAt: (w['updatedAt'] as String?) ?? created,
    layout: layoutFromMap({'shelves': w['shelves'], 'placements': w['placements'], 'drawer': w['drawer']}),
    books: books,
  );
}
