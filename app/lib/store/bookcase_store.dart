// 연도 책장 저장소(지금 앱 store/bookcase-store.ts): 남긴 연도 책장 목록과, 해가 바뀌면 그해 책장을 남기는 일(규칙은 domain/bookcase).
// 확인하는 때: 앱 시작, 앱으로 돌아올 때, 앱을 켜 둔 채 새해 자정이 지날 때
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../db/kv_store.dart';
import '../db/library_write.dart' show localDataChanged, nowIso;
import '../domain/bookcase.dart';
import '../domain/sample_cleanup.dart' show isSampleBookId;
import '../domain/layout.dart' show ShelfLayout;
import '../domain/library.dart' show Library;
import 'library_model.dart';
import 'library_store.dart' show layoutChangedAt, loadLayout, readBookcases, writeBookcase;

/// 서버에서 서재 전체를 처음부터 받는 중(services/sync가 쓰고 지운다). 그동안 연도 책장을 남기지 않는다(반쯤 받은 서재로 한 해를 고정하지 않게)
const pullAllKey = 'sync-pulling-all:v1';

// 손대지 않은 지금 앱 예시 책(지금 앱 home-reference checkSampleBooks): 연도 책장에 남기지 않는다
const _sampleSource = '시안 예시';

Set<String> _pureSamples(Library lib) {
  final touched = {for (final r in lib.rounds.values) r.myBookId, for (final s in lib.sessions.values) ?s.myBookId, for (final m in lib.bookmarks.values) m.myBookId};
  final out = <String>{};
  for (final b in lib.books.values) {
    if (!isSampleBookId(b.id)) continue;
    final e = lib.editions[b.editionId];
    if (e == null || e.sourceName != _sampleSource) continue;
    final bd = b.bindingId == null ? null : lib.bindings[b.bindingId];
    final changed = b.updatedAt != b.createdAt ||
        e.updatedAt != e.createdAt ||
        (bd != null && bd.updatedAt != bd.createdAt) ||
        b.status.name != 'want' ||
        (b.rating != null && b.rating != 0) ||
        (b.note != null && b.note!.isNotEmpty) ||
        (b.currentPage != null && b.currentPage != 0) ||
        touched.contains(b.id) ||
        lib.books.values.any((o) => o.id != b.id && o.editionId == b.editionId);
    if (!changed) out.add(b.id);
  }
  return out;
}

class BookcaseStore extends ChangeNotifier with WidgetsBindingObserver {
  BookcaseStore._();
  static final instance = BookcaseStore._();

  List<Bookcase> bookcases = const [];
  bool loaded = false;

  /// 동기화가 도는 동안은 확인하지 않는다(받는 도중의 서재로 남기지 않게)
  bool syncBusy = false;
  Future<int?>? _checking;
  Timer? _timer;
  bool _watching = false;

  Future<void> load() async {
    bookcases = await readBookcases();
    loaded = true;
    notifyListeners();
  }

  /// 지난해 책장을 남기기 전에 서버의 가장 최근 모습부터 받는 일(services/sync가 건다: 12월에 다른 기기에서 정리한 책장이 빠지지 않게).
  /// true를 돌려주면 받은 뒤 남기는 일까지 그쪽이 했다([checkYear] afterPull)
  Future<bool> Function()? pullFirst;

  /// 해가 바뀌었으면 그해 책장을 남긴다. 남긴 해(없으면 null). 동시에 부르면 한 번만 한다. afterPull: 동기화가 서버 것을 다 받고 부른다
  Future<int?> checkYear({DateTime? now, bool afterPull = false}) =>
      afterPull ? _check(now ?? DateTime.now(), true) : _checking ??= _check(now ?? DateTime.now(), false).whenComplete(() => _checking = null);

  /// 아직 남기지 않은 지난해. 이게 남아 있는 동안은 책장을 앱이 스스로 줄이지 않는다(place_books enforceShelfLimit)
  Future<int?> dueYear([DateTime? now]) async {
    final model = LibraryModel.instance;
    await model.load();
    if (!loaded) await load();
    return yearToArchive(model.lib, await layoutChangedAt(), [for (final c in bookcases) c.year], now ?? DateTime.now(), _pureSamples(model.lib));
  }

  /// 그해 책장(없으면 null)
  Bookcase? of(int year) => bookcases.where((c) => c.year == year).firstOrNull;

  /// 지금 고칠 수 있는 지난해 책장(1월 1일 ~ 7일, domain bookcaseEditable)
  Bookcase? editable([DateTime? now]) => bookcases.where((c) => bookcaseEditable(c.year, now ?? DateTime.now())).firstOrNull;

