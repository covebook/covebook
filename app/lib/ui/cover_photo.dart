// 표지 사진을 앞표지 면에 꽉 채워 그린다: 그림 바깥 흰 여백은 표지가 아니라서 빼고(whiteMat), 채도는 사진 책 규칙(0.85)으로.
// 지금 앱 ui/book3d/art.tsx PhotoCover와 domain/cover-url whiteMat을 옮긴 것.
// 책 옆면 모양(scene_config/spine_look, 책마다)에 쓰는 그림도 함께 둔다: 실물(YES24 책등 사진)·겹무늬(앞표지 가장자리 줄무늬)
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../domain/binding_material.dart';
import '../domain/color.dart' show hexOf, titleInk;
import '../domain/cover_url.dart' show isSpineImage, spineOfCover;
import '../domain/types.dart' show Book;
import '../scene_config/spine_look.dart';
import '../services/cover_cache.dart' show loadCover, rawImageInLine;

/// 표지 그림 둘레 흰 여백(변마다 잘라 낼 비율)
class CoverMat {
  const CoverMat(this.l, this.t, this.r, this.b);
  final double l;
  final double t;
  final double r;
  final double b;
  static const none = CoverMat(0, 0, 0, 0);
}

const _nearWhite = 245;
const _matMin = 0.01;
const _matMax = 0.07;
const _matLines = [0.2, 0.35, 0.5, 0.65, 0.8];

/// 네 변 모두 거의 흰 띠가 있고 그 폭이 좁을 때만 여백으로 본다(원래 흰 표지는 띠가 없는 변이 있거나 폭이 넓다). 여백이 아니면 null
CoverMat? whiteMat(int width, int height, Uint8List rgba) {
  bool white(int x, int y) {
    final i = (y * width + x) * 4;
    return rgba[i] >= _nearWhite && rgba[i + 1] >= _nearWhite && rgba[i + 2] >= _nearWhite;
  }

  final band = [double.infinity, double.infinity, double.infinity, double.infinity];
  for (final f in _matLines) {
    final row = (height * f).floor(), col = (width * f).floor();
    var l = 0, r = 0, t = 0, b = 0;
    while (l < width && white(l, row)) {
      l++;
    }
    while (r < width && white(width - 1 - r, row)) {
      r++;
    }
    while (t < height && white(col, t)) {
      t++;
    }
    while (b < height && white(col, height - 1 - b)) {
      b++;
    }
    band[0] = math.min(band[0], l.toDouble());
    band[1] = math.min(band[1], r.toDouble());
    band[2] = math.min(band[2], t.toDouble());
    band[3] = math.min(band[3], b.toDouble());
  }
  final l = band[0] / width, r = band[1] / width, t = band[2] / height, b = band[3] / height;
  if ([l, r, t, b].reduce(math.min) < _matMin || [l, r, t, b].reduce(math.max) > _matMax) return null;
  return CoverMat(l, t, r, b);
}

/// 서점이 작은 표지 그림 둘레에 넣은 1화소짜리 어두운 테두리(변마다 잘라 낼 비율). 없으면 null.
/// 큰 그림(XL)에는 없는 선이라 표지가 아니다. 2026-12-22 사용자 '아몬드 책 테두리가 사각선으로 애매하게': 밝은 표지에서 책 가장자리와
/// 책등 이음에 검은 선으로 보였다(책 61권 가운데 15권). 테두리 옆 화소도 선이 번져 있어 두 줄을 뺀다.
/// 원래 가장자리가 어두운 표지(검은 띠가 있는 변)와 가르려고, 맨 끝 화소가 바로 안쪽보다 뚜렷이 어두운 변이 셋 이상일 때만 테두리로 본다
CoverMat? frameLine(int width, int height, Uint8List rgba) {
  if (width < 40 || height < 40) return null;
  double lum(int x, int y) {
    final i = (y * width + x) * 4;
    return 0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2];
  }

  // 변마다 아홉 곳에서 (맨 끝 − 셋 안쪽) 밝기 차이의 가운데 값
  bool lined(double Function(int k, double f) at) {
    final d = [for (var i = 1; i <= 9; i++) at(0, i / 10) - at(3, i / 10)]..sort();
    return d[4] <= -_lineDrop;
  }

  final sides = [
    lined((k, f) => lum(k, (height * f).floor())),
    lined((k, f) => lum((width * f).floor(), k)),
    lined((k, f) => lum(width - 1 - k, (height * f).floor())),
    lined((k, f) => lum((width * f).floor(), height - 1 - k)),
  ];
  if (sides.where((v) => v).length < 3) return null;
  const cut = 2;
  return CoverMat(cut / width, cut / height, cut / width, cut / height);
}

const _lineDrop = 25.0;

/// 표지 이어 쌓기 책등: 앞표지에서 책등과 맞닿는 가장자리 띠를 줄마다 평균 낸 폭 1화소 그림(책등 폭으로 늘린다)과,
/// 제목 색을 고르는 줄 평균색 누적 합(지금 앱 coverEdgeStripe)
class SpineStripe {
  const SpineStripe(this.image, this._acc, this._rows);
  final ui.Image image;
  final Float64List _acc;
  final int _rows;

