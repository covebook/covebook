// 문장 고르기(2026-12-01 사용자 시안): 찍거나 고른 페이지 사진을 크게 보이고, 남길 구절을 손가락으로 그어 고른다.
// - 사진을 받으면 기기 안 문장 인식을 한 번만 돌린다(사진은 밖으로 보내지 않는다). 긋거나 손잡이를 옮길 때는 그 결과의 글자 자리만 쓴다(domain/ocr_select).
// - 한 손가락으로 그으면 처음 낱말부터 지금 낱말까지(여러 줄이면 읽는 차례로 이어서), 누르면 그 낱말. 고른 줄마다 고른 글자 길이만큼 옅은 형광펜.
//   양끝 손잡이를 끌면 글자 하나씩 범위를 고친다. 두 손가락으로 벌리면 사진을 키우고 옮긴다(손가락 자리는 늘 사진 화소로 바꿔 글자를 찾는다).
// - '이 문장 쓰기'는 고른 구절만 갈피 남기기로 넘긴다. 글자를 못 찾았거나 사진만 남기려면 '사진만 저장', 못 찾았으면 '직접 적기'도.
// - 형광펜은 이 화면에서만 그린다(갈피 남기기의 사진은 원본 그대로)
// - 머리 오른쪽 '자르기'(2026-12-01 댓글 '1:1 3:4 자르기 · 되돌리기'): 원본 위에서 자르고, 글자 위치는 다시 인식하지 않고 옮긴다(고른 구절도 남긴다).
//   그래서 '사진만 저장'은 머리에서 아래 '이 문장 쓰기' 밑 글자 단추로 옮겼다
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';

import '../../domain/ocr_select.dart';
import '../../domain/ocr_text.dart' show LineMode;
import '../../domain/photo_crop.dart';
import '../../services/text_recognition.dart';
import '../../store/settings_store.dart';
import '../../ui/blend_clip.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'photo_crop_screen.dart';
import 'photo_plate.dart' show BookmarkPhoto;

/// 찍기 · 고르기 결과: 사진(주소 · 가로/세로), 인식 결과, 고른 구절(없으면 직접 적기 · 사진만 저장), 사진만 저장인지,
/// 자른 사진이면 그 원본(source)
typedef PagePick = ({String uri, double? ratio, OcrScan? scan, Span? span, bool photoOnly, PageSource? source});

/// 문장 고르기 열기. scan · span: 이미 읽은 사진을 다시 고를 때(인식을 다시 돌리지 않는다). source: 자른 사진의 원본
Future<PagePick?> openSentencePick(BuildContext context, {required String uri, double? ratio, OcrScan? scan, Span? span, PageSource? source}) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<PagePick>(
      settings: const RouteSettings(name: '/bookmark/sentence'),
      builder: (_) => SentencePickScreen(uri: uri, ratio: ratio, scan: scan, span: span, source: source),
    ));

String _path(String uri) => uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri;

class SentencePickScreen extends StatefulWidget {
  const SentencePickScreen({super.key, required this.uri, this.ratio, this.scan, this.span, this.source, this.recognize = recognizePage, this.canRecognize, this.crop = cropPagePhoto});
  final String uri;
  final double? ratio;
  final OcrScan? scan;
  final Span? span;
  final PageSource? source;

  /// 자르기(시험에서 바꾼다)
  final Future<PageCrop?> Function(BuildContext context, {required String uri, Size? size, OcrScan? scan, PageSource? source}) crop;

  /// 인식(시험에서 바꾼다)
  final Future<OcrScan> Function(String path) recognize;
  final bool? canRecognize;

  @override
  State<SentencePickScreen> createState() => _SentencePickScreenState();
}

enum _Drag { none, select, start, end, zoom }

class _SentencePickScreenState extends State<SentencePickScreen> {
  OcrScan? _scan;
  OcrLayout? _layout;

  /// 보이는 사진(자르면 자른 사진)과 그 원본 · 가로/세로
  late String _uri = widget.uri;
  late PageSource? _source = widget.source;
  late double? _ratio = widget.ratio;

  /// running · done · failed · unavailable
  late String _state;
  Span? _sel;

  // 사진 배율: 화면 칸에 맞춘 배율 × _zoom(1~4), 칸 가운데에서 _pan만큼 옮김
  double _zoom = 1;
  Offset _pan = Offset.zero;
  Size _box = Size.zero;

  _Drag _drag = _Drag.none;
  Span? _anchor;
  Offset? _down;
  Offset _grab = Offset.zero;
  double _zoom0 = 1;
  Offset _focalImg = Offset.zero;

