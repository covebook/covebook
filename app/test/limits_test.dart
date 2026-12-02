// 기록 한도(2026-12-02 사용자 '갯수제한 필요하지 않나' → '제한을 걸어야 하는 건 맞는 거 같아'):
// 사진 줄이기(남길 때 · 자르기 원본) · 글 칸 한도(입력칸 안내 · 저장 막기) · 개수 한도 · 사진 올리기 실패 안내
import 'dart:io';

import 'package:chaekjang/db/library_write.dart' show applyLocalChanges;
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/photo_crop.dart';
import 'package:chaekjang/features/bookmark/new_bookmark_screen.dart';
import 'package:chaekjang/services/photo_crop_file.dart';
import 'package:chaekjang/services/photo_size.dart';
import 'package:chaekjang/services/sync.dart' show apiErrorOf, uploadError;
import 'package:chaekjang/store/files.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'sentence_pick_test.dart' show fakeDb;

/// 왼쪽 반 빨강 · 오른쪽 반 파랑(저장된 화소 기준)
img.Image _halves(int w, int h) {
  final i = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      i.setPixelRgb(x, y, x < w ~/ 2 ? 255 : 0, 0, x < w ~/ 2 ? 0 : 255);
    }
  }
  return i;
}

img.Image _read(String path) => img.decodeImage(File(path).readAsBytesSync())!;

