// 2026-12-17 전체 QA에서 찾은 버그가 다시 나오지 않게 하는 시험.
// 동기화 전체(실제 SQLite · 실제 서버)는 저장소 밖에서 돌렸다: docs/reports/2026-12-17-full-qa.md
import 'package:chaekjang/domain/layout.dart';
import 'package:chaekjang/domain/layout_engine.dart';
import 'package:chaekjang/domain/library.dart' hide Library;
import 'package:chaekjang/domain/library.dart' as full show Library;
import 'package:chaekjang/domain/reading.dart';
import 'package:chaekjang/domain/session_edit.dart';
import 'package:chaekjang/domain/shelf_scene.dart' show resolveLeans;
import 'package:chaekjang/domain/sync.dart';
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/scene_config/skin.dart';
import 'package:chaekjang/store/files.dart';
import 'package:chaekjang/store/library_read.dart';
import 'package:chaekjang/store/library_store.dart' show Library, saveLayout;
import 'package:chaekjang/store/placement_store.dart';
import 'package:chaekjang/store/skin_store.dart';
import 'package:flutter_test/flutter_test.dart';

const t1 = '2026-12-01T00:00:00.000Z', t2 = '2026-12-02T00:00:00.000Z', t3 = '2026-12-03T00:00:00.000Z';

full.Library _lib() {
  final l = full.Library();
  l.editions['e'] = Edition(id: 'e', title: '책', authors: const ['저자'], source: 'manual', pageCount: 200, createdAt: t1, updatedAt: t1);
  l.bindings['bd'] = Binding(id: 'bd', myBookId: 'b', spineColor: '#111111', motif: 'none', source: 'default', status: 'ready', seed: 0, createdAt: t1, updatedAt: t1);
  l.books['b'] = MyBook(id: 'b', editionId: 'e', bindingId: 'bd', status: ReadStatus.reading, createdAt: t1, updatedAt: t1);
  return l;
}

