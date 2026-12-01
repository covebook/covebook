// 사진 자르기(2026-12-01 전후 페이지 댓글 '이런 1:1 3:4 자르기 이런 것도 넣어줘 되돌리기랑'): 찍은 뒤 늘 뜨지 않고,
// 문장 고르기 머리 '자르기' · 갈피 남기기 · 갈피 수정 사진 메뉴 '사진 자르기'에서 연다(갈피 수정의 사진 바꾸기 뒤에도 연다).
// - 앱 테마(흰 바탕 · 흰 머리 · 갈색)로 그린다. 예전 자르기 화면(image_cropper)은 검은 바탕 · 주황이었다.
// - 비율: 자유 · 1:1 · 3:4 · 4:3(전환 칸 Segmented). 90° 돌리기. '되돌리기'는 한 단계씩, '원본으로'는 처음 사진(자르지 않고 돌리지 않음).
// - 늘 원본 위에서 자른다: 자른 뒤 다시 열면 원본과 지금 자른 네모가 보인다. 돌려주는 값은 원본 화소의 네모 + 돌림 수(PhotoCrop)
// - 끌기: 모서리(비율을 지킨다) · 변(자유일 때) · 안쪽(옮기기). 네모 밖 사진은 어둡게, 끄는 동안 삼등분 줄
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../domain/ocr_select.dart' show OcrScan;
import '../../domain/photo_crop.dart';
import '../../services/photo_crop_file.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'photo_plate.dart' show BookmarkPhoto;

/// 자르기 화면 열기. img: 원본 사진(돌려 세운) 가로 · 세로, crop: 지금 자른 값(없으면 원본 전체).
/// '완료'를 누르면 finish(자른 값)를 화면 안에서 기다린 뒤(자른 사진 만들기) 그 결과를 돌려준다. 닫으면 null
Future<T?> openPhotoCrop<T>(BuildContext context, {required String uri, required Size img, PhotoCrop? crop, required Future<T> Function(PhotoCrop) finish}) async {
  final r = await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<Object>(
    settings: const RouteSettings(name: '/bookmark/crop'),
    builder: (_) => PhotoCropScreen(uri: uri, img: img, crop: crop, finish: finish),
  ));
  return r is T ? r : null;
}

/// 페이지 사진 자르기 결과: 보일 사진 · 그 사진의 인식(옮긴 것) · 원본 기록(원본 그대로면 null)
typedef PageCrop = ({String uri, Size size, OcrScan? scan, PageSource? source});

/// 페이지 사진 자르기: 늘 원본 위에서 자른다(source가 있으면 그 원본, 없으면 지금 사진이 원본). 인식은 다시 돌리지 않고 옮긴다.
/// size · scan은 지금 사진의 것(모르면 size는 그림을 풀어 잰다). 닫으면 null
Future<PageCrop?> cropPagePhoto(BuildContext context, {required String uri, Size? size, OcrScan? scan, PageSource? source}) async {
  final oUri = source?.uri ?? uri;
  final oScan = source == null ? scan : source.scan;
  final r = oScan?.result;
  final oSize = source?.size ?? (r != null && r.width > 0 && r.height > 0 ? Size(r.width.toDouble(), r.height.toDouble()) : size ?? await imageSize(oUri));
  if (!context.mounted) return null;
  return openPhotoCrop<PageCrop>(context, uri: oUri, img: oSize, crop: source?.crop, finish: (c) async {
    if (c.isWhole(oSize)) return (uri: oUri, size: oSize, scan: oScan, source: null);
    final file = await renderCrop(oUri, c);
    final cs = oScan == null ? null : cropScan(oScan, c);
    return (uri: file, size: c.size, scan: cs?.scan, source: PageSource(uri: oUri, size: oSize, scan: oScan, crop: c, lines: cs?.lines ?? const {}));
  });
}

/// 비율(가로 ÷ 세로). 자유는 null
enum CropRatio {
  free('자유', null),
  square('1:1', 1),
  r34('3:4', 3 / 4),
  r43('4:3', 4 / 3);

