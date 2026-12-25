// 책장 배치 저장소(지금 앱 store/placement-store.ts의 확정·되돌리기): 편집 엔진(domain/layout_engine)이 만든 배치를 받아
// 기대기 정리(받침 잃은 책은 기대거나 눕거나 다시 선다. 옆 벽이 있어 선반 밖으로 떨어지지 않는다) → 구조·공간 검증 → 저장(바뀐 행만) → 책장 다시 굽기.
// 되돌리기는 바로 앞 한 번. 배치는 홈이 책장을 그리려고 읽은 서재를 그대로 받는다(adopt: 따로 DB를 다시 읽지 않는다)
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../domain/clear_view.dart' show hiddenTotal;
import '../domain/layout.dart';
import '../domain/layout_engine.dart';
import '../domain/placed.dart' show jsRound;
import '../domain/types.dart' show BookPlacement;
import '../domain/shelf_scene.dart';
import '../services/cover_colors.dart' show shelfRefresh;
import 'library_store.dart';

class PlacementStore {
  PlacementStore._() : read = loadLibrary, writeLayout = saveLayout;
  static final instance = PlacementStore._();

  /// 지금 책장이 아닌 배치를 같은 규칙으로 고친다(지난해 책장, store/year_edit)
  PlacementStore.of({required this.read, required this.writeLayout});

  /// 책과 배치를 읽는 곳
  final Future<Library> Function() read;

  ShelfLayout? layout;
  BookMap books = {};
  /// 되돌리기 차례(오래된 것부터): 확정할 때마다 바꾸기 전 배치를 쌓는다. 여러 번 되돌릴 수 있다
  /// (2026-11-21 사용자 '되돌리기 1번밖에 안 되는 게 좀 별론데'). 너무 길어지지 않게 [_undoMax]까지
  /// 그때 책 크기도 함께 둔다: 되돌릴 때 크기가 달라진 책이 있으면 지금 크기에 맞춰 놓는다
  final List<({ShelfLayout layout, BookMap books})> _undo = [];
  static const _undoMax = 30;

  /// 책장에서 뺀 책이 있던 자리(뺄 때 배치와 그 선반에서의 차례). '책장에 진열'로 되돌리면 그 자리부터 본다(앱을 끄면 잊는다).
  /// 2026-11-16 QA 현우 F12: 빼고 나서 다시 진열하면 선반 맨 끝으로 갔다
  final _spots = <String, ({BookPlacement was, int index})>{};

  /// 마지막으로 뺄 때 자리로 되돌린 책
  String? lastRestored;

  /// 뺄 때 자리를 기억하고 있는지
  bool hadSpot(String bookId) => _spots.containsKey(bookId);

  bool get canUndo => _undo.isNotEmpty;

  /// 되돌리기와 뺀 자리 기억을 비운다: 로그아웃, 다른 기기에서 정리한 책장을 받았을 때, 앱이 선반을 닫았을 때
  /// (2026-12-17 QA: 계정을 바꾼 뒤 '되돌리기'를 누르면 앞 계정의 배치가 새 계정 책장을 통째로 덮었다)
  void clearHistory() {
    _undo.clear();
    _spots.clear();
    lastRestored = null;
  }

  /// 되돌리기 차례만 비운다: 꾸미기를 시작할 때(2026-12-17 사용자 '당연히 이번 꾸미기만이지'. 들어가 바로 되돌리기를 누르면 방금 추가한 책이 빠졌다).
  /// 뺀 자리 기억은 둔다: '책장에서 뺐어요' 토스트와 '책장에 진열'이 있던 자리로 돌린다
  void clearUndo() => _undo.clear();

  /// 배치를 쓸 때마다(쓰기 시작과 끝에 하나씩) 오른다. 서재를 읽기 전에 받아 두었다가 [adopt]의 since로 넘긴다
  int get rev => _rev;
  int _rev = 0;

  /// 배치를 바꾼 차례(편집 · 되돌리기 하나에 하나씩)
  int get editMark => _edit;
  int _edit = 0;

  /// 홈이 읽은 서재(책 크기·배치)를 받는다.
  /// since: 읽기 전에 받아 둔 [rev]. 읽는 동안 배치를 썼으면 읽은 배치는 그 쓰기 전 것일 수 있어 배치는 받지 않고 책만 받는다
  /// (2026-12-16 QA: 여러 권을 넣는 동안 홈이 한 권 전 배치를 받아, 같은 끝자리에 두 권이 저장되고 칸이 넘쳤다). 받지 않았으면 다음 다시 그리기에서 받는다
  void adopt(Library lib, {int? since}) {
    books = {for (final b in lib.books) b.id: b};
    if (since != null && since != _rev && layout != null) return;
    layout = lib.layout;
  }

