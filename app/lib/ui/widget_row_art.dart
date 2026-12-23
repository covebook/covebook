// 책장 위젯 한 칸의 그림(2026-12-17 사용자 시안 세 가지 '기본형 · 벽 없이 · 투명형'): 홈과 같은 굽기 · 같은 셰이더로 그린 칸을 양옆으로 넓힌다.
// 앱의 칸은 책이 판 양 끝에 붙을 수 있고 그 바깥은 벽이지만, 위젯은 칸 끝이 곧 그림 끝이라 붙은 책이 '끝'이 되어 잘린 것처럼 보였다
// (사용자 '양끝을 너무 타이트하게 잘라서 책이 끝이 되버린 느낌'). 그래서
//   1. 같은 칸을 책 없이 한 번 더 그리고(빈 칸), 왼쪽 반은 왼쪽으로 · 오른쪽 반은 오른쪽으로 옮겨 벽과 판을 넓힌다(가운데는 부드럽게 잇는다).
//      뒷벽부터 쓰므로 옆벽 · 천장의 비스듬한 면은 들어가지 않고, 뒷벽 가장자리의 은은한 그늘이 위젯 가장자리에 온다
//   2. 책이 벽과 판에 드리운 그늘은 '책 있는 칸 ÷ 빈 칸'으로 얻어 넓힌 바탕에 곱한다(빛 계산을 따로 흉내 내지 않는다)
//   3. 그 위에 책과 갈피만 그린 그림을 얹는다
// wide: 벽까지(기본형 · 벽 없이), cut: 판과 책만(투명형). 둘은 같은 크기 · 같은 책 자리다.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart' show Canvas, Color, Offset, Paint, Path, Size;

import '../domain/camera.dart';
import '../domain/geometry.dart';
import '../domain/shelf_row.dart';
import '../domain/vec3.dart';
import '../features/home/home_screen.dart' show ShelfPainter;
import 'bake.dart' show Spot;
import 'book_key.dart';
import 'cover_photo.dart';
import 'metrics.dart' as metrics;
import 'outline.dart';
import 'plane_key.dart';
import 'scene.dart';

/// 구워 둔 한 칸(책 있는 칸이나 빈 칸)
class RowSource {
  const RowSource(this.row, this.atlas, this.spots, this.keys, [this.bookKeys = const {}]);
  final RowCase row;
  final ui.Image atlas;
  final List<Spot> spots;
  final ({PlaneKey wall, PlaneKey floor}) keys;
  final Map<String, BookKey> bookKeys;
}

/// 위젯 한 칸 그림: 화소(RGBA, 알파를 곱한 값)와 책마다 누르는 자리 [왼, 위, 오른, 아래](px)
class WidgetRowArt {
  const WidgetRowArt(this.width, this.height, this.wide, this.cut, this.hits, {int? safe}) : safe = safe ?? width;
  final int width, height;

  /// 가운데에서 꼭 남겨야 하는 폭(px): 네모난 위젯에서 양옆 벽을 잘라도 책이 잘리지 않는 한계
  final int safe;
  final Uint8List wide, cut;
  final List<({String id, double l, double t, double r, double b})> hits;

  Future<ui.Image> wideImage() => _image(wide);
  Future<ui.Image> cutImage() => _image(cut);

  Future<ui.Image> _image(Uint8List px) {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, width, height, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }
}

/// 책 줄 양 끝에서 그림 끝까지 더 두는 폭(구멍 폭 대비, 시안 2.8 ~ 7%)
const widgetEdge = 0.045;

/// 넓힌 그림의 폭(px). 위젯 그림 상한(ShelfWidgetRenderer.MAX_W)과 같다
const widgetArtWidth = 1000;

/// 아이폰 위젯의 칸 하나(폭 ÷ 높이): 가로로 긴 위젯이 안드로이드보다 납작하다(중간 크기 338×158 · 364×170, 흰 테 안은 약 2.3).
/// 책은 같은 크기로 두고 양옆 벽과 판만 더 넓힌다. 네모난 큰 위젯(두 칸)은 위젯이 양옆을 잘라 쓴다. 폭은 3배 화면에 맞춘다
const iosWidgetShape = (ratio: 2.34, width: 1290);

const _size = Size(390, 400);

/// 한 칸의 재료(그리기 명령만 적어 둔 것). 화소로 만드는 일은 나중에 해도 구운 그림이 버려지는 것과 상관없다
class WidgetRowShots {
  WidgetRowShots._(this._full, this._empty, this._books, this._board, this._at, this.safe, this.hits);
  final ui.Picture _full, _empty, _books, _board;
  final _Places _at;

