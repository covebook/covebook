// 홈 화면 '읽는 책' 위젯(2026-12-02 사용자 시안 '누르면 이런 식으로 … 읽은 시간 … 앱이랑 동기화해서').
// Android: 책장 위젯에서 책을 누르면 그 위젯이 그 책의 읽기 화면으로 바뀐다(2026-12-03 사용자 '기존 위젯에서 책 클릭하면 그게 뜨는 거야').
// 그래서 위젯 칸에 있는 책마다 제목 · 지은이 · 표지 · 갈피를 넘긴다(shelfReadingData). 따로 놓는 '읽는 책' 위젯은 없앴다.
// iOS 17+: 책장 위젯이 없어 따로 놓는 '읽는 책' 위젯 그대로(읽기 탭 '최근 읽던 책' 한 권, readingWidgetData).
// 위젯은 서버와 따로 동기화하지 않는다. 앱이 '읽는 책 · 갈피 · 타이머'를 넘기고(update), 위젯 단추는 앱의 타이머(ReadingStore)를 움직인다:
// 앱 엔진이 떠 있으면 네이티브가 이 채널로 'action'을 보내 여기서 시작 · 멈춤 · 이어 하기를 하고(한 곳에서만 쓴다),
// 앱이 꺼져 있으면 네이티브(ReadingWidgetStore.kt)가 같은 저장(reading-state:v2)을 직접 고친다. 앱이 다시 켜지면 그 값을 읽는다.
// 위젯이 놓여 있으면 시간은 실제 시계로 잰다(위젯이 스스로 흐르는 시계를 보여 주므로 앱이 꺼져 있던 동안도 센다, ReadingStore.wallClock).
// iOS는 위젯이 앱 상자 밖이라 저장을 고치지 못한다: 위젯이 누른 시각을 남기고(rw.pending), 앱이 앞으로 올 때 그 시각으로 따라 한다(takePending).
// 위젯에서 시작한 독서는 분위기 소리를 켜지 않는다(홈 화면에서 갑자기 소리가 나지 않게). Android는 재는 동안 위젯의 스피커로 켜고 끈다
// (2026-12-17 사용자 '위젯에 소리 아이콘도 … 무슨 소린지도'). 누를 때마다 꺼짐 → 빗소리 → 벽난로 → 꺼짐(2026-12-18 사용자
// '한 번 더 누르면 난로 … 한 번 더 누르면 꺼지게'): 차례(all)를 넘겨 위젯이 다음 소리를 정하고, 앱은 그 소리로 맞춘다(빠르게 눌러도 어긋나지 않는다). 앱이 꺼져 있으면 소리를 낼 곳이 없어 앱이 열리며 켜진다('sound:책 id')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../app/app_nav.dart';
import '../domain/library.dart';
import '../domain/reading.dart';
import '../store/finish_reading.dart' show widgetToggle;
import '../store/library_model.dart';
import '../store/reading_store.dart';
import '../store/settings_store.dart';
import '../store/timer_scene.dart';
import 'ambient.dart';
import 'cover_cache.dart';
import 'shelf_widget.dart' show shelfWidgetBookIds;

const _channel = MethodChannel('app.covebook/reading_widget');

/// 위젯이 넘겨 보는 갈피 수(최근 남긴 것부터)
const readingWidgetMarksMax = 30;

/// 책장 위젯 읽기 화면이 책마다 넘겨 보는 갈피 수(칸에 책이 많아 한 권에 30개는 넘기지 않는다)
const shelfReadingMarksMax = 20;

List<Map<String, Object?>> _marksOf(Library lib, String bookId, int max) {
  final marks = [for (final m in lib.bookmarks.values) if (m.myBookId == bookId && m.text.trim().isNotEmpty) m]
    ..sort((a, b) => (b.savedAt ?? b.createdAt).compareTo(a.savedAt ?? a.createdAt));
  return [for (final m in marks.take(max)) {'id': m.id, 'text': m.text.trim(), 'page': ?m.page}];
}

Map<String, Object?>? _timerOf(Active? active) => active == null
    ? null
    : {'id': active.id, 'book': active.myBookId, 'running': active.runningSince != null, 'since': active.runningSince, 'acc': active.accumulatedMs};