  static const _maxZoom = 4.0;

  /// 손잡이를 잡는 거리(화면) · 손잡이 끝 원 반지름
  static const _grabReach = Space.hit / 2, _knob = 6.0;

  bool get _canRecognize => widget.canRecognize ?? textRecognitionAvailable;

  @override
  void initState() {
    super.initState();
    final s = widget.scan;
    if (s != null) {
      _setScan(s);
      final sp = widget.span;
      if (sp != null && _layout != null && sp.$2 < _layout!.glyphs.length) _sel = sp;
    } else if (!_canRecognize) {
      _state = 'unavailable';
    } else {
      _state = 'running';
      _run();
    }
  }

  void _setScan(OcrScan s) {
    _scan = s;
    _layout = OcrLayout(s);
    _state = 'done';
  }

  Future<void> _run() async {
    setState(() {
      _state = 'running';
      _sel = null;
    });
    try {
      final s = await widget.recognize(_path(_uri));
      if (!mounted) return;
      setState(() => _setScan(s));
    } catch (e) {
      debugPrint('[ocr] 실패 $e');
      if (mounted) setState(() => _state = 'failed');
    }
  }

  bool get _empty => _state == 'done' && (_layout?.isEmpty ?? true);
  bool get _ready => _state == 'done' && !_empty;

  // ── 사진 화소 ↔ 화면 ──
  Size get _img {
    final r = _scan?.result;
    if (r != null && r.width > 0 && r.height > 0) return Size(r.width.toDouble(), r.height.toDouble());
    final ratio = _ratio != null && _ratio! > 0 ? _ratio! : 0.75;
    return Size(1000 * ratio, 1000);
  }

  double get _base => _box.isEmpty ? 1 : math.min(_box.width / _img.width, _box.height / _img.height);
  double get _scale => _base * _zoom;
  Offset _center(double s) => Offset((_box.width - _img.width * s) / 2, (_box.height - _img.height * s) / 2);
  Offset get _origin => _center(_scale) + _pan;
  Offset _toImage(Offset q) => (q - _origin) / _scale;
  Offset _toScreen(Offset p) => _origin + p * _scale;

  void _clampPan() {
    final w = _img.width * _scale, h = _img.height * _scale;
    final mx = math.max(0.0, (w - _box.width) / 2), my = math.max(0.0, (h - _box.height) / 2);
    _pan = Offset(_pan.dx.clamp(-mx, mx), _pan.dy.clamp(-my, my));
  }

  // ── 고르기 ──
  void _setSel(Span? s) {
    if (s == _sel) return;
    if (s != null && SettingsStore.instance.haptics) HapticFeedback.selectionClick();
    setState(() => _sel = s);
  }

  /// 손잡이 화면 자리: 끝 원 중심과 막대 반대쪽 끝
  ({Offset knob, Offset foot})? _handle(bool start) {
    final l = _layout, s = _sel;
    if (l == null || s == null) return null;
    final e = start ? l.startEdge(s.$1) : l.endEdge(s.$2);
    final top = _toScreen(e.top), bottom = _toScreen(e.bottom);
    final d = bottom - top;
    final u = d.distance < 1 ? const Offset(0, 1) : d / d.distance;
    return start ? (knob: top - u * _knob, foot: bottom) : (knob: bottom + u * _knob, foot: top);
  }

