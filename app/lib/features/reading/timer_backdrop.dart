// 타이머 화면의 배경 셋(2026-12-16 사용자 시안): 흐린 책 표지 · 흐린 비 오는 창가 영상 · 흐린 벽난로 영상.
// 어느 배경이든 위에 흰 글자가 읽히게 어둠을 덮는다: 전체에 옅게, 아래로 갈수록 그 배경의 어두운 색으로 짙게(시안에서 잰 값).
// 표지는 한 번만 흐려 두고 그린다(화면을 넘길 때마다 다시 흐리지 않는다). 장면 색은 화면 색 토큰이 아니다(DESIGN 16장).
// 2026-12-17 사용자 '픽셀이 보이니까 안 보이게': 120×260으로 흐린 8비트 그림을 아홉 배로 늘려 모눈 같은 줄이 보였다. 흐린 정도와 색은 그대로 두고,
// 소수로 계산해 화면 크기로 매끈하게 펴고(3차 스플라인) 어둠까지 한 번에 섞은 뒤 아주 옅은 알갱이를 더해 줄 · 띠를 없앤다
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../services/cover_cache.dart';

/// 흐린 장면 영상과 첫 장면 그림(원본과 만드는 법은 app/tool/scene_art)
const _videos = {'rain': 'assets/scenes/rain-window-blur.mp4', 'fire': 'assets/scenes/fireplace-blur.mp4'};
const _stills = {'rain': 'assets/scenes/rain-window-blur.jpg', 'fire': 'assets/scenes/fireplace-blur.jpg'};

/// 길쭉한 화면에서 좌우가 잘릴 때 남길 쪽: 창가는 왼쪽 커튼이 보이게(시안), 벽난로는 가운데
const _sceneAlign = {'rain': Alignment(-0.7, 0), 'fire': Alignment.center};

/// 장면을 덮는 어둠의 색: 비 오는 밤은 남색(시안 아래쪽 (12, 29, 51)), 벽난로는 그을린 갈색
const _sceneDeep = {'rain': Color(0xFF0D1D33), 'fire': Color(0xFF1B100A)};

/// 그 장면 위 흰 단추 안 그림 색(시안: 배경의 어두운 색)
Color sceneDeep(String id) => _sceneDeep[id]!;

/// 책이 없거나 표지를 아직 못 읽었을 때의 바탕
const _plainTop = Color(0xFF4B5563), _plainDeep = Color(0xFF1B222C);

/// 아래로 갈수록 짙어지는 어둠의 높이(화면 높이 비율). 사이는 꺾이지 않게 매끈하게 잇는다([_smooth])
const _veilAt = [0.0, 0.42, 0.56, 0.72, 0.86, 1.0];

/// 표지 배경의 어둠 짙기
const _coverVeil = [0.0, 0.14, 0.38, 0.62, 0.80, 0.90];

/// 점들을 지나는 매끈한 곡선(오르기만 하는 3차 보간). 곧은 선으로 이으면 꺾이는 높이마다 가로줄이 보인다
double _smooth(List<double> xs, List<double> ys, double x) {
  if (x <= xs.first) return ys.first;
  if (x >= xs.last) return ys.last;
  var i = 0;
  while (x > xs[i + 1]) {
    i++;
  }
  double slope(int k) => (ys[k + 1] - ys[k]) / (xs[k + 1] - xs[k]);
  double tangent(int k) {
    if (k == 0) return slope(0);
    if (k == xs.length - 1) return slope(k - 1);
    final a = slope(k - 1), b = slope(k);
    return a * b <= 0 ? 0 : 2 * a * b / (a + b);
  }

  final h = xs[i + 1] - xs[i], t = (x - xs[i]) / h, t2 = t * t, t3 = t2 * t;
  return (2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * h * tangent(i) + (3 * t2 - 2 * t3) * ys[i + 1] + (t3 - t2) * h * tangent(i + 1);
}

/// 세로로 짙어지는 어둠(영상 위)
class _Veil extends StatelessWidget {
  const _Veil({required this.color, required this.alphas});
  final Color color;
  final List<double> alphas;

  static const _n = 24;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: [for (var i = 0; i <= _n; i++) i / _n],
            colors: [for (var i = 0; i <= _n; i++) color.withValues(alpha: _smooth(_veilAt, alphas, i / _n))],
          ),
        ),
      );
}