void main() {
  group('읽기', () {
    test('지난 날짜로 완독하면 시작일도 그날로 당긴다(완독일이 시작일보다 앞서면 서버가 받지 않아 동기화가 멈췄다)', () {
      final l = _lib();
      l.rounds['r'] = Round(id: 'r', myBookId: 'b', index: 1, startedAt: '2026-12-17', createdAt: t1, updatedAt: t1);
      final r = applyStatus(l, 'b', ReadStatus.read, t2, day: '2026-12-16').rounds['r']!;
      expect([r.startedAt, r.finishedAt], ['2026-12-16', '2026-12-16']);
      // 시작일이 먼저면 그대로
      l.rounds['r'] = Round(id: 'r', myBookId: 'b', index: 1, startedAt: '2026-12-01', createdAt: t1, updatedAt: t1);
      expect(applyStatus(l, 'b', ReadStatus.read, t2, day: '2026-12-16').rounds['r']!.startedAt, '2026-12-01');
    });

    test('이미 그렇게 저장된 회차는 읽을 때 바로잡는다', () {
      final r = roundOf({'id': 'r', 'my_book_id': 'b', 'idx': 1, 'created_at': t1, 'updated_at': t1, 'started_on': '2026-12-17', 'finished_on': '2026-12-16', 'paused': 0});
      expect([r.startedAt, r.finishedAt], ['2026-12-16', '2026-12-16']);
    });

    test('다시 읽는 중에 지난 회차 기록의 쪽을 마지막 쪽으로 고쳐도 지금 회차는 끝나지 않는다', () {
      final l = _lib();
      l.rounds['r1'] = Round(id: 'r1', myBookId: 'b', index: 1, startedAt: '2026-11-01', finishedAt: '2026-11-10', createdAt: t1, updatedAt: t1);
      l.rounds['r2'] = Round(id: 'r2', myBookId: 'b', index: 2, startedAt: '2026-12-01', createdAt: t1, updatedAt: t1);
      l.sessions['s1'] = Session(id: 's1', myBookId: 'b', roundId: 'r1', startedAt: t1, endedAt: t1, durationMs: 60000, pagesRead: 150, createdAt: t1, updatedAt: t1);
      final out = updateSessionIn(l, 's1', {'pagesRead': 200}, t2);
      expect(out.rounds['r2']!.finishedAt, isNull);
      expect(out.books['b']!.status, ReadStatus.reading);
    });
  });

  group('받은 변경 합치기', () {
    Map<String, Object?> gone(String at, {bool book = true}) => {
          'editions': [{'id': 'e', 'deleted': true, 'updatedAt': at}],
          'bindings': [{'id': 'bd', 'deleted': true, 'updatedAt': at}],
          if (book) 'books': [{'id': 'b', 'deleted': true, 'updatedAt': at}],
        };
    test('다른 기기가 지운 책을 더 늦게 고쳤으면 책 정보 · 장정까지 살린다(제목 없는 책이 남았다)', () {
      final l = _lib();
      l.books['b'] = l.books['b']!.patch(rating: 5, updatedAt: t3);
      final m = mergeRemote(l, gone(t2), 'file:///x/images/');
      expect(m.lib.books['b'], isNotNull);
      expect([m.lib.editions['e']?.title, m.lib.bindings['bd']?.spineColor], ['책', '#111111']);
      expect(m.erases, isEmpty);
      expect({for (final r in m.revives) r.id}, {'e', 'bd'});
    });
    test('다른 기기가 지운 책에 이 기기에서 더 늦게 갈피 · 감상을 남겼으면 책도 살린다(쓴 글이 책 없이 남아 안 보였다)', () {
      final l = _lib()..bookmarks['m'] = Bookmark(id: 'm', myBookId: 'b', text: '나중에 쓴 글', createdAt: t3, updatedAt: t3);
      final m = mergeRemote(l, gone(t2), 'file:///x/images/');
      expect([m.lib.books.keys, m.lib.editions.keys, m.lib.bindings.keys], [['b'], ['e'], ['bd']]);
      expect(m.erases, isEmpty);
      expect({for (final r in m.revives) r.id}, {'b', 'e', 'bd'});
      // 지우기 전에 쓴 글이면 책은 지워진다
      final old = mergeRemote(_lib()..essays['es'] = Essay(id: 'es', myBookId: 'b', body: '전에 쓴 글', createdAt: t1, updatedAt: t1), gone(t2), 'file:///x/images/');
      expect(old.lib.books, isEmpty);
      expect(old.revives, isEmpty);
    });
    test('살아남은 책은 그때 함께 지워진 회차 · 갈피 · 감상과 독서 기록 연결도 살린다. 따로 지운 것은 지워진다', () {
      final l = _lib()
        ..rounds['r'] = Round(id: 'r', myBookId: 'b', index: 1, startedAt: '2026-12-01', createdAt: t1, updatedAt: t1)
        ..bookmarks['old'] = Bookmark(id: 'old', myBookId: 'b', text: '전에 쓴 글', createdAt: t1, updatedAt: t1)
        ..bookmarks['cut'] = Bookmark(id: 'cut', myBookId: 'b', text: '그 폰에서 먼저 지운 글', createdAt: t1, updatedAt: t1)
        ..bookmarks['new'] = Bookmark(id: 'new', myBookId: 'b', text: '나중에 쓴 글', createdAt: t3, updatedAt: t3)
        ..essays['es'] = Essay(id: 'es', myBookId: 'b', title: '제목', body: '감상', createdAt: t1, updatedAt: t1)
        ..sessions['s'] = Session(id: 's', myBookId: 'b', roundId: 'r', startedAt: t1, endedAt: t1, durationMs: 60000, createdAt: t1, updatedAt: t1);
      final m = mergeRemote(l, {
        ...gone(t2),
        'rounds': [{'id': 'r', 'deleted': true, 'updatedAt': t2}],
        'bookmarks': [{'id': 'old', 'deleted': true, 'updatedAt': t2}, {'id': 'cut', 'deleted': true, 'updatedAt': '2026-12-01T12:00:00.000Z'}],
        'essays': [{'id': 'es', 'deleted': true, 'updatedAt': t2}],
        'sessions': [{'id': 's', 'startedAt': t1, 'endedAt': t1, 'durationMs': 60000, 'createdAt': t1, 'updatedAt': t2}],
      }, 'file:///x/images/');
      expect({for (final r in m.revives) r.id}, {'b', 'e', 'bd', 'r', 'old', 'es', 's'});
      expect([for (final e in m.erases) e.id], ['cut']);
      expect(m.writes, isEmpty);
      expect([m.lib.sessions['s']!.myBookId, m.lib.sessions['s']!.roundId, m.lib.rounds['r']!.startedAt, m.lib.essays['es']!.title], ['b', 'r', '2026-12-01', '제목']);
      for (final r in m.revives) {
        expect((renewedItem(r.item, t3) as dynamic).updatedAt, t3);
      }
      expect((renewedItem(l.sessions['s']!, t3) as Session).roundId, 'r');
      // 책이 그대로 지워지면 독서 기록은 책 연결만 비고 나머지는 지워진다
      final all = mergeRemote(_lib()..rounds['r'] = l.rounds['r']!..sessions['s'] = l.sessions['s']!, {
        ...gone(t2),
        'rounds': [{'id': 'r', 'deleted': true, 'updatedAt': t2}],
        'sessions': [{'id': 's', 'startedAt': t1, 'endedAt': t1, 'durationMs': 60000, 'createdAt': t1, 'updatedAt': t2}],
      }, 'file:///x/images/');
      expect([all.lib.books, all.lib.rounds, all.lib.sessions['s']!.myBookId, all.revives], [isEmpty, isEmpty, isNull, isEmpty]);
    });
    test('고치지 않은 책은 지워진다. 책의 삭제가 다음 쪽에 와도 책 정보를 되살리지 않는다', () {
      final m = mergeRemote(_lib(), gone(t2), 'file:///x/images/');
      expect([m.lib.books, m.lib.editions, m.lib.bindings], [isEmpty, isEmpty, isEmpty]);
      final half = mergeRemote(_lib(), gone(t2, book: false), 'file:///x/images/');
      expect(half.revives, isEmpty);
      expect(half.lib.editions, isEmpty);
    });
    test('고친 때만 바꾼 사본', () {
      final l = _lib();
      expect([l.editions['e']!.renewed(t3).updatedAt, l.editions['e']!.renewed(t3).title], [t3, '책']);
      expect([l.bindings['bd']!.renewed(t3).updatedAt, l.bindings['bd']!.renewed(t3).id, l.bindings['bd']!.renewed(t3).myBookId], [t3, 'bd', 'b']);
    });
  });

  test('아이폰 앱 업데이트로 앱 폴더 주소가 바뀌어도 사진을 새 폴더에서 찾는다', () {
    addTearDown(() => imageBase = null);
    imageBase = 'file:///var/mobile/Containers/Data/Application/NEW/Documents/images/';
    expect(localImage('file:///var/mobile/Containers/Data/Application/OLD/Documents/images/bm_1.jpg'), '${imageBase}bm_1.jpg');
    expect(localImage('${imageBase}bm_1.jpg'), '${imageBase}bm_1.jpg');
    expect(localImage('https://image.yes24.com/goods/1/L'), 'https://image.yes24.com/goods/1/L');
    expect(localImage(null), isNull);
    imageBase = null;
    expect(localImage('file:///a/images/x.jpg'), 'file:///a/images/x.jpg');
  });

  group('모양 저장', () {
    const free = defaultSkin;
    final paidPlank = plankSkins.keys.firstWhere(paidPlanks.contains);
    final freeWall = wallSkins.keys.firstWhere((k) => !paidWalls.contains(k) && k != free.wall);
    final paidWall = wallSkins.keys.where(paidWalls.contains).firstOrNull;
    test('잠긴 선반을 보던 중에 고른 무료 벽지는 남고, 잠긴 선반은 남지 않는다', () {
      final shown = free.copyWith(plank: paidPlank);
      expect(keepFree(free, shown, shown.copyWith(wall: freeWall)), free.copyWith(wall: freeWall));
      // 잠긴 것을 하나 더 눌러 본 것뿐이면 그대로
      if (paidWall != null) expect(keepFree(free, shown, shown.copyWith(wall: paidWall)), free);
    });
  });

  test('꽉 찬 줄에서 한 권을 빼면 그 자리에 같은 두께의 책이 들어간다(0.01씩 겹친 만큼 모자란다고 보고 꽉 찼다고 했다)', () {
    Book b(String id, double t) => Book(id: id, title: id, dims: BookDims(180, t, 120));
    final books = {for (var i = 0; i < 13; i++) 'b$i': b('b$i', i == 11 ? 30.02 : 28)};
    var l = ensureShelves(const ShelfLayout([], []));
    for (final id in books.keys) {
      l = resolveLeans(fitCandidates(l, books, id).first, books);
    }
    final row = l.shelves.first.id;
    expect(l.placements.every((p) => p.shelfId == row), isTrue, reason: '첫 칸에 열세 권이 꼭 찬다');
    final out = moveToDrawer(l, 'b6', books).layout!;
    books['new'] = b('new', 28);
    final back = fitCandidates(out, books, 'new').first;
    expect(placementOf(back, 'new')!.shelfId, row);
    expect(checkSpace(back, books), isNull);
  });

  group('책장 되돌리기', () {
    final s = PlacementStore.instance;
    Book b(String id, {double h = 150, double t = 28}) => Book(id: id, title: id, dims: BookDims(h, t, 100));
    Set<String> placed() => {for (final p in s.layout!.placements) p.bookId};

    setUp(() {
      s.clearHistory();
      s.books = {for (final id in ['a', 'b', 'c']) id: b(id)};
      s.layout = ensureShelves(const ShelfLayout([], []));
      s.writeLayout = (_, _) async {};
    });
    tearDown(() {
      s.clearHistory();
      s.writeLayout = saveLayout;
      s.layout = null;
      s.books = {};
    });

    test('토스트 되돌리기는 그 책만: 그사이 다른 책을 꽂았으면 다른 책은 그대로다', () async {
      await s.placeOnShelf('a');
      final mark = s.editMark;
      await s.placeOnShelf('b');
      expect(await s.undoShelving('a', out: false, mark: mark), isTrue);
      expect(placed(), {'b'});
      final out = s.editMark; // a를 뺀 뒤
      await s.placeOnShelf('c');
      expect(await s.undoShelving('a', out: true, mark: out), isTrue);
      expect(placed(), {'a', 'b', 'c'});
    });

    test('바로 누르면 마지막 편집을 되돌린다', () async {
      await s.placeOnShelf('a');
      expect(await s.undoShelving('a', out: false, mark: s.editMark), isTrue);
      expect(placed(), isEmpty);
      expect(s.canUndo, isFalse);
    });

    test('한 책을 지워도 앞서 옮긴 것은 되돌릴 수 있다(지운 책은 돌아오지 않는다)', () async {
      await s.placeOnShelf('a');
      await s.placeOnShelf('b');
      await s.placeOnShelf('c');
      await s.forget(['a']);
      expect(s.canUndo, isTrue);
      await s.undo();
      expect(placed(), {'b'});
      await s.undo();
      expect(placed(), isEmpty);
    });

    test('크기를 바꾼 뒤에도 앞서 한 일을 되돌릴 수 있다', () async {
      await s.placeOnShelf('a');
      await s.placeOnShelf('b');
      s.adopt(Library([b('a', t: 40), b('b'), b('c')], s.layout!));
      expect(await s.undo(), isTrue);
      expect(placed(), {'a'});
      expect(checkSpace(s.layout!, s.books), isNull);
    });

    test('다른 기기가 지운 책이 되돌리기 차례에 남아 있어도 다른 책을 지우고 되돌릴 수 있다(널 오류로 멈췄다)', () async {
      await s.placeOnShelf('a');
      await s.placeOnShelf('b');
      await s.placeOnShelf('c');
      // 받기로 a가 사라졌다(배치는 이 기기 것이 더 새롭다)
      s.adopt(Library([b('b'), b('c')], normalize(ShelfLayout(s.layout!.shelves, [for (final p in s.layout!.placements) if (p.bookId != 'a') p], const []))));
      await s.forget(['c']);
      expect(placed(), {'b'});
      expect(await s.undo(), isTrue);
      expect(placed(), {'b'});
    });

    test('앱이 닫은 선반은 되돌리기로 다시 열리지 않는다', () async {
      await s.addShelf();
      final n = s.layout!.shelves.length;
      await s.placeOnShelf('a');
      await s.closeShelvesBeyondLimit(n - 1);
      expect(s.layout!.shelves.length, n - 1);
      expect(s.canUndo, isFalse);
    });

    test('계정을 바꾸면 되돌리기를 비운다', () async {
      await s.placeOnShelf('a');
      s.clearHistory();
      expect(await s.undo(), isFalse);
      expect(placed(), {'a'});
    });
  });
}
