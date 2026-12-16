// 문장 고르기(2026-12-01 사용자 시안 '남길 문장을 손가락으로 그어 보세요'): 사진 위에서 그은 자리를 인식한 글자 자리로 바꿔 구절을 고른다.
// - 인식은 한 번만 하고(OcrScan), 긋거나 손잡이를 옮길 때는 처음 받은 글자와 자리만 쓴다.
// - 자리는 모두 사진 화소(돌려 세운 그림 기준). 화면에 줄이거나 키운 배율은 부르는 쪽이 사진 화소로 바꿔 넘긴다.
// - 줄마다 네 꼭짓점으로 읽는 방향(기운 사진도)과 줄 높이를 잡고, 낱말 상자(없으면 줄 상자)를 글자 폭 비율로 나눠 글자 하나하나의 자리를 만든다.
// - 읽는 차례: 가로로 겹치는 블록끼리 한 단으로 묶어 단은 왼쪽부터, 단 안은 위부터(옆 쪽 가장자리 글자가 본문 줄 사이에 끼지 않게). 기운 사진은 바로 세운 자리로 견준다.
// - 고른 구절의 글은 고른 줄만 남긴 인식 결과를 ocr_text.readOcr로 잇는다(줄바꿈 설정 · 낱말 잇기 규칙이 전체 인식과 같다)
library;

import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'ocr_text.dart';

/// 네 꼭짓점(왼위 · 오른위 · 오른아래 · 왼아래, 사진 화소)
typedef Quad = List<Offset>;

/// 인식한 낱말 하나(띄어 쓴 덩어리)와 그 상자
typedef OcrWordBox = ({String text, Quad quad});

/// 인식 한 줄의 자리: 줄 꼭짓점(없으면 줄 상자로)과 낱말 상자들(없거나 줄 글과 안 맞으면 줄 상자를 글자 폭으로 나눈다)
typedef OcrLineGeo = ({Quad? quad, List<OcrWordBox> words});

/// 인식 한 번의 결과: 글(블록 · 줄)과 같은 차례의 자리(geometry[블록][줄]). 자리가 없는 기기 · 시험은 빈 목록
class OcrScan {
  const OcrScan(this.result, [this.geometry = const []]);
  final OcrResult result;
  final List<List<OcrLineGeo>> geometry;

  OcrLineGeo? geoAt(int block, int line) => block < geometry.length && line < geometry[block].length ? geometry[block][line] : null;

  bool get empty => result.blocks.every((b) => b.lines.every((l) => l.text.trim().isEmpty));
}

/// 글자 하나: 줄 번호(읽는 차례), 줄 글 안 자리, 낱말 번호(전체), 줄 방향으로 시작 · 끝(u0 · u1, 사진 화소)
typedef Glyph = ({int line, int char, int word, double u0, double u1});

/// 고른 구절: 처음 · 끝 글자(Glyph 번호, 처음 <= 끝)
typedef Span = (int, int);

/// 읽는 차례로 늘어놓은 줄 하나: 꼭짓점 원점 o(왼위), 읽는 방향 dir, 아래쪽 n, 길이, 높이
class LayoutLine {
  LayoutLine({required this.block, required this.line, required this.text, required this.o, required this.dir, required this.len, required this.h, required this.box});
  final int block, line;
  final String text;
  final Offset o, dir;
  final double len, h;
  final OcrLine box;
  int first = 0, last = -1; // 이 줄 글자 번호 범위(빈 줄이 아니면 first <= last)

  Offset get n => Offset(-dir.dy, dir.dx);
  Offset at(double u, double v) => o + dir * u + n * v;
  double u(Offset p) => _dot(p - o, dir);
  double v(Offset p) => _dot(p - o, n);
}

double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;

/// 글자 폭 비율: 한글 · 한자 · 전각 1, 마침표 · 쉼표 · 따옴표 0.35, 그 밖(라틴 · 숫자) 0.58, 빈칸 0.33
double _weight(int c) {
  if ((c >= 0xAC00 && c <= 0xD7A3) || (c >= 0x3130 && c <= 0x318F) || (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3000 && c <= 0x303F) || (c >= 0xFF00 && c <= 0xFFEF)) return 1;
  if (c == 0x20 || c == 0x09) return 0.33;
  if ('.,:;\'"`!|·’‘”“'.codeUnits.contains(c)) return 0.35;
  return 0.58;
}

bool _space(int c) => c == 0x20 || c == 0x09 || c == 0xA0 || c == 0x3000;

/// 줄 글을 낱말(띄어 쓴 덩어리)로: [처음, 끝) 글자 자리
List<(int, int)> _tokens(String t) {
  final out = <(int, int)>[];
  var i = 0;
  while (i < t.length) {
    if (_space(t.codeUnitAt(i))) {
      i++;
      continue;
    }
    var j = i;
    while (j < t.length && !_space(t.codeUnitAt(j))) {
      j++;
    }
    out.add((i, j));
    i = j;
  }
  return out;
}