  /// 책등 세로 구간(머리 0 ~ 꼬리 1)에 놓이는 글자의 색: 그 구간 줄무늬 평균색에 대해 공통 규칙(titleInk).
  /// 위는 검고 아래는 흰 띠인 표지(데미안)에서 한 색이면 위 글자가 묻혀서 글자마다 고른다
  String inkAt(double f0, double f1) {
    final hh = _rows;
    final a = math.max(0, math.min(hh - 1, (f0 * hh).floor()));
    final b = math.max(a + 1, math.min(hh, (f1 * hh).ceil()));
    final mean = [for (var c = 0; c < 3; c++) ((_acc[b * 3 + c] - _acc[a * 3 + c]) / (b - a)).round()];
    return titleInk(hexOf((mean[0] << 16) | (mean[1] << 8) | mean[2]));
  }
}

/// 띠 위치(그림 끝 이음 흐림을 피해 조금 안쪽부터)와 폭(표지 폭에 대한 비율)
const _stripeIn = 0.004;
const _stripeW = 0.012;

({Uint8List pixels, Float64List acc, int rows})? _stripePixels(int iw, int ih, Uint8List rgba, CoverMat m) {
  final x0 = ((m.l + _stripeIn) * iw).round();
  final bw = math.max(2, (_stripeW * iw).round());
  final y0 = (m.t * ih).round();
  final hh = ((1 - m.b) * ih).round() - y0;
  if (hh < 2 || x0 + bw > iw) return null;
  final out = Uint8List(hh * 4);
  final acc = Float64List((hh + 1) * 3);
  for (var y = 0; y < hh; y++) {
    for (var c = 0; c < 3; c++) {
      var v = 0;
      for (var x = 0; x < bw; x++) {
        v += rgba[((y0 + y) * iw + x0 + x) * 4 + c];
      }
      out[y * 4 + c] = (v / bw).round();
      acc[(y + 1) * 3 + c] = acc[y * 3 + c] + v / bw;
    }
    out[y * 4 + 3] = 255;
  }
  return (pixels: out, acc: acc, rows: hh);
}

/// 표지 사진 한 장(그림 + 흰 여백) + 옆면 모양에 쓰는 그림(줄무늬, 실물이면 책등 사진)
class CoverPhoto {
  const CoverPhoto(this.image, this.mat, {this.stripe, this.spine, this.spineMissed = false, this.spineAsked = false});
  final ui.Image image;
  final CoverMat mat;
  final SpineStripe? stripe;

  /// YES24 책등 사진('실물'을 골랐고 좁고 긴 그림이 있을 때만)
  final ui.Image? spine;

  /// 책등 사진을 받으려 했지만 받지 못했다(인터넷이 끊겼거나 늦었다): 책장이 잠시 뒤·앱으로 돌아올 때 다시 받는다
  final bool spineMissed;

  /// 책등 사진까지 찾아 읽은 그림인지(책등 사진이 없는 책도 찾아봤으면 true). 아니면 '실물'인 책에는 다시 읽어야 한다([coverNeedsLoad])
  final bool spineAsked;

  static Future<CoverPhoto> of(ui.Image image, {ui.Image? spine, bool spineMissed = false, bool spineAsked = false}) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    final rgba = data?.buffer.asUint8List();
    final mat = (rgba == null ? null : whiteMat(image.width, image.height, rgba) ?? frameLine(image.width, image.height, rgba)) ?? CoverMat.none;
    SpineStripe? stripe;
    final px = rgba == null ? null : _stripePixels(image.width, image.height, rgba, mat);
    if (px != null) {
      final img = await rawImageInLine(px.pixels, 1, px.rows);
      if (img != null) stripe = SpineStripe(img, px.acc, px.rows);
    }
    return CoverPhoto(image, mat, stripe: stripe, spine: spine, spineMissed: spineMissed, spineAsked: spineAsked);
  }
}

/// 이 책에 고른 옆면 모양으로 책등에 그릴 그림과 제목 색. 사진이면 제목을 쓰지 않는다(사진 안에 있다). null이면 단색
({ui.Image image, String Function(double, double)? ink})? spineArtOf(CoverPhoto? p, SpineLook look) {
  if (p == null) return null;
  switch (look) {
    case SpineLook.photo:
      final s = p.spine;
      return s == null ? null : (image: s, ink: null);
    case SpineLook.stripe:
      final s = p.stripe;
      return s == null ? null : (image: s.image, ink: s.inkAt);
    case SpineLook.color:
      return null;
  }
}

/// '실물'을 고른 책의 표지 주소: 이 표지는 책등 사진도 받는다(같은 표지를 쓰는 책 하나라도 실물이면).
/// 받을 책 목록에서 바로 고른다(책장이 아직 들고 있지 않은 책도 맞게)
Set<String> spinePhotoCovers(Iterable<Book> books) => {for (final b in books) if (b.coverArtUri case final u? when spineLooks.of(b.id) == SpineLook.photo) u};

