// 꾸미기에서 할 수 있는 편집을 아무렇게나 이어서 한다(2026-12-17 전체 QA). 씨앗마다 같은 차례라 걸리면 그대로 다시 나온다.
// 편집이 된 뒤에는 늘: 책이 사라지거나 두 자리에 있지 않고, 줄 밖이나 옆 책과 겹치지 않고, 저장했다 읽어도 그대로다
import 'dart:math';

import 'package:chaekjang/domain/book3_physics.dart' show cornersOfPlaced, fromPlaced, gap;
import 'package:chaekjang/domain/geometry.dart';
import 'package:chaekjang/domain/layout.dart';
import 'package:chaekjang/domain/layout_engine.dart';
import 'package:chaekjang/domain/layout_json.dart';
import 'package:chaekjang/domain/shelf_scene.dart';
import 'package:chaekjang/domain/types.dart';
import 'package:flutter_test/flutter_test.dart';

const _seeds = int.fromEnvironment('LAYOUT_SEEDS', defaultValue: 12);
const _first = int.fromEnvironment('LAYOUT_FIRST', defaultValue: 1);
const _steps = int.fromEnvironment('LAYOUT_STEPS', defaultValue: 120);

void main() {
  for (var seed = _first; seed < _first + _seeds; seed++) {
    test('아무렇게나 꾸미기 $seed', () {
      final r = Random(seed);
      final books = <String, Book>{};
      var n = 0;
      double between(double a, double b) => a + r.nextDouble() * (b - a);
      String add() {
        final id = 'b${n++}';
        books[id] = Book(id: id, title: id, dims: BookDims(between(120, 200), between(9, 46), between(85, 135)));
        return id;
      }

      for (var i = 0; i < 6 + r.nextInt(22); i++) {
        add();
      }
      var l = ensureShelves(ShelfLayout(const [], const [], books.keys.toList()));
      final log = <String>[];
      var done = 0;

      T pick<T>(List<T> of) => of[r.nextInt(of.length)];

      void check(ShelfLayout x) {
        String why() => '씨앗 $seed\n${log.skip(max(0, log.length - 12)).join('\n')}';
        expect(validateLayout(x, books, books.keys.toList()), isEmpty, reason: why());
        expect(layoutToJson(layoutFromJson(layoutToJson(x))!), layoutToJson(x), reason: '저장했다 읽으면 달라진다\n${why()}');
        for (final s in x.shelves) {
          final frames = computeShelf(x, books, s.id);
          // 실제 모양(돌린 각 · 깊이 · 기운 각)으로 본 겹침
          for (var a = 0; a < frames.length; a++) {
            for (var b = a + 1; b < frames.length; b++) {
              final g = gap(fromPlaced(frames[a].box), fromPlaced(frames[b].box));
              expect(g, greaterThan(-0.5), reason: '${frames[a].bookId}와 ${frames[b].bookId}가 겹친다\n${layoutToJson(x)}\n${why()}');
            }
          }
          for (final f in frames) {
            for (final c in cornersOfPlaced(f.box)) {
              expect(c.x.isFinite && c.y.isFinite && c.z.isFinite, isTrue, reason: '${f.bookId} 모서리\n${why()}');
            }
          }
        }
        // 저장한 배치를 다시 읽어 기대기를 풀어도 그대로여야 한다(앱을 다시 켜면 책이 움직이지 않게)
        final again = resolveLeans(x, books);
        for (final p in x.placements) {
          final q = placementOf(again, p.bookId)!;
          expect(((q.pos ?? 0) - (p.pos ?? 0)).abs(), lessThan(0.06), reason: '${p.bookId} 자리가 다시 읽을 때 움직인다\n${why()}');
          expect(((q.leanAngle ?? 0) - (p.leanAngle ?? 0)).abs(), lessThan(0.2), reason: '${p.bookId} 기대기가 다시 읽을 때 바뀐다 ${p.leanAngle} → ${q.leanAngle}\n${why()}');
        }
      }

      for (var i = 0; i < _steps; i++) {
        final placed = [for (final p in l.placements) p.bookId];
        final shelves = [for (final s in sortedShelves(l)) s.id];
        ShelfLayout? next;
        String what;
        final k = r.nextInt(20);
        if (placed.isEmpty || (k < 4 && l.drawer.isNotEmpty)) {
          if (l.drawer.isEmpty) continue;
          final id = pick(l.drawer);
          if (r.nextBool()) {
            what = '꽂기 $id';
            next = fitCandidates(l, books, id).firstOrNull;
          } else {
            final s = pick(shelves);
            final x = between(-10, 400);
            what = '끌어 꽂기 $id → $s $x';
            next = placeFromDrawer(l, books, id, findDropTarget(l, books, s, x, Pose.upright, bookThickness(books[id]!))).layout;
          }
        } else {
          final id = pick(placed);
          final p = placementOf(l, id)!;
          EditResult? e;
          switch (k) {
            case 4:
              what = '빼기 $id';
              e = moveToDrawer(l, id, books);
            case 5 || 6:
              final x = between(-10, 400);
              what = '같은 줄 끌기 $id → $x';
              final t = findSwapTarget(l, books, id, x);
              e = applySwapTarget(l, books, id, t);
            case 7 || 8:
              final s = pick(shelves), x = between(-10, 400);
              what = '다른 줄 끌기 $id → $s $x';
              if (s == p.shelfId) continue;
              final d = detach(l, id, books);
              final row = itemPositions(shelfItems(l, p.shelfId), l, books);
              e = moveBook(l, books, id, findDropTarget(d, books, s, x, p.pose, row.firstWhere((x) => x.item.bookIds.contains(id)).width));
            case 9 || 10:
              final pose = pick(Pose.values);
              what = '자세 $id ${pose.name}';
              e = setPose(l, books, id, pose);
            case 11:
              final t = pick([-7, 0, 7]);
              what = '기울이기 $id $t';
              e = setTilt(l, books, id, t);
            case 12 || 13:
              final deg = between(-100, 100);
              what = '돌리기 $id $deg';
              if (p.pose == Pose.upright) {
                e = setStandTurn(l, books, id, deg);
              } else if (p.pose == Pose.horizontal) {
                e = setSpin(l, books, id, deg);
              } else {
                final fs = frontStateOf(l, books, id);
                final q = fs == null ? null : frontSpin(l, books, id, fs.state, fs.qx, deg);
                final fin = q == null ? null : frontRelease(q.layout, books, id, q.state, fs!.qx);
                e = fin == null ? const EditResult.fail('no-space') : EditResult.ok(fin);
              }
            case 14:
              what = '젖히기 $id';
              final fs = frontStateOf(l, books, id);
              final q = fs == null ? null : frontTilt(l, books, id, fs.state, fs.qx, between(-5, 40));
              final fin = q == null ? null : frontRelease(q.layout, books, id, q.state, fs!.qx);
              e = fin == null ? const EditResult.fail('no-space') : EditResult.ok(fin);
            case 15:
              final z = between(-10, 130);
              what = '앞뒤 $id $z';
              e = setDepth(l, books, id, z);
            case 16:
              what = '표지 뒤로 기대기 $id';
              e = setFrontLean(l, books, id, r.nextBool());
            case 17:
              what = '한 칸 옮기기 $id';
              e = moveBy(l, books, id, pick([-1, 1]));
            case 18:
              what = '크기 $id';
              final before = {...books};
              final d = books[id]!.dims!;
              books[id] = Book(id: id, title: id, dims: BookDims(between(110, 210), between(8, 60), d.coverWidth));
              final fit = fitToShelf(keepGaps(l, before, books), books);
              log.add('$what ${books[id]!.dims!.height} ${books[id]!.dims!.thickness}');
              l = resolveLeans(fit.layout, books);
              check(l);
              done++;
              continue;
            default:
              final nid = add();
              what = '새 책 $nid';
              next = fitCandidates(l, books, nid).firstOrNull ?? normalize(ShelfLayout(l.shelves, l.placements, [nid, ...l.drawer]));
          }
          next ??= e?.layout;
          if (next == null) {
            log.add('$what ✗ ${e?.reason}');
            continue;
          }
        }
        if (next == null) {
          log.add('$what ✗');
          continue;
        }
        final fin = resolveLeans(ensureShelves(next), books);
        // 앱은 맞지 않는 배치를 저장하지 않고 알린다(commit). 편집이 된다고 했는데 거절되면 이유 없는 실패다
        log.add('$what ✓');
        check(fin);
        l = fin;
        done++;
      }
      expect(done, greaterThan(_steps ~/ 6), reason: '된 편집이 너무 적다');
    });
  }
}
