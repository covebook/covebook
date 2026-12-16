// 페이지 찍기 → 문장 고르기 → 갈피 남기기(2026-12-01 사용자 시안): 그어 고르기(여러 줄) · 손잡이로 범위 고치기 · 두 손가락 확대 뒤에도 손가락 자리 = 글자 ·
// 이 문장 쓰기 · 사진만 저장 · 직접 적기 · 고른 구절로 문장 칸 채우고 고쳐 저장 · 카메라를 못 켜도 앨범
import 'dart:async';
import 'dart:io';

import 'package:chaekjang/db/library_write.dart' show applyLocalChanges;
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/ocr_select.dart';
import 'package:chaekjang/domain/ocr_text.dart';
import 'package:chaekjang/domain/photo_crop.dart';
import 'package:chaekjang/features/bookmark/new_bookmark_screen.dart';
import 'package:chaekjang/features/bookmark/page_camera_screen.dart';
import 'package:chaekjang/features/bookmark/photo_crop_screen.dart' show PageCrop;
import 'package:chaekjang/features/bookmark/sentence_pick_screen.dart';
import 'package:chaekjang/services/photo_crop_file.dart' show readCropSource;
import 'package:chaekjang/services/photos.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'ocr_select_test.dart' show page, spanOf;

const t0 = '2026-12-01T01:00:00.000Z';

void phone(WidgetTester t) {
  t.view.physicalSize = const Size(1080, 2400);
  t.view.devicePixelRatio = 2.625;
  addTearDown(t.view.reset);
}

/// 사진 화소 → 화면(사진 칸의 지금 자리 · 배율로)
Offset screenOf(WidgetTester t, Offset p, {double width = 1000}) {
  final r = t.getRect(find.byKey(const ValueKey('pagePhoto')));
  return r.topLeft + p * (r.width / width);
}

/// 줄에서 글자 하나의 가운데(사진 화소)
Offset glyphMid(OcrLayout l, String text, {bool last = false}) {
  final li = l.lines.indexWhere((x) => x.text.contains(text));
  final line = l.lines[li];
  final at = line.text.indexOf(text) + (last ? text.length - 1 : 0);
  final g = l.glyphs.firstWhere((x) => x.line == li && x.char == at);
  return line.at((g.u0 + g.u1) / 2, line.h / 2);
}

Future<Future<PagePick?> Function()> host(WidgetTester t, Widget screen) async {
  PagePick? got;
  var done = false;
  await t.pumpWidget(MaterialApp(
    home: Builder(
      builder: (c) => TextButton(
        onPressed: () async {
          got = await Navigator.of(c).push<PagePick>(MaterialPageRoute(builder: (_) => screen));
          done = true;
        },
        child: const Text('열기'),
      ),
    ),
  ));
  return () async {
    expect(done, isTrue, reason: '화면이 닫혔다');
    return got;
  };
}

Future<void> drag(WidgetTester t, Offset a, Offset b) async {
  final g = await t.startGesture(a);
  await t.pump(const Duration(milliseconds: 20));
  for (var i = 1; i <= 6; i++) {
    await g.moveTo(Offset.lerp(a, b, i / 6)!);
    await t.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await t.pump();
}

/// 사진 복사(실제 파일 쓰기)가 끝나도록 실제 시간을 조금씩 흘린다
Future<void> settleIo(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump(const Duration(milliseconds: 50));
  }
}

void fakeDb() {
  databaseFactory = databaseFactorySqflitePlugin;
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => Directory.systemTemp.path);
  m.setMockMethodCallHandler(const MethodChannel('com.tekartik.sqflite'), (c) async {
    final sql = ((c.arguments as Map?)?['sql'] as String?) ?? '';
    return switch (c.method) {
      'openDatabase' => 1,
      'query' => sql.contains('user_version') ? {'columns': ['user_version'], 'rows': [[10]]} : {'columns': <String>[], 'rows': <List<Object?>>[]},
      _ => null,
    };
  });
}