/// 들고 있는 그림([have])으로 모자라 이 표지를 읽어야 하는지: 아직 없거나, '실물'인데([spine]) 책등 사진을 찾아본 적 없는 그림이다.
/// 책장을 처음 그리는 사이 계정에서 '실물' 설정을 받으면 단색으로 읽어 둔 그림이 그대로 남아 있다가, 아무 책이나 옆면을 바꾸는 순간
/// 나머지가 한꺼번에 실물로 바뀌었다(2026-12-22 사용자)
bool coverNeedsLoad(CoverPhoto? have, {required bool spine}) => have == null || (spine && !have.spineAsked);

final _made = <String, Future<CoverPhoto?>>{};

/// 책등 사진을 못 받은 횟수(표지 주소별). 세 번 못 받으면 이번 실행에서는 단색으로 둔다(없는 그림을 계속 묻지 않게)
final _spineMisses = <String, int>{};
const _spineTries = 3;

/// 표지 사진(주소)을 받아 그릴 준비를 한다: 흰 여백·줄무늬를 재고, [withSpine](이 표지의 책 가운데 '실물'을 고른 책이 있으면)이면 YES24 책등 사진도 받는다.
/// 같은 주소·같은 모양은 한 번만(못 받았으면 다음에 다시). 책등 사진만 못 받았으면 표지는 그대로 쓰고 [CoverPhoto.spineMissed]로 알린다:
/// 전에는 그 결과를 그대로 기억해 앱을 끄기 전까지 '실물'이 단색으로 남았다(2026-12-18)
Future<CoverPhoto?> loadCoverPhoto(String uri, {bool withSpine = false}) {
  final key = '$uri|${withSpine ? 's' : ''}';
  return _made[key] ??= () async {
    final img = await loadCover(uri);
    if (img == null) {
      _made.remove(key);
      return null;
    }
    ui.Image? spine;
    var missed = false;
    final side = withSpine ? spineOfCover(uri, 'XL') : null;
    if (side != null) {
      final s = await loadCover(side);
      // 책등이 없는 책은 YES24가 '이미지 준비중' 대체 그림(넓은 그림)을 주므로 좁고 긴 그림만 쓴다
      if (s != null && isSpineImage(s.width, s.height)) spine = s;
      if (s == null && (_spineMisses[uri] = (_spineMisses[uri] ?? 0) + 1) < _spineTries) {
        missed = true;
        _made.remove(key);
      }
    }
    if (_made.length > 256) _made.remove(_made.keys.first);
    return CoverPhoto.of(img, spine: spine, spineMissed: missed, spineAsked: withSpine);
  }();
}

/// 사진 색 행렬(Flutter 색 행렬 5×4): 채도(휘도는 그대로 두고 회색 쪽으로) 뒤 무광 인쇄 보정(binding_material printed와 같은 식).
/// 2026-11-16 사용자가 세 안(지금·채도 0.7·인쇄 느낌) 가운데 인쇄 느낌을 골랐다
final _photoMatrix = () {
  final m = saturationMatrix(photoSaturation);
  const a = photoContrast, b = photoInkBlack;
  return <double>[
    a * m[0][0], a * m[0][1], a * m[0][2], 0, b, //
    a * m[1][0], a * m[1][1], a * m[1][2], 0, b, //
    a * m[2][0], a * m[2][1], a * m[2][2], 0, b, //
    0, 0, 0, 1, 0,
  ];
}();

/// 면 그림 좌표(0..w, 0..h)에 책등 그림(사진·줄무늬)을 늘려 채운다(지금 앱 fit="fill"), 채도는 사진 규칙
void drawSpineImage(ui.Canvas canvas, ui.Image img, double w, double h) {
  canvas.drawImageRect(
    img,
    ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
    ui.Rect.fromLTWH(0, 0, w, h),
    ui.Paint()
      ..filterQuality = ui.FilterQuality.medium
      ..colorFilter = ui.ColorFilter.matrix(_photoMatrix),
  );
}

/// 면 그림 좌표(0..w, 0..h)에 표지 사진을 꽉 채운다(비율이 다르면 넘치는 쪽을 가운데로 자른다)
void drawPhotoCover(ui.Canvas canvas, CoverPhoto photo, double w, double h) {
  final img = photo.image, m = photo.mat;
  final iw = img.width.toDouble(), ih = img.height.toDouble();
  final k = math.max(w / (iw * (1 - m.l - m.r)), h / (ih * (1 - m.t - m.b)));
  final x = w / 2 - (m.l + (1 - m.l - m.r) / 2) * iw * k;
  final y = h / 2 - (m.t + (1 - m.t - m.b) / 2) * ih * k;
  canvas.save();
  canvas.clipRect(ui.Rect.fromLTWH(0, 0, w, h));
  canvas.drawImageRect(
    img,
    ui.Rect.fromLTWH(0, 0, iw, ih),
    ui.Rect.fromLTWH(x, y, iw * k, ih * k),
    ui.Paint()
      ..filterQuality = ui.FilterQuality.medium
      ..colorFilter = ui.ColorFilter.matrix(_photoMatrix),
  );
  canvas.restore();
}