  const CropRatio(this.label, this.value);
  final String label;
  final double? value;

  /// 90° 돌리면 세로 · 가로가 바뀐다
  CropRatio get turned => switch (this) { r34 => r43, r43 => r34, _ => this };
}

typedef _St = ({int turns, Rect rect, CropRatio ratio});

enum _Grip { none, move, tl, tr, br, bl, l, t, r, b }

class PhotoCropScreen extends StatefulWidget {
  const PhotoCropScreen({super.key, required this.uri, required this.img, this.crop, this.finish});
  final String uri;
  final Size img;
  final PhotoCrop? crop;

  /// '완료' 뒤 할 일(자른 사진 만들기). 없으면 자른 값을 그대로 돌려준다
  final Future<Object?> Function(PhotoCrop)? finish;

  @override
  State<PhotoCropScreen> createState() => _PhotoCropScreenState();
}

class _PhotoCropScreenState extends State<PhotoCropScreen> {
  // 지금 상태: 돌림 수, 돌린 사진 화소의 네모, 비율
  late int _turns;
  late Rect _rect;
  CropRatio _ratio = CropRatio.free;
  final _undo = <_St>[];

  // 화면 배치(그릴 때 정한다)
  Size _box = Size.zero;
  double _scale = 1;
  Offset _origin = Offset.zero;

  _Grip _grip = _Grip.none;
  Offset _grab = Offset.zero; // 잡은 자리와 모서리 · 네모 왼위의 차이(사진 화소)
  bool _dragging = false;
  bool _busy = false;
  String? _error;

  /// 사진 둘레 여백 · 모서리 · 변을 잡는 거리(화면) · 가장 작은 네모(화면)
  static const _pad = Space.page, _cornerReach = 28.0, _edgeReach = 20.0, _minScreen = 48.0;

  Size get _img => widget.img;
  Size get _shown => _turns.isOdd ? Size(_img.height, _img.width) : _img;
  double get _min => math.max(16, _minScreen / _scale);

  @override
  void initState() {
    super.initState();
    final c = widget.crop;
    _turns = c?.turns ?? 0;
    _rect = c == null ? Offset.zero & _img : _clampRect(mapRect(c.rect, (p) => turnPoint(p, _img, _turns)));
  }

  Rect _clampRect(Rect r) {
    final s = _shown;
    final l = r.left.clamp(0.0, s.width), t = r.top.clamp(0.0, s.height);
    return Rect.fromLTRB(l, t, r.right.clamp(l, s.width), r.bottom.clamp(t, s.height));
  }

  _St get _now => (turns: _turns, rect: _rect, ratio: _ratio);

  void _push() => _undo.add(_now);

  void _restore(_St s) => setState(() {
        _turns = s.turns;
        _rect = s.rect;
        _ratio = s.ratio;
      });

  bool get _whole => _turns == 0 && (_rect.left).abs() < 1 && _rect.top.abs() < 1 && (_rect.width - _img.width).abs() < 1 && (_rect.height - _img.height).abs() < 1;

  // ── 단추 ──
  void _setRatio(CropRatio r) {
    if (r == _ratio) return;
    _push();
    setState(() {
      _ratio = r;
      final v = r.value;
      if (v != null) _rect = _fitRatio(_rect, v);
    });
  }

  /// 네모 안에 들어가는 가장 큰 v 비율 네모(가운데 그대로)
  Rect _fitRatio(Rect r, double v) {
    var w = r.width, h = r.height;
    if (w / h > v) {
      w = h * v;
    } else {
      h = w / v;
    }
    return _clampRect(Rect.fromCenter(center: r.center, width: w, height: h));
  }

  void _rotate() {
    _push();
    setState(() {
      final s = _shown;
      _rect = mapRect(_rect, (p) => turnPoint(p, s, 1));
      _turns = (_turns + 1) % 4;
      _ratio = _ratio.turned;
    });
  }

