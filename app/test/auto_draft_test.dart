// 쓰던 글 자동 저장(2026-12-17 사용자 '자동 저장하게 해'): 나가거나 앱이 꺼져도 다시 열면 이어 쓰고, 저장하면 지운다
import 'dart:convert';
import 'dart:io';

import 'package:chaekjang/db/kv_store.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/store/draft_store.dart';
import 'package:chaekjang/ui/auto_draft.dart';
import 'package:chaekjang/ui/draft_guard.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

final kv = <String, String>{};
final dir = Directory.systemTemp.createTempSync('drafts');

void fakeKv() {
  databaseFactory = databaseFactorySqflitePlugin;
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => dir.path);
  m.setMockMethodCallHandler(const MethodChannel('com.tekartik.sqflite'), (c) async {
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
}

class _Form extends StatefulWidget {
  const _Form();
  @override
  State<_Form> createState() => _FormState();
}

class _FormState extends State<_Form> with AutoDraft {
  String text = '';
  @override
  String get draftKey => 'essay-new:';
  @override
  Draft? get draft => text.trim().isEmpty ? null : {'body': text};
  @override
  void applyDraft(Draft d) => text = d['body']! as String;
  @override
  void resetDraft() => text = '';
  @override
  Widget build(BuildContext context) => DraftGuard.keep(
        dirty: () => text.trim().isNotEmpty && !draftEnded,
        onKept: () => draftLeft(context),
        child: Scaffold(
          body: Column(children: [
            ...draftNotice(),
            Field(label: '감상', value: text, onChange: (t) => setState(() => text = t)),
            TextButton(
              onPressed: () {
                endDraft();
                Navigator.pop(context);
              },
              child: const Text('저장'),
            ),
          ]),
        ),
      );
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    fakeKv();
    await KvStore.get('');
  });
  setUp(kv.clear);
  tearDownAll(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 4; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 400));
    }
  }

  Future<void> open(WidgetTester t) async {
    await t.tap(find.text('열기'));
    await settle(t);
  }

  Widget app() => MaterialApp(home: Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () => Navigator.push(c, MaterialPageRoute<void>(builder: (_) => const _Form())), child: const Text('열기')))));

  testWidgets('나가면 묻지 않고 임시 저장하고 알린다 · 다시 열면 이어 쓴다 · 저장하면 지운다', (t) async {
    await t.pumpWidget(app());
    await open(t);
    await t.enterText(find.byType(TextField), '문장 하나');
    await t.pump();
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.text('쓰던 글을 임시 저장했어요.'), findsOneWidget);
    expect(find.text('그만 쓸까요?'), findsNothing);
    expect(jsonDecode(kv['draft:essay-new:']!), {'body': '문장 하나'});
    await open(t);
    expect(find.text('쓰던 글을 이어서 열었어요.'), findsOneWidget);
    expect(find.text('문장 하나'), findsOneWidget);
    await t.tap(find.text('저장'));
    await settle(t);
    expect(kv.containsKey('draft:essay-new:'), isFalse);
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('알림의 지우기를 누르면 버린다', (t) async {
    await t.pumpWidget(app());
    await open(t);
    await t.enterText(find.byType(TextField), '버릴 글');
    await t.pump();
    await t.binding.handlePopRoute();
    await settle(t);
    await t.tap(find.text('지우기'));
    await settle(t);
    expect(kv, isEmpty);
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('쓰는 중 앱이 꺼져도 남는다 · 이어서 연 글에서 새로 쓰기', (t) async {
    await t.pumpWidget(app());
    await open(t);
    await t.enterText(find.byType(TextField), '쓰던 중');
    await t.pump(const Duration(milliseconds: 600)); // 나가지 않았다
    await settle(t);
    expect(kv['draft:essay-new:'], contains('쓰던 중'));
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(app());
    await open(t);
    await t.tap(find.text('새로 쓰기'));
    await t.pumpAndSettle();
    expect(find.text('쓰던 글을 지울까요?'), findsOneWidget);
    await t.tap(find.text('지우기'));
    await settle(t);
    expect(find.text('쓰던 중'), findsNothing);
    expect(find.text('쓰던 글을 이어서 열었어요.'), findsNothing);
    expect(kv, isEmpty);
  });

  test('새로 고른 사진은 사본을 남기고, 지우면 사본도 없앤다. 앱에 있던 사진은 주소만', () async {
    final s = DraftStore.instance;
    final photo = File('${dir.path}/cache.jpg')..writeAsBytesSync([1, 2, 3]);
    final uri = Uri.file(photo.path).toString();
    const mine = 'file:///data/images/essay_1.jpg';
    await s.write('bookmark-new:bk1', {'text': 'a', 'photos': [{'uri': uri, 'ratio': 0.7}]});
    photo.deleteSync(); // 운영체제가 임시 파일을 치웠다
    final d = await s.read('bookmark-new:bk1');
    final kept = File.fromUri(Uri.parse(((d!['photos']! as List).single as Map)['uri'] as String));
    expect(kept.readAsBytesSync(), [1, 2, 3]);
    // 다시 남겨도 같은 사본을 쓴다
    await s.write('bookmark-new:bk1', {'text': 'b', 'photos': d['photos']});
    expect((await draftDir()).listSync(), hasLength(1));
    await s.write('essay-edit:es1', {'photos': [{'uri': mine, 'ratio': null}]});
    expect(jsonDecode(kv['draft:essay-edit:es1']!), {'photos': [{'uri': mine, 'ratio': null}]});
    await s.remove('bookmark-new:bk1');
    expect(kept.existsSync(), isFalse);
  });

  test('지운 책 · 갈피를 쓰던 글은 함께 지운다', () async {
    final s = DraftStore.instance;
    for (final k in ['bookmark-new:', 'bookmark-new:bk1', 'bookmark-new:gone', 'bookmark-edit:gone', 'essay-edit:gone', 'inquiry']) {
      await s.write(k, {'text': 'x'});
    }
    await s.sweep(Library(books: {'bk1': MyBook(id: 'bk1', editionId: 'e', status: ReadStatus.read, createdAt: '', updatedAt: '')}));
    expect({for (final k in kv.keys) if (k.startsWith('draft:')) k}, {'draft:bookmark-new:', 'draft:bookmark-new:bk1', 'draft:inquiry'});
    expect(await KvStore.get('draft:inquiry'), isNotNull);
  });
}
