// 화면에서 옆 책을 가리지 않게 벌리기(2026-12-25 사용자 '이렇게 하니까 겹치네 … 기울기 하면 맨 왼쪽 하단이 그 왼쪽 책이랑 겹쳐').
// 배치(layout_engine)는 책 상자끼리 부딪히는지만 본다. 앞뒤로 떨어져 선 책은 부딪히지 않아 가로 자리가 겹칠 수 있고, 그러면 앞 책이 뒤 책의
// 표지나 책등을 가린다. 편집한 줄에서 앞을 향한 면이 옆 책에 가리면 빈자리만큼 옆으로 비켜 세운다. 빈자리가 모자라 새로 가리게 되는 편집은
// 하지 않는다(clearEdit). 예전에 겹쳐 꽂은 책은 업데이트 뒤 한 번 벌린다(clearShelves, library_store).
library;

import 'dart:math' as math;

import 'book3_physics.dart';
import 'camera.dart';
import 'layout.dart';
import 'layout_engine.dart';
import 'occlusion.dart';
import 'shelf_scene.dart';
import 'types.dart';

/// 비킨 뒤 두 권 사이에 남기는 틈(DU)
const _air = 0.3;

/// 기울인 책과 (받치지 않는) 옆 책 사이에 보이는 틈(DU): 밑동 모서리와 고른 책의 흰 테두리가 옆 책에 걸치지 않는 만큼
const _footAir = 1.2;

/// 이 줄에서 서로 가리는 두 자리(왼쪽 · 오른쪽 차례)와 더 벌려야 하는 거리. 기울인 책은 이웃에 닿아 보이기만 해도 넣는다.
/// touched: 이 책이 든 짝만. foot: 기울인 책 밑동의 틈까지 보는지(가리는 것만 보려면 false)
Map<(int, int), double> hiddenPairs(ShelfLayout layout, BookMap books, String shelfId, {Set<String>? touched, bool foot = true}) {
  final eye = eyeAt(viewPitchMin);
  final items = shelfItems(layout, shelfId);
  final seen = {for (final f in computeShelf(layout, books, shelfId)) f.bookId: Silhouette(fromPlaced(f.box), eye)};
  bool tilted(ShelfItem it) => !it.stacked && (placementOf(layout, it.bookIds[0])?.tilt ?? 0) != 0;
  final out = <(int, int), double>{};
  for (var j = 0; j < items.length; j++) {
    for (var k = j + 1; k < items.length; k++) {
      if (touched != null && !items[j].bookIds.any(touched.contains) && !items[k].bookIds.any(touched.contains)) continue;
      // 기댄 책과 받치는 책은 맞닿아 있는 것이 제자리다
      if (leansOn(layout, items[j], items[k]) || leansOn(layout, items[k], items[j])) continue;
      final beside = foot && k == j + 1 && (tilted(items[j]) || tilted(items[k]));
      var need = 0.0;
      for (final a in items[j].bookIds) {
        for (final b in items[k].bookIds) {
          final sa = seen[a], sb = seen[b];
          if (sa == null || sb == null) continue;
          need = math.max(need, hiddenGap(eye, sa, sb));
          final over = beside ? outlineOverlap(sa, sb) + _footAir : 0.0;
          if (over > 0.2) need = math.max(need, over - _air);
        }
      }
      if (need > 0) out[(j, k)] = need;
    }
  }
  return out;
}

bool _moved(BookPlacement? a, BookPlacement b) =>
    a == null ||
    a.shelfId != b.shelfId ||
    a.pose != b.pose ||
    a.tilt != b.tilt ||
    a.stackId != b.stackId ||
    ((a.pos ?? -1) - (b.pos ?? -1)).abs() > 0.05 ||
    ((a.depth ?? 0) - (b.depth ?? 0)).abs() > 0.05 ||
    ((a.spin ?? 0) - (b.spin ?? 0)).abs() > 0.05 ||
    ((a.pitch ?? 0) - (b.pitch ?? 0)).abs() > 0.05;

/// 편집 결과 [after]에서 바뀐 책이 옆 책을 가리거나 옆 책에 가리면 빈자리만큼 벌린다. [hold]는 되도록 제자리에 둔다(지금 만지는 책).
/// 벌릴 수 없으면 그대로(partly면 되는 만큼은 벌린다). 바뀌지 않은 책끼리 이미 가리던 것은 건드리지 않는다
ShelfLayout clearView(ShelfLayout before, ShelfLayout after, BookMap books, {String? hold, bool partly = false}) {
  final was = {for (final p in before.placements) p.bookId: p};
  var cur = after;
  for (final shelf in after.shelves) {
    final touched = {for (final p in after.placements) if (p.shelfId == shelf.id && _moved(was[p.bookId], p)) p.bookId};
    if (touched.isNotEmpty) cur = _clearRow(cur, books, shelf.id, touched, hold, partly);
  }
  return cur;
}