  void _undoOne() {
    if (_undo.isEmpty) return;
    _restore(_undo.removeLast());
  }

  void _reset() {
    if (_whole && _ratio == CropRatio.free) return;
    _push();
    _restore((turns: 0, rect: Offset.zero & _img, ratio: CropRatio.free));
  }

  Future<void> _done() async {
    if (_busy) return;
    final back = mapRect(_rect, (p) => turnPoint(p, _shown, (4 - _turns) % 4));
    final r = Rect.fromLTRB(back.left.clamp(0, _img.width).roundToDouble(), back.top.clamp(0, _img.height).roundToDouble(), back.right.clamp(0, _img.width).roundToDouble(), back.bottom.clamp(0, _img.height).roundToDouble());
    final crop = PhotoCrop(r, _turns);
    final finish = widget.finish;
    if (finish == null) {
      Navigator.pop<Object>(context, crop);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final out = await finish(crop);
      if (mounted) Navigator.pop<Object>(context, out);
    } catch (e) {
      debugPrint('[crop] $e');
      // 공통 규칙 11장: 실패는 화면 안 글, 다시 누를 수 있게
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '사진을 자르지 못했어요. 다시 시도해 주세요.';
        });
      }
    }
  }

  // ── 끌기 ──
  Offset _toImg(Offset q) => (q - _origin) / _scale;
  Offset _toScreen(Offset p) => _origin + p * _scale;

  void _onStart(DragStartDetails d) {
    final q = d.localPosition;
    final r = Rect.fromPoints(_toScreen(_rect.topLeft), _toScreen(_rect.bottomRight));
    final corners = {_Grip.tl: r.topLeft, _Grip.tr: r.topRight, _Grip.br: r.bottomRight, _Grip.bl: r.bottomLeft};
    _Grip g = _Grip.none;
    var best = _cornerReach;
    for (final e in corners.entries) {
      final dist = (e.value - q).distance;
      if (dist <= best) {
        best = dist;
        g = e.key;
      }
    }
    if (g == _Grip.none && _ratio.value == null) {
      final inY = q.dy > r.top && q.dy < r.bottom, inX = q.dx > r.left && q.dx < r.right;
      if (inY && (q.dx - r.left).abs() <= _edgeReach) g = _Grip.l;
      if (inY && (q.dx - r.right).abs() <= _edgeReach) g = _Grip.r;
      if (inX && (q.dy - r.top).abs() <= _edgeReach) g = _Grip.t;
      if (inX && (q.dy - r.bottom).abs() <= _edgeReach) g = _Grip.b;
    }
    if (g == _Grip.none && r.contains(q)) g = _Grip.move;
    _grip = g;
    if (g == _Grip.none) return;
    final p = _toImg(q);
    _grab = switch (g) {
      _Grip.move => p - _rect.topLeft,
      _Grip.tl => p - _rect.topLeft,
      _Grip.tr => p - _rect.topRight,
      _Grip.br => p - _rect.bottomRight,
      _Grip.bl => p - _rect.bottomLeft,
      _ => Offset.zero,
    };
    _push();
    setState(() => _dragging = true);
  }

  void _onUpdate(DragUpdateDetails d) {
    if (_grip == _Grip.none) return;
    final p = _toImg(d.localPosition) - _grab;
    final s = _shown, m = _min;
    final r = _rect;
    Rect next;
    switch (_grip) {
      case _Grip.move:
        final l = p.dx.clamp(0.0, s.width - r.width), t = p.dy.clamp(0.0, s.height - r.height);
        next = Offset(l, t) & r.size;
      case _Grip.l:
        next = Rect.fromLTRB(p.dx.clamp(0.0, r.right - m), r.top, r.right, r.bottom);
      case _Grip.r:
        next = Rect.fromLTRB(r.left, r.top, p.dx.clamp(r.left + m, s.width), r.bottom);
      case _Grip.t:
        next = Rect.fromLTRB(r.left, p.dy.clamp(0.0, r.bottom - m), r.right, r.bottom);
      case _Grip.b:
        next = Rect.fromLTRB(r.left, r.top, r.right, p.dy.clamp(r.top + m, s.height));
      case _Grip.tl || _Grip.tr || _Grip.br || _Grip.bl:
        next = _corner(p, s, m);
      case _Grip.none:
        return;
    }
    setState(() => _rect = next);
  }

  /// 모서리 끌기: 맞은편 모서리는 그대로, 비율이 있으면 지킨다
  Rect _corner(Offset p, Size s, double m) {
    final r = _rect;
    final right = _grip == _Grip.tr || _grip == _Grip.br, down = _grip == _Grip.bl || _grip == _Grip.br;
    final fx = right ? r.left : r.right, fy = down ? r.top : r.bottom;
    final maxW = right ? s.width - fx : fx, maxH = down ? s.height - fy : fy;
    var w = ((p.dx - fx) * (right ? 1 : -1)).clamp(m, maxW), h = ((p.dy - fy) * (down ? 1 : -1)).clamp(m, maxH);
    final v = _ratio.value;
    if (v != null) {
      if (w / h > v) {
        w = h * v;
      } else {
        h = w / v;
      }
      if (w > maxW) {
        w = maxW;
        h = w / v;
      }
      if (h > maxH) {
        h = maxH;
        w = h * v;
      }
    }
    final x0 = right ? fx : fx - w, y0 = down ? fy : fy - h;
    return Rect.fromLTWH(x0, y0, w, h);
  }

  void _onEnd([DragEndDetails? _]) {
    if (_grip != _Grip.none && _undo.isNotEmpty && _undo.last.rect == _rect && _undo.last.turns == _turns) _undo.removeLast();
    _grip = _Grip.none;
    setState(() => _dragging = false);
  }

  @override
  Widget build(BuildContext context) => Screen(
        title: '사진 자르기',
        scroll: false,
        fixedHead: true,
        left: IconBtn(label: '닫기', onPress: () => Navigator.maybePop(context), child: const LucideIcon('X', size: IconSize.back, color: AppColors.title)),
        // 머리줄 '완료'는 본문색 글자 단추(DESIGN 5-1, 꾸미기와 같다)
        right: TextLink(label: '완료', ink: true, bold: true, disabled: _busy, onPress: _done),
        footer: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_error case final e?) Padding(padding: const EdgeInsets.only(bottom: Space.s), child: NoticeText(e, error: true, center: true)),
          Segmented<CropRatio>(items: [for (final r in CropRatio.values) (r, r.label)], value: _ratio, onChange: _setRatio),
          const SizedBox(height: Space.s),
          Row(children: [
            Expanded(child: _Tool(icon: 'RotateCw', label: '돌리기', onPress: _rotate)),
            Expanded(child: _Tool(icon: 'Undo2', label: '되돌리기', onPress: _undo.isEmpty ? null : _undoOne)),
            Expanded(child: _Tool(icon: 'RotateCcw', label: '원본으로', onPress: _whole && _ratio == CropRatio.free ? null : _reset)),
          ]),
        ]),
        children: [Expanded(child: Bleed(child: _viewer()))],
      );

  Widget _viewer() => LayoutBuilder(builder: (context, c) {
        _box = c.biggest;
        final s = _shown;
        _scale = math.max(0.0001, math.min((_box.width - _pad * 2) / s.width, (_box.height - _pad * 2) / s.height));
        _origin = Offset((_box.width - s.width * _scale) / 2, (_box.height - s.height * _scale) / 2);
        final photo = _origin & (s * _scale);
        final crop = Rect.fromPoints(_toScreen(_rect.topLeft), _toScreen(_rect.bottomRight));
        return Semantics(
          container: true,
          label: '자를 영역',
          value: '가로 ${_rect.width.round()}, 세로 ${_rect.height.round()}화소${_turns == 0 ? '' : ', ${_turns * 90}도 돌림'}',
          hint: '모서리를 끌어 크기를, 안쪽을 끌어 자리를 바꿔요',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: _busy ? null : _onStart,
            onPanUpdate: _onUpdate,
            onPanEnd: _onEnd,
            onPanCancel: _onEnd,
            child: ColoredBox(
              color: AppColors.surface,
              child: Stack(children: [
                Positioned.fromRect(
                  key: const ValueKey('cropPhoto'),
                  rect: photo,
                  child: ExcludeSemantics(child: RotatedBox(quarterTurns: _turns, child: BookmarkPhoto(uri: widget.uri, fit: BoxFit.fill))),
                ),
                Positioned.fill(child: CustomPaint(painter: _CropPainter(photo: photo, crop: crop, grid: _dragging))),
                if (_busy) Positioned.fill(child: ColoredBox(color: AppColors.white.withValues(alpha: 0.6), child: const Center(child: Spinner(color: AppColors.accent)))),
              ]),
            ),
          ),
        );
      });
}