class OcrLayout {
  OcrLayout(this.scan) {
    _build();
  }

  final OcrScan scan;
  final lines = <LayoutLine>[];
  final glyphs = <Glyph>[];

  bool get isEmpty => glyphs.isEmpty;

  /// 사진 속 글줄의 방향(긴 줄일수록 크게 치는 평균). 꼭짓점이 없으면 가로
  static Offset _tilt(OcrScan s) {
    var sum = Offset.zero;
    for (final b in s.geometry) {
      for (final l in b) {
        final q = l.quad;
        if (q != null && q.length == 4) sum += q[1] - q[0];
      }
    }
    final len = sum.distance;
    return len < 1 ? const Offset(1, 0) : sum / len;
  }

  /// 블록 차례: 가로로 겹치는 블록을 한 단으로, 단은 왼쪽부터 · 단 안은 위부터.
  /// 자리는 줄 꼭짓점을 글줄 방향으로 바로 세워 잰다: 책이 5°만 기울어도 긴 아랫줄의 오른쪽 끝이 짧은 윗줄보다 높아
  /// 문장 차례가 뒤바뀌고 긋지 않은 머리글이 끼었다(2026-12-17 QA)
  static List<int> readingOrder(OcrScan scan) {
    final r = scan.result;
    final dir = _tilt(scan), n = Offset(-dir.dy, dir.dx);
    final ext = <int, (double, double, double)>{}; // 블록 → (왼, 오른, 위)
    for (var b = 0; b < r.blocks.length; b++) {
      final corners = <Offset>[];
      for (var li = 0; li < r.blocks[b].lines.length; li++) {
        final l = r.blocks[b].lines[li];
        if (l.text.trim().isEmpty || l.right <= l.left) continue;
        final q = scan.geoAt(b, li)?.quad;
        corners.addAll(q != null && q.length == 4
            ? q
            : [for (final x in [l.left, l.right]) for (final y in [l.top, l.bottom]) Offset(x.toDouble(), y.toDouble())]);
      }
      if (corners.isEmpty) continue;
      final us = corners.map((p) => _dot(p, dir));
      ext[b] = (us.reduce(math.min), us.reduce(math.max), corners.map((p) => _dot(p, n)).reduce(math.min));
    }
    final noGeo = [for (var b = 0; b < r.blocks.length; b++) if (!ext.containsKey(b) && r.blocks[b].lines.any((l) => l.text.trim().isNotEmpty)) b];
    final byTop = ext.keys.toList()..sort((a, b) => ext[a]!.$3.compareTo(ext[b]!.$3));
    final cols = <({double l, double r, List<int> blocks})>[];
    for (final b in byTop) {
      final (l, rr, _) = ext[b]!;
      final w = math.max(1.0, rr - l);
      // 여러 단에 걸치면 그 단들을 하나로 합친다(오른쪽 위 머리글과 짧은 첫 줄이 다른 단이 됐다가 긴 줄이 머리글 단에 붙어 차례가 섞였다)
      final hit = cols.where((c) => math.min(c.r, rr) - math.max(c.l, l) >= 0.3 * math.min(w, c.r - c.l)).toList();
      cols.removeWhere(hit.contains);
      final blocks = [for (final c in hit) ...c.blocks, b]..sort((a, b) => ext[a]!.$3.compareTo(ext[b]!.$3));
      cols.add((l: hit.fold(l, (a, c) => math.min(a, c.l)), r: hit.fold(rr, (a, c) => math.max(a, c.r)), blocks: blocks));
    }
    cols.sort((a, b) => a.l.compareTo(b.l));
    return [for (final c in cols) ...c.blocks, ...noGeo];
  }