  /// 가운데에서 꼭 남겨야 하는 폭(px)
  final int safe;
  final List<({String id, double l, double t, double r, double b})> hits;

  /// 쓰지 않게 됐을 때
  void dispose() {
    for (final p in [_full, _empty, _books, _board]) {
      p.dispose();
    }
  }
}

/// 한 칸을 그려 둔다. empty: 같은 자리(맨 윗줄인지 아닌지)의 빈 칸.
/// shape: 칸의 폭 ÷ 높이와 그림 폭(px). 없으면 책 줄 양옆에 [widgetEdge]만 둔다(안드로이드 · 스토어 미리보기)
WidgetRowShots shootWidgetRow(RowSource full, RowSource empty, {Map<String, CoverPhoto> photos = const {}, ({double ratio, int width})? shape}) {
  final m = metrics.makeMetrics(_size.width);
  final g = metrics.computeRows(1, m.scale).single;
  final cam = Cam(viewPitchMin);
  final px = Affine(m.scale, m.originX + sideMargin * m.scale, g.baseline);
  Offset at(double x, double y, double z) => toPx(cam, px, Vec3(x, y, z));

  // 구멍 앞 끝과 뒷벽의 화면 자리(dp)
  final hole0 = at(shelfX0, g.space, -frameFront), hole1 = at(shelfX1, g.space, -frameFront);
  final back0 = at(shelfX0, g.space, shelfDepth), back1 = at(shelfX1, g.space, shelfDepth);
  final plank = plankShape((v) => toPx(cam, px, v), m.scale).outline;
  final top = full.row.top ? hole0.dy : g.top;
  final bottom = pathOf(plank).getBounds().bottom;

  final holeW = hole1.dx - hole0.dx;
  final outW = shape?.width ?? widgetArtWidth;
  // 맨 윗줄은 천장까지라 조금 더 높다: 줄마다 책 크기가 달라지지 않게 늘 보통 칸 높이로 폭을 정한다
  final edge = math.max(holeW * widgetEdge, shape == null ? 0.0 : ((bottom - g.top) * shape.ratio - holeW) / 2);
  final k = outW / (holeW + edge * 2); // dp → px

  ui.Picture shot(RowSource s, {bool bare = false, bool plank = true}) {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)
      ..scale(k)
      ..translate(0, -top);
    ShelfPainter(
      rows: [s.row],
      atlases: [s.atlas],
      rowSpots: [s.spots],
      spaces: [g.space],
      keys: [s.keys],
      bookKeys: [s.bookKeys],
      photos: photos,
      contentTop: 0,
      viewport: 0,
      bare: bare,
      plank: plank,
    ).paint(c, _size);
    return rec.endRecording();
  }

  // 넓힌 판의 윤곽(투명형이 남길 자리): 왼쪽 점은 왼쪽으로, 오른쪽 점은 오른쪽으로
  final mid = (hole0.dx + hole1.dx) / 2;
  ui.Picture board() {
    final rec = ui.PictureRecorder();
    final path = Path()..addPolygon([for (final p in plank) Offset((p.dx - hole0.dx + edge + (p.dx < mid ? -edge : edge)) * k, (p.dy - top) * k)], true);
    Canvas(rec).drawPath(path, Paint()..color = const Color(0xFFFFFFFF));
    return rec.endRecording();
  }

  final places = _Places(
    w: (_size.width * k).ceil(),
    // 아래 끝 화소 줄은 판 모서리가 반쯤 비친 줄이라 뺀다(위젯 아래에 어두운 선이 남았다)
    h: ((bottom - top) * k).floor() - 1,
    outW: outW,
    ox: ((hole0.dx - edge) * k).round(),
    edge: edge * k,
    backL: back0.dx * k,
    backR: back1.dx * k,
    backT: full.row.top ? (back0.dy - top) * k : 0,
    frontT: (at(0, 0, -shelfFront).dy - top) * k,
  );
  // 양옆을 자를 수 있는 한계: 책 줄과 그 양옆 [widgetEdge]
  final safe = ((holeW + holeW * widgetEdge * 2) * k).round();
  return WidgetRowShots._(shot(full), shot(empty), shot(full, bare: true, plank: false), board(), places, safe, [
    for (final b in full.row.books)
      () {
        final r = pathOf(bookOutlinePoints(cam, px, b)).getBounds();
        double x(double v) => ((v - hole0.dx + edge) * k).clamp(0, outW).toDouble();
        double y(double v) => ((v - top) * k).clamp(0, places.h).toDouble();
        return (id: b.id, l: x(r.left), t: y(r.top), r: x(r.right), b: y(r.bottom));
      }(),
  ]);
}