/// 아래 줄 단추: 아이콘 + 글자(꾸미기 '되돌리기'와 같은 모양), 못 누르면 흐리게
class _Tool extends StatelessWidget {
  const _Tool({required this.icon, required this.label, required this.onPress});
  final String icon, label;
  final VoidCallback? onPress;

  @override
  Widget build(BuildContext context) {
    final on = onPress != null;
    final color = on ? AppColors.inkSoft : AppColors.inkFaint;
    return Semantics(
      button: true,
      enabled: on,
      label: label,
      onTap: onPress,
      excludeSemantics: true,
      child: Pressable(
        onPress: onPress,
        disabled: !on,
        child: SizedBox(
          height: Space.hit,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            LucideIcon(icon, size: IconSize.small, color: color),
            const SizedBox(width: Space.xs),
            Text(label, softWrap: false, style: AppType.body.copyWith(color: color)),
          ]),
        ),
      ),
    );
  }
}

/// 네모 밖 사진은 어둡게, 흰 테두리와 네 모서리 갈고리(네모 바깥쪽, 어두운 쪽에 놓여 흰 종이 사진에서도 보인다), 끄는 동안 삼등분 줄
class _CropPainter extends CustomPainter {
  _CropPainter({required this.photo, required this.crop, required this.grid});
  final Rect photo, crop;
  final bool grid;

