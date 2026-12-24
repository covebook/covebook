// 섞기 모드(곱하기 · 닷지)로 그리는 자리: 화소에 맞춘 네모로 좁히고, 이 모드를 쓰는 화면 코드는 모두 그 규칙을 거친다
import 'dart:io';
import 'dart:ui' as ui;

import 'package:chaekjang/ui/blend_clip.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('네모는 그림을 덮는 화소 경계보다 아주 조금 넓다(버림 뒤에도 화소 수가 그대로)', () {
    const b = ui.Rect.fromLTRB(10.3, 20.7, 57.9, 133.2);
    for (final s in [1.0, 2.625, 3.0, 3.5]) {
      for (final (tx, ty) in [(0.0, 0.0), (16.54, -301.27)]) {
        final r = pixelRect(b, s, s, tx, ty);
        double px(double v, double t) => v * s + t;
        final w = r.width * s, h = r.height * s;
        final want = (px(b.right, tx).ceil() - px(b.left, tx).floor(), px(b.bottom, ty).ceil() - px(b.top, ty).floor());
        expect((w.floor(), h.floor()), want);
        expect(w - w.floor(), lessThan(0.02));
        expect(r.left <= b.left && r.top <= b.top && r.right >= b.right && r.bottom >= b.bottom, isTrue);
        // 원점이 화소 경계라 떠 온 밑그림이 옆 화소로 번지지 않는다
        expect(px(r.left, tx) - px(r.left, tx).roundToDouble(), closeTo(0, 0.01));
        expect(px(r.top, ty) - px(r.top, ty).roundToDouble(), closeTo(0, 0.01));
      }
    }
  });

  test('그림으로 굳히는 캔버스(배율 3.5)에서도 그 둘레만 남긴다', () async {
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec)..scale(3.5);
    canvas.save();
    clipForBlend(canvas, const ui.Rect.fromLTRB(2.1, 2.1, 5.2, 5.2));
    canvas.drawPaint(ui.Paint()..color = const ui.Color(0xFFFF0000));
    canvas.restore();
    final img = await rec.endRecording().toImage(35, 35);
    final data = (await img.toByteData())!;
    int alpha(int x, int y) => data.getUint8((y * 35 + x) * 4 + 3);
    // 2.1 × 3.5 = 7.35 → 7, 5.2 × 3.5 = 18.2 → 19
    expect([alpha(5, 10), alpha(7, 10), alpha(18, 10), alpha(20, 10)], [0, 255, 255, 0]);
    expect([alpha(10, 5), alpha(10, 7), alpha(10, 18), alpha(10, 20)], [0, 255, 255, 0]);
  });

  test('곱하기 · 닷지를 쓰는 코드는 모두 clipForBlend로 자리를 좁힌다', () {
    final blend = RegExp(r'BlendMode\.(multiply|colorDodge|colorBurn|overlay|softLight|hardLight|screen|darken|lighten|difference|exclusion|hue|saturation|color|luminosity)\b');
    final missing = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && !f.path.endsWith('ui/bake.dart') && blend.hasMatch(f.readAsStringSync()) && !f.readAsStringSync().contains('clipForBlend(')) f.path,
    ];
    // bake.dart는 셰이더를 미리 만들려고 1화소씩 그려 볼 뿐이다
    expect(missing, isEmpty);
  });
}