  void _build() {
    final r = scan.result;
    var wordNo = 0;
    for (final b in readingOrder(scan)) {
      final block = r.blocks[b];
      for (var li = 0; li < block.lines.length; li++) {
        final box = block.lines[li];
        final text = box.text;
        final toks = _tokens(text);
        if (toks.isEmpty) continue;
        final geo = scan.geoAt(b, li);
        final line = _axis(b, li, box, geo?.quad);
        // 줄 방향으로 낱말마다 [시작, 끝]: 낱말 상자가 줄 글의 낱말 수와 맞으면 그 상자, 아니면 줄 길이를 글자 폭으로 나눈다
        final words = geo?.words ?? const <OcrWordBox>[];
        final spans = <(double, double)>[];
        if (words.length == toks.length && words.every((w) => w.quad.length == 4)) {
          for (final w in words) {
            final us = w.quad.map(line.u);
            spans.add((us.reduce(math.min), us.reduce(math.max)));
          }
        } else {
          final total = [for (var i = 0; i < text.length; i++) _weight(text.codeUnitAt(i))].fold<double>(0, (a, x) => a + x);
          final unit = total > 0 ? line.len / total : 0.0;
          var u = 0.0;
          var at = 0;
          for (final (s, e) in toks) {
            for (; at < s; at++) {
              u += _weight(text.codeUnitAt(at)) * unit;
            }
            final u0 = u;
            for (; at < e; at++) {
              u += _weight(text.codeUnitAt(at)) * unit;
            }
            spans.add((u0, u));
          }
        }
        line.first = glyphs.length;
        for (var k = 0; k < toks.length; k++) {
          final (s, e) = toks[k];
          final (u0, u1) = spans[k];
          final ws = [for (var i = s; i < e; i++) _weight(text.codeUnitAt(i))];
          final sum = ws.fold<double>(0, (a, x) => a + x);
          var u = u0;
          for (var i = s; i < e; i++) {
            final du = sum > 0 ? (u1 - u0) * ws[i - s] / sum : 0.0;
            glyphs.add((line: lines.length, char: i, word: wordNo, u0: u, u1: u + du));
            u += du;
          }
          wordNo++;
        }
        line.last = glyphs.length - 1;
        lines.add(line);
      }
    }
  }

  static LayoutLine _axis(int b, int li, OcrLine box, Quad? q) {
    if (q != null && q.length == 4) {
      final d = q[1] - q[0];
      final len = d.distance;
      if (len >= 1) {
        final dir = d / len;
        final n = Offset(-dir.dy, dir.dx);
        final h = (_dot(q[3] - q[0], n) + _dot(q[2] - q[1], n)) / 2;
        if (h >= 1) return LayoutLine(block: b, line: li, text: box.text, o: q[0], dir: dir, len: len, h: h, box: box);
      }
    }
    return LayoutLine(
      block: b,
      line: li,
      text: box.text,
      o: Offset(box.left.toDouble(), box.top.toDouble()),
      dir: const Offset(1, 0),
      len: math.max(1, box.right - box.left).toDouble(),
      h: math.max(1, box.bottom - box.top).toDouble(),
      box: box,
    );
  }

  /// 사진 화소 p에 가장 가까운 글자. reach: 가장 가까운 줄이 줄 높이의 몇 배보다 멀면 null(빈 곳을 누름)
  int? hit(Offset p, {double reach = double.infinity}) {
    LayoutLine? best;
    var bestScore = double.infinity;
    for (final l in lines) {
      final u = l.u(p), v = l.v(p);
      final dv = v < 0 ? -v : (v > l.h ? v - l.h : 0.0);
      final du = u < 0 ? -u : (u > l.len ? u - l.len : 0.0);
      // 줄 끝을 지나 그어도 그 줄로(옆 거리는 덜 친다). 위아래는 줄 높이로 견준다
      final score = dv / l.h + 0.25 * du / l.h;
      if (score < bestScore) {
        bestScore = score;
        best = l;
      }
    }
    if (best == null || bestScore > reach) return null;
    final u = best.u(p);
    var pick = best.first;
    var gap = double.infinity;
    for (var g = best.first; g <= best.last; g++) {
      final x = glyphs[g];
      if (u >= x.u0 && u <= x.u1) return g;
      final d = u < x.u0 ? x.u0 - u : u - x.u1;
      if (d < gap) {
        gap = d;
        pick = g;
      }
    }
    return pick;
  }

  /// 글자 g가 든 낱말의 처음 · 끝 글자
  Span wordOf(int g) {
    final w = glyphs[g].word;
    var a = g, b = g;
    while (a > 0 && glyphs[a - 1].word == w) {
      a--;
    }
    while (b < glyphs.length - 1 && glyphs[b + 1].word == w) {
      b++;
    }
    return (a, b);
  }

  /// 두 끝(차례 상관없이)을 고른 구절로
  static Span span(int a, int b) => a <= b ? (a, b) : (b, a);

  /// 형광펜: 고른 줄마다 고른 글자 길이만큼의 네 꼭짓점(사진 화소). pad: 줄 높이에 대한 위아래 여유
  List<Quad> marks(Span s, {double pad = 0.1}) {
    final out = <Quad>[];
    final (a, b) = s;
    for (var li = glyphs[a].line; li <= glyphs[b].line; li++) {
      final l = lines[li];
      final u0 = li == glyphs[a].line ? glyphs[a].u0 : glyphs[l.first].u0;
      final u1 = li == glyphs[b].line ? glyphs[b].u1 : glyphs[l.last].u1;
      final p = pad * l.h;
      out.add([l.at(u0, -p), l.at(u1, -p), l.at(u1, l.h + p), l.at(u0, l.h + p)]);
    }
    return out;
  }

