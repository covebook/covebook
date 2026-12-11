// 화면별 이용 기록: 어느 화면을 열었는지만 모아 서버에 보낸다(POST /events, 서버 events.go).
// - 보내는 것: 화면 이름('/book', 'tab/books')과 몇 초 전인지. 책 · 글 · 검색어 같은 내용은 보내지 않는다
// - 이름은 아래 모양만 통과한다(서버도 같은 모양만 받는다). 화면 이름에 다른 글이 섞여도 나가지 않는다
// - 로그인해 서버 계정이 있을 때만 보낸다. 못 보내면 버린다(다시 보내려고 쌓아 두지 않는다)
// - 처리방침 '이용 기록' 항목에 적혀 있다. 여기서 보내는 것을 늘리면 그 글도 같이 고친다
import 'dart:async';

import 'package:flutter/widgets.dart';

import '../db/kv_store.dart';
import 'error_log.dart';
import 'sync.dart';

final _screenName = RegExp(r'^(/[a-z]{1,16}){1,4}$|^tab/[a-z]{1,16}$');

/// 화면 이름이 기록할 모양인지(시험에서도 본다)
bool usageNameOk(String? name) => name != null && _screenName.hasMatch(name);

class UsageLog with WidgetsBindingObserver {
  UsageLog._();
  static final instance = UsageLog._();

  final _queue = <(String, DateTime)>[];
  Timer? _timer;
  bool _watching = false, _sending = false;

  /// 화면 하나를 열었다
  void screen(String? name) {
    if (syncBase.isEmpty || !usageNameOk(name)) return; // 서버 없는 빌드(시험 포함)는 아무것도 하지 않는다
    if (!_watching) {
      _watching = true;
      WidgetsBinding.instance.addObserver(this);
    }
    if (_queue.length >= 200) _queue.removeAt(0);
    _queue.add((name!, DateTime.now()));
    if (_queue.length >= 20) {
      flush();
    } else {
      _timer ??= Timer(const Duration(seconds: 30), flush);
    }
  }

  // 앱을 내릴 때 남은 것을 보낸다
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) flush();
  }

  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    if (_sending || _queue.isEmpty) return;
    _sending = true;
    final batch = _queue.take(50).toList();
    _queue.removeRange(0, batch.length);
    try {
      // 서버 계정이 이미 있을 때만(여기서 계정을 새로 만들지 않는다)
      final token = await KvStore.get(syncTokenKey);
      if (token != null && SyncService.instance.loggedIn && !SyncService.instance.paused) {
        final now = DateTime.now();
        await api('POST', '/events', token, {
          'events': [for (final (name, at) in batch) {'name': name, 'agoSec': now.difference(at).inSeconds.clamp(0, 86400)}],
        });
      }
    } catch (_) {
      // 못 보낸 기록은 버린다
    } finally {
      _sending = false;
      if (_queue.isNotEmpty) _timer ??= Timer(const Duration(seconds: 30), flush);
    }
  }
}

/// 화면(PageRoute)이 열릴 때 그 이름을 기록한다. 시트 · 확인창은 세지 않는다
class UsageObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute) {
      UsageLog.instance.screen(route.settings.name);
      ErrorLog.instance.screen = route.settings.name ?? '';
    }
  }

  // 화면을 닫으면 그 아래 화면이 지금 화면이다(오류가 어느 화면에서 났는지 보려고 둔다. 이용 기록에는 세지 않는다)
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute && previousRoute is PageRoute) ErrorLog.instance.screen = previousRoute.settings.name ?? '';
  }

  // pushReplacement로 연 화면(책 추가 · 갈피 저장 · 감상 저장 직후의 화면)은 didPush가 아니라 여기로 온다
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute is PageRoute) {
      UsageLog.instance.screen(newRoute.settings.name);
      ErrorLog.instance.screen = newRoute.settings.name ?? '';
    }
  }
}
