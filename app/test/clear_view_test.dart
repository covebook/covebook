import 'dart:math' as math;

import 'package:chaekjang/domain/book3_physics.dart';
import 'package:chaekjang/domain/camera.dart';
import 'package:chaekjang/domain/clear_view.dart';
import 'package:chaekjang/domain/geometry.dart';
import 'package:chaekjang/domain/layout.dart';
import 'package:chaekjang/domain/layout_engine.dart';
import 'package:chaekjang/domain/occlusion.dart';
import 'package:chaekjang/domain/shelf_scene.dart';
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/ui/scene.dart' show bookPaintOrder;
import 'package:flutter_test/flutter_test.dart';

const _s = 'shelf-1';

Book _book(String id) => Book(id: id, title: id, dims: shelfDims(realDimensions(145, 205, 400)));

BookPlacement _at(String id, int order, double pos, {Pose pose = Pose.upright, double depth = 0, double? spin}) =>
    BookPlacement(bookId: id, shelfId: _s, order: order, pose: pose, pos: pos, depth: depth, spin: spin);

ShelfLayout _row(List<BookPlacement> ps) => ShelfLayout([const Shelf(_s, 0)], ps, const []);

void main() {
  final books = {for (final id in ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i']) id: _book(id)};
  double posOf(ShelfLayout l, String id) => placementOf(l, id)!.pos!;

  test('앞에 선 표지 책이 뒤 책의 책등을 가리면 옆으로 비킨다', () {
    // 2026-12-25 사용자 폰: 앞으로 나온 표지 책과 옆 책등의 가로 자리가 20DU 겹쳤다(깊이가 달라 부딪히지는 않는다)
    final before = _row([_at('a', 0, 150), _at('b', 1, 200, pose: Pose.front, depth: -45)]);
    final next = _row([_at('a', 0, 150), _at('b', 1, 158, pose: Pose.front, depth: -45)]);
    expect(validateLayout(next, books), isEmpty);
    expect(hiddenPairs(next, books, _s), hasLength(1));
    final got = clearView(before, next, books, hold: 'b');
    expect(hiddenPairs(got, books, _s), isEmpty);
    expect(validateLayout(got, books), isEmpty);
    expect(posOf(got, 'b'), 158); // 만지던 책은 제자리, 옆 책이 비킨다
    expect(posOf(got, 'a'), lessThan(150));
  });

  test('돌려 세운 두 표지: 앞 책이 뒤 책 표지를 가리지 않게 벌린다', () {
    final before = _row([_at('a', 0, 10, pose: Pose.front, depth: -9, spin: 28), _at('b', 1, 240, pose: Pose.front, depth: 10, spin: 35)]);
    final next = _row([_at('a', 0, 10, pose: Pose.front, depth: -9, spin: 28), _at('b', 1, 112, pose: Pose.front, depth: 10, spin: 35)]);
    expect(hiddenPairs(next, books, _s), isNotEmpty);
    final got = clearView(before, next, books, hold: 'b');
    expect(hiddenPairs(got, books, _s), isEmpty);
    expect(validateLayout(got, books), isEmpty);
  });

  test('앞으로 나온 책을 기울여도 아래 모서리가 옆 책을 가리지 않는다', () {
    final before = _row([_at('a', 0, 20), _at('b', 1, 20 + books['a']!.dims!.thickness, depth: -52), _at('c', 2, 160)]);
    final r = setTilt(before, books, 'b', 7);
    expect(r.ok, isTrue);
    final got = resolveLeans(clearView(before, r.layout!, books, hold: 'b'), books);
    expect(hiddenPairs(got, books, _s), isEmpty);
    expect(placementOf(got, 'b')!.leanOn, 'c');
    // 밑동 왼쪽 모서리와 왼쪽 책 사이가 화면에서 떠 보인다
    final eye = eyeAt(viewPitchMin), seen = {for (final f in computeShelf(got, books, _s)) f.bookId: Silhouette(fromPlaced(f.box), eye)};
    expect(outlineOverlap(seen['a']!, seen['b']!), closeTo(-1.2, 0.25));
    // 다시 만져도 더 벌어지지 않는다
    final again = resolveLeans(clearView(before, got, books, hold: 'b'), books);
    expect(posOf(again, 'a'), posOf(got, 'a'));
    expect(posOf(again, 'b'), posOf(got, 'b'));
  });

  test('자리가 모자라면 그대로 두고, 바뀌지 않은 책끼리는 건드리지 않는다', () {
    final t = books['a']!.dims!.thickness;
    // 꽉 찬 줄 앞에 표지 책을 세웠다: 비킬 자리가 없다
    final n = (shelfUsableW / t).floor();
    final many = {for (var i = 0; i < n; i++) 'm$i': _book('m$i'), 'z': _book('z')};
    ShelfLayout around(int k) => _row([
          for (var i = 0; i < n; i++) _at('m$i', i < k ? i : i + 1, i * t),
          _at('z', k, 120, pose: Pose.front, depth: -45),
        ]);
    final next = around(((120 + frontWidth(many['z']!) / 2) / t).round());
    expect(hiddenPairs(next, many, _s).length, greaterThan(2));
    final got = clearView(_row([for (var i = 0; i < n; i++) _at('m$i', i, i * t)]), next, many, hold: 'z');
    expect([for (final p in got.placements) (p.bookId, p.pos)], [for (final p in next.placements) (p.bookId, p.pos)]);
    // 이미 가리고 있던 두 권은 다른 책을 만져도 그대로
    final hidden = _row([_at('a', 0, 60), _at('b', 1, 70, pose: Pose.front, depth: -45), _at('c', 2, 300)]);
    final moved = _row([_at('a', 0, 60), _at('b', 1, 70, pose: Pose.front, depth: -45), _at('c', 2, 320)]);
    expect(identical(clearView(hidden, moved, books, hold: 'c'), moved), isTrue);
  });

  test('비킬 자리가 없어 새로 가리게 되는 편집은 하지 않는다', () {
    final t = books['a']!.dims!.thickness, n = (shelfUsableW / t).floor();
    final many = {for (var i = 0; i < n; i++) 'm$i': _book('m$i'), 'z': _book('z')};
    final full = [for (var i = 0; i < n; i++) _at('m$i', i, i * t)];
    final before = _row(full);
    // 꽉 찬 줄 앞에 표지 책을 세우기
    final front = EditResult.ok(_row([...full, _at('z', n, 120, pose: Pose.front, depth: -45)]));
    final r = clearEdit(before, front, many, hold: 'z');
    expect((r.ok, r.reason), (false, 'hides'));
    // 실패한 편집은 까닭 그대로, 가리지 않는 편집은 그대로 된다
    expect(clearEdit(before, const EditResult.fail('outside'), many).reason, 'outside');
    expect(clearEdit(before, setDepth(before, many, 'm3', 6), many, hold: 'm3').ok, isTrue);
    // 이미 겹쳐 있던 책을 덜 가리게 옮기는 것은 된다
    expect(clearEdit(front.layout!, EditResult.ok(before), many).ok, isTrue);
  });

  test('이미 겹쳐 꽂힌 책을 한 번에 벌리고, 가리는 책이 없으면 그대로 둔다', () {
    final l = _row([_at('a', 0, 60), _at('b', 1, 70, pose: Pose.front, depth: -45), _at('c', 2, 300)]);
    final got = resolveLeans(clearShelves(l, books), books);
    expect(hiddenTotal(l, books), greaterThan(0));
    expect(hiddenTotal(got, books), 0);
    expect(validateLayout(got, books), isEmpty);
    expect(identical(clearShelves(got, books), got), isTrue);
  });

  test('다 벌릴 자리가 없으면 되는 만큼은 벌린다', () {
    final t = books['a']!.dims!.thickness, w = frontWidth(books['a']!);
    // 앞뒤로 겹쳐 선 두 표지 뒤로 책등이 이어진다: 오른쪽에 남은 자리가 겹친 폭보다 조금 모자라다
    final spines = ['c', 'd', 'e', 'f', 'g', 'h'], over = w * 0.5, from = 2 * w - over;
    final l = _row([
      _at('a', 0, 0, pose: Pose.front, depth: 40),
      _at('b', 1, w - over, pose: Pose.front, depth: -40),
      for (final (i, id) in spines.indexed) _at(id, 2 + i, from + i * t),
    ]);
    final room = shelfUsableW - (from + spines.length * t);
    expect(room, inExclusiveRange(over * 0.5, over)); // 시험 자리가 맞는지
    final got = resolveLeans(clearShelves(l, books), books);
    expect(validateLayout(got, books), isEmpty);
    expect(hiddenTotal(got, books), lessThan(hiddenTotal(l, books) * 0.6));
  });

  test('나란히 꽂은 책은 앞뒤 자리가 조금 달라도 밀리지 않는다', () {
    final t = books['a']!.dims!.thickness;
    final ids = books.keys.toList();
    final l = _row([for (var i = 0; i < ids.length; i++) _at(ids[i], i, 4 + i * t, depth: i.isEven ? -12 : 8)]);
    expect(identical(clearView(_row(const []), l, books), l), isTrue);
  });

  test('무작위 편집: 벌린 뒤에도 배치가 맞고, 그리는 차례가 실제 앞뒤와 같다', () {
    final r = math.Random(7), eye = eyeAt(viewPitchMin);
    final some = {for (final id in ['a', 'b', 'c', 'd', 'e']) id: books[id]!};
    var l = resolveLeans(settle(_row([for (final (i, id) in some.keys.indexed) _at(id, i, i * 60.0)]), some, {for (final (i, id) in some.keys.indexed) id: i * 60.0}), some);
    var edits = 0, pairs = 0;
    for (var i = 0; i < 160; i++) {
      final id = some.keys.elementAt(r.nextInt(some.length));
      final e = switch (r.nextInt(4)) {
        0 => setTilt(l, some, id, r.nextBool() ? 7 : -7),
        1 => setDepth(l, some, id, -52 + r.nextDouble() * 150),
        2 => setStandTurn(l, some, id, r.nextDouble() * 90),
        _ => setTilt(l, some, id, 0),
      };
      if (!e.ok) continue;
      edits++;
      l = resolveLeans(clearView(l, e.layout!, some, hold: id), some);
      expect(validateLayout(l, some), isEmpty);
      final row = [for (final f in computeShelf(l, some, _s)) fromPlaced(f.box)];
      final seen = [for (final b in row) Silhouette(b, eye)], order = bookPaintOrder(row, eye.x);
      for (var a = 0; a < row.length; a++) {
        for (var b = a + 1; b < row.length; b++) {
          final f = frontOf(eye, seen[a], seen[b]);
          if (f == 0) continue;
          pairs++;
          expect(order.indexOf(a) > order.indexOf(b), f > 0);
        }
      }
    }
    expect(edits, greaterThan(40));
    expect(pairs, greaterThan(5));
  });
}