  static double _segDist(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    final t = len2 == 0 ? 0.0 : (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  void _onScaleStart(ScaleStartDetails d) {
    _zoom0 = _zoom;
    _focalImg = _toImage(d.localFocalPoint);
    if (d.pointerCount >= 2) {
      _drag = _Drag.zoom;
      return;
    }
    final layout = _layout;
    if (!_ready || layout == null) {
      _drag = _Drag.none;
      return;
    }
    final q = _down ?? d.localFocalPoint;
    // 손잡이 가까이에서 시작하면 그 끝을 옮긴다(둘 다 가까우면 더 가까운 쪽)
    final hs = _handle(true), he = _handle(false);
    if (hs != null && he != null) {
      final ds = _segDist(q, hs.knob, hs.foot), de = _segDist(q, he.knob, he.foot);
      if (math.min(ds, de) <= _grabReach) {
        final start = ds <= de;
        final h = start ? hs : he;
        _drag = start ? _Drag.start : _Drag.end;
        // 손가락이 가리지 않게 잡은 자리와 막대 가운데의 차이를 두고 옮긴다
        _grab = (h.knob + h.foot) / 2 - q;
        return;
      }
    }
    final g = layout.hit(_toImage(q), reach: 2.5);
    if (g == null) {
      _drag = _Drag.none;
      return;
    }
    _drag = _Drag.select;
    _anchor = layout.wordOf(g);
    _setSel(_anchor);
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (d.pointerCount >= 2 || _drag == _Drag.zoom) {
      if (d.pointerCount < 2) return;
      _drag = _Drag.zoom;
      setState(() {
        _zoom = (_zoom0 * d.scale).clamp(1.0, _maxZoom);
        // 벌린 가운데의 사진 자리가 손가락 가운데에 남게
        _pan = d.localFocalPoint - _focalImg * _scale - _center(_scale);
        _clampPan();
      });
      return;
    }
    final layout = _layout, sel = _sel;
    if (layout == null) return;
    switch (_drag) {
      case _Drag.select:
        final g = layout.hit(_toImage(d.localFocalPoint));
        final a = _anchor;
        if (g == null || a == null) return;
        final w = layout.wordOf(g);
        _setSel((math.min(a.$1, w.$1), math.max(a.$2, w.$2)));
      case _Drag.start || _Drag.end:
        if (sel == null) return;
        final g = layout.hit(_toImage(d.localFocalPoint + _grab));
        if (g == null) return;
        if (_drag == _Drag.start) {
          if (g > sel.$2) {
            _drag = _Drag.end;
            _setSel((sel.$2, g));
          } else {
            _setSel((g, sel.$2));
          }
        } else {
          if (g < sel.$1) {
            _drag = _Drag.start;
            _setSel((g, sel.$1));
          } else {
            _setSel((sel.$1, g));
          }
        }
      case _Drag.none || _Drag.zoom:
        break;
    }
  }

  void _onScaleEnd(ScaleEndDetails d) {
    _drag = _Drag.none;
    _down = null;
  }

  void _onTapUp(TapUpDetails d) {
    final layout = _layout;
    if (!_ready || layout == null) return;
    final g = layout.hit(_toImage(d.localPosition), reach: 1.5);
    _setSel(g == null ? null : layout.wordOf(g));
  }

  // ── 자르기 ──
  bool _cropping = false;

  Future<void> _crop() async {
    if (_cropping || _state == 'running') return;
    _cropping = true;
    try {
      final r = _scan?.result;
      final c = await widget.crop(context, uri: _uri, size: r != null && r.width > 0 && r.height > 0 ? Size(r.width.toDouble(), r.height.toDouble()) : null, scan: _scan, source: _source);
      if (!mounted || c == null) return;
      final next = c.scan == null ? null : OcrLayout(c.scan!);
      final sel = carrySpan(_sel, from: _layout, fromSource: _source, to: next, toSource: c.source);
      setState(() {
        _uri = c.uri;
        _source = c.source;
        _ratio = c.size.height > 0 ? c.size.width / c.size.height : _ratio;
        if (c.scan != null) {
          _scan = c.scan;
          _layout = next;
          _state = 'done';
        } else {
          // 원본의 글자 인식이 없던 사진: 앞 사진의 크기 · 글자 자리를 쓰지 않는다(사진이 찌그러지고 형광펜이 어긋났다, 2026-12-17 QA)
          _scan = null;
          _layout = null;
        }
        _sel = sel;
        _zoom = 1;
        _pan = Offset.zero;
      });
      if (c.scan == null && _state == 'done' && _canRecognize) _run().ignore();
    } finally {
      _cropping = false;
    }
  }

  // ── 넘기기 ──
  void _use() {
    final s = _sel;
    if (s == null) return;
    Navigator.pop<PagePick>(context, (uri: _uri, ratio: _ratio, scan: _scan, span: s, photoOnly: false, source: _source));
  }

  void _photoOnly() => Navigator.pop<PagePick>(context, (uri: _uri, ratio: _ratio, scan: _scan, span: null, photoOnly: true, source: _source));

  void _typeIt() => Navigator.pop<PagePick>(context, (uri: _uri, ratio: _ratio, scan: _scan, span: null, photoOnly: false, source: _source));

  String get _guide => switch (_state) {
        'running' => '사진 속 글자를 읽는 중이에요',
        'failed' => '글자를 읽지 못했어요. 다시 인식하거나 사진만 저장할 수 있어요.',
        'unavailable' => textRecognitionReason,
        _ => _empty ? '사진에서 글자를 찾지 못했어요. 사진만 저장하거나 직접 적을 수 있어요.' : '남길 문장을 손가락으로 그어 보세요',
      };

  @override
  Widget build(BuildContext context) {
    final stuck = _state == 'failed' || _state == 'unavailable' || _empty;
    return Screen(
      title: '문장 고르기',
      scroll: false,
      fixedHead: true,
      // 오른쪽 위 '자르기'(읽는 동안은 흐리게). '사진만 저장'은 아래 주요 단추 밑 글자 단추(못 읽었으면 주요 단추가 된다)
      right: IconBtn(
        label: '자르기',
        disabled: _state == 'running',
        onPress: _crop,
        child: HeadIcon('Crop', color: _state == 'running' ? AppColors.inkFaint : AppColors.title),
      ),
      footer: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (stuck) Btn(label: '사진만 저장', size: 'xlarge', onPress: _photoOnly) else Btn(label: '이 문장 쓰기', size: 'xlarge', disabled: _sel == null, onPress: _use),
        Padding(
          padding: const EdgeInsets.only(top: Space.xs),
          child: Center(child: stuck ? TextLink(label: '직접 적기', soft: true, onPress: _typeIt) : TextLink(label: '사진만 저장', soft: true, onPress: _photoOnly)),
        ),
      ]),
      children: [
        Padding(
          padding: const EdgeInsets.only(top: Space.xs, bottom: Space.m),
          child: Column(children: [
            Semantics(liveRegion: true, child: WordText(_guide, style: _state == 'failed' ? AppType.sub.copyWith(color: AppColors.danger) : AppType.sub, textAlign: TextAlign.center)),
            if (_state == 'failed') TextLink(label: '다시 인식', onPress: _run),
          ]),
        ),
        Expanded(child: Bleed(child: _viewer())),
      ],
    );
  }