void main() {
  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('limits');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => tmp.path);
  });

  group('사진 줄이기', () {
    testWidgets('긴 변이 한도를 넘으면 줄인 JPEG, 돌림 정보를 따른 모양 그대로', (t) async {
      // 저장은 300×100, 돌림 6(시계 방향 90°) → 보이는 사진은 100×300, 저장된 왼쪽(빨강)이 위로
      final src = _halves(300, 100)..exif.imageIfd.orientation = 6;
      final f = File('${tmp.path}/rot.jpg')..writeAsBytesSync(img.encodeJpg(src));
      final out = '${tmp.path}/rot_small.jpg';
      final r = await t.runAsync(() => shrinkPhoto(f.path, out, maxSide: 150));
      expect(r, isNotNull);
      expect(r!.sx, closeTo(0.5, 1e-9));
      final got = _read(out);
      expect((got.width, got.height), (50, 150));
      final top = got.getPixel(25, 20), bottom = got.getPixel(25, 130);
      expect(top.r > 200 && top.b < 60, isTrue, reason: '위는 빨강 ${top.r},${top.b}');
      expect(bottom.b > 200 && bottom.r < 60, isTrue, reason: '아래는 파랑 ${bottom.r},${bottom.b}');
    });

    testWidgets('작고 가벼우면 그대로 · 긴 변이 작아도 파일이 크면 JPEG로 다시 · 풀 수 없으면 그대로', (t) async {
      final f = File('${tmp.path}/small.png')..writeAsBytesSync(img.encodePng(_halves(60, 40)));
      expect(await t.runAsync(() => shrinkPhoto(f.path, '${tmp.path}/x.jpg', maxSide: 100)), isNull);
      final again = await t.runAsync(() => shrinkPhoto(f.path, '${tmp.path}/y.jpg', maxSide: 100, maxBytes: 10));
      expect(again, isNotNull);
      expect((again!.sx, again.sy), (1.0, 1.0));
      expect((_read('${tmp.path}/y.jpg').width, _read('${tmp.path}/y.jpg').height), (60, 40));
      final broken = File('${tmp.path}/broken.jpg')..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xD9]);
      expect(await t.runAsync(() => shrinkPhoto(broken.path, '${tmp.path}/z.jpg', maxBytes: 1)), isNull);
    });

    testWidgets('앱에 남길 때(keepImage) 큰 사진은 긴 변 2560 JPEG로, 작은 사진은 그대로 복사', (t) async {
      final big = File('${tmp.path}/big.png')..writeAsBytesSync(img.encodePng(_halves(3000, 300)));
      final kept = (await t.runAsync(() => keepImage(Uri.file(big.path).toString(), 'page')))!;
      expect(kept, endsWith('.jpg'));
      final got = _read(Uri.parse(kept).toFilePath());
      expect((got.width, got.height), (photoKeepSide, 256));
      final small = File('${tmp.path}/small.png')..writeAsBytesSync(img.encodePng(_halves(60, 40)));
      final copy = (await t.runAsync(() => keepImage(Uri.file(small.path).toString(), 'page')))!;
      expect(copy, endsWith('.png'));
      expect(File(Uri.parse(copy).toFilePath()).readAsBytesSync(), small.readAsBytesSync());
    });

    testWidgets('자르기 원본은 긴 변 4096까지 줄여 남기고 자르기 값도 같은 배율로', (t) async {
      final src = File('${tmp.path}/wide.png')..writeAsBytesSync(img.encodePng(_halves(8192, 64)));
      final photo = Uri.file('${tmp.path}/page_a.jpg').toString();
      const crop = PhotoCrop(Rect.fromLTWH(4096, 0, 2048, 64), 1);
      await t.runAsync(() => keepCropSource(photo, Uri.file(src.path).toString(), crop));
      final back = (await t.runAsync(() => readCropSource(photo)))!;
      final kept = _read(Uri.parse(back.uri).toFilePath());
      expect((kept.width, kept.height), (cropMaxSide, 32));
      expect(back.crop, const PhotoCrop(Rect.fromLTWH(2048, 0, 1024, 32), 1));
    });
  });

  test('글 칸 한도 · 숫자 안내', () {
    expect(overLimit('가' * 5, 5), isFalse);
    expect(overLimit('가' * 6, 5), isTrue);
    expect(clipText('가나다라마', 3), '가나다');
    expect(clipText('가나', 3), '가나');
    expect(groupDigits(100000), '100,000');
    expect(groupDigits(999), '999');
    expect(countText(bookmarkMax, '개'), '10만 개');
    expect(countText(bookMax, '권'), '2만 권');
    expect(countText(1500, '개'), '1,500개');
    // 서버(limits.go)는 앱보다 넉넉하다: 앱이 먼저 막아야 동기화가 멈추지 않는다
    expect(markTextMax * 2, 10000);
    expect(essayBodyMax * 2, 40000);
  });

  testWidgets('입력칸: 한도의 80%부터 글자 수, 넘으면 빨간 안내(글은 자르지 않는다)', (t) async {
    var value = '';
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Field(label: '갈피 메모', value: value, maxLength: 10, onChange: (v) => value = v))));
    await t.enterText(find.byType(TextField), '1234567');
    await t.pump();
    expect(find.textContaining('/10자'), findsNothing);
    await t.enterText(find.byType(TextField), '12345678');
    await t.pump();
    expect(find.text('8/10자'), findsOneWidget);
    await t.enterText(find.byType(TextField), '12345678901');
    await t.pump();
    expect(find.text('10자까지 적을 수 있어요(지금 11자)'), findsOneWidget);
    expect(value, '12345678901');
  });

  testWidgets('갈피 남기기: 메모가 한도를 넘으면 저장 단추는 눌리지만 저장하지 않고 그 칸의 안내를 보인다(DESIGN 12장)', (t) async {
    fakeDb();
    const t0 = '2026-12-02T00:00:00.000Z';
    LibraryModel.instance
      ..useForTest(Library(
        editions: {'ed1': Edition(id: 'ed1', title: '느린 계절', authors: const ['한서윤'], source: 'manual', createdAt: t0, updatedAt: t0)},
        books: {'bk1': MyBook(id: 'bk1', editionId: 'ed1', status: ReadStatus.reading, createdAt: t0, updatedAt: t0)},
      ))
      ..writeChanges = (_) async {};
    addTearDown(() => LibraryModel.instance.writeChanges = applyLocalChanges);
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 2.625;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: NewBookmarkScreen(book: 'bk1')));
    await t.pump();
    final fields = find.byType(TextField);
    await t.enterText(fields.first, '간직하고 싶은 문장');
    await t.enterText(fields.last, '메' * (markMemoMax + 1));
    await t.pump();
    expect(find.text('2,000자까지 적을 수 있어요(지금 2,001자)'), findsOneWidget);
    await t.tap(find.text('갈피 저장'));
    await t.pumpAndSettle();
    expect(LibraryModel.instance.lib.bookmarks, isEmpty);
    expect(find.byType(NewBookmarkScreen), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  test('사진 올리기 실패: 서버가 보낸 까닭 그대로, 없으면 상태 번호', () {
    final full = uploadError(413, '{"error":{"code":"storage_full","message":"사진 저장 공간(5GB)이 가득 찼어요. 기록은 기기에 남아 있어요."}}');
    expect((full.status, full.code, full.message), (413, 'storage_full', '사진 저장 공간(5GB)이 가득 찼어요. 기록은 기기에 남아 있어요.'));
    final plain = uploadError(502, 'bad gateway');
    expect((plain.code, plain.message), ('upload', '사진을 올리지 못했어요(502)'));
  });

  test('서버가 정리한 사진을 다시 올려 달라는 오류(missing_files)는 사진 id를 함께 읽는다', () {
    final e = apiErrorOf(409, '{"error":{"code":"missing_files","message":"사진 일부가 서버에 없어 다시 올려야 해요.","files":["p1.jpg","p2.png"]}}');
    expect((e.status, e.code), (409, 'missing_files'));
    expect(e.files, ['p1.jpg', 'p2.png']);
    final other = apiErrorOf(409, '{"error":{"code":"missing_reference","message":"참조하는 항목이 서버에 아직 없어요"}}');
    expect(other.code, 'missing_reference');
    expect(other.files, isEmpty);
    final plain = apiErrorOf(500, 'oops');
    expect((plain.code, plain.message), ('http', '서버 응답 500'));
    expect(plain.files, isEmpty);
  });

  group('개수 한도', () {
    const t0 = '2026-12-02T00:00:00.000Z';
    final ed = Edition(id: 'ed1', title: '책', authors: const [], source: 'manual', createdAt: t0, updatedAt: t0);
    final book = MyBook(id: 'bk1', editionId: 'ed1', status: ReadStatus.reading, createdAt: t0, updatedAt: t0);
    tearDown(() => LibraryModel.instance.useForTest(Library()));

    test('갈피가 한도만큼 있으면 더 남기지 못하고 까닭을 알린다', () async {
      final marks = {for (var i = 0; i < bookmarkMax; i++) 'm$i': Bookmark(id: 'm$i', myBookId: 'bk1', text: '$i', createdAt: t0, updatedAt: t0)};
      LibraryModel.instance
        ..useForTest(Library(editions: {'ed1': ed}, books: {'bk1': book}, bookmarks: marks))
        ..writeChanges = (_) async {};
      await expectLater(LibraryModel.instance.addBookmark(myBookId: 'bk1', text: '하나 더'), throwsA(isA<StateError>().having((e) => e.message, 'message', '갈피는 10만 개까지 남길 수 있어요. 지운 갈피는 세지 않아요.')));
      // 하나 지운 만큼은 다시 남길 수 있다
      marks.remove('m0');
      LibraryModel.instance.useForTest(Library(editions: {'ed1': ed}, books: {'bk1': book}, bookmarks: marks));
      expect(await LibraryModel.instance.addBookmark(myBookId: 'bk1', text: '하나 더'), isNotEmpty);
    });

    test('감상 · 책도 한도에서 멈춘다', () async {
      final essays = {for (var i = 0; i < essayMax; i++) 'e$i': Essay(id: 'e$i', myBookId: 'bk1', body: '$i', createdAt: t0, updatedAt: t0)};
      LibraryModel.instance
        ..useForTest(Library(editions: {'ed1': ed}, books: {'bk1': book}, essays: essays))
        ..writeChanges = (_) async {};
      await expectLater(LibraryModel.instance.addEssay(myBookId: 'bk1', body: '하나 더'), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('1만 편까지'))));
      final books = {for (var i = 0; i < bookMax; i++) 'b$i': MyBook(id: 'b$i', editionId: 'ed1', status: ReadStatus.want, createdAt: t0, updatedAt: t0)};
      LibraryModel.instance.useForTest(Library(editions: {'ed1': ed}, books: books));
      await expectLater(LibraryModel.instance.addBook(title: '새 책', authors: const [], source: 'manual', status: ReadStatus.want), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('2만 권까지'))));
    });
  });
}
