// 지운 갈피 · 감상 · 책의 사진은 폰에서도 지운다(2026-12-17 사용자 '지워')
import 'dart:convert';
import 'dart:io';

import 'package:chaekjang/db/kv_store.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/store/draft_store.dart';
import 'package:chaekjang/store/files.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/store/photo_sweep.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

final kv = <String, String>{};
final root = Directory.systemTemp.createTempSync('photos');
const t = '2026-12-01T00:00:00.000Z';

void main() {
  late Directory images;
  late String base;
  final m = LibraryModel.instance;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    databaseFactory = databaseFactorySqflitePlugin;
    final b = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    b.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => root.path);
    b.setMockMethodCallHandler(const MethodChannel('com.tekartik.sqflite'), (c) async {
      final a = c.arguments is Map ? c.arguments as Map : const {};
      final sql = (a['sql'] as String?) ?? '', args = (a['arguments'] as List?) ?? const [];
      if (c.method == 'openDatabase') return 1;
      if (c.method == 'insert') kv[args[0] as String] = args[1] as String;
      if (c.method == 'update' && sql.startsWith('DELETE')) kv.remove(args.firstOrNull);
      if (c.method != 'query') return null;
      if (sql.contains('user_version')) return {'columns': ['user_version'], 'rows': [[10]]};
      if (sql.startsWith('SELECT key')) return {'columns': ['key'], 'rows': [for (final k in kv.keys) if (k.startsWith(args[1] as String)) [k]]};
      return {'columns': ['value'], 'rows': [if (sql.contains('FROM storage') && kv.containsKey(args[0])) [kv[args[0]]]]};
    });
    await KvStore.get('');
  });
  tearDownAll(() => root.deleteSync(recursive: true));

  setUp(() async {
    kv.clear();
    images = await imageDir();
    for (final f in images.listSync()) {
      f.deleteSync(recursive: true);
    }
    base = Uri.directory(images.path).toString();
    m.writeChanges = (_) async {};
  });

  File photo(String name, {bool old = true}) {
    final f = File('${images.path}/$name')..createSync(recursive: true);
    if (old) f.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 2)));
    return f;
  }

  Edition ed(String id, String? cover) => Edition(id: id, title: id, authors: const [], source: 'photo', coverUri: cover, createdAt: t, updatedAt: t);
  MyBook book(String id, String edition) => MyBook(id: id, editionId: edition, status: ReadStatus.read, createdAt: t, updatedAt: t);
  Bookmark mark(String id, String photo, [String b = 'bk1']) => Bookmark(id: id, myBookId: b, text: '', photoUri: '$base$photo', createdAt: t, updatedAt: t);
  Essay essay(String id, List<String> photos) => Essay(id: id, myBookId: 'bk1', body: 'x', photos: [for (final p in photos) EssayPhoto('$base$p')], createdAt: t, updatedAt: t);

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 60));
  List<String> left() => [for (final f in images.listSync(recursive: true).whereType<File>()) f.path.substring(images.path.length + 1)]..sort();

  /// 지우기는 저장 뒤에 따로 돈다: 다 지워질 때까지 기다렸다가(바쁜 기계에서 60ms로는 모자랐다) 남은 것을 본다
  Future<void> expectLeft(List<String> want) async {
    for (var i = 0; i < 100 && left().length > want.length; i++) {
      await settle();
    }
    expect(left(), want);
  }

  test('갈피를 지우면 사진 · 자르기 원본도 지운다. 다른 갈피가 함께 쓰는 사진은 남긴다', () async {
    for (final n in ['a.jpg', 'same.jpg', 'originals/src_1.jpg', 'originals/src_2.jpg']) {
      photo(n);
    }
    photo('originals/a.jpg.json').writeAsStringSync(jsonEncode({'source': '${base}originals/src_1.jpg'}));
    photo('originals/same.jpg.json').writeAsStringSync(jsonEncode({'source': '${base}originals/src_2.jpg'}));
    m.useForTest(Library(books: {'bk1': book('bk1', 'ed1')}, editions: {'ed1': ed('ed1', null)}, bookmarks: {'a': mark('a', 'a.jpg'), 'b': mark('b', 'same.jpg'), 'c': mark('c', 'same.jpg')}));
    await m.deleteBookmark('a');
    await m.deleteBookmark('b');
    await expectLeft(['originals/same.jpg.json', 'originals/src_2.jpg', 'same.jpg']);
  });

  test('책을 지우면 표지 · 갈피 · 감상 사진을 지운다. 숨긴 책은 남긴다', () async {
    for (final n in ['cover.jpg', 'a.jpg', 'e1.jpg', 'e2.jpg', 'other.jpg']) {
      photo(n);
    }
    m.useForTest(Library(
      books: {'bk1': book('bk1', 'ed1'), 'bk2': book('bk2', 'ed2')},
      editions: {'ed1': ed('ed1', '${base}cover.jpg'), 'ed2': ed('ed2', '${base}other.jpg')},
      bookmarks: {'a': mark('a', 'a.jpg')},
      essays: {'e': essay('e', ['e1.jpg', 'e2.jpg'])},
    ));
    await m.deleteBook('bk2', archived: true);
    await settle();
    expect(left(), hasLength(5));
    await m.deleteBook('bk1', archived: false);
    await expectLeft(['other.jpg']);
  });

  test('저장하지 못해 되돌아온 기록의 사진은 지우지 않는다 · 감상에서 뺀 사진은 지운다', () async {
    photo('e1.jpg');
    photo('e2.jpg');
    m.useForTest(Library(books: {'bk1': book('bk1', 'ed1')}, editions: {'ed1': ed('ed1', null)}, essays: {'e': essay('e', ['e1.jpg', 'e2.jpg'])}));
    m.writeChanges = (_) async => throw StateError('저장 공간 없음');
    await expectLater(m.deleteEssay('e'), throwsStateError);
    await settle();
    expect(left(), ['e1.jpg', 'e2.jpg']);
    m.writeChanges = (_) async {};
    await m.updateEssay('e', body: 'x', photos: [EssayPhoto('${base}e2.jpg')]);
    await expectLeft(['e2.jpg']);
  });

  test('켤 때 정리: 주인 없는 것만. 쓰던 글 · 책 없이 읽기 · 막 넣은 사진 · 켠 뒤 다른 기기에서 지운 기록의 사진은 남긴다', () async {
    for (final n in ['used.jpg', 'gone.jpg', 'draft.jpg', 'nobook_1.jpg', 'pulled.jpg', 'originals/src_x.jpg']) {
      photo(n);
    }
    photo('new.jpg', old: false);
    photo('originals/src_new.jpg', old: false);
    await DraftStore.instance.write('essay-edit:e', {'photos': [{'uri': '${base}draft.jpg', 'ratio': 1}]});
    final start = Library(bookmarks: {'a': mark('a', 'used.jpg'), 'p': mark('p', 'pulled.jpg')});
    final now = Library(bookmarks: {'a': mark('a', 'used.jpg')});
    expect(await sweepPhotos(start, now: () => now, keep: {'nobook_1.jpg'}), 1);
    expect(left(), ['draft.jpg', 'new.jpg', 'nobook_1.jpg', 'originals/src_new.jpg', 'pulled.jpg', 'used.jpg']);
  });
}
