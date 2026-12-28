// 사용자 설정(기기 로컬, 지금 앱 store/settings-store.ts): 효과음·진동·동작 줄이기·타이머 배경·읽기 탭 목록.
// 소리 크기(volume) · 음소거(muted) · 소리 켬(soundOn)은 2026-12-16부터 쓰지 않는다(타이머는 무음이 기본, 크기는 휴대폰 음량). 저장본에 남은 값은 그대로 둔다
// 저장본(app-settings:v1)을 그대로 읽고 쓴다: 모르는 키도 지우지 않고 함께 다시 저장한다
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../db/kv_store.dart';
import 'account_prefs.dart';

const _key = 'app-settings:v1';

const defaultSettings = <String, Object?>{
  'sound': true,
  'haptics': true,
  'reduceMotion': 'system',
  // 마지막으로 고른 소리 배경(타이머 첫 화면에서 스피커를 누르면 여기로. 처음이면 빗소리)
  'scene': 'rain',
  'readList': <String>[],
  // 글씨체: 'app' 책장한켠 글꼴 | 'system' 휴대폰 기본 글꼴 | 'device' · 'file' 글꼴 파일(fontPath · fontName, app/font_choice.dart)
  'font': 'app',
  // 독서 알림(store/reading_reminder.dart): 켰는지와 시각('HH:MM')
  'reminderOn': false,
  'reminderTime': '21:00',
};

/// 예전에 있던 장면('room' 등)이 남아 있으면 빗소리로
Map<String, Object?> _fixScene(Map<String, Object?> s) =>
    !s.containsKey('scene') || s['scene'] == 'rain' || s['scene'] == 'fire' ? s : {...s, 'scene': 'rain'};

class SettingsStore extends ChangeNotifier {
  SettingsStore._();
  static final instance = SettingsStore._();

  Map<String, Object?> _s = {...defaultSettings};
  bool loaded = false;
  Future<void>? _loading;

  bool get sound => _s['sound'] == true;
  bool get haptics => _s['haptics'] == true;
  String get reduceMotion => _s['reduceMotion'] as String? ?? 'system';
  String get scene => _s['scene'] as String? ?? 'rain';
  List<String> get readList => ((_s['readList'] as List?) ?? const []).cast<String>();

  /// 지금 독서의 타이머 배경과 소리 끔({reading, page, muted}). 읽고 쓰는 곳은 store/timer_scene.dart 하나
  Map<String, Object?>? get timerScene => (_s['timerScene'] as Map?)?.cast<String, Object?>();
  /// 글씨체: 'app' 책장한켠 글꼴 | 'system' 휴대폰 기본 글꼴 | 'device' 휴대폰에 있는 글꼴 파일 | 'file' 넣은 글꼴 파일(fontPath · fontName)
  String get font => switch (_s['font']) { 'system' => 'system', 'device' => 'device', 'file' => 'file', _ => 'app' };
  String? get fontPath => _s['fontPath'] as String?;
  String? get fontName => _s['fontName'] as String?;

  bool get reminderOn => _s['reminderOn'] == true;
  String get reminderTime => switch (_s['reminderTime']) {
        final String t when RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(t) => t,
        _ => '21:00',
      };

  /// '책 없이 읽기' 그림의 파일 이름(store/no_book_photo.dart)
  String? get noBookPhoto => _s['noBookPhoto'] as String?;

  Future<void> load() => _loading ??= () async {
        try {
          final raw = await KvStore.get(_key);
          if (raw != null) _s = {...defaultSettings, ..._fixScene((jsonDecode(raw) as Map).cast<String, Object?>())};
        } catch (_) {
          // 못 읽으면 기본값
        }
        loaded = true;
        notifyListeners();
      }();

  /// 저장할 값 전부(백업)
  Map<String, Object?> get raw => {..._s};

  /// fromAccount: 계정에서 받은 값이거나 로그아웃으로 비우는 것이라 다시 올리지 않는다
  void set(Map<String, Object?> patch, {bool fromAccount = false}) {
    // 읽기 전에 바꾸면 저장본 대신 기본값 위에 덮어써 고른 값이 사라진다: 다 읽은 뒤에 반영한다
    if (!loaded) {
      load().then((_) => set(patch, fromAccount: fromAccount));
      return;
    }
    _s = {..._s, ..._fixScene(patch)};
    notifyListeners();
    // 읽기 탭 목록은 계정에도 저장한다(store/account_prefs). 나머지는 이 폰의 설정이다
    if (patch.containsKey('readList') && !fromAccount) AccountPrefs.instance.mark(readListPref, jsonEncode(readList)).ignore();
    KvStore.set(_key, jsonEncode(_s)).catchError((_) {});
  }
}
