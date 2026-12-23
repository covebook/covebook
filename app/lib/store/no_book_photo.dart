// '책 없이 읽기'의 그림: 2026-12-16 ~ 12-23에 사용자가 넣어 둔 사진 한 장. 앱 어디서나 책 없이 읽은 기록의 표지 자리에 보인다(타이머 · 통계 · 무음 알림).
// 읽기 탭에서 '책 없이 읽기'를 빼면서(2026-12-23 사용자) 새로 넣는 곳은 없앴다. 이 기기에만 있고 로그아웃하면 지운다.
// 설정에는 파일 이름만 둔다: 아이폰은 앱을 올릴 때마다 앱 폴더 주소가 바뀌어 전체 주소로 두면 사라진다
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

import 'files.dart';
import 'settings_store.dart';

class NoBookPhoto extends ChangeNotifier {
  NoBookPhoto._();
  static final instance = NoBookPhoto._();

  static const _key = 'noBookPhoto';

  File? _file;

  /// 넣은 사진(없으면 null)
  File? get file => _file;

  /// 타이머 · 알림에 넘기는 주소
  String? get uri => _file == null ? null : Uri.file(_file!.path).toString();

  /// 저장본의 이름으로 파일을 찾는다(앱을 켤 때 한 번)
  Future<void> load() async {
    final s = SettingsStore.instance;
    await s.load();
    final name = s.noBookPhoto;
    if (name == null) return;
    try {
      final f = File('${(await imageDir()).path}/$name');
      if (!f.existsSync()) return;
      _file = f;
      notifyListeners();
    } catch (e) {
      debugPrint('[no-book-photo] $e');
    }
  }

  Future<void> remove() async {
    final old = _file;
    _file = null;
    SettingsStore.instance.set({_key: null});
    notifyListeners();
    await _delete(old);
  }

  static Future<void> _delete(File? f) async {
    try {
      if (f != null && f.existsSync()) await f.delete();
    } catch (_) {
      // 못 지운 사진 한 장은 남아도 된다(로그아웃하면 사진 폴더째 지운다)
    }
  }
}
