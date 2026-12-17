// 계정에 저장하는 꾸미기 · 목록(2026-12-17 사용자 '벽지 선반 이런 건 전부 계정 단위야, 폰 단위는 아님 …
// 폰에 캐싱하려 저장해도 계정 단위로 저장해야 돼'): 선반 · 벽지(skin), 책마다 고른 옆면(spine · spine:<책 id>), 읽기 탭 목록(read-list).
// 쓰는 값은 전처럼 각 저장소(skin_store · spine_look · settings_store)에 있고, 여기에는 '언제 고쳤고 서버에 올렸는지'를 값과 함께 적어 둔다.
// 올리기 · 받기는 services/sync, 받은 값을 화면에 쓰는 곳은 store/adopt_prefs.dart. 충돌은 서재처럼 늦게 고친 쪽이 이긴다.
// 로그아웃하면 이 폰의 사본을 지운다(store/local_reset): 다음 계정이 앞 계정의 벽지를 이어받지 않는다
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../db/kv_store.dart';
import '../db/library_write.dart' show localDataChanged, nowIso;

const skinPref = 'skin', spinePref = 'spine', readListPref = 'read-list';
String spinePrefOf(String bookId) => '$spinePref:$bookId';

typedef AccountPref = ({String value, String at, bool dirty});

/// 받은 값(서버 형식 {key, value, updatedAt})을 합친다. 올리지 못한 값이 더 늦으면 그것을 지킨다.
/// changed: 이 폰에서 값이 달라진 것(화면에 써야 하는 것)
({Map<String, AccountPref> prefs, Map<String, String> changed}) mergePrefs(Map<String, AccountPref> local, List<Object?> remote) {
  final next = {...local};
  final changed = <String, String>{};
  for (final r in remote) {
    if (r is! Map) continue;
    final (key, value, at) = (r['key'], r['value'], r['updatedAt']);
    if (key is! String || value is! String || at is! String) continue;
    final when = DateTime.tryParse(at);
    if (when == null) continue;
    final mine = next[key];
    if (mine != null && mine.dirty && DateTime.parse(mine.at).isAfter(when)) continue;
    if (mine?.value != value) changed[key] = value;
    next[key] = (value: value, at: at, dirty: false);
  }
  return (prefs: next, changed: changed);
}

class AccountPrefs {
  AccountPrefs._();
  static final instance = AccountPrefs._();

  static const _key = 'account-prefs:v1';

  /// 이 기능 전에 고른 값의 때: 서버에 값이 있으면 그것이 이기고, 없으면 이 폰의 값이 올라간다
  static const _before = '2000-01-01T00:00:00.000Z';

  Map<String, AccountPref> _m = {};
  Future<void>? _loading;

  /// 이 폰이 처음 이 값들을 받는지: 전 버전 앱이 이미 지나친 변경 번호에 값이 있을 수 있어 처음부터 한 번 받는다(services/sync)
  bool _needsFull = false;

  Future<void> load() => _loading ??= () async {
        final raw = await KvStore.get(_key);
        if (raw == null) {
          _m = await _saved();
          _needsFull = true;
          await _save();
          return;
        }
        try {
          final j = jsonDecode(raw) as Map;
          _needsFull = j['full'] == true;
          _m = {
            for (final e in (j['prefs'] as Map).entries)
              if (e.value case [final String value, final String at, final bool dirty]) '${e.key}': (value: value, at: at, dirty: dirty),
          };
        } catch (_) {
          // 깨진 값은 버린다(다음에 서버에서 받는다)
          _needsFull = true;
        }
      }();

  /// 전부터 폰에 있던 값(앱을 올린 뒤 처음 한 번)
  static Future<Map<String, AccountPref>> _saved() async {
    Map<Object?, Object?> json(String? raw) {
      try {
        return jsonDecode(raw!) as Map;
      } catch (_) {
        return const {};
      }
    }

    final list = json(await KvStore.get('app-settings:v1'))['readList'];
    return {
      for (final (key, value) in [
        (skinPref, await KvStore.get('shelf-skin')),
        (spinePref, await KvStore.get('spine-look')),
        for (final e in json(await KvStore.get('spine-look-books')).entries) (spinePrefOf('${e.key}'), '${e.value}'),
        (readListPref, list is List && list.isNotEmpty ? jsonEncode(list) : null),
      ])
        if (value != null) key: (value: value, at: _before, dirty: true),
    };
  }

  Future<void> _save() => KvStore.set(
      _key,
      jsonEncode({
        if (_needsFull) 'full': true,
        'prefs': {for (final e in _m.entries) e.key: [e.value.value, e.value.at, e.value.dirty]},
      }));

  /// 사용자가 이 폰에서 값을 고쳤다: 적어 두고 동기화를 부른다(4초 뒤 묶어 올린다)
  Future<void> mark(String key, String value) async {
    await load();
    if (_m[key]?.value == value) return;
    _m[key] = (value: value, at: nowIso(), dirty: true);
    await _save();
    localDataChanged.value++;
  }

  Map<String, AccountPref> get unsent => {for (final e in _m.entries) if (e.value.dirty) e.key: e.value};

  /// 올린 값을 올림으로 표시한다. 그사이 또 고친 값은 남긴다
  Future<void> sent(Map<String, AccountPref> rows) async {
    for (final e in rows.entries) {
      if (_m[e.key] == e.value) _m[e.key] = (value: e.value.value, at: e.value.at, dirty: false);
    }
    await _save();
  }

  /// 서버에서 받은 값. 이 폰에서 달라진 것을 돌려준다
  Future<Map<String, String>> adopt(List<Object?> remote) async {
    await load();
    if (remote.isEmpty) return const {};
    final r = mergePrefs(_m, remote);
    _m = r.prefs;
    await _save();
    return r.changed;
  }

  /// 새 서버 계정에 처음부터 올린다(계정을 만들었거나 바꿨다)
  Future<void> queueAll() async {
    await load();
    _m = {for (final e in _m.entries) e.key: (value: e.value.value, at: e.value.at, dirty: true)};
    await _save();
  }

  /// 처음부터 받아야 하면 [reset](받은 자리를 처음으로) 뒤 표시를 지운다
  Future<void> fullOnce(Future<void> Function() reset) async {
    await load();
    if (!_needsFull) return;
    await reset();
    _needsFull = false;
    await _save();
  }

  /// 로그아웃: 저장본은 local_reset이 지우고, 여기서는 메모리 사본을 비운다
  void forget() {
    _m = {};
    _loading = null;
    _needsFull = false;
  }

  @visibleForTesting
  Map<String, AccountPref> get all => {..._m};
}