  /// 고친 배치를 그해 책장에 저장한다(지난해 책장 고치기, store/year_edit)
  Future<void> saveYear(int year, ShelfLayout next) async {
    final c = of(year);
    if (c == null) throw StateError('$year년 책장을 찾지 못했어요');
    final model = LibraryModel.instance;
    await model.load();
    final r = relayBookcase(c, next, model.lib, nowIso());
    if (r.bindings.isNotEmpty) await model.commitLib(model.lib.copy(bindings: {...model.lib.bindings, for (final b in r.bindings) b.id: b}));
    await _put(r.bookcase);
  }

  Future<void> _put(Bookcase c) async {
    await writeBookcase(c);
    bookcases = [...bookcases.where((x) => x.year != c.year), c]..sort((a, b) => a.year - b.year);
    notifyListeners();
    localDataChanged.value++;
  }

  /// 그해 책장으로 볼 서재(그때 값 · 그해까지의 기록, domain bookcaseLibrary). 그해 책장이 없으면 null
  Library? view(int year) {
    final c = of(year);
    return c == null ? null : bookcaseLibrary(LibraryModel.instance.lib, c);
  }

  /// 새해에 뒤늦게 적은 지난해 완독을 그해 책장에 옮기고, 옛 앱이 남겨 비어 있는 책 메모 · 태그를 채운다
  Future<void> _catchUp(DateTime now) async {
    final c = editable(now);
    final books = c == null ? null : lateFinishes(c, LibraryModel.instance.lib);
    if (c != null && books != null) await _put(c.edited(nowIso(), books: books));
    for (final old in [...bookcases]) {
      final filled = fillNotes(old, LibraryModel.instance.lib);
      if (filled != null) await _put(filled);
    }
  }

  Future<int?> _check(DateTime now, bool afterPull) async {
    if ((syncBusy && !afterPull) || await KvStore.get(pullAllKey) != null) return null;
    final year = await dueYear(now);
    if (year == null) {
      await _catchUp(now);
      return null;
    }
    if (!afterPull && await (pullFirst?.call() ?? Future.value(false))) return bookcases.any((c) => c.year == year) ? year : null;
    return _keep(year, now);
  }

  /// 지금 서재·배치를 그해 책장으로 남긴다. 장정 복사본은 서재 항목으로 저장한다(동기화로 올라간다). 그해가 지난 뒤 추가한 책은 뺀다
  Future<int?> _keep(int year, DateTime now, {bool all = false}) async {
    final model = LibraryModel.instance;
    final full = model.lib;
    final skip = {..._pureSamples(full), if (!all) for (final b in full.books.values) if (addedAfter(b, year)) b.id};
    final r = snapshotBookcase(full, await loadLayout(), year, now.toUtc().toIso8601String(), skip);
    if (r.bookcase.books.isEmpty) return null;
    // 배치를 읽는 사이 바뀐 서재에 얹는다(앞에 잡아 둔 서재로 저장하면 그사이 넣은 책 · 기록이 지워진다, 2026-12-17 QA)
    await model.commitLib(model.lib.copy(bindings: {...model.lib.bindings, for (final b in r.bindings) b.id: b}));
    await _put(r.bookcase);
    // ignore: avoid_print
    print('[bookcase] $year년 책장을 남겼어요(${r.bookcase.books.length}권, 선반 ${r.bookcase.layout.shelves.length})');
    return year;
  }

  /// 시험용(QA_SEED_YEAR로 빌드했을 때만): 지금 책장을 지난 해 책장으로 남긴다. 그해 책장이 있으면 그대로 둔다
  Future<int?> seedYear(int year) async {
    await LibraryModel.instance.load();
    if (!loaded) await load();
    if (bookcases.any((c) => c.year == year)) return null;
    return _keep(year, DateTime.now(), all: true);
  }

  /// 앱으로 돌아올 때와 새해 자정에 확인한다
  void watch() {
    if (_watching) return;
    _watching = true;
    WidgetsBinding.instance.addObserver(this);
    _arm();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    checkYear().catchError((Object e) {
      // ignore: avoid_print
      print('연도 책장 확인 실패 $e');
      return null;
    });
    _arm();
  }

  // 앱을 켜 둔 채 새해가 되면 자정 직후에 한 번 확인한다(하루 안으로 남았을 때만 예약)
  void _arm() {
    _timer?.cancel();
    _timer = null;
    final now = DateTime.now();
    final left = DateTime(now.year + 1).difference(now);
    if (left > const Duration(hours: 24)) return;
    _timer = Timer(left + const Duration(seconds: 5), () {
      _timer = null;
      checkYear().catchError((_) => null).whenComplete(_arm);
    });
  }
}
