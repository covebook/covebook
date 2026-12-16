// 타이머 화면의 배경 셋(2026-12-16 사용자 시안): 흐린 책 표지 · 흐린 비 오는 창가 영상 · 흐린 벽난로 영상.
// 어느 배경이든 위에 흰 글자가 읽히게 어둠을 덮는다: 전체에 옅게, 아래로 갈수록 그 배경의 어두운 색으로 짙게(시안에서 잰 값).
// 표지는 작은 그림으로 한 번만 흐려 두고 늘려 그린다(화면을 넘길 때마다 다시 흐리지 않는다). 장면 색은 화면 색 토큰이 아니다(DESIGN 16장)
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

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

/// 세로로 짙어지는 어둠. stops는 화면 높이 비율
class _Veil extends StatelessWidget {
  const _Veil({required this.color, required this.alphas});
  final Color color;
  final List<double> alphas;

  static const _stops = [0.0, 0.42, 0.56, 0.72, 0.86, 1.0];

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: _stops,
            colors: [for (final a in alphas) color.withValues(alpha: a)],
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

/// 흐린 표지 배경. image가 없으면(책 없이 읽기 · 표지 사진 없는 책) 책 색으로
class CoverBackdrop extends StatelessWidget {
  const CoverBackdrop({super.key, this.glow, this.bookColor});
  final CoverGlow? glow;
  final Color? bookColor;

  @override
  Widget build(BuildContext context) {
    final g = glow;
    if (g == null) {
      final c = bookColor;
      final hsl = c == null ? null : HSLColor.fromColor(c);
      final top = hsl == null ? _plainTop : hsl.withLightness(hsl.lightness.clamp(0.22, 0.42)).withSaturation(math.min(hsl.saturation, 0.55)).toColor();
      final deep = hsl == null ? _plainDeep : hsl.withLightness(0.13).withSaturation(math.min(hsl.saturation, 0.45)).toColor();
      return DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [top, deep])));
    }
    return IgnorePointer(
      child: Stack(fit: StackFit.expand, children: [
        RawImage(image: g.image, fit: BoxFit.cover, filterQuality: FilterQuality.medium),
        ColoredBox(color: Colors.black.withValues(alpha: g.veil)),
        _Veil(color: g.deep, alphas: const [0, 0.14, 0.38, 0.62, 0.80, 0.90]),
      ]),
    );
  }
}

/// 흐려 둔 표지: 그림, 전체를 덮을 검정의 짙기(밝은 표지일수록 짙다), 아래쪽 어두운 색(표지의 대표 색에서)
class CoverGlow {
  const CoverGlow(this.image, {required this.veil, required this.deep});
  final ui.Image image;
  final double veil;
  final Color deep;
}

const _glowW = 120, _glowH = 260;

/// 표지 그림 한 장을 흐린 배경으로
Future<CoverGlow?> blurCover(ui.Image cover) async {
  try {
    final rec = ui.PictureRecorder();
    final size = Size(_glowW.toDouble(), _glowH.toDouble());
    final canvas = Canvas(rec, Offset.zero & size);
    // 흐림은 시안처럼 글자 · 그림이 큰 얼룩으로만 남는 세기(화면 폭 390에서 약 36), 채도는 조금 올린다(흐리면 탁해진다)
    canvas.saveLayer(
      Offset.zero & size,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(sigmaX: 11, sigmaY: 11, tileMode: TileMode.clamp)
        ..colorFilter = const ColorFilter.matrix([
          1.236, -0.215, -0.022, 0, 0, //
          -0.064, 1.085, -0.022, 0, 0, //
          -0.064, -0.215, 1.278, 0, 0, //
          0, 0, 0, 1, 0,
        ]),
    );
    final iw = cover.width.toDouble(), ih = cover.height.toDouble();
    final k = math.max(size.width / iw, size.height / ih);
    final src = Rect.fromCenter(center: Offset(iw / 2, ih / 2), width: size.width / k, height: size.height / k);
    canvas.drawImageRect(cover, src, Offset.zero & size, Paint()..filterQuality = FilterQuality.medium);
    canvas.restore();
    final pic = rec.endRecording();
    final image = await pic.toImage(_glowW, _glowH);
    pic.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return CoverGlow(image, veil: 0.3, deep: _plainDeep);
    return glowTones(data.buffer.asUint8List(), image);
  } catch (e) {
    debugPrint('[timer] 표지 배경을 만들지 못함 $e');
    return null;
  }
}

double _lin(double v) => v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();

/// 흐린 표지의 밝기로 덮을 어둠을 정한다. 위쪽(⌄ · 상태 표시줄) 흰 그림이 보이고 시안의 하늘색 표지와 같은 밝기(빛의 양 약 0.24)가 되게
CoverGlow glowTones(List<int> rgba, ui.Image image) {
  var r = 0.0, g = 0.0, b = 0.0, n = 0;
  for (var i = 0; i + 3 < rgba.length; i += 4 * 7) {
    r += rgba[i];
    g += rgba[i + 1];
    b += rgba[i + 2];
    n++;
  }
  r /= 255 * n;
  g /= 255 * n;
  b /= 255 * n;
  final lum = 0.2126 * _lin(r) + 0.7152 * _lin(g) + 0.0722 * _lin(b);
  final keep = lum <= 0 ? 1.0 : math.pow(0.24 / lum, 1 / 2.2).toDouble();
  final hsl = HSLColor.fromColor(Color.from(alpha: 1, red: r, green: g, blue: b));
  return CoverGlow(
    image,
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