  static bool _resized(ShelfLayout l, BookMap a, BookMap b) => l.placements.any((p) {
        final x = a[p.bookId]?.dims, y = b[p.bookId]?.dims;
        return x != null && y != null && (x.height != y.height || x.thickness != y.thickness || x.coverWidth != y.coverWidth);
      });

  /// 서재를 다시 읽는다(숨긴 책을 되돌린 뒤·책 정보나 장정을 고친 뒤처럼 책이 바뀌었을 때). 홈 책장도 다시 그린다.
  /// 책 크기(판형·쪽수)가 바뀐 책이 선반에 있으면 그 틈을 지키며 새 크기로 맞추고, 안 들어가면 끝 책을 책장에서 뺀다(지금 앱 syncBooks). 뺀 책 수.
  /// remote: 서버에서 받은 뒤. 받은 배치는 이미 새 크기에 맞춘 것이라 다시 맞추지 않는다(2026-12-17 QA: 다른 기기에서 크기를 바꾸고 옮기면
  /// 이 기기가 옛 배치로 다시 맞춰 올려 그 기기가 옮긴 것이 되돌아갔다). 넘친 칸은 서재를 읽을 때 고친다(library_store _fitOverflowOnLoad)
  Future<int> reload({bool remote = false}) async {
    final before = books, l = layout;
    final since = _rev;
    adopt(await read(), since: since);
    if (l == null) return 0;
    final kept = _present(l);
    // 크기만 받고 배치는 이 기기 것이 더 새로워 받지 않았으면 여기서 맞춘다(안 맞으면 그 뒤 편집이 모두 거절된다)
    if (!_resized(kept, before, books) || (remote && checkSpace(_present(layout ?? l), books) == null)) {
      shelfRefresh.value++;
      return 0;
    }
    final fit = fitToShelf(keepGaps(kept, before, books), books);
    final next = resolveLeans(fit.layout, books);
    layout = l;
    // 새 크기의 책은 이미 서재에 있으니 저장하지 못해도 화면은 새 크기에 맞춘 배치로 둔다
    await _write(next, keep: true);
    return fit.moved.length;
  }

  /// 서버에서 받은 배치로 바꾼다(이 기기 배치보다 새로울 때만). 저장과 화면 배치를 한 번에 바꾸고 되돌리기를 비운다.
  /// 2026-12-17 QA: DB만 먼저 바뀌고 화면은 옛 배치인 동안 책을 옮기면 바뀐 행만 덮어써 두 배치가 섞였다. 이제 쓰기가 차례를 지키고([_inTurn]),
  /// 받은 배치가 들어온 뒤의 옛 배치 쓰기는 버린다([_write]). 바꿨으면 true
  Future<bool> adoptRemote(String json, String at) => _inTurn(() async {
        final mine = await layoutWaiting() ? [for (final p in layout?.placements ?? const <BookPlacement>[]) p.bookId] : const <String>[];
        if (!await saveRemoteLayout(json, at)) return false;
        _strays.addAll(mine);
        _remote++;
        _rev++;
        clearHistory();
        adopt(await read());
        _remote++; // 읽는 사이 옛 배치로 한 편집도 버린다
        _rev++;
        shelfRefresh.value++;
        return true;
      });

  /// 서버의 책장을 처음 받는 동안 이 기기에서 꽂아 두었던 책(받은 책장이 그 자리를 덮었다)
  final _strays = <String>{};

  /// 그 책을 받은 책장의 빈자리에 다시 꽂는다(자리가 없으면 내 책에 남는다). 동기화가 다 받은 뒤 부른다
  Future<void> placeStrays() async {
    if (_strays.isEmpty) return;
    final ids = [..._strays];
    _strays.clear();
    for (final id in ids) {
      if (books.containsKey(id)) await placeOnShelf(id);
    }
    clearHistory(); // 앱이 스스로 꽂은 것이라 되돌리기에 두지 않는다
  }

  int _remote = 0;
  Future<void>? _turn;

