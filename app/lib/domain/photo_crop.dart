// 갈피 사진 자르기(2026-12-01 전후 페이지 댓글 '1:1 3:4 자르기 이런 것도 넣어줘 되돌리기랑'):
// - 자르기는 원본(돌려 세운) 사진 화소의 네모 + 자른 뒤 시계 방향 90° 돌림 수로 적는다. 원본은 그대로 두고 자른 사진만 새로 만든다.
// - 자른 뒤 글자 인식을 다시 돌리지 않는다: 처음 인식한 줄 · 낱말 꼭짓점을 자른 사진 화소로 옮기고, 자른 영역 밖 줄은 뺀다.
//   고른 구절도 같은 줄 · 글자로 옮겨 남긴다(구절 끝이 잘려 나가면 남은 데까지).
library;

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'ocr_select.dart';
import 'ocr_text.dart';

/// 자르기 한 번: 원본 화소의 네모(rect)와 자른 뒤 시계 방향 90° 돌림 수(turns, 0~3)
class PhotoCrop {
  const PhotoCrop(this.rect, [int turns = 0]) : turns = turns % 4;
  final Rect rect;
  final int turns;

  /// 원본 사진 전체 그대로
  factory PhotoCrop.whole(Size img) => PhotoCrop(Offset.zero & img);

  /// 자른 사진의 가로 · 세로
  Size get size => turns.isOdd ? Size(rect.height, rect.width) : rect.size;

  /// 원본 화소 → 자른 사진 화소
  Offset map(Offset p) {
    var q = p - rect.topLeft;
    var h = rect.height, w = rect.width;
    for (var i = 0; i < turns; i++) {
      // 시계 방향 90°: 가로 w · 세로 h 칸의 (x, y) → 가로 h · 세로 w 칸의 (h - y, x)
      q = Offset(h - q.dy, q.dx);
      final t = w;
      w = h;
      h = t;
    }
    return q;
  }

  /// 원본 사진 전체이고 돌리지 않았는지(1화소 안쪽 차이는 같다고 본다)
  bool isWhole(Size img) => turns == 0 && rect.left.abs() < 1 && rect.top.abs() < 1 && (rect.width - img.width).abs() < 1 && (rect.height - img.height).abs() < 1;

  Map<String, Object> toJson() => {'l': rect.left, 't': rect.top, 'w': rect.width, 'h': rect.height, 'turns': turns};

  static PhotoCrop? fromJson(Object? j) {
    if (j is! Map) return null;
    final l = j['l'], t = j['t'], w = j['w'], h = j['h'], k = j['turns'];
    if (l is! num || t is! num || w is! num || h is! num || w <= 0 || h <= 0) return null;
    return PhotoCrop(Rect.fromLTWH(l.toDouble(), t.toDouble(), w.toDouble(), h.toDouble()), k is num ? k.toInt() : 0);
  }

  @override
  bool operator ==(Object other) => other is PhotoCrop && other.rect == rect && other.turns == turns;

  @override
  int get hashCode => Object.hash(rect, turns);
}

/// 사진 전체를 turns번 돌렸을 때 원본 화소 → 돌린 화소(자르기 화면이 돌린 사진 위에서 네모를 다룬다)
Offset turnPoint(Offset p, Size img, int turns) => PhotoCrop(Offset.zero & img, turns).map(p);

/// 네 꼭짓점을 옮긴 뒤 둘러싼 네모
Rect mapRect(Rect r, Offset Function(Offset) f) {
  final ps = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft].map(f).toList();
  final xs = ps.map((p) => p.dx), ys = ps.map((p) => p.dy);
  return Rect.fromLTRB(xs.reduce(math.min), ys.reduce(math.min), xs.reduce(math.max), ys.reduce(math.max));
}

/// 줄 이름(블록 번호, 블록 안 줄 번호)
typedef LineKey = (int, int);

