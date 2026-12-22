// 서점이 작은 표지 그림 둘레에 넣은 어두운 1화소 테두리(2026-12-22 사용자 '아몬드 책 테두리가 사각선으로 애매하게')와,
// 책장을 처음 그리는 사이 '실물' 설정을 받으면 책등 사진 없이 읽어 둔 그림을 다시 읽는 규칙(같은 날 '한 권을 바꾸니 나머지가 전부 실물책이 됨')
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:chaekjang/ui/cover_photo.dart';
import 'package:flutter_test/flutter_test.dart';

typedef Px = (int, int, int) Function(int x, int y);

Uint8List _px(int w, int h, Px at) {
  final o = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final (r, g, b) = at(x, y);
      o.setAll((y * w + x) * 4, [r, g, b, 255]);
    }
  }
  return o;
}

const w = 257, h = 400;
const pink = (231, 195, 197), line = (99, 78, 75);
bool _edge(int x, int y) => x == 0 || y == 0 || x == w - 1 || y == h - 1;

Future<ui.Image> _image(Uint8List rgba) async {
  final desc = ui.ImageDescriptor.raw(await ui.ImmutableBuffer.fromUint8List(rgba), width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
  return (await (await desc.instantiateCodec()).getNextFrame()).image;
}

void main() {
  test('네 변에 어두운 한 줄이 있으면 두 화소씩 잘라 낸다', () {
    final m = frameLine(w, h, _px(w, h, (x, y) => _edge(x, y) ? line : pink))!;
    expect(m.l, closeTo(2 / w, 1e-9));
    expect(m.t, closeTo(2 / h, 1e-9));
    expect(m.r, closeTo(2 / w, 1e-9));
    expect(m.b, closeTo(2 / h, 1e-9));
  });

  test('아래가 검은 띠라 그 변의 선이 안 보여도(아몬드) 나머지 세 변으로 안다', () {
    expect(frameLine(w, h, _px(w, h, (x, y) => y > 320 ? (1, 1, 1) : _edge(x, y) ? line : pink)), isNotNull);
  });

  test('테두리가 없는 표지는 그대로: 한 색, 아래만 어두운 띠, 두 변만 어두운 그림, 가장자리로 서서히 어두워지는 그림', () {
    expect(frameLine(w, h, _px(w, h, (x, y) => pink)), isNull);
    expect(frameLine(w, h, _px(w, h, (x, y) => y > 320 ? (10, 10, 10) : pink)), isNull);
    expect(frameLine(w, h, _px(w, h, (x, y) => x == 0 || y == 0 ? line : pink)), isNull);
    expect(frameLine(w, h, _px(w, h, (x, y) {
      final d = [x, y, w - 1 - x, h - 1 - y].reduce((a, b) => a < b ? a : b);
      final v = 120 + (d > 40 ? 100 : d * 100 ~/ 40);
      return (v, v, v);
    })), isNull);
  });

  test('흰 표지에 밝은 회색 선은 표지로 둔다(뚜렷이 어두울 때만)', () {
    expect(frameLine(w, h, _px(w, h, (x, y) => _edge(x, y) ? (238, 238, 238) : (252, 252, 252))), isNull);
  });

  testWidgets('표지 사진을 만들 때 테두리를 뺀다. 줄무늬 책등도 선 색을 먹지 않는다', (t) async {
    await t.runAsync(() async {
      final p = await CoverPhoto.of(await _image(_px(w, h, (x, y) => _edge(x, y) ? line : pink)));
      expect(p.mat.l, greaterThan(0));
      final d = (await p.stripe!.image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      for (var y = 0; y < p.stripe!.image.height; y++) {
        expect(d.getUint8(y * 4), 231);
      }
    });
  });

  testWidgets('실물인데 책등 사진을 찾아본 적 없는 그림이면 다시 읽는다', (t) async {
    await t.runAsync(() async {
      final img = await _image(_px(w, h, (x, y) => pink));
      final plain = await CoverPhoto.of(img), asked = await CoverPhoto.of(img, spineAsked: true);
      expect(coverNeedsLoad(null, spine: false), isTrue);
      expect(coverNeedsLoad(plain, spine: false), isFalse);
      expect(coverNeedsLoad(plain, spine: true), isTrue);
      // 찾아봤지만 책등 사진이 없는 책은 다시 묻지 않는다
      expect(coverNeedsLoad(asked, spine: true), isFalse);
      expect(coverNeedsLoad(asked, spine: false), isFalse);
    });
  });
}
