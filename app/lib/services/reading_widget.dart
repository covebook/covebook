// 홈 화면 '읽는 책' 위젯(Android · iOS 17+, 2026-12-02 사용자 시안 '누르면 이런 식으로 … 읽은 시간 … 앱이랑 동기화해서').
// 위젯은 서버와 따로 동기화하지 않는다. 앱이 '읽는 책 · 갈피 · 타이머'를 넘기고(update), 위젯 단추는 앱의 타이머(ReadingStore)를 움직인다:
// 앱 엔진이 떠 있으면 네이티브가 이 채널로 'action'을 보내 여기서 시작 · 멈춤 · 이어 하기를 하고(한 곳에서만 쓴다),
// 앱이 꺼져 있으면 네이티브(ReadingWidgetStore.kt)가 같은 저장(reading-state:v2)을 직접 고친다. 앱이 다시 켜지면 그 값을 읽는다.
// 위젯이 놓여 있으면 시간은 실제 시계로 잰다(위젯이 스스로 흐르는 시계를 보여 주므로 앱이 꺼져 있던 동안도 센다, ReadingStore.wallClock).
// iOS는 위젯이 앱 상자 밖이라 저장을 고치지 못한다: 위젯이 누른 시각을 남기고(rw.pending), 앱이 앞으로 올 때 그 시각으로 따라 한다(takePending).
// 위젯에서 시작한 독서는 분위기 소리를 켜지 않는다(홈 화면에서 갑자기 소리가 나지 않게)
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../app/app_nav.dart';
import '../domain/library.dart';
import '../domain/reading.dart';
import '../store/library_model.dart';
import '../store/reading_store.dart';
import '../store/settings_store.dart';
import 'cover_cache.dart';

const _channel = MethodChannel('app.covebook/reading_widget');

/// 위젯이 넘겨 보는 갈피 수(최근 남긴 것부터)
const readingWidgetMarksMax = 30;

/// 위젯에 넘길 값(시험할 수 있게 순수 함수). cover: 기기에 있는 표지 파일 경로
Map<String, Object?> readingWidgetData(Library lib, {required Active? active, required List<String> listIds, String? cover}) {
  final f = featuredRead(lib, listIds, active);
  final book = f.id == null ? null : lib.books[f.id];
  final ed = book == null ? null : lib.editions[book.editionId];
  final timer = active == null
      ? null
      : {'id': active.id, 'book': active.myBookId, 'running': active.runningSince != null, 'since': active.runningSince, 'acc': active.accumulatedMs};
  if (book == null || ed == null) {
    // 책 없이 재는 중이면 타이머만, 고를 책이 없으면 빈 안내
    return {'v': 1, 'book': null, 'noBook': active != null && active.myBookId == null, 'marks': const <Object>[], 'timer': timer};
  }
  final marks = [for (final m in lib.bookmarks.values) if (m.myBookId == book.id && m.text.trim().isNotEmpty) m]
    ..sort((a, b) => (b.savedAt ?? b.createdAt).compareTo(a.savedAt ?? a.createdAt));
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
    'marks': [
      for (final m in marks.take(readingWidgetMarksMax)) {'id': m.id, 'text': m.text.trim(), 'page': ?m.page},
    ],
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

  /// 놓인 위젯이 있는지(앱을 켤 때 타이머 복구가 묻는다)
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
        if (at != null) rs.toggleAt(m['book'] as String?, m['page'] as num?, at);
      }
    } catch (_) {
      // 위젯이 없는 기기 · 시험
    }
  }

  // 위젯의 '앱으로 이동'으로 열렸으면 그 책의 읽기 탭으로(네이티브가 받아 둔 값을 한 번 꺼낸다)
  Future<void> _takeOpen() async {
    try {
      final target = await _channel.invokeMethod<String>('takeOpen');
      if (target == null) return;
      // 갈피 문장을 누르면 그 책 갈피 목록, 나머지는 읽기 탭(그 책을 맨 앞에)
      if (target.startsWith('marks:') && target.length > 6) return AppNav.instance.goBookmarks(target.substring(6));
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
    final ids = readListIds(lib.lib, day: today(), activeId: active?.myBookId, added: SettingsStore.instance.readList);
    final cover = await _coverOf(lib.lib, featuredRead(lib.lib, ids, active).id);
    final text = jsonEncode(readingWidgetData(lib.lib, active: active, listIds: ids, cover: cover));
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

  // 네이티브(위젯 단추)가 앱 엔진이 떠 있을 때 보내는 타이머 조작
  Future<Object?> _handle(MethodCall call) async {
    if (call.method != 'action') throw MissingPluginException();
    final args = (call.arguments as Map).cast<String, Object?>();
    final rs = ReadingStore.instance;
    await rs.load();
    switch (args['action']) {
      case 'toggle':
        if (rs.active == null) {
          final book = args['book'] as String?;
          rs.start(book, book == null ? null : LibraryModel.instance.lib.books[book]?.currentPage);
        } else if (rs.running) {
          rs.pause();
        } else {
          rs.resume();
        }
        return true;
    }
    throw MissingPluginException();
  }
}