/// 인식 결과를 자른 사진 화소로 옮긴다. 가운데가 자른 영역 밖인 줄은 뺀다(빈 블록도). lines: 원본 줄 → 옮긴 줄
({OcrScan scan, Map<LineKey, LineKey> lines}) cropScan(OcrScan s, PhotoCrop c) {
  final out = c.size;
  final blocks = <OcrBlock>[];
  final geometry = <List<OcrLineGeo>>[];
  final lines = <LineKey, LineKey>{};
  final hasGeo = s.geometry.isNotEmpty;
  final r = s.result;
  for (var b = 0; b < r.blocks.length; b++) {
    final kept = <OcrLine>[];
    final keptGeo = <OcrLineGeo>[];
    for (var l = 0; l < r.blocks[b].lines.length; l++) {
      final line = r.blocks[b].lines[l];
      final geo = s.geoAt(b, l);
      final q = geo?.quad;
      final mid = q != null && q.length == 4
          ? Offset(q.map((p) => p.dx).reduce((a, b) => a + b) / 4, q.map((p) => p.dy).reduce((a, b) => a + b) / 4)
          : Offset((line.left + line.right) / 2, (line.top + line.bottom) / 2);
      final m = c.map(mid);
      if (m.dx < 0 || m.dy < 0 || m.dx > out.width || m.dy > out.height) continue;
      final box = mapRect(Rect.fromLTRB(line.left.toDouble(), line.top.toDouble(), line.right.toDouble(), line.bottom.toDouble()), c.map);
      lines[(b, l)] = (blocks.length, kept.length);
      kept.add((text: line.text, left: box.left.round(), top: box.top.round(), right: box.right.round(), bottom: box.bottom.round(), confidence: line.confidence));
      if (hasGeo) {
        keptGeo.add((
          quad: q == null ? null : [for (final p in q) c.map(p)],
          words: [for (final w in geo?.words ?? const <OcrWordBox>[]) (text: w.text, quad: [for (final p in w.quad) c.map(p)])],
        ));
      }
    }
    if (kept.isEmpty) continue;
    blocks.add((text: kept.map((l) => l.text).join('\n'), lines: kept));
    if (hasGeo) geometry.add(keptGeo);
  }
  return (scan: OcrScan((width: out.width.round(), height: out.height.round(), blocks: blocks), hasGeo ? geometry : const []), lines: lines);
}

/// 고른 구절을 다른 배치로 옮긴다: 같은 줄(lineOf로 바꾼 이름) · 같은 글자. 처음 · 끝 글자가 잘려 나갔으면 구절 안쪽으로 남은 글자까지. 남은 글자가 없으면 null
Span? remapSpan(OcrLayout from, OcrLayout to, LineKey? Function(LineKey) lineOf, Span s) {
  final index = <(int, int, int), int>{};
  for (var i = 0; i < to.glyphs.length; i++) {
    final g = to.glyphs[i];
    final l = to.lines[g.line];
    index[(l.block, l.line, g.char)] = i;
  }
  int? at(int i) {
    if (i < 0 || i >= from.glyphs.length) return null;
    final g = from.glyphs[i];
    final l = from.lines[g.line];
    final k = lineOf((l.block, l.line));
    return k == null ? null : index[(k.$1, k.$2, g.char)];
  }

  int? a, b;
  for (var i = s.$1; i <= s.$2 && a == null; i++) {
    a = at(i);
  }
  for (var i = s.$2; i >= s.$1 && b == null; i--) {
    b = at(i);
  }
  if (a == null || b == null) return null;
  return a <= b ? (a, b) : (b, a);
}

/// 자른 사진의 원본: 원본 사진(주소 · 돌려 세운 가로세로 · 인식)과 지금 자르기, 원본 줄 → 자른 사진 줄
class PageSource {
  PageSource({required this.uri, required this.size, this.scan, required this.crop, this.lines = const {}})
      : _back = {for (final e in lines.entries) e.value: e.key};
  final String uri;
  final Size size;
  final OcrScan? scan;
  final PhotoCrop crop;
  final Map<LineKey, LineKey> lines;
  final Map<LineKey, LineKey> _back;

  /// 자른 사진 줄 → 원본 줄
  LineKey? back(LineKey k) => _back[k];
}

/// 고른 구절을 사진이 바뀐 뒤(자르기 · 원본으로)의 배치로 옮긴다. 원본 줄을 거쳐 잇는다
Span? carrySpan(Span? s, {required OcrLayout? from, PageSource? fromSource, required OcrLayout? to, PageSource? toSource}) {
  if (s == null || from == null || to == null) return null;
  return remapSpan(from, to, (k) {
    final o = fromSource == null ? k : fromSource.back(k);
    if (o == null) return null;
    return toSource == null ? o : toSource.lines[o];
  }, s);
}