  /// 배치 쓰기를 한 줄로 세운다(앞 쓰기가 없으면 바로)
  Future<T> _inTurn<T>(Future<T> Function() f) {
    final before = _turn;
    final r = before == null ? f() : before.then((_) => f());
    late final Future<void> done;
    done = r.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_turn, done)) _turn = null;
    });
    _turn = done;
    return r;
  }

  /// 아직 받은 게 없을 때만 읽는다
  Future<void> ensure() async {
    if (layout == null) adopt(await read());
  }

  /// 배치에 없는 책은 서랍 끝에(지금 앱 commit과 같다)
  ShelfLayout _withMissing(ShelfLayout l) {
    final placed = {for (final p in l.placements) p.bookId, ...l.drawer};
    final missing = [for (final id in books.keys) if (!placed.contains(id)) id];
    return missing.isEmpty ? l : ShelfLayout(l.shelves, l.placements, [...l.drawer, ...missing]);
  }

  /// 배치를 기기에 쓴다(시험에서 성공 · 실패를 바꿔 끼운다)
  Future<void> Function(ShelfLayout prev, ShelfLayout next) writeLayout;

  /// 화면 배치를 바꾸고 저장한다. 저장하지 못하면(트랜잭션이라 DB는 그대로) keep이 아니면 화면 배치도 앞 배치로 되돌린 뒤 던진다
  /// (2026-11-20 QA: 저장이 실패해도 화면은 새 배치였다가 앱을 다시 켜면 돌아왔다)
  Future<void> _write(ShelfLayout next, {bool keep = false}) async {
    final prev = layout!, remote = _remote;
    _rev++;
    _edit++;
    layout = next;
    try {
      await _inTurn(() async {
        if (remote != _remote) throw StateError('다른 기기에서 정리한 책장을 막 받았어요. 다시 해 주세요.');
        await writeLayout(prev, next);
      });
    } catch (_) {
      if (!keep && identical(layout, next)) layout = prev;
      _rev++;
      shelfRefresh.value++;
      rethrow;
    }
    _rev++;
    shelfRefresh.value++;
  }

  /// 확정: 기대기 결과(최종 각·상대)와 넘어진 책까지 풀어 검증한 뒤 저장. 안 되면 false. undoable이 아니면 되돌리기에 쌓지 않는다(앱이 스스로 한 것)
  Future<bool> commit(ShelfLayout input, {bool undoable = true}) async {
    final cur = layout;
    if (cur == null) return false;
    final next = resolveLeans(ensureShelves(_withMissing(input)), books);
    final errors = validateLayout(next, books, books.keys.toList());
    if (errors.isNotEmpty) {
      debugPrint('[layout] 확정 거절 $errors');
      return false;
    }
    if (undoable) {
      _undo.add((layout: cur, books: books));
      if (_undo.length > _undoMax) _undo.removeAt(0);
    }
    try {
      await _write(next);
    } catch (_) {
      if (_undo.isNotEmpty && identical(_undo.last.layout, cur)) _undo.removeLast();
      rethrow;
    }
    return true;
  }

  // ---------- 책장에 놓기·빼기(지금 앱 placement-store addToShelf·fromDrawer·addToDrawer·toDrawer·addShelf) ----------

  /// 책장에 놓기는 다른 책을 건드리지 않는다(2026-10-31 지시): 선반마다 맨 끝 후보를 기대기까지 풀어 보고,
  /// 다른 책의 선반·자세·자리·깊이·쌓기·기대기가 모두 그대로인 첫 후보만 쓴다
  static double? _r2(double? v) => v == null ? null : jsRound(v * 100) / 100;
  static String _spot(BookPlacement p) =>
      jsonEncode([p.shelfId, p.pose.index, p.tilt, _r2(p.pos), _r2(p.depth), _r2(p.spin), _r2(p.pitch), p.stackId, p.stackOrder, _r2(p.leanAngle), p.leanOn]);

  static String _place(BookPlacement p) => jsonEncode([p.shelfId, p.pose.index, _r2(p.pos), _r2(p.depth), _r2(p.spin), _r2(p.pitch), p.stackId, p.stackOrder]);

  /// lean: 기대기(기운 각·기댄 책)까지 같아야 하는지
  bool _undisturbed(ShelfLayout next, String shelfId, {bool lean = true}) {
    final after = {for (final p in resolveLeans(ensureShelves(next), books, shelfId).placements) p.bookId: p};
    final key = lean ? _spot : _place;
    return layout!.placements.every((p) {
      final q = after[p.bookId];
      return q != null && key(q) == key(p);
    });
  }

  /// 책장에 놓기(서랍에 있든 처음이든). 뺀 책이면 뺄 때 자리부터, 그다음 선반마다 끝, 줄 안의 빈 틈(fitCandidates). 놓았으면 true, 자리가 없으면 false
  Future<bool> placeOnShelf(String bookId) async {
    // 서버에서 막 받아 아직 책장이 모르는 책(여러 쪽을 받는 동안 내 책에는 먼저 보인다, 2026-12-17 QA: 꽂으면 멈췄다)
    if (!books.containsKey(bookId)) {
      adopt(await read(), since: _rev);
      if (!books.containsKey(bookId)) return false;
    }
    final l = layout;
    lastBlocked = false;
    if (l == null || placementOf(l, bookId) != null) return l != null;
    final spot = _spots.remove(bookId);
    if (spot != null) {
      final next = reinsertAt(l, books, spot.was, spot.index);
      // 다른 책은 자리·자세·깊이가 그대로일 때만(기대기는 뺄 때처럼 다시 풀린다: 이 책에 기대 있던 옆 책은 다시 기댄다)
      try {
        if (next != null && _undisturbed(next, spot.was.shelfId, lean: false) && await commit(next)) {
          lastRestored = bookId;
          return true;
        }
      } catch (_) {
        // 저장하지 못했으면 뺄 때 자리를 계속 기억한다
        _spots[bookId] = spot;
        rethrow;
      }
    }
    lastRestored = null;
    // 옆 책을 가리지 않는 자리부터, 그런 자리가 없으면 첫 빈자리
    ShelfLayout? pick;
    final hid = hiddenTotal(l, books);
    for (final next in fitCandidates(l, books, bookId)) {
      if (!_undisturbed(next, placementOf(next, bookId)!.shelfId)) continue;
      pick ??= next;
      if (hiddenTotal(next, books) > hid + 0.5) continue;
      pick = next;
      break;
    }
    if (pick == null) return false;
    final ok = await commit(pick);
    if (!ok) lastBlocked = true;
    return ok;
  }

  /// 마지막 [placeOnShelf]가 빈 자리를 찾고도 확정에서 거절됐는지(책장이 꽉 찬 것이 아니다: 결과 문구가 '꽉 차서'라고 하지 않게)
  bool lastBlocked = false;

  /// 책장에 없는 책으로 둔다(이미 어디든 있으면 그대로)
  Future<bool> addToDrawer(String bookId) async {
    final l = layout;
    if (l == null) return false;
    if (l.drawer.contains(bookId) || placementOf(l, bookId) != null) return true;
    return commit(normalize(ShelfLayout(l.shelves, l.placements, [bookId, ...l.drawer])));
  }

  /// 책장에서 빼기(책은 전체 책에 남는다). 있던 자리를 기억해 다시 진열할 때 그 자리로 돌린다
  Future<bool> toDrawer(String bookId) async {
    final l = layout;
    final r = l == null ? null : moveToDrawer(l, bookId, books);
    final p = l == null ? null : placementOf(l, bookId);
    if (r == null || !r.ok || !await commit(r.layout!)) return false;
    if (p != null) {
      final index = shelfItems(l!, p.shelfId).indexWhere((it) => it.bookIds.contains(bookId));
      _spots[bookId] = (was: p, index: index);
    }
    return true;
  }

  /// 쓸 수 있는 칸(allowed)보다 아래의 선반을 닫는다(환불로 구매한 칸이 줄었을 때, ADR-0002 D13).
  /// 그 선반의 책은 책장에서 빼 내 책에 보관하고, 칸은 아직 안 연 선반처럼 잠긴 모양으로 돌아간다. 옮긴 책 수를 돌려준다
  Future<int> closeShelvesBeyondLimit(int allowed) async {
    final l = layout;
    final next = l == null ? null : closeShelvesBeyond(l, allowed);
    if (l == null || next == null) return 0;
    final moved = next.drawer.length - l.drawer.length;
    if (!await commit(next, undoable: false)) return 0;
    // 되돌리기로 닫은 칸이 다시 열리지 않게(2026-12-17 QA)
    clearHistory();
    return moved;
  }

  /// 선반 한 칸 더 열기(맨 끝에 빈 선반)
  Future<bool> addShelf() async {
    final l = layout;
    return l != null && await commit(addShelfTo(l, 'shelf-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}'));
  }

  /// 지금 서재에 있는 책만 남긴 배치. 다른 기기가 지운 책은 화면 배치 · 되돌리기 차례에 잠깐 남아 있을 수 있다(2026-12-17 QA: 크기를 고치거나 다른 책을 지우면 멈췄다)
  ShelfLayout _present(ShelfLayout x) {
    if (x.placements.every((p) => books.containsKey(p.bookId)) && x.drawer.every(books.containsKey)) return x;
    return normalize(ShelfLayout(x.shelves, [for (final p in x.placements) if (books.containsKey(p.bookId)) p], [for (final id in x.drawer) if (books.containsKey(id)) id]));
  }

  /// 지우거나 숨긴 책을 배치에서 뺀다(지금 앱 syncBooks: 서재에 없는 책은 배치에서 빠진다)
  Future<void> forget(Iterable<String> ids) async {
    final l = layout;
    final gone = ids.toSet();
    if (l == null || gone.isEmpty) return;
    books = {for (final e in books.entries) if (!gone.contains(e.key)) e.key: e.value};
    _spots.removeWhere((id, _) => gone.contains(id));
    ShelfLayout without(ShelfLayout x) => resolveLeans(_present(x), books);
    // 되돌리기 차례에서도 그 책(과 그사이 다른 기기가 지운 책)만 뺀다(앞서 옮긴 것은 계속 되돌릴 수 있게)
    for (var i = 0; i < _undo.length; i++) {
      _undo[i] = (layout: without(_undo[i].layout), books: _undo[i].books);
    }
    // 책은 이미 서재에서 빠졌으니 저장하지 못해도 화면 배치는 그 책 없이 둔다(다시 켜면 서재에 없는 책의 자리는 읽을 때 빠진다)
    await _write(without(l), keep: true);
  }

  Future<bool> undo() async {
    if (_undo.isEmpty || layout == null) return false;
    final was = _undo.removeLast();
    var prev = _present(was.layout);
    // 그 뒤로 책 크기가 바뀌었으면 지금 크기에 맞춰 놓는다(2026-12-17 QA: 크기를 바꾸면 앞서 옮긴 것을 되돌릴 수 없는데 단추는 켜져 있었다)
    if (_resized(prev, was.books, books)) prev = resolveLeans(fitToShelf(keepGaps(prev, was.books, books), books).layout, books);
    try {
      await _write(_withMissing(prev));
    } catch (_) {
      _undo.add(was);
      rethrow;
    }
    // 빼기를 되돌려 책장에 다시 선 책은 기억한 자리가 필요 없다
    _spots.removeWhere((id, _) => placementOf(prev, id) != null);
    return true;
  }

  /// '책장에서 뺐어요 · 진열했어요' 토스트의 되돌리기: 그 일만 되돌린다. mark는 그 일 바로 뒤의 [editMark], out은 뺀 것인지(아니면 꽂은 것).
  /// 그사이 다른 것을 바꿨으면 마지막 편집이 아니라 그 책만 다시 꽂거나 뺀다(2026-12-17 QA: 다른 책이 되돌아갔다)
  Future<bool> undoShelving(String bookId, {required bool out, required int mark}) async {
    if (mark == _edit && _undo.isNotEmpty) return undo();
    if (layout == null || !books.containsKey(bookId)) return false;
    return out ? placeOnShelf(bookId) : toDrawer(bookId);
  }
}

