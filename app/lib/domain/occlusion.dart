// 화면에서 두 책이 겹칠 때 어느 책이 앞인지와 얼마나 가리는지(눈에서 책 상자까지 곧은 길로 잰다). 그리는 차례(ui/scene bookPaintOrder)와
// 옆 책을 가리지 않게 벌리기(clear_view)가 같은 계산을 쓴다.
library;

import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'book3.dart';
import 'camera.dart';
import 'vec3.dart';

/// 이만큼까지는 가린 것으로 보지 않는다(DU, 약 2mm): 나란히 꽂은 책도 앞뒤 자리가 조금씩 달라 원근으로 이 정도는 겹쳐 보인다
const hideTolerance = 1.5;

/// 앞을 향한 면으로 보는 정도(눈 쪽을 향한 몫). 곧게 꽂은 책의 앞표지는 거의 옆을 봐 원래 옆 책에 가려 있다
const _facingMin = 0.2;

Offset _onScreen(Eye e, Vec3 p) {
  final k = e.dist / (e.dist + p.z);
  return Offset(e.x + (p.x - e.x) * k, e.y + (p.y - e.y) * k);
}

/// 볼록 껍질(반시계)
List<Offset> _hull(List<Offset> pts) {
  final p = [...pts]..sort((a, b) => a.dx != b.dx ? a.dx.compareTo(b.dx) : a.dy.compareTo(b.dy));
  double cross(Offset o, Offset a, Offset b) => (a.dx - o.dx) * (b.dy - o.dy) - (a.dy - o.dy) * (b.dx - o.dx);
  List<Offset> half(Iterable<Offset> q) {
    final out = <Offset>[];
    for (final c in q) {
      while (out.length >= 2 && cross(out[out.length - 2], out.last, c) <= 0) {
        out.removeLast();
      }
      out.add(c);
    }
    return out..removeLast();
  }

  return [...half(p), ...half(p.reversed)];
}

