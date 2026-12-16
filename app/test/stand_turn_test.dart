// 세운 책 돌리기(2026-11-26 사용자 '정면이랑 측면을 세우기로 통일'): 0° 책등이 앞(책등 자세) ~ 90° 표지가 앞(표지 자세 돌림 0).
// 그 사이는 표지 자세를 책등 쪽(+)으로 (90 − 각) 돌린 것. 물리 규칙(겹치지 않음 · 선반 안)은 엔진 그대로
import 'dart:convert';
import 'dart:io';

import 'package:chaekjang/domain/book3.dart';
import 'package:chaekjang/domain/book3_physics.dart';
import 'package:chaekjang/domain/front_pose.dart';
import 'package:chaekjang/domain/geometry.dart' show shelfInnerLeft, shelfUsableW;
import 'package:chaekjang/domain/layout.dart';
import 'package:chaekjang/domain/layout_engine.dart';
import 'package:chaekjang/domain/layout_json.dart';
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/domain/vec3.dart';
import 'package:flutter_test/flutter_test.dart';

import 'edit_matches_app_test.dart' show layoutOf, d;

Book _b(String id, double t) => Book(id: id, title: id, dims: BookDims(220, t, 140));

void main() {
  final books = {'a': _b('a', 30), 'b': _b('b', 30), 'c': _b('c', 30)};
  final l = ShelfLayout(
    [const Shelf('s1', 0)],
    [
      BookPlacement(bookId: 'a', shelfId: 's1', order: 0, pos: 0),
      BookPlacement(bookId: 'b', shelfId: 's1', order: 1, pos: 200),
      BookPlacement(bookId: 'c', shelfId: 's1', order: 2, pos: 450),
    ],
    const [],
  );

  test('돌림 +90 표지 자세는 책등이 앞(보는 쪽 −z)을 본다: 책등 자세와 같은 방향', () {
    final dims = Dims(30, 220, 140);
    final b = frontBook3('x', dims, 0, 0, 0, 90);
    // 책등 면 가운데(책 좌표 z = 0 면)와 앞마구리 면 가운데(z = w): 책등 쪽이 더 앞(작은 z)
    final spine = toWorld(b, Vec3(dims.t / 2, dims.h / 2, 0));
    final fore = toWorld(b, Vec3(dims.t / 2, dims.h / 2, dims.w));
    expect(spine.z, lessThan(fore.z - dims.w + 0.01));
    expect(frontSpinOfTurn(0), 90);
    expect(frontSpinOfTurn(90), 0);
    expect(standTurnOf(60), 30);
  });

  test('책등 자세에서 30° 돌리면 표지 자세 돌림 60, 겹치지 않고 선반 안. 90°면 표지가 앞, 0°면 다시 책등 자세', () {
    final r = setStandTurn(l, books, 'b', 30);
    expect(r.ok, isTrue, reason: r.reason);
    final p = placementOf(r.layout!, 'b')!;
    expect(p.pose, Pose.front);
    final fs = frontStateOf(r.layout!, books, 'b')!;
    expect(standTurnOf(fs.state.spin), closeTo(30, 0.6));
    expect(checkSpace(r.layout!, books), isNull);
    final full = setStandTurn(r.layout!, books, 'b', 90);
    expect(full.ok, isTrue, reason: full.reason);
    expect(frontStateOf(full.layout!, books, 'b')!.state.spin.abs(), lessThan(0.01));
    final back = setStandTurn(full.layout!, books, 'b', 0);
    expect(back.ok, isTrue, reason: back.reason);
    expect(placementOf(back.layout!, 'b')!.pose, Pose.upright);
    expect(checkSpace(back.layout!, books), isNull);
    expect(setStandTurn(back.layout!, books, 'b', 0).reason, 'no-change');
  });

  // 2026-12-07 사용자 '정면 보이는 책들이 붕 떠 있다': 표지 책이 책등 앞줄보다 뒤에 서면 원근으로 밑선이 올라가고 앞 판이 띠로 보였다
  double frontOf(ShelfLayout l, String id) {
    final fs = frontStateOf(l, books, id)!;
    return fs.state.depth + frontExtent(frontDims(books[id]!), fs.state.pitch, fs.state.spin).z0;
  }

  test('돌리는 동안 가장 앞 끝은 책등 앞줄: 90°면 표지 앞면이 책등 앞면 자리, 0°로 되돌리면 같은 자리 책등', () {
    final spineFront = boxOf(l, books, 'b')!.z;
    for (final deg in [30.0, 60.0, 90.0]) {
      final r = setStandTurn(l, books, 'b', deg);
      expect(r.ok, isTrue, reason: '$deg ${r.reason}');
      expect(frontOf(r.layout!, 'b'), closeTo(spineFront, 0.02), reason: '$deg');
      expect(checkSpace(r.layout!, books), isNull);
    }
    final full = setStandTurn(l, books, 'b', 90).layout!;
    expect(frontStateOf(full, books, 'b')!.state.depth, closeTo(spineFront, 0.02));
    final back = setStandTurn(full, books, 'b', 0);
    expect(back.ok, isTrue, reason: back.reason);
    expect(boxOf(back.layout!, books, 'b')!.z, closeTo(spineFront, 0.02));
  });

  test("뒤 벽에 기댄 표지 책은 돌려도 머리가 벽에 닿은 채, '기본'으로 세우면 책등 앞줄(z = 0)에 바로 선다", () {
    final full = setStandTurn(l, books, 'b', 90).layout!;
    final leaned = setFrontLean(full, books, 'b', true);
    expect(leaned.ok, isTrue, reason: leaned.reason);
    final ls = frontStateOf(leaned.layout!, books, 'b')!.state;
    expect(ls.pitch, greaterThan(1));
    expect(ls.depth, greaterThan(10));
    final turned = setStandTurn(leaned.layout!, books, 'b', 80);
    if (turned.ok) expect(frontStateOf(turned.layout!, books, 'b')!.state.pitch, greaterThan(1));
    final straight = setFrontLean(leaned.layout!, books, 'b', false);
    expect(straight.ok, isTrue, reason: straight.reason);
    final st = frontStateOf(straight.layout!, books, 'b')!.state;
    expect(st.pitch, lessThan(0.05));
    expect(frontOf(straight.layout!, 'b'), closeTo(0, 0.02));
    expect(checkSpace(straight.layout!, books), isNull);
  });

  test('업데이트 때 한 번: 똑바로 섰는데 앞줄보다 뒤에 있는 표지 책만 앞줄로, 기댄 책 · 앞에 나온 책 · 다른 책은 그대로', () {
    final full = setStandTurn(l, books, 'b', 90).layout!;
    final behind = setDepth(full, books, 'b', 40);
    expect(behind.ok, isTrue, reason: behind.reason);
    expect(frontOf(behind.layout!, 'b'), greaterThan(30));
    final xs = bookXs(behind.layout!, books);
    final fixed = frontsToLine(behind.layout!, books);
    expect(frontOf(fixed, 'b'), closeTo(0, 0.02));
    expect(frontStateOf(fixed, books, 'b')!.state.pitch, lessThan(0.05));
    expect(bookXs(fixed, books), xs);
    for (final id in ['a', 'c']) {
      expect(placementToJson(placementOf(fixed, id)!), placementToJson(placementOf(behind.layout!, id)!), reason: id);
    }
    expect(checkSpace(fixed, books), isNull);
    // 이미 앞줄이면 그대로(같은 배치를 돌려준다)
    expect(identical(frontsToLine(fixed, books), fixed), isTrue);
    // 뒤 벽에 기댄 책('뒤'), 앞줄보다 앞에 나온 책은 건드리지 않는다
    final leaned = setFrontLean(full, books, 'b', true).layout!;
    expect(identical(frontsToLine(leaned, books), leaned), isTrue);
    final ahead = setDepth(full, books, 'b', -10);
    expect(ahead.ok, isTrue, reason: ahead.reason);
    expect(identical(frontsToLine(ahead.layout!, books), ahead.layout!), isTrue);
  });

  test('옆 책과 붙어 표지를 앞으로 다 돌릴 자리가 없어도 닿는 데까지는 돌아간다(겹치지 않게)', () {
    final tight = ShelfLayout(
      [const Shelf('s1', 0)],
      [
        for (var i = 0; i < 3; i++) BookPlacement(bookId: 'abc'[i], shelfId: 's1', order: i, pos: i * 31.0),
      ],
      const [],
    );
    final r = setStandTurn(tight, books, 'b', 60);
    if (r.ok) {
      expect(checkSpace(r.layout!, books), isNull);
      final p = placementOf(r.layout!, 'b')!;
      expect(p.pose, Pose.front);
      final turn = standTurnOf(frontStateOf(r.layout!, books, 'b')!.state.spin);
      expect(turn, inInclusiveRange(0.75, 60.6));
    } else {
      expect(r.reason, 'no-space');
    }
  });

  test('벽에 붙은 책 · 벽까지 들어찬 줄의 책도 빈 쪽으로 비켜 표지까지 돌고, 다시 책등으로 돌아온다(2026-12-17: 옆이 비었는데 막혔다)', () {
    ShelfLayout row(Map<String, double> at) => ShelfLayout(const [Shelf('s1', 0)], [for (final (i, e) in at.entries.indexed) BookPlacement(bookId: e.key, shelfId: 's1', order: i, pos: e.value)], const []);
    final lo = shelfInnerLeft, hi = shelfInnerLeft + shelfUsableW;
    for (final (at, id) in [
      ({'a': lo, 'b': lo + 250}, 'a'), // 왼쪽 벽
      ({'b': lo, 'a': hi - 30}, 'a'), // 오른쪽 벽
      ({'a': lo, 'b': lo + 30, 'c': lo + 60}, 'b'), // 왼쪽에 붙여 꽂은 줄 가운데
      ({'a': hi - 90, 'b': hi - 60, 'c': hi - 30}, 'c'), // 오른쪽 벽에 붙여 꽂은 줄 끝
    ]) {
      final r = setStandTurn(row(at), books, id, 90);
      expect(r.ok, isTrue, reason: '$at ${r.reason}');
      expect(frontStateOf(r.layout!, books, id)!.state.spin.abs(), lessThan(0.6), reason: '$at 표지가 앞');
      expect(checkSpace(r.layout!, books), isNull, reason: '$at');
      expect([for (final p in [...r.layout!.placements]..sort((x, y) => x.order.compareTo(y.order))) p.bookId], at.keys, reason: '차례는 그대로');
      final back = setStandTurn(r.layout!, books, id, 0);
      expect(back.ok, isTrue, reason: '$at ${back.reason}');
      expect(placementOf(back.layout!, id)!.pose, Pose.upright);
      expect(checkSpace(back.layout!, books), isNull);
    }
    // 양쪽이 다 찼으면 전처럼 못 돌린다
    final full = {for (var i = 0; i < 12; i++) 'f$i': _b('f$i', 30)};
    expect(setStandTurn(row({for (var i = 0; i < 12; i++) 'f$i': lo + i * 30}), full, 'f5', 90).layout, anyOf(isNull, predicate<ShelfLayout>((l) => frontStateOf(l, full, 'f5')!.state.spin.abs() > 30)));
  });

  test('지금 앱 편집 사례의 모든 세운 책: 20° 돌리면 겹치지 않고, 0°로 되돌리면 책등 자세', () {
    final json = jsonDecode(File('test/fixtures/edit_cases.json').readAsStringSync()) as Map<String, dynamic>;
    var turned = 0;
    for (final c in (json['cases'] as List).cast<Map<String, dynamic>>()) {
      final BookMap bs = {
        for (final b in (c['books'] as List).cast<Map<String, dynamic>>())
          b['id'] as String: Book(id: b['id'] as String, title: b['title'] as String, dims: BookDims(d(b['dims']['height'])!, d(b['dims']['thickness'])!, d(b['dims']['coverWidth'])!)),
      };
      for (final s in (c['steps'] as List).cast<Map<String, dynamic>>()) {
        final layout = layoutOf(s['before'] as Map<String, dynamic>);
        for (final p in layout.placements) {
          if (p.pose != Pose.upright || p.stackId != null || boxOf(layout, bs, p.bookId) == null) continue;
          final r = setStandTurn(layout, bs, p.bookId, 20);
          if (!r.ok) {
            expect(r.reason, 'no-space', reason: '${c['name']} ${p.bookId}');
            continue;
          }
          expect(checkSpace(r.layout!, bs), isNull, reason: '${c['name']} ${p.bookId}');
          final turn = standTurnOf(frontStateOf(r.layout!, bs, p.bookId)!.state.spin);
          expect(turn, inInclusiveRange(0.75, 20.6), reason: '${c['name']} ${p.bookId}');
          final back = setStandTurn(r.layout!, bs, p.bookId, 0);
          expect(back.ok, isTrue, reason: '${c['name']} ${p.bookId} ${back.reason}');
          expect(placementOf(back.layout!, p.bookId)!.pose, Pose.upright);
          turned++;
        }
      }
    }
    expect(turned, greaterThan(5));
  });
}