/// 편집 실패 까닭 → 알림 글(지금 앱 ko.fail)
const editFailText = {
  'no-space': '공간이 부족해요. 다른 자리로 옮겨 주세요.',
  // 세운 책 돌리기(꾸미기 '돌리기')만: 옆 책에 막혔다. '뒤'는 기대기 줄의 단추 이름(표지가 앞으로 서서 뒤 벽에)
  'no-turn-room': '옆 책에 막혀 돌릴 수 없어요. 옆 책을 빈 쪽으로 옮기거나 ‘뒤’를 눌러 표지를 앞으로 세워 보세요.',
  // 비켜 줄 자리가 없어 옆 책의 표지나 책등을 가리게 된다(domain clearEdit)
  'hides': '자리가 좁아 옆 책을 가려요. 옆 책을 먼저 옮겨 주세요.',
  'unsupported': '아래 책 위에 다 올라가지 않아요. 더 큰 책 위에 쌓아 주세요.',
  'spin-only-lying': '눕힌 책만 돌릴 수 있어요.',
  'stack-full': '쌓기는 3권까지예요.',
  'not-stackable': '눕힌 책끼리만 쌓을 수 있어요.',
  'tilt-only-spine': '세운 책만 기울일 수 있어요.',
  'cannot-lean': '이 책은 두꺼워서 기울여 기댈 수 없어요.',
  'shelf-not-empty': '책이 있는 선반은 지울 수 없어요.',
  'outside': '책장 안에 놓아 주세요.',
};
