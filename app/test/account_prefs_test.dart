// 선반 · 벽지 · 책 옆면 · 읽기 목록은 계정에 저장한다(2026-12-17 사용자 '전부 계정 단위야, 폰 단위는 아님')
import 'dart:convert';
import 'dart:io';

import 'package:chaekjang/db/kv_store.dart';
import 'package:chaekjang/scene_config/skin.dart';
import 'package:chaekjang/scene_config/spine_look.dart';
import 'package:chaekjang/store/account_prefs.dart';
import 'package:chaekjang/store/adopt_prefs.dart';
import 'package:chaekjang/store/settings_store.dart';
import 'package:chaekjang/store/skin_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

/// 키 · 값 저장소만 흉내 낸다(값이 정말 남아야 하는 시험이라)
final kv = <String, String>{};
void fakeKv() {
  databaseFactory = databaseFactorySqflitePlugin;
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => Directory.systemTemp.path);
  m.setMockMethodCallHandler(const MethodChannel('com.tekartik.sqflite'), (c) async {
    final a = c.arguments is Map ? c.arguments as Map : const {};
    final sql = (a['sql'] as String?) ?? '', args = (a['arguments'] as List?) ?? const [];
    if (c.method == 'openDatabase') return 1;
    if (c.method == 'insert') kv[args[0] as String] = args[1] as String;
    if (c.method == 'update' && sql.startsWith('DELETE')) kv.remove(args.firstOrNull);
    if (c.method != 'query') return null;
    if (sql.contains('user_version')) return {'columns': ['user_version'], 'rows': [[10]]};
    return {'columns': ['value'], 'rows': [if (sql.contains('FROM storage') && kv.containsKey(args[0])) [kv[args[0]]]]};
  });
}

Map<String, Object?> wire(String key, String value, String at) => {'key': key, 'value': value, 'updatedAt': at};

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    fakeKv();
  });

  group('합치기', () {
    const mine = {'skin': (value: 'a', at: '2026-12-17T10:00:00.000Z', dirty: true)};
    test('올리지 못한 값이 더 늦으면 지킨다', () {
      final r = mergePrefs(mine, [wire('skin', 'b', '2026-12-17T09:00:00Z')]);
      expect(r.prefs, mine);
      expect(r.changed, isEmpty);
    });
    test('서버 값이 더 늦거나 같으면 서버 값', () {
      for (final at in ['2026-12-17T10:00:00Z', '2026-12-17T11:00:00.5Z']) {
        final r = mergePrefs(mine, [wire('skin', 'b', at)]);
        expect(r.prefs['skin'], (value: 'b', at: at, dirty: false));
        expect(r.changed, {'skin': 'b'});
      }
    });
    test('이미 올린 값은 서버가 바로잡은 때를 따르고, 값이 같으면 화면에 다시 쓰지 않는다', () {
      const sent = {'skin': (value: 'a', at: '2030-01-01T00:00:00.000Z', dirty: false)};
      final r = mergePrefs(sent, [wire('skin', 'a', '2026-12-17T11:00:00Z')]);
      expect(r.prefs['skin']!.at, '2026-12-17T11:00:00Z');
      expect(r.changed, isEmpty);
    });
    test('모양이 이상한 줄은 건너뛴다', () {
      expect(mergePrefs(const {}, [null, 3, {'key': 'skin'}, wire('skin', 'x', '어제')]).prefs, isEmpty);
    });
  });

  test('전부터 폰에 있던 값은 한 번 올리고, 고치면 그 값만 올린다. 처음부터 받기는 한 번', () async {
    final prefs = AccountPrefs.instance..forget();
    await KvStore.set('shelf-skin', 'oak,white,white');
    await KvStore.set('spine-look-books', '{"b1":"photo"}');
    await KvStore.set('app-settings:v1', jsonEncode({'readList': ['b1', 'b2']}));
    await KvStore.remove('account-prefs:v1');
    await prefs.load();
    expect({for (final e in prefs.unsent.entries) e.key: e.value.value}, {'skin': 'oak,white,white', 'spine:b1': 'photo', 'read-list': '["b1","b2"]'});
    var reset = 0;
    await prefs.fullOnce(() async => reset++);
    await prefs.fullOnce(() async => reset++);
    expect(reset, 1);

    final rows = prefs.unsent;
    await prefs.mark('spine:b1', 'stripe'); // 올리는 사이에 또 고쳤다
    await prefs.sent(rows);
    expect({for (final e in prefs.unsent.entries) e.key: e.value.value}, {'spine:b1': 'stripe'});

    // 앱을 다시 켜도 남는다
    prefs.forget();
    await prefs.load();
    expect(prefs.unsent.keys, ['spine:b1']);
    await prefs.fullOnce(() async => reset++);
    expect(reset, 1);
  });

  test('받은 값을 저장하고 화면에 알린다. 받은 것은 다시 올리지 않는다', () async {
    final prefs = AccountPrefs.instance;
    await prefs.sent(prefs.unsent);
    await SettingsStore.instance.load();
    var told = 0;
    void listen() => told++;
    lookArrived.addListener(listen);
    addTearDown(() => lookArrived.removeListener(listen));
    await adoptPrefs([
      wire('skin', 'pine,white,paper', '2099-01-01T00:00:00Z'),
      wire('spine:b9', 'photo', '2099-01-01T00:00:00Z'),
      wire('read-list', '["b7"]', '2099-01-01T00:00:00Z'),
      wire('나중에 생길 값', 'x', '2099-01-01T00:00:00Z'),
    ]);
    expect(wantedSkin.key, 'pine,white,paper');
    expect(await KvStore.get('shelf-skin'), 'pine,white,paper');
    expect(spineLooks.of('b9'), SpineLook.photo);
    expect(SettingsStore.instance.readList, ['b7']);
    expect(prefs.unsent, isEmpty);
    expect(told, 1);

    // 읽기 목록만 바뀌면 책장을 다시 굽지 않는다
    await adoptPrefs([wire('read-list', '["b7","b8"]', '2099-01-02T00:00:00Z')]);
    expect(told, 1);

    // 이 폰에서 고친 것은 올릴 값이 된다
    SettingsStore.instance.set({'readList': ['b8']});
    await saveSkin(const SkinChoice(plank: 'oak', frame: 'white', wall: 'white'));
    await spineLooks.set('b9', SpineLook.color);
    await pumpEventQueue();
    expect({for (final e in prefs.unsent.entries) e.key: e.value.value}, {'read-list': '["b8"]', 'skin': 'oak,white,white', 'spine:b9': 'color'});
  });

  test('로그아웃하면 기본 모양으로', () {
    resetSkin();
    expect(wantedSkin, defaultSkin);
    expect(skinChoice, defaultSkin);
  });
}
