// 계정에서 받은 꾸미기 · 목록(store/account_prefs)을 이 폰에 쓴다: 저장하고, 화면이 다시 그리게 알린다.
// 선반 · 벽지 · 옆면은 책장을 다시 구워야 해서 홈이 [lookArrived]를 듣고 한다(꾸미는 중 · 잠긴 모양 미리 보는 중이면 홈이 맞게 미룬다)
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../scene_config/spine_look.dart';
import 'account_prefs.dart';
import 'settings_store.dart';
import 'skin_store.dart';

/// 다른 폰에서 고른 선반 · 벽지 · 옆면을 받았다
final lookArrived = ValueNotifier<int>(0);

Future<void> adoptPrefs(List<Object?> remote) async {
  final changed = await AccountPrefs.instance.adopt(remote);
  if (changed.isEmpty) return;
  var look = false;
  if (changed.remove(readListPref) case final raw?) {
    try {
      SettingsStore.instance.set({'readList': [for (final x in jsonDecode(raw) as List) '$x']}, fromAccount: true);
    } catch (_) {
      // 읽을 수 없는 목록은 그대로 둔다
    }
  }
  if (changed.remove(skinPref) case final raw?) look = await adoptSkin(raw);
  if (changed.isNotEmpty) {
    await spineLooks.adopt({for (final e in changed.entries) if (e.key == spinePref) null: e.value else if (e.key.startsWith('$spinePref:')) e.key.substring(spinePref.length + 1): e.value});
    look = true;
  }
  if (look) lookArrived.value++;
}
