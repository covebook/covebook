// 그래픽에서 화소를 읽어 오지 못하는 기기(2026-12-31 안드로이드 17 새 설치의 오류): 읽기가 실패해도 책장 · 표지 · 갈피가 그려진다
import 'dart:ui' as ui;

import 'package:chaekjang/services/error_log.dart';
import 'package:chaekjang/ui/cover_photo.dart';
import 'package:chaekjang/ui/read_pixels.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _image() async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 40, 60), ui.Paint()..color = const Color(0xFF336699));
  return rec.endRecording().toImage(40, 60);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => readPixelsFailsForTest = false);

  testWidgets('읽기가 되면 화소를, 안 되면 오류 없이 null을 준다', (t) async {
    await t.runAsync(() async {
      final img = await _image();
      expect((await readPixels(img))!.lengthInBytes, 40 * 60 * 4);
      readPixelsFailsForTest = true;
      expect(await readPixels(img), isNull);
    });
  });

  testWidgets('표지 여백을 재지 못해도 표지는 쓴다', (t) async {
    await t.runAsync(() async {
      readPixelsFailsForTest = true;
      final img = await _image();
      final p = await CoverPhoto.of(img);
      expect(p.image, same(img));
      expect(p.mat, CoverMat.none);
    });
  });

  test('코드 위치가 빈 오류도 받은 곳을 적는다', () {
    final log = ErrorLog.instance;
    log.resetForTest();
    log.enabledForTest = true;
    log.capture(Exception(''), StackTrace.empty);
    final stack = '${log.queueForTest.single['stack']}';
    expect(stack, contains('no_readback_test.dart'));
    expect(stack, isNot(contains('error_log.dart')));
    log.resetForTest();
    log.enabledForTest = null;
  });
}