/// Android 책장 위젯 읽기 화면에 넘길 값(시험할 수 있게 순수 함수): 위젯 칸에 있는 책(ids)마다 제목 · 지은이 · 쪽 · 표지 · 갈피, 진행 중 독서 하나.
/// sound: 지금 나는 소리의 id(꺼져 있으면 now: null)와, 위젯의 스피커가 도는 소리 차례. canStart: 완독한 책은 위젯에서 바로 재지 않는다(다시 읽기를 물어야 해서 앱을 연다). 다른 책을 재는 중인지는 위젯이 timer로 가린다
Map<String, Object?> shelfReadingData(
  Library lib, {
  required Active? active,
  required List<String> ids,
  Map<String, String> covers = const {},
  ({String? now})? sound,
}) {
  final books = <String, Object?>{};
  for (final id in ids) {
    final book = lib.books[id];
    final ed = book == null ? null : lib.editions[book.editionId];
    if (book == null || ed == null || books.containsKey(id)) continue;
    books[id] = {
      'title': ed.title,
      'author': ed.authors.isEmpty ? '' : ed.authors.first,
      'page': ?book.currentPage,
      'canStart': active?.myBookId == id || book.status != ReadStatus.read,
      'cover': ?covers[id],
      'marks': _marksOf(lib, id, shelfReadingMarksMax),
    };
  }
  final timer = _timerOf(active);
  if (timer != null && sound != null) {
    timer['sound'] = {
      'now': sound.now,
      'all': [for (final s in scenes) {'id': s.id, 'name': sceneShortName(s.id)}],
    };
  }
  return {'v': 2, 'books': books, 'timer': timer};
}

/// 위젯에 넘길 값(시험할 수 있게 순수 함수). cover: 기기에 있는 표지 파일 경로
Map<String, Object?> readingWidgetData(Library lib, {required Active? active, required List<String> listIds, String? cover}) {
  final f = featuredRead(lib, listIds, active);
  final book = f.id == null ? null : lib.books[f.id];
  final ed = book == null ? null : lib.editions[book.editionId];
  final timer = _timerOf(active);
  if (book == null || ed == null) {
    // 책 없이 재는 중이면 타이머만, 고를 책이 없으면 빈 안내
    return {'v': 1, 'book': null, 'noBook': active != null && active.myBookId == null, 'marks': const <Object>[], 'timer': timer};
  }
  return {
    'v': 1,
    'book': {
      'id': book.id,
      'title': ed.title,
      'author': ed.authors.isEmpty ? '' : ed.authors.first,
      'page': ?book.currentPage,
      // 완독한 책은 위젯에서 바로 재지 않는다(다시 읽기를 물어야 해서 앱을 연다, start_book confirmReread)
      'canStart': active != null || book.status != ReadStatus.read,
    },
    'cover': ?cover,
    'noBook': false,
    'marks': _marksOf(lib, book.id, readingWidgetMarksMax),
    'timer': timer,
  };
}

class ReadingWidget with WidgetsBindingObserver {
  ReadingWidget._();
  static final instance = ReadingWidget._();

  bool _started = false;
  Timer? _debounce;
  String _sent = '';
  final _asked = <String>{};

  static bool get _android => Platform.isAndroid || Platform.isIOS;

  /// 놓인 위젯이 있는지(앱을 켤 때 타이머 복구가 묻는다. Android는 책장 위젯 수)
  static Future<bool> installed() async {
    if (!_android) return false;
    return ((await _channel.invokeMethod<int>('count')) ?? 0) > 0;
  }

  /// 앱을 켤 때 한 번: 서재 · 타이머 · 읽기 목록이 바뀌면 위젯을 다시 그린다. 위젯의 '앱으로 이동'으로 열렸으면 읽기 탭(갈피 문장은 그 책 갈피)으로
  void start() {
    if (_started || !_android) return;
    _started = true;
    _channel.setMethodCallHandler(_handle);
    LibraryModel.instance.addListener(_schedule);
    ReadingStore.instance.addListener(_schedule);
    SettingsStore.instance.addListener(_schedule);
    Ambient.instance.addListener(_schedule);
    shelfWidgetBookIds.addListener(_schedule);
    WidgetsBinding.instance.addObserver(this);
    _schedule();
    WidgetsBinding.instance.addPostFrameCallback((_) => _resumed());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _resumed();
  }

  Future<void> _resumed() async {
    await _takePending();
    await _takeOpen();
  }

  // iOS: 앱이 꺼져 있거나 뒤에 있는 동안 위젯에서 누른 재생 · 멈춤을 누른 차례 · 시각대로 따라 한다
  Future<void> _takePending() async {
    if (!Platform.isIOS) return;
    try {
      final list = await _channel.invokeMethod<List<Object?>>('takePending');
      if (list == null || list.isEmpty) return;
      final rs = ReadingStore.instance;
      await rs.load();
      for (final x in list) {
        final m = (x! as Map).cast<String, Object?>();
        final at = m['at'] as num?;
        if (at != null) await widgetToggle(book: m['book'] as String?, page: m['page'] as num?, at: at, run: m['run'] as bool?);
      }
    } catch (_) {
      // 위젯이 없는 기기 · 시험
    }
  }