  /// 손잡이 자리: 처음 손잡이는 첫 글자 앞 모서리(위 · 아래), 끝 손잡이는 끝 글자 뒤 모서리(위 · 아래)
  ({Offset top, Offset bottom}) startEdge(int g) {
    final x = glyphs[g], l = lines[x.line];
    return (top: l.at(x.u0, 0), bottom: l.at(x.u0, l.h));
  }

  ({Offset top, Offset bottom}) endEdge(int g) {
    final x = glyphs[g], l = lines[x.line];
    return (top: l.at(x.u1, 0), bottom: l.at(x.u1, l.h));
  }

  /// 고른 줄 높이(손잡이 크기를 맞출 때)
  double lineHeight(int g) => lines[glyphs[g].line].h;

  /// 줄 사이(앞 줄 아래 끝 → 다음 줄 위 끝, 줄 방향에 수직) 보통 값과 줄 높이 보통 값(문단 나누기 기준)
  late final ({double gap, double h}) _metrics = () {
    double q(List<double> xs, double at) {
      if (xs.isEmpty) return 0;
      final s = [...xs]..sort();
      return s[math.min(s.length - 1, (at * (s.length - 1)).round())];
    }

    final gaps = <double>[];
    for (var i = 1; i < lines.length; i++) {
      final g = _gap(lines[i - 1], lines[i]);
      if (g != null && g >= 0) gaps.add(g);
    }
    return (gap: q(gaps, 0.3), h: q([for (final l in lines) l.h], 0.5));
  }();

  /// 바로 아래 줄이면 두 줄 사이 틈(같은 단에서 아래로 이어질 때만), 아니면 null
  static double? _gap(LayoutLine a, LayoutLine b) {
    final pitch = _dot(b.o - a.o, a.n);
    if (pitch <= 0) return null;
    final side = _dot(b.o - a.o, a.dir);
    if (side > a.len || side < -b.len) return null;
    return pitch - a.h;
  }

  /// 고른 구절에서 b 줄이 새 문단인가: 줄 사이가 보통보다 크게 벌었거나(빈 줄 · 연 구분),
  /// 앞 줄이 문장으로 끝나고 b 줄이 들여 썼다(한국 책의 문단 첫 줄). 인식 모델의 블록 나누기는 따르지 않는다
  /// (2026-12-01 에뮬 확인: 같은 문단 두 줄이 다른 블록으로 와 사이에 빈 줄이 끼었다)
  bool _newParagraph(LayoutLine a, LayoutLine b) {
    final g = _gap(a, b);
    if (g == null) return a.block != b.block;
    final m = _metrics;
    if (g > math.max(m.gap * 1.8, m.gap + 0.5 * m.h)) return true;
    final indent = _dot(b.o - a.o, a.dir) + (glyphs[b.first].u0 - glyphs[a.first].u0);
    return indent >= 0.8 * m.h && RegExp('[.!?。…"”’」』]\$').hasMatch(a.text.trimRight());
  }

  /// 고른 구절만 남긴 인식 결과(줄 상자는 그대로, 글만 고른 만큼). 블록은 읽는 차례의 문단(_newParagraph)
  OcrResult part(Span s) {
    final (a, b) = s;
    final blocks = <OcrBlock>[];
    LayoutLine? prev;
    var cur = <OcrLine>[];
    void flush() {
      if (cur.isNotEmpty) blocks.add((text: cur.map((l) => l.text).join('\n'), lines: cur));
      cur = <OcrLine>[];
    }

    for (var li = glyphs[a].line; li <= glyphs[b].line; li++) {
      final l = lines[li];
      final c0 = li == glyphs[a].line ? glyphs[a].char : glyphs[l.first].char;
      final c1 = li == glyphs[b].line ? glyphs[b].char : glyphs[l.last].char;
      final t = l.text.substring(c0, c1 + 1);
      if (prev != null && _newParagraph(prev, l)) flush();
      prev = l;
      final x = l.box;
      cur.add((text: t, left: x.left, top: x.top, right: x.right, bottom: x.bottom, confidence: x.confidence));
    }
    flush();
    return (width: scan.result.width, height: scan.result.height, blocks: blocks);
  }

  /// 고른 구절의 글(줄바꿈 설정 · 낱말 잇기는 전체 인식과 같은 규칙)
  String text(Span s, LineMode mode, {WordJoin words = WordJoin.auto}) => readOcr(part(s), mode, words: words, margins: false, ordered: true).text;

  /// 처음부터 끝까지(화면 읽기 '모두 고르기')
  Span? get all => glyphs.isEmpty ? null : (0, glyphs.length - 1);
}