/// 소리 배경 하나: 흐린 영상 + 어둠. play가 아니면 멈춘 한 장면
class SceneBackdrop extends StatelessWidget {
  const SceneBackdrop({super.key, required this.id, required this.play});
  final String id;
  final bool play;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Stack(fit: StackFit.expand, children: [
          SceneVideo(id: id, play: play),
          // 벽난로는 불꽃이 제목 바로 뒤라 가운데를 조금 더 어둡게
          _Veil(color: _sceneDeep[id]!, alphas: id == 'fire' ? const [0.30, 0.40, 0.55, 0.76, 0.90, 0.95] : const [0.22, 0.30, 0.48, 0.76, 0.92, 0.96]),
        ]),
      );
}

/// 흐린 표지 배경. glow가 없으면(책 없이 읽기 · 표지 사진 없는 책 · 아직 만드는 중) 책 색으로, 생기면 그 위로 서서히 나타난다
class CoverBackdrop extends StatelessWidget {
  const CoverBackdrop({super.key, this.glow, this.bookColor, this.still = false});
  final CoverGlow? glow;
  final Color? bookColor;

  /// 동작 줄이기: 서서히 나타나지 않고 바로
  final bool still;

  @override
  Widget build(BuildContext context) {
    final g = glow, c = bookColor;
    final hsl = c == null ? null : HSLColor.fromColor(c);
    final top = hsl == null ? _plainTop : hsl.withLightness(hsl.lightness.clamp(0.22, 0.42)).withSaturation(math.min(hsl.saturation, 0.55)).toColor();
    final deep = hsl == null ? _plainDeep : hsl.withLightness(0.13).withSaturation(math.min(hsl.saturation, 0.45)).toColor();
    return IgnorePointer(
      child: Stack(fit: StackFit.expand, children: [
        DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [top, deep]))),
        if (g != null)
          TweenAnimationBuilder<double>(
            key: ObjectKey(g),
            tween: Tween(begin: still ? 1 : 0, end: 1),
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOut,
            // RawImage의 opacity는 값을 바꿔 넣어도 다시 그리지 않는다(투명한 채로 남았다)
            builder: (context, t, child) => Opacity(opacity: t, child: child),
            child: RawImage(image: g.image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
          ),
      ]),
    );
  }
}

/// 흐려 둔 표지(어둠까지 섞은 그림)와 아래쪽 어두운 색(표지의 대표 색에서. 흰 단추 안 그림 색)
class CoverGlow {
  const CoverGlow(this.image, {required this.deep});
  final ui.Image image;
  final Color deep;
}

/// 흐리기 전 표지를 줄여 담는 칸의 폭. 크게 흐려서 이 이상은 보이지 않는다
const _gridW = 60;