/// 높이 y에서 볼록 다각형의 가로 범위(안 닿으면 null)
({double lo, double hi})? _spanAt(List<Offset> poly, double y) {
  var lo = double.infinity, hi = double.negativeInfinity;
  for (var i = 0; i < poly.length; i++) {
    final a = poly[i], b = poly[(i + 1) % poly.length];
    if ((a.dy - y) * (b.dy - y) > 0) continue;
    final x = a.dy == b.dy ? null : a.dx + (b.dx - a.dx) * (y - a.dy) / (b.dy - a.dy);
    for (final v in x == null ? [a.dx, b.dx] : [x]) {
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
  }
  return hi < lo ? null : (lo: lo, hi: hi);
}

/// 줄에 선 책 한 권의 화면 모습(윤곽과 앞을 향한 면). 화면 자리는 z = 0 면의 DU
class Silhouette {
  Silhouette(this.book, Eye eye)
      : ax = rot(book.roll, book.yaw, const Vec3(1, 0, 0), book.spin, book.pitch),
        ay = rot(book.roll, book.yaw, const Vec3(0, 1, 0), book.spin, book.pitch),
        az = rot(book.roll, book.yaw, const Vec3(0, 0, 1), book.spin, book.pitch) {
    final cs = [for (final c in corners(book)) _onScreen(eye, c)];
    outline = _hull(cs);
    x0 = outline.map((p) => p.dx).reduce(math.min);
    x1 = outline.map((p) => p.dx).reduce(math.max);
    faces = [
      for (final f in FaceId.values)
        if (facing(eye, book, f) >= _facingMin)
          (poly: _hull([for (final i in faceCorners(f)) cs[i]]), n: rot(book.roll, book.yaw, faceNormal(f), book.spin, book.pitch), at: faceCenter(book, f)),
    ];
  }

  final Book3 book;
  final Vec3 ax, ay, az;
  late final List<Offset> outline;
  late final double x0, x1;
  late final List<({List<Offset> poly, Vec3 n, Vec3 at})> faces;

  static double _dot(Vec3 a, Vec3 b) => a.x * b.x + a.y * b.y + a.z * b.z;

  /// 눈에서 점 [q]로 가는 길을 이 책이 막는가
  bool blocks(Eye e, Vec3 q) {
    final eye = Vec3(e.x, e.y, -e.dist);
    final o = eye - book.t, d = q - eye;
    var t0 = 0.0, t1 = 1.0 - 1e-6;
    for (final (axis, len) in [(ax, book.dims.t), (ay, book.dims.h), (az, book.dims.w)]) {
      final oo = _dot(o, axis), dd = _dot(d, axis);
      if (dd.abs() < 1e-9) {
        if (oo < 0 || oo > len) return false;
        continue;
      }
      final a = -oo / dd, b = (len - oo) / dd;
      t0 = math.max(t0, math.min(a, b));
      t1 = math.min(t1, math.max(a, b));
    }
    return t1 > t0;
  }
}

/// 화면 점 (x, y)에서 면 [f]가 책 [near]에 가려 있는지: 눈에서 그 면 위의 점까지 가는 길을 near가 막으면 가린 것
bool _covers(Eye e, Silhouette near, ({List<Offset> poly, Vec3 n, Vec3 at}) f, double x, double y) {
  final dir = Vec3(x - e.x, y - e.y, e.dist), eye = Vec3(e.x, e.y, -e.dist);
  final den = Silhouette._dot(dir, f.n);
  if (den.abs() < 1e-9) return false;
  return near.blocks(e, eye + dir * (Silhouette._dot(f.at - eye, f.n) / den));
}

/// 왼쪽 책 [a]와 오른쪽 책 [b]가 화면에서 서로의 앞을 향한 면을 가리지 않으려면 더 벌려야 하는 거리(DU). 가리지 않으면 0
double hiddenGap(Eye e, Silhouette a, Silhouette b) {
  if (a.x1 - b.x0 <= hideTolerance || b.x1 - a.x0 <= hideTolerance) return 0;
  var need = 0.0;
  for (final (near, far, nearLeft) in [(a, b, true), (b, a, false)]) {
    for (final f in far.faces) {
      final ys = [for (final p in near.outline) p.dy, for (final p in f.poly) p.dy];
      final lo = math.max(near.outline.map((p) => p.dy).reduce(math.min), f.poly.map((p) => p.dy).reduce(math.min));
      final hi = math.min(near.outline.map((p) => p.dy).reduce(math.max), f.poly.map((p) => p.dy).reduce(math.max));
      if (hi - lo < 1) continue;
      for (final y in {lo + 0.01, (lo + hi) / 2, hi - 0.01, for (final v in ys) if (v > lo && v < hi) v}) {
        final s = _spanAt(near.outline, y), t = _spanAt(f.poly, y);
        if (s == null || t == null) continue;
        final from = math.max(s.lo, t.lo), to = math.min(s.hi, t.hi);
        if (to - from <= hideTolerance) continue;
        // 겹친 데 가운데에서 어느 책이 앞인지: 그 면 위의 점까지 눈길을 near가 막으면 가린 것
        if (!_covers(e, near, f, (from + to) / 2, y)) continue;
        need = math.max(need, nearLeft ? s.hi - t.lo : t.hi - s.lo);
      }
    }
  }
  return need;
}

/// 화면에서 왼쪽 책 [a]의 윤곽이 오른쪽 책 [b]의 윤곽을 넘어선 거리(DU, 사이가 떠 있으면 음수). 높이가 안 겹치면 −∞
double outlineOverlap(Silhouette a, Silhouette b) {
  final ya = a.outline.map((p) => p.dy), yb = b.outline.map((p) => p.dy);
  final lo = math.max(ya.reduce(math.min), yb.reduce(math.min)), hi = math.min(ya.reduce(math.max), yb.reduce(math.max));
  if (hi - lo < 1) return double.negativeInfinity;
  var over = double.negativeInfinity;
  for (final y in {lo + 0.01, hi - 0.01, for (final v in [...ya, ...yb]) if (v > lo && v < hi) v}) {
    final s = _spanAt(a.outline, y), t = _spanAt(b.outline, y);
    if (s != null && t != null) over = math.max(over, s.hi - t.lo);
  }
  return over;
}

/// 두 책이 화면에서 겹치면 앞에 보이는 쪽(앞을 향한 면을 가리는 쪽): a면 1, b면 −1, 겹치지 않거나 살짝(0.6DU 아래) 겹치면 0
int frontOf(Eye e, Silhouette sa, Silhouette sb) {
  if (sa.x1 - sb.x0 <= 0.6 || sb.x1 - sa.x0 <= 0.6) return 0;
  for (final (near, far, sign) in [(sa, sb, 1), (sb, sa, -1)]) {
    for (final f in far.faces) {
      final lo = math.max(near.outline.map((p) => p.dy).reduce(math.min), f.poly.map((p) => p.dy).reduce(math.min));
      final hi = math.min(near.outline.map((p) => p.dy).reduce(math.max), f.poly.map((p) => p.dy).reduce(math.max));
      for (var k = 1; k < 8 && hi - lo > 1; k++) {
        final y = lo + (hi - lo) * k / 8, s = _spanAt(near.outline, y), t = _spanAt(f.poly, y);
        if (s == null || t == null) continue;
        final from = math.max(s.lo, t.lo), to = math.min(s.hi, t.hi);
        if (to - from > 0.6 && _covers(e, near, f, (from + to) / 2, y)) return sign;
      }
    }
  }
  return 0;
}
