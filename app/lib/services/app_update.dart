// 업데이트 안내(2026-12-25 사용자 '업데이트안내 기능도 만들어줘'): 이 폰의 스토어에 새 버전이 공개됐는지 서버에 묻는다.
//  - 서버는 스토어에 이미 공개된 버전만 준다(server live_versions.go). 심사 중인 버전은 스토어에 가도 받을 수 없다
//  - 개발용 앱(책장한켠 dev)과 서버 없는 빌드는 묻지 않는다: 스토어의 앱이 아니다
//  - 창은 버전마다 한 번(features/home/update_notice.dart). 그 뒤에는 내 정보 › 앱 정보에서만 보인다
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../app/app_env.dart' show devBuild;
import '../db/kv_store.dart';
import 'sync.dart' show api, syncBase;

const _shownKey = 'update-shown:v1';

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
  AppUpdate({this.fetch = _fetch, this.current = _current, this.now = DateTime.now});
  static final instance = AppUpdate();

  final Future<String> Function() fetch;
  final Future<String> Function() current;
  final DateTime Function() now;

  /// 스토어에 나온 새 버전(없으면 null)
  String? version;
  DateTime? _asked;

  static Future<String> _current() async => (await PackageInfo.fromPlatform()).version;

  static Future<String> _fetch() async {
    if (devBuild || syncBase.isEmpty) return '';
    final r = await api('GET', '/app/version?platform=${Platform.isIOS ? 'ios' : 'android'}', null);
    return r is Map && r['version'] is String ? r['version'] as String : '';
  }

  /// 새 버전이 있는지 묻는다(여섯 시간에 한 번까지). 못 물으면 다음에 다시
  Future<void> check() async {
    final t = now();
    if (_asked != null && t.difference(_asked!) < const Duration(hours: 6)) return;
    _asked = t;
    try {
      final latest = await fetch();
      final next = isNewer(latest, await current()) ? latest : null;
      // 서버가 막 켜져 아직 버전을 모르면 빈 글이다: 다음에 다시 묻는다
      if (latest.isEmpty) _asked = null;
      if (next == version) return;
      version = next;
      notifyListeners();
    } catch (_) {
      _asked = null;
    }
  }

  /// 아직 창으로 알리지 않은 새 버전
  Future<String?> due() async {
    final v = version;
    return v == null || await KvStore.get(_shownKey) == v ? null : v;
  }

  Future<void> markShown(String v) => KvStore.set(_shownKey, v);
}