/// 표지 그림 한 장을 흐린 배경으로. screen은 채울 화면 크기, pixels는 그 화면의 화소 밀도
Future<CoverGlow?> blurCover(ui.Image cover, Size screen, {double pixels = 1}) async {
  try {
    final gridH = (_gridW * screen.height / screen.width).round().clamp(20, 240);
    final rec = ui.PictureRecorder();
    final size = Size(_gridW.toDouble(), gridH.toDouble());
    final canvas = Canvas(rec, Offset.zero & size);
    final iw = cover.width.toDouble(), ih = cover.height.toDouble();
    final k = math.max(size.width / iw, size.height / ih);
    final src = Rect.fromCenter(center: Offset(iw / 2, ih / 2), width: size.width / k, height: size.height / k);
    canvas.drawImageRect(cover, src, Offset.zero & size, Paint()..filterQuality = FilterQuality.medium);
    final pic = rec.endRecording();
    final small = await pic.toImage(_gridW, gridH);
    pic.dispose();
    final data = await small.toByteData(format: ui.ImageByteFormat.rawRgba);
    small.dispose();
    if (data == null) return null;
    // 알갱이가 보이지 않게 휴대폰 화소에 가깝게(폭 720까지). 계산은 따로 돌린다(화면이 멈추지 않게)
    final k2 = math.min(pixels, 720 / screen.width);
    final w = (screen.width * k2).round(), h = (screen.height * k2).round();
    final r = await compute(glowPixels, (rgba: data.buffer.asUint8List(), gridW: _gridW, gridH: gridH, w: w, h: h));
    final buffer = await ui.ImmutableBuffer.fromUint8List(r.rgba);
    final desc = ui.ImageDescriptor.raw(buffer, width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
    final codec = await desc.instantiateCodec();
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    desc.dispose();
    buffer.dispose();
    return CoverGlow(image, deep: Color(r.deep));
  } catch (e) {
    debugPrint('[timer] 표지 배경을 만들지 못함 $e');
    return null;
  }
}

typedef GlowJob = ({Uint8List rgba, int gridW, int gridH, int w, int h});

/// 줄인 표지 화소 → 흐리고 어둠을 섞은 화면 크기 그림. 모두 소수로 계산하고 마지막에 한 번만 8비트로 바꾼다
({Uint8List rgba, int deep}) glowPixels(GlowJob job) {
  final gw = job.gridW, gh = job.gridH, n = gw * gh;
  // 흐림은 시안처럼 글자 · 그림이 큰 얼룩으로만 남는 세기(화면 폭 390에서 약 36), 채도는 조금 올린다(흐리면 탁해진다)
  const spread = 36 / 390, vivid = 1.3;
  var a = Float64List(n * 3);
  for (var i = 0; i < n; i++) {
    for (var c = 0; c < 3; c++) {
      a[i * 3 + c] = job.rgba[i * 4 + c] / 255;
    }
  }
  final sigma = spread * gw, radius = (sigma * 3).ceil();
  final kernel = [for (var i = -radius; i <= radius; i++) math.exp(-i * i / (2 * sigma * sigma))];
  final total = kernel.reduce((x, y) => x + y);
  Float64List pass(Float64List from, int dx, int dy) {
    final to = Float64List(n * 3);
    for (var y = 0; y < gh; y++) {
      for (var x = 0; x < gw; x++) {
        var r = 0.0, g = 0.0, b = 0.0;
        for (var k = -radius; k <= radius; k++) {
          final at = ((y + dy * k).clamp(0, gh - 1) * gw + (x + dx * k).clamp(0, gw - 1)) * 3, v = kernel[k + radius];
          r += from[at] * v;
          g += from[at + 1] * v;
          b += from[at + 2] * v;
        }
        final i = (y * gw + x) * 3;
        to[i] = r / total;
        to[i + 1] = g / total;
        to[i + 2] = b / total;
      }
    }
    return to;
  }

  a = pass(pass(a, 1, 0), 0, 1);
  for (var i = 0; i < n * 3; i += 3) {
    final r = a[i], g = a[i + 1], b = a[i + 2], grey = 0.213 * r + 0.715 * g + 0.072 * b;
    a[i] = (grey + (r - grey) * vivid).clamp(0.0, 1.0);
    a[i + 1] = (grey + (g - grey) * vivid).clamp(0.0, 1.0);
    a[i + 2] = (grey + (b - grey) * vivid).clamp(0.0, 1.0);
  }
  final tone = glowTones(a);
  final w = job.w, h = job.h;
  final out = Uint8List(w * h * 4);
  // 늘리기: 가로를 먼저 펴 두고 세로로 잇는다(꺾인 자리가 없는 3차 B-스플라인)
  final wide = Float64List(w * gh * 3);
  for (var x = 0; x < w; x++) {
    final (at, wt) = _spline((x + 0.5) / w * gw - 0.5, gw);
    for (var y = 0; y < gh; y++) {
      for (var c = 0; c < 3; c++) {
        wide[(y * w + x) * 3 + c] = a[(y * gw + at[0]) * 3 + c] * wt[0] + a[(y * gw + at[1]) * 3 + c] * wt[1] + a[(y * gw + at[2]) * 3 + c] * wt[2] + a[(y * gw + at[3]) * 3 + c] * wt[3];
      }
    }
  }
  final noise = math.Random(7);
  for (var y = 0; y < h; y++) {
    final (at, wt) = _spline((y + 0.5) / h * gh - 0.5, gh);
    final dark = _smooth(_veilAt, _coverVeil, (y + 0.5) / h), keep = (1 - tone.veil) * (1 - dark);
    final add = [tone.deep.r * dark, tone.deep.g * dark, tone.deep.b * dark];
    for (var x = 0; x < w; x++) {
      // 8비트 한 칸보다 작은 알갱이: 띠가 보이지 않게
      final grain = noise.nextDouble() - noise.nextDouble();
      final o = (y * w + x) * 4;
      for (var c = 0; c < 3; c++) {
        final v = wide[(at[0] * w + x) * 3 + c] * wt[0] + wide[(at[1] * w + x) * 3 + c] * wt[1] + wide[(at[2] * w + x) * 3 + c] * wt[2] + wide[(at[3] * w + x) * 3 + c] * wt[3];
        out[o + c] = ((v * keep + add[c]) * 255 + grain + 0.5).floor().clamp(0, 255);
      }
      out[o + 3] = 255;
    }
  }
  return (rgba: out, deep: tone.deep.toARGB32());
}

/// 칸 자리 p(소수)를 둘러싼 네 칸과 그 몫
(List<int>, List<double>) _spline(double p, int n) {
  final i = p.floor(), t = p - i, t2 = t * t, t3 = t2 * t;
  return (
    [for (var k = -1; k <= 2; k++) (i + k).clamp(0, n - 1)],
    [(1 - 3 * t + 3 * t2 - t3) / 6, (4 - 6 * t2 + 3 * t3) / 6, (1 + 3 * t + 3 * t2 - 3 * t3) / 6, t3 / 6],
  );
}

double _lin(double v) => v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();

/// 흐린 표지(0~1, 빨강 · 초록 · 파랑 차례)의 밝기로 전체를 덮을 어둠과 아래쪽 색을 정한다.
/// 위쪽(⌄ · 상태 표시줄) 흰 그림이 보이고 시안의 하늘색 표지와 같은 밝기(빛의 양 약 0.24)가 되게
({double veil, Color deep}) glowTones(List<double> rgb) {
  final m = [0.0, 0.0, 0.0];
  for (var i = 0; i < rgb.length; i++) {
    m[i % 3] += rgb[i];
  }
  final [r, g, b] = [for (final v in m) v / (rgb.length ~/ 3)];
  final lum = 0.2126 * _lin(r) + 0.7152 * _lin(g) + 0.0722 * _lin(b);
  final keep = lum <= 0 ? 1.0 : math.pow(0.24 / lum, 1 / 2.2).toDouble();
  final hsl = HSLColor.fromColor(Color.from(alpha: 1, red: r, green: g, blue: b));
  return (
    veil: (1 - keep).clamp(0.10, 0.55),
    // 회색 표지는 회색 그대로, 색이 있는 표지는 그 색으로 어두워진다
    deep: hsl.withSaturation((hsl.saturation * 1.1).clamp(0.0, 0.5)).withLightness(0.16 + 0.06 * math.min(1.0, hsl.saturation * 2)).toColor(),
  );
}

/// 표지 그림(주소면 받아 둔 것, 내가 찍은 사진이면 그 파일)
Future<ui.Image?> timerCoverImage(String uri) async {
  final hit = coverInMemory(uri);
  if (hit != null) return hit;
  if (uri.startsWith(RegExp(r'https?://', caseSensitive: false))) return loadCover(uri);
  final f = File(uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri);
  return f.existsSync() ? decodeImageInLine(await f.readAsBytes()) : null;
}

/// 흐린 장면 영상을 칸에 꽉 채운다(넘치는 위아래는 잘림). 소리가 없는 영상이고, 환경음은 따로 난다.
/// 보이는 동안만 재생한다(나가거나 동작 줄이기면 멈춘 한 장면). 영상이 준비되기 전에는 같은 장면의 정지 그림
class SceneVideo extends StatefulWidget {
  const SceneVideo({super.key, required this.id, required this.play});
  final String id;
  final bool play;

  @override
  State<SceneVideo> createState() => _SceneVideoState();
}

class _SceneVideoState extends State<SceneVideo> {
  VideoPlayerController? _c;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(SceneVideo old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) {
      _c?.dispose();
      _c = null;
      _ready = false;
      _load();
    } else if (old.play != widget.play) {
      widget.play ? _c?.play() : _c?.pause();
    }
  }

  Future<void> _load() async {
    final c = VideoPlayerController.asset(_videos[widget.id]!, videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
    _c = c;
    try {
      await c.initialize();
      if (!identical(_c, c)) {
        await c.dispose();
        return;
      }
      await c.setLooping(true);
      await c.setVolume(0);
      if (widget.play) await c.play();
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      // 영상을 못 열면 정지 그림으로 둔다
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    _c = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final align = _sceneAlign[widget.id]!;
    return ClipRect(
      child: Stack(fit: StackFit.expand, children: [
        Image.asset(_stills[widget.id]!, fit: BoxFit.cover, alignment: align),
        if (_ready && c != null)
          FittedBox(fit: BoxFit.cover, alignment: align, clipBehavior: Clip.hardEdge, child: SizedBox(width: c.value.size.width, height: c.value.size.height, child: VideoPlayer(c))),
      ]),
    );
  }
}