  Widget _viewer() => LayoutBuilder(builder: (context, c) {
        if (_box != c.biggest) {
          _box = c.biggest;
          _clampPan();
        }
        final o = _origin, s = _scale, img = _img;
        final layout = _layout, sel = _sel;
        final marks = layout != null && sel != null ? [for (final q in layout.marks(sel)) q.map(_toScreen).toList()] : const <Quad>[];
        final selected = layout != null && sel != null ? layout.text(sel, LineMode.join) : null;
        return Semantics(
          container: true,
          label: '페이지 사진',
          value: selected == null ? '고른 문장 없음' : '고른 문장: $selected',
          hint: _ready ? '손가락으로 그어 남길 문장을 골라요' : null,
          customSemanticsActions: _ready && layout != null ? {const CustomSemanticsAction(label: '모든 글 고르기'): () => _setSel(layout.all)} : null,
          child: Listener(
            onPointerDown: (e) => _down ??= e.localPosition,
            onPointerUp: (_) => _down = null,
            onPointerCancel: (_) => _down = null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: _onTapUp,
              onScaleStart: _onScaleStart,
              onScaleUpdate: _onScaleUpdate,
              onScaleEnd: _onScaleEnd,
              child: ClipRect(
                child: ColoredBox(
                  color: AppColors.surface,
                  child: Stack(children: [
                    Positioned(
                      key: const ValueKey('pagePhoto'),
                      left: o.dx,
                      top: o.dy,
                      width: img.width * s,
                      height: img.height * s,
                      child: ExcludeSemantics(child: BookmarkPhoto(key: ValueKey(_uri), uri: _uri, fit: BoxFit.fill)),
                    ),
                    Positioned.fill(child: CustomPaint(painter: _MarkPainter(marks: marks, start: _handle(true), end: _handle(false)))),
                    if (_state == 'running') Positioned.fill(child: ColoredBox(color: AppColors.white.withValues(alpha: 0.6), child: const Center(child: Spinner(color: AppColors.accent)))),
                  ]),
                ),
              ),
            ),
          ),
        );
      });
}

/// 형광펜(곱하기로 칠해 글자가 비친다)과 양끝 손잡이(갈색 막대 + 끝 원)
class _MarkPainter extends CustomPainter {
  _MarkPainter({required this.marks, required this.start, required this.end});
  final List<Quad> marks;
  final ({Offset knob, Offset foot})? start, end;

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()
      ..color = AppColors.marker
      ..blendMode = BlendMode.multiply;
    for (final q in marks) {
      final path = Path()..addPolygon(q, true);
      canvas.save();
      clipForBlend(canvas, path.getBounds());
      canvas.drawPath(path, fill);
      canvas.restore();
    }
    final bar = Paint()
      ..color = AppColors.accent
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final dot = Paint()..color = AppColors.accent;
    for (final h in [start, end]) {
      if (h == null) continue;
      canvas.drawLine(h.knob, h.foot, bar);
      canvas.drawCircle(h.knob, _SentencePickScreenState._knob, dot);
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) => true;
}
