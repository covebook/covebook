// 갈피 사진 자르기(2026-12-01 댓글 '1:1 3:4 자르기 이런 것도 넣어줘 되돌리기랑'):
// 자르기 값(네모 + 90° 돌림) · 글자 위치 옮기기(다시 인식하지 않음) · 고른 구절 옮기기 · 자른 사진 파일 · 자르기 화면(비율 · 돌리기 · 되돌리기 · 원본으로 · 모서리 끌기)
import 'dart:io';
import 'dart:typed_data';

import 'package:chaekjang/domain/ocr_select.dart';
import 'package:chaekjang/domain/ocr_text.dart';
import 'package:chaekjang/domain/photo_crop.dart';
import 'package:chaekjang/features/bookmark/photo_crop_screen.dart';
import 'package:chaekjang/services/photo_crop_file.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'ocr_select_test.dart' show page, spanOf;

void main() {
  group('자르기 값', () {
    test('네모 왼위가 0, 시계 방향으로 돌리면 가로 · 세로가 바뀐다', () {
      const c = PhotoCrop(Rect.fromLTWH(10, 20, 100, 50), 1);
      expect(c.size, const Size(50, 100));
      expect(c.map(const Offset(10, 20)), const Offset(50, 0), reason: '왼위 → 오른위');
      expect(c.map(const Offset(110, 70)), const Offset(0, 100), reason: '오른아래 → 왼아래');
      expect(const PhotoCrop(Rect.fromLTWH(10, 20, 100, 50), 4).turns, 0);
      // 네 번 돌리면 제자리
      var p = const Offset(37, 12);
      for (var i = 0; i < 4; i++) {
        p = turnPoint(p, i.isEven ? const Size(100, 60) : const Size(60, 100), 1);
      }
      expect(p, const Offset(37, 12));
    });

    test('원본 전체 · 저장 값', () {
      expect(PhotoCrop.whole(const Size(1000, 1400)).isWhole(const Size(1000, 1400)), isTrue);
      expect(const PhotoCrop(Rect.fromLTWH(0, 0, 1000, 1400), 1).isWhole(const Size(1000, 1400)), isFalse);
      const c = PhotoCrop(Rect.fromLTWH(1, 2, 3, 4), 3);
      expect(PhotoCrop.fromJson(c.toJson()), c);
      expect(PhotoCrop.fromJson({'l': 0, 't': 0, 'w': 0, 'h': 1}), isNull);
    });
  });

  group('글자 위치 옮기기', () {
    final scan = page();
    final layout = OcrLayout(scan);

    test('자른 영역 밖 줄은 빠지고, 남은 줄은 자른 사진 화소로 옮겨진다', () {
      // 둘째 문단(나는 … 기다렸다.)만 남게 자른다
      final cs = cropScan(scan, const PhotoCrop(Rect.fromLTWH(100, 560, 800, 140)));
      final r = cs.scan.result;
      expect((r.width, r.height), (800, 140));
      expect([for (final b in r.blocks) for (final l in b.lines) l.text], ['나는 창가에 앉아', '빗소리가 멎기를 기다렸다.']);
      final first = r.blocks.single.lines.first;
      expect((first.left, first.top, first.right, first.bottom), (20, 20, 280, 60));
      expect(cs.lines[(2, 0)], (0, 0));
      expect(cs.lines[(1, 0)], isNull);
    });

    test('고른 구절은 같은 글자로 옮기고, 잘려 나간 끝은 남은 데까지', () {
      final span = spanOf(layout, '나는', '기다렸다.');
      // 그 문단만 남긴 자르기: 그대로
      const c1 = PhotoCrop(Rect.fromLTWH(100, 560, 800, 140));
      final cs1 = cropScan(scan, c1);
      final l1 = OcrLayout(cs1.scan);
      final src1 = PageSource(uri: 'x', size: const Size(1000, 1400), scan: scan, crop: c1, lines: cs1.lines);
      final s1 = carrySpan(span, from: layout, to: l1, toSource: src1)!;
      expect(l1.text(s1, LineMode.join), '나는 창가에 앉아 빗소리가 멎기를 기다렸다.');
      // 첫 줄만 남긴 자르기: 남은 첫 줄까지
      const c2 = PhotoCrop(Rect.fromLTWH(100, 560, 800, 70), 1);
      final cs2 = cropScan(scan, c2);
      final l2 = OcrLayout(cs2.scan);
      final src2 = PageSource(uri: 'x', size: const Size(1000, 1400), scan: scan, crop: c2, lines: cs2.lines);
      final s2 = carrySpan(span, from: layout, to: l2, toSource: src2)!;
      expect(l2.text(s2, LineMode.join), '나는 창가에 앉아');
      // 다시 원본으로(자른 사진 → 원본): 원본 줄로 돌아간다
      final back = carrySpan(s1, from: l1, fromSource: src1, to: layout)!;
      expect(layout.text(back, LineMode.join), '나는 창가에 앉아 빗소리가 멎기를 기다렸다.');
      // 구절이 모두 잘려 나가면 없음
      const c3 = PhotoCrop(Rect.fromLTWH(100, 280, 800, 100));
      final cs3 = cropScan(scan, c3);
      expect(carrySpan(span, from: layout, to: OcrLayout(cs3.scan), toSource: PageSource(uri: 'x', size: const Size(1000, 1400), crop: c3, lines: cs3.lines)), isNull);
    });

    test('줄 · 낱말 꼭짓점도 돌린 사진에 맞게 옮긴다', () {
      final geo = OcrScan(
        (width: 400, height: 200, blocks: [(text: '가나 다라', lines: [(text: '가나 다라', left: 100, top: 50, right: 300, bottom: 90, confidence: 0.9)])]),
        [
          [
            (
              quad: const [Offset(100, 50), Offset(300, 50), Offset(300, 90), Offset(100, 90)],
              words: const [
                (text: '가나', quad: [Offset(100, 50), Offset(190, 50), Offset(190, 90), Offset(100, 90)]),
                (text: '다라', quad: [Offset(210, 50), Offset(300, 50), Offset(300, 90), Offset(210, 90)]),
              ],
            ),
          ],
        ],
      );
      final cs = cropScan(geo, const PhotoCrop(Rect.fromLTWH(0, 0, 400, 200), 1));
      final q = cs.scan.geoAt(0, 0)!.quad!;
      // 시계 방향으로 돌리면 줄은 위에서 아래로 읽힌다(왼위 → 오른위가 아래쪽으로)
      expect(q.first, const Offset(150, 100));
      expect(q[1], const Offset(150, 300));
      final l = OcrLayout(cs.scan);
      expect(l.lines.single.dir.dy, closeTo(1, 1e-9));
      expect(l.text(l.all!, LineMode.join), '가나 다라');
    });
  });

  testWidgets('자른 사진 파일: 네모만, 돌린 방향으로', (t) async {
    // 40×20: 왼쪽 위 빨강 · 오른쪽 위 파랑 · 아래는 초록
    final src = img.Image(width: 40, height: 20);
    for (var y = 0; y < 20; y++) {
      for (var x = 0; x < 40; x++) {
        src.setPixelRgb(x, y, y >= 10 ? 0 : (x < 20 ? 255 : 0), y >= 10 ? 255 : 0, y < 10 && x >= 20 ? 255 : 0);
      }
    }
    final dir = Directory.systemTemp.createTempSync('crop');
    final f = File('${dir.path}/src.png')..writeAsBytesSync(img.encodePng(src));
    final out = await t.runAsync(() => renderCrop(Uri.file(f.path).toString(), const PhotoCrop(Rect.fromLTWH(0, 0, 40, 10), 1), dir: dir));
    final got = img.decodeJpg(Uint8List.fromList(File(Uri.parse(out!).toFilePath()).readAsBytesSync()))!;
    expect((got.width, got.height), (10, 40));
    // 시계 방향: 왼쪽(빨강)이 위로, 오른쪽(파랑)이 아래로, 초록은 잘려 나감
    final top = got.getPixel(5, 5), bottom = got.getPixel(5, 35);
    expect(top.r > 200 && top.b < 60, isTrue, reason: '위는 빨강 ${top.r},${top.g},${top.b}');
    expect(bottom.b > 200 && bottom.r < 60, isTrue, reason: '아래는 파랑 ${bottom.r},${bottom.g},${bottom.b}');
    final size = await t.runAsync(() => imageSize(out));
    expect(size, const Size(10, 40));
  });

  group('자르기 화면', () {
    void phone(WidgetTester t) {
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 2.625;
      addTearDown(t.view.reset);
    }

    Future<Future<PhotoCrop?> Function()> open(WidgetTester t, {PhotoCrop? crop}) async {
      PhotoCrop? got;
      var done = false;
      await t.pumpWidget(MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () async {
              got = await Navigator.of(c).push<Object>(MaterialPageRoute(builder: (_) => PhotoCropScreen(uri: '/nope/page.jpg', img: const Size(1000, 1400), crop: crop))) as PhotoCrop?;
              done = true;
            },
            child: const Text('열기'),
          ),
        ),
      ));
      await t.tap(find.text('열기'));
      await t.pumpAndSettle();
      return () async {
        expect(done, isTrue);
        return got;
      };
    }

    testWidgets('비율 · 돌리기 · 되돌리기 · 원본으로 · 완료', (t) async {
      phone(t);
      final result = await open(t);
      expect(find.text('사진 자르기'), findsOneWidget);
      for (final l in ['자유', '1:1', '3:4', '4:3', '돌리기', '되돌리기', '원본으로']) {
        expect(find.text(l), findsOneWidget, reason: l);
      }
      // 1:1 → 원본 안에서 가장 큰 정사각형(가운데)
      await t.tap(find.text('1:1'));
      await t.pump();
      // 돌리면 1:1은 그대로, 사진은 가로로 누운다
      await t.tap(find.text('돌리기'));
      await t.pump();
      // 되돌리기 한 번 → 돌리기 전(1:1)
      await t.tap(find.text('되돌리기'));
      await t.pump();
      await t.tap(find.text('완료'));
      await t.pumpAndSettle();
      final c = (await result())!;
      expect(c.turns, 0);
      expect(c.rect, const Rect.fromLTWH(0, 200, 1000, 1000));
      expect(t.takeException(), isNull);
    });

    testWidgets('자른 값으로 다시 열면 그 네모, 원본으로 누르면 전체 · 모서리를 끌면 그만큼', (t) async {
      phone(t);
      var result = await open(t, crop: const PhotoCrop(Rect.fromLTWH(100, 100, 400, 600), 1));
      await t.tap(find.text('완료'));
      await t.pumpAndSettle();
      expect(await result(), const PhotoCrop(Rect.fromLTWH(100, 100, 400, 600), 1), reason: '열고 바로 완료하면 같은 값');

      result = await open(t, crop: const PhotoCrop(Rect.fromLTWH(100, 100, 400, 600), 1));
      await t.tap(find.text('원본으로'));
      await t.pump();
      await t.tap(find.text('완료'));
      await t.pumpAndSettle();
      expect((await result())!.isWhole(const Size(1000, 1400)), isTrue);

      // 원본 전체에서 오른아래 모서리를 사진 가운데까지 끌면 왼위 4분의 1
      result = await open(t);
      final photo = t.getRect(find.byKey(const ValueKey('cropPhoto')));
      final g = await t.startGesture(photo.bottomRight - const Offset(2, 2));
      for (var i = 1; i <= 8; i++) {
        await g.moveTo(Offset.lerp(photo.bottomRight - const Offset(2, 2), photo.center - const Offset(2, 2), i / 8)!);
        await t.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await t.pump();
      await t.tap(find.text('완료'));
      await t.pumpAndSettle();
      final c = (await result())!;
      expect(c.rect.left, 0);
      expect(c.rect.width, closeTo(500, 6));
      expect(c.rect.height, closeTo(700, 6));
      expect(t.takeException(), isNull);
    });
  });
}
