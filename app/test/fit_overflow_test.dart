// 넘친 칸이 저장된 책장 읽기 복구(2026-12-16 페르소나 QA: 같은 끝자리에 두 권이 저장돼 한 칸에 14권이 되고, 맨 왼쪽 책이 화면 밖으로 잘렸으며
// 그 뒤 꽂기가 모두 거절됐다). 넘친 칸의 끝 책만 서랍으로 옮기고, 맞는 칸 · 책 기록은 그대로 둔다
import 'package:chaekjang/domain/layout.dart';
import 'package:chaekjang/domain/layout_engine.dart';
import 'package:chaekjang/domain/types.dart';
import 'package:flutter_test/flutter_test.dart';

Book _b(String id) => Book(id: id, title: id, dims: BookDims(150, 28, 100));

void main() {
  final shelves = ensureShelves(const ShelfLayout([], [])).shelves;
  final ordered = sortedShelves(ShelfLayout(shelves, const []));
  final s1 = ordered[0].id, s2 = ordered[1].id;
  final books = {for (var i = 0; i < 20; i++) 'n$i': _b('n$i')};

  // 첫 칸 14권(n12와 n13이 같은 끝자리), 둘째 칸 2권, 나머지는 서랍
  ShelfLayout overflowing() => ShelfLayout(
        shelves,
        [
          for (var i = 0; i < 14; i++) BookPlacement(bookId: 'n$i', shelfId: s1, order: i == 13 ? 12 : i, pos: (i == 13 ? 12 : i) * 28.0),
          BookPlacement(bookId: 'n14', shelfId: s2, order: 0, pos: 0),
          BookPlacement(bookId: 'n15', shelfId: s2, order: 1, pos: 28),
        ],
        [for (var i = 16; i < 20; i++) 'n$i'],
      );

  test('넘친 칸은 끝 책 하나만 서랍으로 옮겨 맞추고, 다른 칸과 책은 그대로', () {
    final l = overflowing();
    expect(checkSpace(l, books), 'no-space');
    expect(itemPositions(shelfItems(l, s1), l, books).first.x, lessThan(0), reason: '맨 왼쪽 책이 선반 밖(화면 밖)으로 밀려 있다');
    final fit = fitOverflow(l, books)!;
    expect(fit.moved, hasLength(1));
    expect(checkSpace(fit.layout, books), isNull);
    expect(fit.layout.placements.where((p) => p.shelfId == s1), hasLength(13));
    expect(itemPositions(shelfItems(fit.layout, s1), fit.layout, books).first.x, greaterThanOrEqualTo(0));
    // 둘째 칸은 손대지 않는다
    String spot(BookPlacement p) => '${p.shelfId}|${p.order}|${p.pos}|${p.pose}|${p.tilt}';
    expect([for (final p in fit.layout.placements.where((p) => p.shelfId == s2)) spot(p)], [for (final p in l.placements.where((p) => p.shelfId == s2)) spot(p)]);
    // 책은 빠지지 않는다(옮긴 책은 서랍에)
    final all = {for (final p in fit.layout.placements) p.bookId, ...fit.layout.drawer};
    expect(all, books.keys.toSet());
    expect(fit.layout.drawer, containsAll(fit.moved));
  });

  test('고칠 것이 없으면 null', () {
    final l = ShelfLayout(shelves, [BookPlacement(bookId: 'n0', shelfId: s1, order: 0, pos: 0)], [for (var i = 1; i < 20; i++) 'n$i']);
    expect(fitOverflow(l, books), isNull);
  });

  test('넘침이 아닌 어긋남(깊이)은 건드리지 않는다: 책을 빼서 맞추지 않는다', () {
    final l = ShelfLayout(
      shelves,
      [BookPlacement(bookId: 'n0', shelfId: s1, order: 0, pos: 0, depth: 500), BookPlacement(bookId: 'n1', shelfId: s1, order: 1, pos: 28)],
      [for (var i = 2; i < 20; i++) 'n$i'],
    );
    expect(checkSpace(l, books), isNotNull);
    expect(fitOverflow(l, books), isNull);
  });
}
