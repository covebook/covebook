// 타이머 뒤 흐린 표지(2026-12-17 사용자 '픽셀이 보이니까 안 보이게'): 모눈 같은 줄 · 꺾이는 띠 없이 매끈하고, 흐린 정도와 색은 전과 같고, 흰 글자가 읽힌다
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:chaekjang/features/reading/timer_backdrop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';

const gw = 60, gh = 133, w = 360, h = 800;

/// 검은 바탕 가운데 주황 딱지('소년이 온다' 표지 같은 것)
Uint8List _label({List<int> back = const [20, 24, 14], List<int> mark = const [240, 138, 0]}) {
  final p = Uint8List(gw * gh * 4);
  for (var y = 0; y < gh; y++) {
    for (var x = 0; x < gw; x++) {
      final on = x > 20 && x < 40 && y > 35 && y < 85;
      p.setRange((y * gw + x) * 4, (y * gw + x) * 4 + 4, [...(on ? mark : back), 255]);
    }
  }
  return p;
}

double _at(Uint8List p, int x, int y, int c) {
  // 알갱이를 지우고 본다(5×5 평균)
  var s = 0.0;
  for (var dy = -2; dy <= 2; dy++) {
    for (var dx = -2; dx <= 2; dx++) {
      s += p[((y + dy) * w + x + dx) * 4 + c];
    }
  }
  return s / 25;
}

void main() {
  test('모눈 같은 줄이 없다: 가까운 줄들의 가운데에서 벗어나지 않는다(옆 41칸 평균, 전 그림은 1.18)', () {
    final out = glowPixels((rgba: _label(), gridW: gw, gridH: gh, w: w, h: h)).rgba;
    double row(int x, int y) {
      var s = 0.0;
      for (var dx = -20; dx <= 20; dx++) {
        s += out[(y * w + x + dx) * 4];
      }
      return s / 41;
    }

    for (final x in [40, 180, 320]) {
      for (var y = 8; y < h - 8; y++) {
        final off = (row(x, y) - (row(x, y - 2) + row(x, y + 2)) / 2).abs();
        expect(off, lessThan(0.45), reason: '$x, $y');
      }
    }
  });

  test('흐린 정도와 색은 전과 같다: 제목 높이에서 가운데와 가장자리의 빨강 차이(전 그림에서 잰 값 133)', () {
    final out = glowPixels((rgba: _label(), gridW: gw, gridH: gh, w: w, h: h)).rgba;
    final y = (h * 0.54).round();
    expect(_at(out, w ~/ 2, y, 0) - _at(out, 20, y, 0), closeTo(133, 6));
  });

  test('흰 표지 · 검은 표지에서도 시계 높이의 흰 글자가 읽힌다(대비 4.5 이상), 검은 표지는 회색으로 뜨지 않는다', () {
    double lin(double v) => v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    for (final c in [255, 128, 0]) {
      final out = glowPixels((rgba: _label(back: [c, c, c], mark: [c, c, c]), gridW: gw, gridH: gh, w: w, h: h)).rgba;
      final v = lin(_at(out, w ~/ 2, (h * 0.67).round(), 0) / 255);
      expect(1.05 / (v + 0.05), greaterThan(4.5), reason: '표지 밝기 $c');
      if (c == 0) expect(_at(out, w ~/ 2, 40, 0), lessThan(3));
    }
  });

  testWidgets('표지 그림에서 화면 크기의 그림을 만들고, 배경에 서서히 나타나 실제로 그려진다', (t) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final glow = await t.runAsync(() async {
      final rec = ui.PictureRecorder();
      Canvas(rec).drawColor(const Color(0xFF3366AA), BlendMode.src);
      return blurCover(await rec.endRecording().toImage(200, 300), const Size(360, 800));
    });
    expect((glow!.image.width, glow.image.height), (360, 800));
    const px = (400 * 360 + 180) * 4;
    final want = (await t.runAsync(() => glow.image.toByteData()))!.getUint8(px + 2);
    final key = GlobalKey();
    Future<int> blue() async {
      final box = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await t.runAsync(() async => (await (await box.toImage()).toByteData())!))!.getUint8(px + 2);
    }

    Widget app({bool still = false}) => Directionality(textDirection: TextDirection.ltr, child: RepaintBoundary(key: key, child: CoverBackdrop(key: ValueKey(still), glow: glow, still: still)));
    await t.pumpWidget(app());
    final start = await blue();
    expect((start - want).abs(), greaterThan(20));
    await t.pumpAndSettle();
    expect(await blue(), closeTo(want, 2));
    await t.pumpWidget(app(still: true));
    expect(await blue(), closeTo(want, 2), reason: '동작 줄이기');
  });
}