  // 위젯의 '앱으로 이동'으로 열렸으면 그 책의 읽기 탭으로, 잠긴 위젯으로 열렸으면 스토어로(네이티브가 받아 둔 값을 한 번 꺼낸다)
  Future<void> _takeOpen() async {
    try {
      final target = await _channel.invokeMethod<String>('takeOpen');
      if (target == null) return;
      // 잠긴 투명 책장 위젯(ShelfWidgetProvider OPEN_STORE)
      if (target == 'store:') return AppNav.instance.goStore();
      // 갈피 문장을 누르면 그 책 갈피 목록, 나머지는 읽기 탭(그 책을 맨 앞에)
      if (target.startsWith('marks:') && target.length > 6) return AppNav.instance.goBookmarks(target.substring(6));
      // 다른 책을 재는 중이거나 완독한 책의 ▶: 앱에서 누른 것과 같게 시작한다(책 바꾸기 · 다시 읽기 묻기, 2026-12-17 QA: 앱만 열리고 시작하지 않았다)
      if (target.startsWith('play:') && target.length > 5) {
        AppNav.instance.readBook = target.substring(5);
        AppNav.instance.readBegin = true;
        return AppNav.instance.goTab(AppTab.read);
      }
      // 앱이 꺼져 있을 때 누른 위젯의 스피커: 소리를 켜고 그 배경이 보이는 타이머 화면으로
      if (target.startsWith('sound:')) return AppNav.instance.goSceneWithSound();
      if (target.isNotEmpty && !target.startsWith('marks:')) AppNav.instance.readBook = target;
      AppNav.instance.goTab(AppTab.read);
    } catch (_) {
      // 위젯이 없는 기기 · 시험
    }
  }

  void _schedule() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () => unawaited(_push()));
  }

  Future<void> _push() async {
    final lib = LibraryModel.instance;
    final rs = ReadingStore.instance;
    if (!lib.loaded || !rs.loaded) return;
    final active = rs.active;
    final String text;
    if (Platform.isAndroid) {
      var ids = shelfWidgetBookIds.value;
      // 이번에 켠 앱이 아직 위젯 칸을 넘기지 않았으면 위젯에 남아 있는 칸의 책들로(빈 목록을 넘기면 위젯의 책 누르기가 앱 열기로 바뀐다)
      if (ids.isEmpty) {
        try {
          ids = (await _channel.invokeListMethod<String>('bookIds')) ?? const [];
        } catch (_) {
          // 위젯이 없는 기기 · 시험
        }
      }
      final covers = <String, String>{};
      for (final id in ids) {
        final c = await _coverOf(lib.lib, id);
        if (c != null) covers[id] = c;
      }
      text = jsonEncode(shelfReadingData(lib.lib, active: active, ids: ids, covers: covers, sound: (now: timerSoundNow)));
    } else {
      final ids = readListIds(lib.lib, day: today(), activeId: active?.myBookId, added: SettingsStore.instance.readList);
      final cover = await _coverOf(lib.lib, featuredRead(lib.lib, ids, active).id);
      text = jsonEncode(readingWidgetData(lib.lib, active: active, listIds: ids, cover: cover));
    }
    if (text == _sent) return;
    try {
      await _channel.invokeMethod<int>('update', text);
      _sent = text;
    } catch (_) {
      // 다음 변경 때 다시
    }
  }

  // 표지 파일: 직접 찍은 표지는 그 파일, 주소 표지는 받아 둔 파일(없으면 받은 뒤 다시 넘긴다)
  Future<String?> _coverOf(Library lib, String? bookId) async {
    final b = bookId == null ? null : lib.books[bookId];
    final uri = b == null ? null : lib.editions[b.editionId]?.coverUri;
    if (uri == null || uri.isEmpty) return null;
    if (!uri.startsWith(RegExp(r'https?://', caseSensitive: false))) {
      final path = uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri;
      return File(path).existsSync() ? path : null;
    }
    final f = await coverFileOf(uri);
    if (f != null) return f.path;
    if (_asked.add(uri)) loadCover(uri).then((_) => _schedule(), onError: (Object _) {});
    return null;
  }

  // 위젯의 스피커: 위젯이 고른 다음 소리로(null이면 끈다). 타이머 화면 배경도 따라 바뀐다
  Future<void> _sound(String? scene) async {
    await ReadingStore.instance.load();
    await SettingsStore.instance.load();
    setTimerSound(scene);
    // 위젯은 먼저 바꿔 그려 두었다: 켜지 못했으면 넘길 값이 앞과 같아도 다시 넘겨 바로잡는다
    _sent = '';
    _schedule();
  }

  // 네이티브(위젯 단추)가 앱 엔진이 떠 있을 때 보내는 타이머 조작
  Future<Object?> _handle(MethodCall call) async {
    if (call.method != 'action') throw MissingPluginException();
    final args = (call.arguments as Map).cast<String, Object?>();
    final rs = ReadingStore.instance;
    await rs.load();
    switch (args['action']) {
      case 'toggle':
        final book = args['book'] as String?;
        await widgetToggle(book: book, page: book == null ? null : LibraryModel.instance.lib.books[book]?.currentPage);
        return true;
      case 'sound':
        await _sound(args['scene'] as String?);
        return true;
    }
    throw MissingPluginException();
  }
}
