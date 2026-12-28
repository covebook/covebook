// 업데이트 안내(2026-12-25 사용자 '업데이트안내 기능도 만들어줘'): 이 폰의 스토어에 새 버전이 공개됐는지 서버에 묻는다.
//  - 서버는 스토어에 이미 공개된 버전만 준다(server live_versions.go). 심사 중인 버전은 스토어에 가도 받을 수 없다
//  - 개발용 앱(책장한켠 dev)과 서버 없는 빌드는 묻지 않는다: 스토어의 앱이 아니다
//  - 세 단계(2026-12-25 사용자 '업데이트도 강제성 있이 없이 권유 이런것도 있지않나'). 권유 · 강제할 버전은 관리자 화면에서 정한다(server app_update.go)
//    안내: 새 버전마다 한 번 · 권유: 일주일 간격으로 세 번까지 · 강제: 업데이트해야 쓸 수 있다
//  - 강제는 서버가 방금 그렇다고 답했을 때만 한다. 닿지 않으면 막지 않는다(인터넷이 없으면 업데이트도 받을 수 없다)
//  - 그 뒤에는 내 정보 › 앱 정보에서만 보인다
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../app/app_env.dart' show devBuild;
import '../db/kv_store.dart';
import 'sync.dart' show api, syncBase;

const _shownKey = 'update-shown:v1';
const _askedKey = 'update-asked:v1';

/// 권유 창을 다시 띄우기까지와 한 버전에 띄우는 횟수
const recommendGap = Duration(days: 7);
const recommendMax = 3;

enum UpdateLevel { none, notice, recommend, force }

/// 서버의 답: 스토어에 공개된 버전, 이보다 옛 앱에 강제 · 권유할 버전(없으면 빈 글), 운영자가 적은 까닭
typedef UpdateInfo = ({String version, String min, String recommend, String message});

UpdateInfo updateInfoOf(Object? r) {
  String s(String k) => r is Map && r[k] is String ? (r[k] as String).trim() : '';
  return (version: s('version'), min: s('minVersion'), recommend: s('recommendVersion'), message: s('message'));
}

/// [current]인 앱이 할 일. 스토어에 받을 새 버전이 없으면 언제나 none(받을 수 없는 것을 시키지 않는다)
UpdateLevel updateLevel(UpdateInfo info, String current) {
  if (!isNewer(info.version, current)) return UpdateLevel.none;
  if (isNewer(info.min, current) && !isNewer(info.min, info.version)) return UpdateLevel.force;
  if (isNewer(info.recommend, current) && !isNewer(info.recommend, info.version)) return UpdateLevel.recommend;
  return UpdateLevel.notice;
}

/// 스토어의 이 앱 주소
String get storeUrl => Platform.isIOS ? 'https://apps.apple.com/kr/app/id6835054912' : 'https://play.google.com/store/apps/details?id=app.covebook';

/// [latest]가 [current]보다 새 버전인지. '0.2.10'은 '0.2.9'보다 새것이다. 버전 글이 아니면 새것으로 치지 않는다
bool isNewer(String latest, String current) {
  List<int>? parts(String v) {
    final m = RegExp(r'^(\d+)\.(\d+)\.(\d+)$').firstMatch(v.trim());
    return m == null ? null : [for (var i = 1; i <= 3; i++) int.parse(m[i]!)];
  }

  final a = parts(latest), b = parts(current);
  if (a == null || b == null) return false;
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return false;
}

class AppUpdate extends ChangeNotifier {
  AppUpdate({this.fetch = _fetch, this.current = _current, this.now = DateTime.now, this.read = KvStore.get, this.write = KvStore.set});
  static final instance = AppUpdate();

  final Future<UpdateInfo> Function() fetch;
  final Future<String> Function() current;
  final DateTime Function() now;
  final Future<String?> Function(String key) read;
  final Future<void> Function(String key, String value) write;

  /// 스토어에 나온 새 버전(없으면 null)
  String? version;
  UpdateLevel level = UpdateLevel.none;

  /// 운영자가 적은 까닭(없으면 빈 글)
  String message = '';
  String _recommend = '';
  DateTime? _asked;

  static Future<String> _current() async => (await PackageInfo.fromPlatform()).version;

  static Future<UpdateInfo> _fetch() async {
    if (devBuild || syncBase.isEmpty) return updateInfoOf(null);
    return updateInfoOf(await api('GET', '/app/version?platform=${Platform.isIOS ? 'ios' : 'android'}', null));
  }

  /// 새 버전이 있는지 묻는다(여섯 시간에 한 번까지). 못 물으면 다음에 다시. 막아 둔 동안은 부를 때마다 묻는다(운영자가 풀면 바로 열리게)
  Future<void> check() async {
    final t = now();
    if (level != UpdateLevel.force && _asked != null && t.difference(_asked!) < const Duration(hours: 6)) return;
    _asked = t;
    try {
      final info = await fetch();
      final next = updateLevel(info, await current());
      // 서버가 막 켜져 아직 버전을 모르면 빈 글이다: 다음에 다시 묻는다
      if (info.version.isEmpty) _asked = null;
      final v = next == UpdateLevel.none ? null : info.version;
      if (v == version && next == level && info.message == message && info.recommend == _recommend) return;
      version = v;
      level = next;
      message = info.message;
      _recommend = info.recommend;
      notifyListeners();
    } catch (_) {
      _asked = null;
      // 막아 둔 채로 인터넷이 끊기면 연다
      if (level == UpdateLevel.force) {
        level = UpdateLevel.notice;
        notifyListeners();
      }
    }
  }

  /// 지금 창을 띄울 새 버전. 안내는 버전마다 한 번, 권유는 [recommendGap]마다 [recommendMax]번까지. 강제는 창이 아니라 화면이다
  Future<String?> due() async {
    final v = version;
    if (v == null) return null;
    switch (level) {
      case UpdateLevel.notice:
        return await read(_shownKey) == v ? null : v;
      case UpdateLevel.recommend:
        final (count, at) = await _askedBefore();
        return count >= recommendMax || at != null && now().difference(at) < recommendGap ? null : v;
      case UpdateLevel.none || UpdateLevel.force:
        return null;
    }
  }

  /// 이 권유 버전으로 띄운 횟수와 마지막 때
  Future<(int, DateTime?)> _askedBefore() async {
    final p = (await read(_askedKey))?.split('|');
    if (p == null || p.length != 3 || p[0] != _recommend) return (0, null);
    final ms = int.tryParse(p[2]);
    return (int.tryParse(p[1]) ?? 0, ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms));
  }

  Future<void> markShown(String v) async {
    if (level == UpdateLevel.recommend) {
      final (count, _) = await _askedBefore();
      await write(_askedKey, '$_recommend|${count + 1}|${now().millisecondsSinceEpoch}');
    }
    // 권유한 버전을 안내로 또 알리지 않는다
    await write(_shownKey, v);
  }
}