  static const _shade = Color(0x8C000000), _corner = 18.0, _thick = 3.0;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(photo)
        ..addRect(crop),
      Paint()..color = _shade,
    );
    if (grid) {
      final g = Paint()
        ..color = AppColors.white.withValues(alpha: 0.55)
        ..strokeWidth = 1;
      for (var i = 1; i < 3; i++) {
        final x = crop.left + crop.width * i / 3, y = crop.top + crop.height * i / 3;
        canvas.drawLine(Offset(x, crop.top), Offset(x, crop.bottom), g);
        canvas.drawLine(Offset(crop.left, y), Offset(crop.right, y), g);
      }
    }
    canvas.drawRect(
      crop,
      Paint()
        ..color = AppColors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    final hook = Paint()
      ..color = AppColors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = _thick
      ..strokeCap = StrokeCap.square;
    final o = _thick / 2;
    final c = math.min(_corner, math.min(crop.width, crop.height) / 2);
    for (final (p, sx, sy) in [(crop.topLeft, 1.0, 1.0), (crop.topRight, -1.0, 1.0), (crop.bottomRight, -1.0, -1.0), (crop.bottomLeft, 1.0, -1.0)]) {
      final q = p + Offset(-sx * o, -sy * o);
      canvas.drawPath(Path()..moveTo(q.dx, q.dy + sy * c)..lineTo(q.dx, q.dy)..lineTo(q.dx + sx * c, q.dy), hook);
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) => old.photo != photo || old.crop != crop || old.grid != grid;
}