/// 그려 둔 칸을 위젯 그림으로 만든다(화소 합치기는 다른 일꾼에서). shots는 다 쓰고 버린다
Future<WidgetRowArt> finishWidgetRow(WidgetRowShots shots) async {
  final p = shots._at;
  try {
    final input = _Input(p, await _pixels(shots._full, p.w, p.h), await _pixels(shots._empty, p.w, p.h), await _pixels(shots._books, p.w, p.h), await _pixels(shots._board, p.outW, p.h));
    final (wide, cut) = await compute(_compose, input);
    return WidgetRowArt(p.outW, p.h, wide, cut, shots.hits, safe: shots.safe);
  } finally {
    shots.dispose();
  }
}

Future<Uint8List> _pixels(ui.Picture pic, int w, int h) async {
  final img = await pic.toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return data!.buffer.asUint8List();
}

class _Input {
  const _Input(this.at, this.full, this.empty, this.books, this.board);
  final _Places at;
  final Uint8List full, empty, books, board;
}

class _Places {
  const _Places({
    required this.w,
    required this.h,
    required this.outW,
    required this.ox,
    required this.edge,
    required this.backL,
    required this.backR,
    required this.backT,
    required this.frontT,
  });

  /// 칸 그림(full · empty · books) 크기, 넓힌 그림 폭(높이는 같다)
  final int w, h, outW;

  /// 넓힌 그림의 왼쪽 끝이 칸 그림의 어디인지(px, 음수일 수 있다)와 넓힌 폭
  final int ox;
  final double edge;

  /// 뒷벽의 왼쪽 · 오른쪽 · 위 끝, 판 앞면의 위 끝(px)
  final double backL, backR, backT, frontT;
}

/// 뒷벽 밖에서 책 그늘이 사라지는 폭(px)
const _fade = 40;

/// 뒷벽 양 끝에서 모서리 곡면이 시작되는 폭(px). 책이 있으면 이 곡면만 조금 어두워져, 벽을 넓히면 그 자리가 세로 띠로 남는다
const _corner = 26;

double _smooth(double t) {
  final x = t.clamp(0.0, 1.0);
  return x * x * (3 - 2 * x);
}