void main() {
  final scan = page();
  final layout = OcrLayout(scan);

  testWidgets('그어 고르기: 여러 줄을 읽는 차례로, 손잡이로 끝을 줄이고, 이 문장 쓰기는 고른 구절만 넘긴다', (t) async {
    phone(t);
    final result = await host(t, SentencePickScreen(uri: '/nope/page.jpg', scan: scan));
    await t.pump();
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    expect(find.text('문장 고르기'), findsOneWidget);
    expect(find.text('남길 문장을 손가락으로 그어 보세요'), findsOneWidget);
    // 고르기 전에는 쓸 수 없다
    await t.tap(find.text('이 문장 쓰기'));
    await t.pump();
    expect(find.text('이 문장 쓰기'), findsOneWidget);

    // '나는'의 '나'에서 '기다렸다.'의 '다'까지 긋는다(줄을 가로질러)
    await drag(t, screenOf(t, glyphMid(layout, '나는')), screenOf(t, glyphMid(layout, '기다렸다', last: true)));
    expect(t.getSemantics(find.byType(SentencePickScreen)), isNotNull);
    expect(find.bySemanticsLabel('페이지 사진'), findsOneWidget);

    // 끝 손잡이(마지막 글자 뒤 막대 가운데)를 '멎기를'의 '를'로 끌어 줄인다
    final end = layout.endEdge(spanOf(layout, '기다렸다.', '기다렸다.').$2);
    await drag(t, screenOf(t, (end.top + end.bottom) / 2), screenOf(t, glyphMid(layout, '멎기를', last: true)));

    await t.tap(find.text('이 문장 쓰기'));
    await t.pumpAndSettle();
    final r = (await result())!;
    expect(r.photoOnly, isFalse);
    expect(layout.text(r.span!, LineMode.join), '나는 창가에 앉아 빗소리가 멎기를');
    expect(identical(r.scan, scan), isTrue, reason: '인식은 다시 돌리지 않는다');
    expect(t.takeException(), isNull);
  });

  testWidgets('두 손가락으로 키운 뒤에도 누른 자리의 낱말, 처음 손잡이도 옮긴다', (t) async {
    phone(t);
    final result = await host(t, SentencePickScreen(uri: '/nope/page.jpg', scan: scan));
    await t.pump();
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    final before = t.getRect(find.byKey(const ValueKey('pagePhoto')));
    // '창가에' 근처에서 두 손가락을 벌린다
    final c = screenOf(t, glyphMid(layout, '창가에'));
    final a = await t.startGesture(c - const Offset(20, 0), pointer: 1);
    final b = await t.startGesture(c + const Offset(20, 0), pointer: 2);
    for (var i = 1; i <= 6; i++) {
      await a.moveTo(c - Offset(20.0 + 12 * i, 0));
      await b.moveTo(c + Offset(20.0 + 12 * i, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await t.pumpAndSettle();
    final after = t.getRect(find.byKey(const ValueKey('pagePhoto')));
    expect(after.width, greaterThan(before.width * 1.5), reason: '사진이 커졌다');
    // 커진 사진에서 '앉아'를 누른다 → 그 낱말
    await t.tapAt(screenOf(t, glyphMid(layout, '앉아')));
    await t.pump();
    // 처음 손잡이를 '창가에'의 '창'으로 끌어 늘린다
    final start = layout.startEdge(spanOf(layout, '앉아', '앉아').$1);
    await drag(t, screenOf(t, (start.top + start.bottom) / 2), screenOf(t, glyphMid(layout, '창가에')));
    await t.tap(find.text('이 문장 쓰기'));
    await t.pumpAndSettle();
    expect(layout.text((await result())!.span!, LineMode.join), '창가에 앉아');
  });

  testWidgets('글자를 못 찾으면 사진만 저장 · 직접 적기, 인식에 실패하면 다시 인식', (t) async {
    phone(t);
    var calls = 0;
    final empty = await host(t, SentencePickScreen(uri: '/nope/blank.jpg', recognize: (_) async => const OcrScan((width: 300, height: 400, blocks: [])), canRecognize: true));
    await t.pump();
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    expect(find.text('사진에서 글자를 찾지 못했어요. 사진만 저장하거나 직접 적을 수 있어요.'), findsOneWidget);
    await t.tap(find.widgetWithText(GestureDetector, '사진만 저장').last);
    await t.pumpAndSettle();
    final r = (await empty())!;
    expect((r.photoOnly, r.span), (true, null));

    final failed = await host(t, SentencePickScreen(
      uri: '/nope/x.jpg',
      canRecognize: true,
      recognize: (_) async {
        calls++;
        throw StateError('x');
      },
    ));
    await t.pump();
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    expect(find.text('다시 인식'), findsOneWidget);
    await t.tap(find.text('다시 인식'));
    await t.pumpAndSettle();
    expect(calls, 2);
    await t.tap(find.text('직접 적기'));
    await t.pumpAndSettle();
    final r2 = (await failed())!;
    expect((r2.photoOnly, r2.span), (false, null));
  });

  testWidgets('카메라를 못 켜도 앨범에서 골라 문장 고르기로 간다(자르기 없음)', (t) async {
    phone(t);
    final result = await host(t, PageCameraScreen(cameras: () async => const [], pickAlbum: () async => const PhotoOk('file:///nope/album.jpg', width: 300, height: 400)));
    await t.pump();
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    expect(find.text('페이지 찍기'), findsOneWidget);
    expect(find.bySemanticsLabel('찍기'), findsOneWidget);
    expect(find.text('이 기기에서는 카메라를 쓸 수 없어요. 아래 앨범에서 사진을 골라 주세요.'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('앨범에서 사진 고르기'));
    await t.pumpAndSettle();
    expect(find.text('문장 고르기'), findsOneWidget);
    // 이 기기(시험)에는 문장 인식이 없다 → 사진만 저장
    await t.tap(find.widgetWithText(GestureDetector, '사진만 저장').last);
    await t.pumpAndSettle();
    final r = (await result())!;
    expect((r.uri, r.photoOnly), ('file:///nope/album.jpg', true));
  });

  /// 자르기 대신: 원본 위의 crop으로 자른 셈 치고 인식을 옮긴다(파일은 만들지 않는다)
  Future<PageCrop?> Function(BuildContext, {required String uri, Size? size, OcrScan? scan, PageSource? source}) fakeCrop(PhotoCrop crop, String out, List<String> calls) =>
      (c, {required uri, size, scan, source}) async {
        calls.add(uri);
        final o = source?.scan ?? scan!;
        final cs = cropScan(o, crop);
        return (uri: out, size: crop.size, scan: cs.scan, source: PageSource(uri: source?.uri ?? uri, size: const Size(1000, 1400), scan: o, crop: crop, lines: cs.lines));
      };

  testWidgets('자르기(머리): 자른 사진으로 바뀌고 고른 구절은 같은 글자로 남는다(인식은 다시 안 돌림)', (t) async {
    phone(t);
    final calls = <String>[];
    final result = await host(
      t,
      SentencePickScreen(
        uri: '/nope/page.jpg',
        scan: scan,
        recognize: (_) => throw StateError('다시 인식하면 안 된다'),
        crop: fakeCrop(const PhotoCrop(Rect.fromLTWH(100, 560, 800, 140)), '/nope/crop.jpg', calls),
      ),
    );
    await t.pump();
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    await drag(t, screenOf(t, glyphMid(layout, '나는')), screenOf(t, glyphMid(layout, '기다렸다', last: true)));
    await t.tap(find.bySemanticsLabel('자르기'));
    await t.pumpAndSettle();
    expect(calls, ['/nope/page.jpg']);
    await t.tap(find.text('이 문장 쓰기'));
    await t.pumpAndSettle();
    final r = (await result())!;
    expect(r.uri, '/nope/crop.jpg');
    expect(r.ratio, closeTo(800 / 140, 1e-9));
    expect(r.source?.uri, '/nope/page.jpg');
    expect(OcrLayout(r.scan!).text(r.span!, LineMode.join), '나는 창가에 앉아 빗소리가 멎기를 기다렸다.');
    expect(t.takeException(), isNull);
  });

  group('갈피 남기기', () {
    late File photo;
    setUp(() {
      fakeDb();
      photo = File('${Directory.systemTemp.createTempSync('ck').path}/page.jpg')..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xD9]);
      // 서재 쓰기는 기기 DB 대신 버린다(화면 서재만 바뀐다)
      LibraryModel.instance
        ..useForTest(Library(
          editions: {'ed1': Edition(id: 'ed1', title: '느린 계절', authors: const ['한서윤'], source: 'photo', createdAt: t0, updatedAt: t0)},
          books: {'bk1': MyBook(id: 'bk1', editionId: 'ed1', status: ReadStatus.reading, createdAt: t0, updatedAt: t0)},
        ))
        ..writeChanges = (_) async {};
    });
    tearDown(() => LibraryModel.instance.writeChanges = applyLocalChanges);

    testWidgets('고른 구절로 문장 칸을 채우고, 줄바꿈 설정 · 고친 뒤 저장', (t) async {
      phone(t);
      final span = spanOf(layout, '나는', '기다렸다.');
      final scans = <OcrScan?>[];
      await t.pumpWidget(MaterialApp(
        home: NewBookmarkScreen(
          book: 'bk1',
          pickPage: (from) async => (uri: Uri.file(photo.path).toString(), ratio: 0.7, scan: scan, span: span, photoOnly: false, source: null),
          repickPage: (uri, s, sp) async {
            scans.add(s);
            return (uri: uri, ratio: 0.7, scan: s, span: spanOf(layout, '창가에', '앉아'), photoOnly: false, source: null);
          },
        ),
      ));
      await t.pump();
      await t.tap(find.text('페이지 찍기'));
      await t.pumpAndSettle();
      expect(find.text('나는 창가에 앉아 빗소리가 멎기를 기다렸다.'), findsOneWidget);
      expect(find.text('사진만 저장'), findsOneWidget);
      // 쪽번호(32)를 쪽수 칸에
      expect(find.text('32'), findsOneWidget);

      // 줄바꿈 그대로 → 사진의 줄대로
      await t.ensureVisible(find.text('줄바꿈 설정'));
      await t.pumpAndSettle();
      await t.tap(find.text('줄바꿈 설정'));
      await t.pumpAndSettle();
      await t.tap(find.text('줄바꿈 그대로'));
      await t.pumpAndSettle();
      expect(find.text('나는 창가에 앉아\n빗소리가 멎기를 기다렸다.'), findsOneWidget);

      // 문장 다시 고르기(사진 메뉴, 사진 오른쪽 위라 올려서 누른다): 인식 결과를 그대로 넘긴다
      await t.ensureVisible(find.bySemanticsLabel('사진 메뉴'));
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel('사진 메뉴'));
      await t.pumpAndSettle();
      await t.tap(find.text('문장 다시 고르기'));
      await t.pumpAndSettle();
      expect(identical(scans.single, scan), isTrue);
      expect(find.text('창가에 앉아'), findsOneWidget);

      // 오타를 고쳐 저장
      await t.enterText(find.text('창가에 앉아'), '창가에 앉아서');
      await t.pump();
      await t.ensureVisible(find.text('갈피 저장'));
      await t.tap(find.text('갈피 저장'));
      await settleIo(t);
      final saved = LibraryModel.instance.lib.bookmarks.values.single;
      expect(saved.text, '창가에 앉아서');
      expect(saved.page, 32);
      expect(saved.photoUri, isNotNull, reason: '원본 사진도 보관(기본 켬)');
      expect(saved.photoRatio, closeTo(1000 / 1400, 1e-9), reason: '비율은 인식이 돌려 세운 크기로');
      expect(t.takeException(), isNull);
    });

    testWidgets('사진 자르기(사진 메뉴): 문장 칸 글은 그대로, 저장하면 원본과 자르기 값도 기기에 남는다', (t) async {
      phone(t);
      final cropped = File('${photo.parent.path}/crop.jpg')..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xD9]);
      final calls = <String>[];
      const crop = PhotoCrop(Rect.fromLTWH(100, 560, 800, 140));
      await t.pumpWidget(MaterialApp(
        home: NewBookmarkScreen(
          book: 'bk1',
          pickPage: (from) async => (uri: Uri.file(photo.path).toString(), ratio: 0.7, scan: scan, span: spanOf(layout, '나는', '기다렸다.'), photoOnly: false, source: null),
          cropPage: fakeCrop(crop, Uri.file(cropped.path).toString(), calls),
        ),
      ));
      await t.pump();
      await t.tap(find.text('페이지 찍기'));
      await t.pumpAndSettle();
      // 사진 메뉴 단추는 내용 폭(화면 - 양옆 24) 안에 있어야 다 눌린다(화면 여백으로 내밀었더니 오른쪽 반이 안 눌렸다)
      final menu = t.getRect(find.bySemanticsLabel('사진 메뉴'));
      expect(menu.right, lessThanOrEqualTo(t.view.physicalSize.width / t.view.devicePixelRatio - 24 + 0.01));
      await t.tapAt(menu.centerRight - const Offset(2, 0));
      await t.pumpAndSettle();
      expect(find.text('사진 자르기'), findsOneWidget);
      await t.tap(find.text('사진 자르기'));
      await t.pumpAndSettle();
      expect(calls, [Uri.file(photo.path).toString()]);
      expect(find.text('나는 창가에 앉아 빗소리가 멎기를 기다렸다.'), findsOneWidget, reason: '문장 칸 글은 그대로');
      await t.ensureVisible(find.text('갈피 저장'));
      await t.tap(find.text('갈피 저장'));
      // 사진 두 장 복사 · 기록 쓰기는 실제 파일 일이라 시험이 몰리면 늦다: 저장될 때까지(길어야 몇 초) 기다린다
      for (var i = 0; i < 100 && LibraryModel.instance.lib.bookmarks.isEmpty; i++) {
        await settleIo(t);
      }
      final saved = LibraryModel.instance.lib.bookmarks.values.single;
      expect(saved.photoRatio, closeTo(800 / 140, 1e-9));
      final kept = await t.runAsync(() => readCropSource(saved.photoUri!));
      expect(kept?.crop, crop);
      expect(t.takeException(), isNull);
    });

    testWidgets('사진만 저장: 글 없이 사진 갈피로', (t) async {
      phone(t);
      await t.pumpWidget(MaterialApp(
        home: NewBookmarkScreen(book: 'bk1', pickPage: (from) async => (uri: Uri.file(photo.path).toString(), ratio: 0.75, scan: scan, span: null, photoOnly: true, source: null)),
      ));
      await t.pump();
      await t.tap(find.text('사진 고르기'));
      await t.pumpAndSettle();
      expect(find.byType(EditableText), findsNWidgets(2), reason: '문장 칸은 접히고 쪽수 · 메모 칸만');
      await t.ensureVisible(find.text('갈피 저장'));
      await t.tap(find.text('갈피 저장'));
      await settleIo(t);
      final saved = LibraryModel.instance.lib.bookmarks.values.single;
      expect((saved.text, saved.photoUri != null), ('', true));
    });

    testWidgets('사진만 저장인데 손으로 적은 문장이 있으면 묻는다(말없이 사라졌다, 2026-12-17 QA)', (t) async {
      phone(t);
      Future<void> open() async {
        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(MaterialApp(
          home: NewBookmarkScreen(book: 'bk1', pickPage: (from) async => (uri: Uri.file(photo.path).toString(), ratio: 0.75, scan: scan, span: null, photoOnly: true, source: null)),
        ));
        await t.pump();
        await t.enterText(find.byType(EditableText).first, '  손으로 적은 시\n둘째 줄');
        await t.tap(find.text('사진 고르기'));
        await t.pumpAndSettle();
        await t.enterText(find.byType(EditableText).last, '  들여 쓴 메모 ');
        await t.ensureVisible(find.text('갈피 저장'));
        await t.tap(find.text('갈피 저장'));
        await t.pumpAndSettle();
        expect(find.text('적은 문장도 함께 저장할까요?'), findsOneWidget);
      }

      await open();
      // 취소: 저장하지 않고 그대로
      await t.tap(find.text('취소'));
      await settleIo(t);
      expect(LibraryModel.instance.lib.bookmarks, isEmpty);

      await open();
      await t.tap(find.text('함께 저장'));
      await settleIo(t);
      var saved = LibraryModel.instance.lib.bookmarks.values.single;
      expect((saved.text, saved.memo, saved.photoUri != null), ('  손으로 적은 시\n둘째 줄', '  들여 쓴 메모', true));

      await open();
      await t.tap(find.text('사진만 저장').last);
      await settleIo(t);
      saved = LibraryModel.instance.lib.bookmarks.values.firstWhere((b) => b.id != saved.id);
      expect((saved.text, saved.photoUri != null), ('', true));
      expect(t.takeException(), isNull);
    });

    testWidgets('다른 사진으로 바꾸고 직접 적기를 고르면 앞 사진에서 채운 글 · 쪽번호를 비운다(2026-12-17 QA)', (t) async {
      phone(t);
      final blank = File('${photo.parent.path}/blank.jpg')..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xD9]);
      var n = 0;
      await t.pumpWidget(MaterialApp(
        home: NewBookmarkScreen(
          book: 'bk1',
          pickPage: (from) async => n++ == 0
              ? (uri: Uri.file(photo.path).toString(), ratio: 0.7, scan: scan, span: spanOf(layout, '나는', '기다렸다.'), photoOnly: false, source: null)
              : (uri: Uri.file(blank.path).toString(), ratio: 0.7, scan: null, span: null, photoOnly: false, source: null),
        ),
      ));
      await t.pump();
      await t.tap(find.text('페이지 찍기'));
      await t.pumpAndSettle();
      expect(find.text('나는 창가에 앉아 빗소리가 멎기를 기다렸다.'), findsOneWidget);
      expect(find.text('32'), findsOneWidget);
      await t.tap(find.bySemanticsLabel('사진 메뉴'));
      await t.pumpAndSettle();
      await t.tap(find.text('다른 사진'));
      await t.pumpAndSettle();
      expect(find.text('나는 창가에 앉아 빗소리가 멎기를 기다렸다.'), findsNothing);
      expect(find.text('32'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('사진 고르기를 빠르게 두 번 눌러도 한 번만 연다(2026-12-17 QA)', (t) async {
      phone(t);
      var n = 0;
      final wait = Completer<PagePick?>();
      await t.pumpWidget(MaterialApp(
        home: NewBookmarkScreen(book: 'bk1', pickPage: (from) {
          n++;
          return wait.future;
        }),
      ));
      await t.pump();
      await t.tap(find.text('사진 고르기'));
      await t.tap(find.text('사진 고르기'));
      await t.pump();
      expect(n, 1);
      wait.complete(null); // 고르지 않고 닫음
      await t.pumpAndSettle();
      await t.tap(find.text('사진 고르기'));
      expect(n, 2);
    });

    testWidgets('직접 적기로 오면 빈 문장 칸과 사진에서 문장 고르기', (t) async {
      phone(t);
      await t.pumpWidget(MaterialApp(
        home: NewBookmarkScreen(
          book: 'bk1',
          pickPage: (from) async => (uri: Uri.file(photo.path).toString(), ratio: 0.75, scan: null, span: null, photoOnly: false, source: null),
          repickPage: (uri, s, sp) async => (uri: uri, ratio: 0.75, scan: scan, span: spanOf(layout, '비가', '그치면,'), photoOnly: false, source: null),
        ),
      ));
      await t.pump();
      await t.tap(find.text('페이지 찍기'));
      await t.pumpAndSettle();
      expect(find.text('사진에서 문장 고르기'), findsOneWidget);
      await t.tap(find.text('사진에서 문장 고르기'));
      await t.pumpAndSettle();
      expect(find.text('비가 그치면,'), findsOneWidget);
      expect(find.text('사진에서 문장 고르기'), findsNothing);
    });
  });
}
