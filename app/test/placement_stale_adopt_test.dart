// 여러 권을 한 번에 넣는 동안 홈이 낡은 배치를 받아도 칸이 넘치지 않는다(2026-12-16 페르소나 QA 장서가:
// 새 책장에 20권을 넣으면 칸 셋이 거의 빈 채 16권에서 '책장이 꽉 차서 4권은 내 책에 보관했어요').
// 원인: 홈 _run이 서재를 읽는 동안 다음 책이 꽂혀, 한 권 전 배치를 받았다. 저장은 바뀐 행만 쓰므로(saveLayout)
// 같은 끝자리에 두 권이 저장돼 한 칸에 14권이 됐고, 그 배치를 다시 받은 뒤로는 꽂기가 모두 거절됐다.
// 여기서는 기기 저장을 '바뀐 행만 쓰는' 맵으로 흉내 낸다.
import 'package:chaekjang/domain/layout.dart';
import 'package:chaekjang/domain/layout_engine.dart';
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/store/library_store.dart' show Library, saveLayout;
import 'package:chaekjang/store/placement_store.dart';
import 'package:flutter_test/flutter_test.dart';

Book _b(String id) => Book(id: id, title: id, dims: BookDims(150, 28, 100));

/// 기기 저장 흉내: 책 id → 자리(null = 서랍). saveLayout처럼 앞 배치와 다른 행만 쓴다
class _Db {
  final shelves = <Shelf>[];
  final rows = <String, BookPlacement?>{};

  Map<String, BookPlacement?> _rowsOf(ShelfLayout l) => {for (final p in l.placements) p.bookId: p, for (final id in l.drawer) id: null};

  String _key(BookPlacement? p) => p == null ? 'drawer' : '${p.shelfId}|${p.order}|${p.pos}|${p.pose}|${p.leanAngle}|${p.leanOn}';

  void save(ShelfLayout prev, ShelfLayout next) {
    final a = _rowsOf(prev), b = _rowsOf(next);
    for (final e in b.entries) {
      if (!a.containsKey(e.key) || _key(a[e.key]) != _key(e.value)) rows[e.key] = e.value;
    }
    for (final id in a.keys) {
      if (!b.containsKey(id)) rows.remove(id);
    }
    shelves
      ..clear()
      ..addAll(next.shelves);
  }

  ShelfLayout load() => ShelfLayout([...shelves], [for (final p in rows.values) ?p], [for (final e in rows.entries) if (e.value == null) e.key]);
}

void main() {
  final s = PlacementStore.instance;
  final ids = [for (var i = 0; i < 20; i++) 'n$i'];
  final bookList = [for (final id in ids) _b(id)];
  late _Db db;

  setUp(() {
    db = _Db();
    s.books = {for (final b in bookList) b.id: b};
    // 새 책장: 빈 선반 세 칸. 새 책은 아직 배치 행이 없다(서재에 더할 때 배치는 쓰지 않는다)
    final empty = ensureShelves(const ShelfLayout([], []));
    db.shelves.addAll(empty.shelves);
    s.layout = empty;
    s.writeLayout = (prev, next) async => db.save(prev, next);
  });
  tearDown(() {
    s.writeLayout = saveLayout;
    s.layout = null;
    s.books = {};
  });

  int onShelf(ShelfLayout l, String id) => l.placements.where((p) => p.shelfId == id).length;

  test('서재를 읽는 동안 배치를 썼으면 읽은 배치는 받지 않는다: 20권이 겹치지 않고 다 꽂힌다', () async {
    var since = 0;
    late ShelfLayout read;
    final results = <bool>[];
    for (var i = 0; i < 20; i++) {
      // 홈 _run: 12권째를 꽂기 전에 rev를 받고 서재를 읽기 시작했는데, 읽기가 끝나 받는 것은 12권째를 꽂은 뒤
      if (i == 12) {
        since = s.rev;
        read = db.load();
      }
      if (i == 13) s.adopt(Library(bookList, read), since: since);
      // 다음 다시 그리기는 조용할 때 읽어 받는다
      if (i == 16) {
        final now = s.rev;
        s.adopt(Library(bookList, db.load()), since: now);
      }
      results.add(await s.placeOnShelf('n$i'));
    }
    expect(results, everyElement(isTrue));
    final l = db.load();
    final per = [for (final sh in sortedShelves(l)) onShelf(l, sh.id)];
    expect(per, [13, 7, 0], reason: '한 칸에 13권(두께 28)까지, 같은 자리에 두 권이 저장되지 않는다');
    expect(checkSpace(l, s.books), isNull);
    expect(validateLayout(l, s.books, ids), isEmpty);
  });

  test('읽는 동안 쓰지 않았으면 읽은 배치를 그대로 받는다(동기화로 받은 배치처럼)', () async {
    expect(await s.placeOnShelf('n0'), isTrue);
    final since = s.rev;
    // 다른 기기에서 받은 배치: n0이 서랍에 있다
    final remote = ShelfLayout(s.layout!.shelves, const [], const ['n0']);
    s.adopt(Library(bookList, remote), since: since);
    expect(identical(s.layout, remote), isTrue);
  });

  test('빈 자리를 찾고도 확정에서 거절되면 lastBlocked(꽉 찬 것이 아니다)', () async {
    // 저장된 배치가 이미 넘쳤다: 첫 칸에 14권(같은 끝자리에 두 권)
    final shelves = ensureShelves(const ShelfLayout([], [])).shelves;
    final first = sortedShelves(ShelfLayout(shelves, const [])).first.id;
    final over = [for (var i = 0; i < 14; i++) BookPlacement(bookId: 'n$i', shelfId: first, order: i == 13 ? 12 : i, pos: (i == 13 ? 12 : i) * 28.0)];
    s.layout = ShelfLayout(shelves, over, [for (var i = 14; i < 20; i++) 'n$i']);
    expect(await s.placeOnShelf('n14'), isFalse);
    expect(s.lastBlocked, isTrue, reason: '둘째 칸에 빈 자리가 있었다');
  });
}