/// 화소 합치기(다른 일꾼에서 돈다). (벽까지, 판과 책만)
(Uint8List, Uint8List) _compose(_Input i) {
  final p = i.at;
  final w = p.w, h = p.h, outW = p.outW;
  final wide = Uint8List(outW * h * 4), cut = Uint8List(outW * h * 4);

  // 1. 책이 드리운 그늘: 책 있는 칸 ÷ 빈 칸(책 화소와 그 둘레 한 칸은 빼고 양옆 값으로 잇는다). 뒷벽 밖(옆벽 · 천장)과 판 앞면에는 없다
  final shade = Float32List(w * h * 3)..fillRange(0, w * h * 3, 1);
  final x0 = p.backL.ceil() + 2, x1 = p.backR.floor() - 2;
  final y0 = p.backT <= 0 ? 0 : p.backT.ceil() + 2, y1 = math.min(h, p.frontT.floor() - 1);
  bool covered(int x, int y) {
    for (var dy = -1; dy <= 1; dy++) {
      final yy = y + dy;
      if (yy < 0 || yy >= h) continue;
      for (var dx = -1; dx <= 1; dx++) {
        final xx = x + dx;
        if (xx >= 0 && xx < w && i.books[(yy * w + xx) * 4 + 3] != 0) return true;
      }
    }
    return false;
  }

  // 그늘을 읽을 왼쪽 · 오른쪽 끝: 모서리 곡면에 책이 없으면 곡면은 빼고 읽는다(책이 있으면 그 책 옆 그늘이라 그대로 둔다)
  bool bookIn(int a, int b) {
    for (var y = y0; y < y1; y++) {
      for (var x = a; x < b; x++) {
        if (i.books[(y * w + x) * 4 + 3] != 0) return true;
      }
    }
    return false;
  }

  final s0 = bookIn(x0, x0 + _corner + 2) ? x0 : x0 + _corner, s1 = bookIn(x1 - _corner - 2, x1) ? x1 : x1 - _corner;
  final ok = Uint8List(w);
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      ok[x] = covered(x, y) ? 0 : 1;
      if (ok[x] == 0) continue;
      final o = (y * w + x) * 4, q = (y * w + x) * 3;
      for (var c = 0; c < 3; c++) {
        shade[q + c] = (i.full[o + c] / math.max(1, i.empty[o + c])).clamp(0.0, 1.25).toDouble();
      }
    }
    // 책 자리: 양옆의 성한 값으로
    var x = x0;
    while (x < x1) {
      if (ok[x] == 1) {
        x++;
        continue;
      }
      var e = x;
      while (e < x1 && ok[e] == 0) {
        e++;
      }
      for (var c = 0; c < 3; c++) {
        final a = x > x0 ? shade[(y * w + x - 1) * 3 + c] : (e < x1 ? shade[(y * w + e) * 3 + c] : 1.0);
        final b = e < x1 ? shade[(y * w + e) * 3 + c] : a;
        for (var j = x; j < e; j++) {
          shade[(y * w + j) * 3 + c] = a + (b - a) * (j - x + 1) / (e - x + 1);
        }
      }
      x = e;
    }
    // 뒷벽 밖으로는 끝 값에서 서서히 없앤다: 판 끝에 붙은 책 바깥쪽에도 그늘이 이어지고, 끊긴 자국이 남지 않는다
    for (final (from, step) in [(s0, -1), (s1 - 1, 1)]) {
      for (var d = 1; d <= _fade; d++) {
        final j = from + step * d;
        if (j < 0 || j >= w) break;
        final t = 1 - _smooth(d / _fade);
        for (var c = 0; c < 3; c++) {
          shade[(y * w + j) * 3 + c] = 1 + (shade[(y * w + from) * 3 + c] - 1) * t;
        }
      }
    }
  }

  // 2. 넓힌 바탕: 왼쪽 반 · 오른쪽 반(가운데 _seam 폭에서 잇는다), 맨 윗줄은 위쪽도 뒷벽 위 끝부터(높이 절반에서 잇는다)
  const seam = 24.0, inset = 2.0;
  final cx = outW / 2, sy = h * 0.5;
  final wallShift = p.backL + inset; // 그림 왼쪽 끝 ↔ 뒷벽 왼쪽 끝
  final liftTop = p.backT <= 0 ? 0.0 : p.backT + inset;
  // 빈 칸의 (x, y) 화소(선형 보간 없이 가까운 화소: 옮김이 정수라 결이 흐려지지 않는다)
  int at(int x, int y) => (y.clamp(0, h - 1) * w + x.clamp(0, w - 1)) * 4;
  final wl = wallShift.round(), wr = (p.backR - inset).round() - outW;
  final bl = p.ox + p.edge.round(), br = p.ox - p.edge.round();
  final lift = liftTop.round();
  for (var y = 0; y < h; y++) {
    final low = liftTop == 0 ? 1.0 : _smooth((y - sy) / (seam * 2) + 0.5);
    for (var x = 0; x < outW; x++) {
      final right = _smooth((x - cx) / (seam * 2) + 0.5);
      final o = (y * outW + x) * 4;
      final sx = x + p.ox;
      final inside = sx >= 0 && sx < w;
      final s = inside ? (y * w + sx) * 3 : -1;
      final b = inside ? (y * w + sx) * 4 : -1;
      final ba = inside ? i.books[b + 3] / 255 : 0.0;
      final boardA = i.board[o + 3] / 255;
      for (var c = 0; c < 3; c++) {
        double pick(int l, int r, int yy) => i.empty[at(x + l, yy) + c] * (1 - right) + i.empty[at(x + r, yy) + c] * right;
        var v = low >= 1 ? pick(wl, wr, y) : pick(wl, wr, y + lift) * (1 - low) + (low > 0 ? pick(wl, wr, y) * low : 0);
        final k = s < 0 ? 1.0 : shade[s + c];
        final book = inside ? i.books[b + c].toDouble() : 0.0;
        v = v * k * (1 - ba) + book;
        wide[o + c] = v.round().clamp(0, 255);
        final plank = boardA == 0 ? 0.0 : pick(bl, br, y) * k * boardA;
        cut[o + c] = (plank * (1 - ba) + book).round().clamp(0, 255);
      }
      wide[o + 3] = 255;
      cut[o + 3] = ((boardA * (1 - ba) + ba) * 255).round().clamp(0, 255);
    }
  }
  return (wide, cut);
}