/// 책장 전체에서 서로 가린 거리의 합(DU)
double hiddenTotal(ShelfLayout layout, BookMap books) =>
    [for (final s in layout.shelves) ...hiddenPairs(layout, books, s.id, foot: false).values].fold(0, (a, b) => a + b);

/// 편집 [r]의 결과를 벌린 것. 자리가 모자라 전보다 더 가리게 되면 하지 않는다(2026-12-25 사용자 '아니 책이 이렇게 겹친다니까').
/// 이미 겹쳐 있던 책을 풀어 가는 편집은 된다
EditResult clearEdit(ShelfLayout before, EditResult r, BookMap books, {String? hold}) {
  if (!r.ok) return r;
  final next = clearView(before, r.layout!, books, hold: hold);
  final hides = hiddenTotal(next, books);
  return hides > 0 && hides > hiddenTotal(before, books) + 0.5 ? const EditResult.fail('hides') : EditResult.ok(next);
}

/// 이미 꽂혀 있는 책 가운데 옆 책을 가리는 것을 빈자리만큼 벌린다(자리가 모자라도 되는 만큼). 바꿀 것이 없으면 그대로
ShelfLayout clearShelves(ShelfLayout layout, BookMap books) =>
    hiddenTotal(layout, books) == 0 ? layout : clearView(ShelfLayout(layout.shelves, const [], const []), layout, books, partly: true);

ShelfLayout _clearRow(ShelfLayout layout, BookMap books, String shelfId, Set<String> touched, String? hold, bool partly) {
  var cur = resolveLeans(layout, books, shelfId);
  final gaps = <(int, int), double>{}, stuck = <(int, int)>{};
  var any = false;
  for (var round = 0; round < 12; round++) {
    final found = hiddenPairs(cur, books, shelfId, touched: touched)..removeWhere((k, _) => stuck.contains(k));
    if (found.isEmpty) break;
    final xs = [for (final p in itemPositions(shelfItems(cur, shelfId), cur, books)) p.x];
    ShelfLayout? spreadTo(Map<(int, int), double> want) {
      final spread = spreadItems(cur, books, shelfId, want, hold);
      final next = spread == null ? null : resolveLeans(spread, books, shelfId);
      return next == null || checkSpace(next, books, shelfId) != null || !_samePoses(cur, next, shelfId) ? null : next;
    }

    var want = {...gaps, for (final e in found.entries) e.key: xs[e.key.$2] - xs[e.key.$1] + e.value + _air};
    var next = spreadTo(want);
    if (next == null) {
      // 자리가 모자라다: 가장 많이 벌려야 하는 짝은 그대로 둔다(partly면 절반 넘게 벌어질 때 되는 만큼만). 만지던 책이 든 짝이면
      // 그 책의 짝은 모두 그대로 둔다(꽉 찬 줄 앞에 세운 책이 몇 권만 비켜 주려고 엉뚱한 데로 옮겨 가지 않게)
      final worst = found.entries.reduce((a, b) => a.value >= b.value ? a : b);
      final gap = xs[worst.key.$2] - xs[worst.key.$1];
      for (var part = 0.95; partly && next == null && part > 0.45; part -= 0.05) {
        want = {...want, worst.key: gap + worst.value * part};
        next = spreadTo(want);
      }
      if (next == null) {
        final items = shelfItems(cur, shelfId);
        bool held(int i) => hold != null && items[i].bookIds.contains(hold);
        final drop = held(worst.key.$1) || held(worst.key.$2) ? [for (final k in found.keys) if (held(k.$1) || held(k.$2)) k] : [worst.key];
        stuck.addAll(drop);
        drop.forEach(gaps.remove);
        continue;
      }
      stuck.add(worst.key);
    }
    final old = {for (final p in cur.placements) p.bookId: p};
    touched = {...touched, for (final p in next.placements) if (p.shelfId == shelfId && _moved(old[p.bookId], p)) p.bookId};
    gaps
      ..clear()
      ..addAll(want);
    cur = next;
    any = true;
  }
  return any ? cur : layout;
}

/// 벌린 뒤에도 자세와 기대기가 그대로인지(받침을 잃고 서거나 넘어지면 벌리지 않는다)
bool _samePoses(ShelfLayout a, ShelfLayout b, String shelfId) {
  final was = {for (final p in a.placements) p.bookId: p};
  return b.placements.every((p) {
    final q = was[p.bookId];
    return p.shelfId != shelfId || (q != null && q.shelfId == p.shelfId && q.pose == p.pose && q.tilt == p.tilt && q.stackId == p.stackId && q.leanOn == p.leanOn);
  });
}
