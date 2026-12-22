// 첫 책 꽂기 안내 겹(2026-11-27 사용자 시안): 고른 책을 들고 책장으로 돌아와 '책장에 꽂기' 시트가 열리면
// 화면 전체에 반투명 차콜(약 45%)을 깔고 그 책 표지 자리만 원래 밝기로 비운다(책장 · 선반 결은 뒤로 비친다).
// 표지 위 빈 벽에 흰 글 두 줄 '눌러서 꽂거나 / 원하는 칸으로 끌어 보세요'와 가는 흰 곡선 화살표 하나가 표지 오른쪽 위 모서리를 가리킨다.
// 글은 선반 판 띠와 시트를 피해 표지에 가장 가까운 빈 벽에 둔다(작은 화면에서도 표지 · 선반을 가리지 않게).
// 누르기는 모두 아래로 지나간다: 표지를 누르거나 끄는 것은 시트가 그대로 받는다(끌기를 시작하면 홈이 이 겹을 바로 걷는다)
//
// 책 빼기 안내 겹(첫 안내의 마지막 차례, 2026-12-18 사용자 '책 삭제(드래그해서 이렇게)까지'): 같은 덮개 위에 꽂은 책과 아래 X만 밝게 두고,
// 흰 점이 책을 꾹 누른 뒤 곡선을 따라 X로 내려가는 것을 되풀이해 보여 준다. 책을 들면(꾹 눌러 끌기) 홈이 이 겹을 걷는다
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'decorate_panel.dart' show RemoveZone;

/// 시작 글(두 줄 고정)
const firstStartCoachText = '내 책장이 생겼어요\n첫 책부터 꽂아 볼까요?';

/// 시작 겹(첫 안내의 맨 처음, 2026-12-22 사용자 '회원가입하자마자 … 첫 책 누르기도 회색으로 시작해야지'): 같은 덮개를 화면 전체에 깔고
/// 흰 글 두 줄 · '첫 책 꽂기' · '다음에 할게요'만 밝게 둔다. 고를 것은 이 둘뿐이라 아래 책장 · 머리 단추는 눌리지 않는다.
/// 글은 단추에서 가장 가까운 빈 벽에(선반 판을 피한다)
class FirstStartCoach extends StatelessWidget {
  const FirstStartCoach({super.key, required this.top, required this.bottom, required this.onStart, required this.onSkip, this.blocked = const []});

  /// 글을 둘 수 있는 위 끝(머리줄 아래)과, 화면 아래 끝에서 띄울 높이(시스템 막대)
  final double top, bottom;
  final VoidCallback onStart, onSkip;
  final List<({double top, double bottom})> blocked;

  /// 단추 둘이 차지하는 높이(위에서부터 첫 책 꽂기 · 사이 · 다음에 할게요)
  static const _buttons = ControlSize.buttonL + Space.m + Space.hit;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final style = AppType.section.copyWith(color: AppColors.white);
    final tp = TextPainter(text: TextSpan(text: firstStartCoachText, style: style), textDirection: TextDirection.ltr, textAlign: TextAlign.center, textScaler: mq.textScaler)..layout();
    final textH = tp.height;
    tp.dispose();
    final floor = mq.size.height - bottom - Space.l - _buttons;
    final free = _freeWall(top, floor, blocked);
    final fits = free.where((f) => f.bottom - f.top >= textH + Space.l * 2);
    final wall = fits.isEmpty ? (top: math.max(top, floor - textH - Space.l * 2), bottom: floor) : fits.last;
    return BlockSemantics(
      child: Stack(children: [
        // 덮개가 누르기 · 밀기를 받는다(아래 책장으로 지나가지 않는다)
        Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, excludeFromSemantics: true, onTap: () {}, onPanUpdate: (_) {}, child: const ColoredBox(color: AppColors.coachScrim))),
        Positioned(
          left: Space.page,
          right: Space.page,
          top: (wall.top + wall.bottom - textH) / 2,
          height: textH,
          child: Semantics(
            liveRegion: true,
            label: firstStartCoachText.replaceAll('\n', ' '),
            excludeSemantics: true,
            child: FittedBox(fit: BoxFit.scaleDown, child: Text(firstStartCoachText, softWrap: false, textAlign: TextAlign.center, style: style)),
          ),
        ),
        Positioned(
          left: Space.page,
          right: Space.page,
          bottom: bottom + Space.l,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: contentMax),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(width: double.infinity, child: Btn(label: '첫 책 꽂기', size: 'xlarge', onPress: onStart)),
                const SizedBox(height: Space.m),
                SizedBox(height: Space.hit, child: FittedBox(fit: BoxFit.scaleDown, child: Btn(label: '다음에 할게요', kind: 'glassDark', size: 'small', onPress: onSkip))),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

/// 안내 글(두 줄 고정: 줄을 넘치면 글자만 줄인다)
const firstBookCoachText = '눌러서 꽂거나\n원하는 칸으로 끌어 보세요';

/// 빈 벽 구간: [top, floor]에서 선반 판 띠를 뺀 것(위에서부터)
List<({double top, double bottom})> _freeWall(double top, double floor, List<({double top, double bottom})> blocked) {
  final free = <({double top, double bottom})>[];
  var y = top;
  for (final b in [...blocked]..sort((a, c) => a.top.compareTo(c.top))) {
    if (b.bottom <= y || b.top >= floor) continue;
    if (b.top > y) free.add((top: y, bottom: math.min(b.top, floor)));
    y = math.max(y, b.bottom);
  }
  if (y < floor) free.add((top: y, bottom: floor));
  return free;
}

/// 글 · 화살표 자리(화면 좌표): 시험이 자리 규칙을 따로 본다
@visibleForTesting
({Rect text, Offset from, Offset control, Offset to}) coachLayout({
  required Size screen,
  required Rect target,
  required Size text,
  required double top,
  required double floor,
  List<({double top, double bottom})> blocked = const [],
}) {
  final free = _freeWall(top, floor, blocked);
  // 표지에 가장 가까운(가장 아래) 구간 중 글이 위아래 여백까지 들어가는 곳. 없으면 가장 넓은 곳
  final need = text.height + Space.l * 2;
  final fits = [for (final f in free) if (f.bottom - f.top >= need) f];
  final pick = fits.isNotEmpty
      ? fits.last
      : free.isEmpty
          ? (top: top, bottom: floor)
          : free.reduce((a, c) => (c.bottom - c.top) > (a.bottom - a.top) ? c : a);
  // 글 아래 끝은 그 구간 아래에서 16 위(판 바로 위 벽), 구간이 좁으면 구간 가운데
  final textTop = pick.bottom - pick.top >= need ? pick.bottom - Space.l - text.height : (pick.top + pick.bottom - text.height) / 2;
  // 가로: 표지 오른쪽으로 비켜(시안: 글 왼쪽이 표지 오른쪽보다 40쯤 오른쪽) 화면 안에
  final left = (target.right + Space.xxl).clamp(Space.page, math.max(Space.page, screen.width - Space.page - text.width)).toDouble();
  final box = Rect.fromLTWH(left, textTop, text.width, text.height);
  // 화살표: 글 왼쪽 아래에서 시작해 표지 오른쪽 위 모서리 바로 바깥을 가리킨다. 오른쪽 아래로 불룩한 곡선(시안)
  final from = Offset(box.left + Space.s, box.bottom + Space.s);
  final to = Offset(target.right + Space.s, target.top - Space.s);
  final control = Offset(math.max(from.dx, to.dx) + Space.l, to.dy - (to.dy - from.dy) * 0.35);
  return (text: box, from: from, control: control, to: to);
}

class FirstBookCoach extends StatelessWidget {
  const FirstBookCoach({super.key, required this.target, required this.top, required this.floor, this.blocked = const []});

  /// 비울 표지 자리(화면 좌표)
  final Rect target;

  /// 글을 둘 수 있는 위 끝(머리줄 아래)과 아래 끝(시트 위 끝)
  final double top, floor;

  /// 선반 판 띠(화면 y 범위): 글이 가리지 않는다
  final List<({double top, double bottom})> blocked;

  /// 표지 둘레로 더 비우는 폭 · 모서리(시안: 표지 둘레 흰 테)
  static const holePad = Space.s, holeRadius = Shape.button;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final style = AppType.section.copyWith(color: AppColors.white);
    final scaler = MediaQuery.textScalerOf(context);
    final maxW = screen.width - Space.page * 2;
    final tp = TextPainter(text: TextSpan(text: firstBookCoachText, style: style), textDirection: TextDirection.ltr, textScaler: scaler)..layout();
    // 두 줄 고정: 화면 폭을 넘으면 글자만 줄인다(FittedBox와 같은 비율)
    final shrink = tp.width > maxW ? maxW / tp.width : 1.0;
    final size = Size(tp.width * shrink, tp.height * shrink);
    tp.dispose();
    final l = coachLayout(screen: screen, target: target, text: size, top: top, floor: floor, blocked: blocked);
    final hole = RRect.fromRectAndRadius(target.inflate(holePad), const Radius.circular(holeRadius));
    return IgnorePointer(
      child: Stack(children: [
        Positioned.fill(child: CustomPaint(painter: _CoachPainter(hole: hole, from: l.from, control: l.control, to: l.to))),
        Positioned.fromRect(
          rect: l.text,
          child: Semantics(
            liveRegion: true,
            label: firstBookCoachText.replaceAll('\n', ' '),
            excludeSemantics: true,
            child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.topLeft, child: Text(firstBookCoachText, softWrap: false, style: style)),
          ),
        ),
      ]),
    );
  }
}

/// 책 빼기 안내 글(두 줄 고정)
const firstTakeCoachText = '책을 꾹 눌러\n아래로 끌면 빠져요';

/// 책 빼기 안내 자리(화면 좌표): 글 · 단추 묶음은 책 아래 첫 빈 벽(없으면 위)에서 책 반대쪽으로 비키고, 곡선은 책 아래에서 X 바로 위로 간다
@visibleForTesting
({Rect box, Offset from, Offset control, Offset to}) takeCoachLayout({
  required Size screen,
  required Rect target,
  required Offset zone,
  required Size content,
  required double top,
  List<({double top, double bottom})> blocked = const [],
}) {
  const reach = Space.hit; // X 둘레 빛(RemoveZone)을 덮지 않는 거리
  final floor = zone.dy - reach - Space.l;
  final need = content.height + Space.l * 2;
  bool fits(({double top, double bottom}) f) => f.bottom - f.top >= need;
  final below = _freeWall(math.min(target.bottom, floor), floor, blocked), above = _freeWall(top, math.max(top, target.top), blocked);
  final pick = below.where(fits).firstOrNull ??
      above.where(fits).lastOrNull ??
      (target.bottom + need <= floor ? (top: target.bottom, bottom: floor) : (top: top, bottom: math.max(top + need, target.top)));
  final y = (pick.top + pick.bottom - content.height) / 2;
  // 책이 왼쪽이면 오른쪽에, 오른쪽이면 왼쪽에: 곡선과 겹치지 않게
  final left = target.center.dx <= screen.width / 2;
  final lo = left ? math.min(target.center.dx + Space.xxl, screen.width / 2) : Space.page;
  final hi = left ? screen.width - Space.page : math.max(target.center.dx - Space.xxl, screen.width / 2);
  final w = math.min(content.width, hi - lo);
  final box = Rect.fromLTWH(left ? math.max(lo, math.min((lo + hi - w) / 2, hi - w)) : math.max(lo, (lo + hi - w) / 2), y, w, content.height);
  final from = Offset(target.center.dx, target.bottom + Space.s);
  final control = Offset(target.center.dx, zone.dy - reach);
  // 곡선 끝: X에서 곡선이 오는 쪽으로 빛 바로 바깥
  final d = control - zone;
  final to = zone + (d.distance == 0 ? const Offset(0, -1) : d / d.distance) * reach;
  return (box: box, from: from, control: control, to: to);
}

class FirstTakeCoach extends StatefulWidget {
  const FirstTakeCoach({super.key, required this.target, required this.top, required this.onSkip, this.blocked = const []});

  /// 빼 볼 책 자리(화면 좌표)
  final Rect target;

  /// 글을 둘 수 있는 위 끝(머리줄 아래)
  final double top;
  final VoidCallback onSkip;
  final List<({double top, double bottom})> blocked;

  @override
  State<FirstTakeCoach> createState() => _FirstTakeCoachState();
}

class _FirstTakeCoachState extends State<FirstTakeCoach> with SingleTickerProviderStateMixin {
  /// 흰 점 한 바퀴: 책 위에서 꾹 누르고(앞 3분의 1) 곡선을 따라 X로 내려가 사라진다
  late final _loop = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _loop.stop();
    } else if (!_loop.isAnimating) {
      _loop.repeat();
    }
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final screen = mq.size;
    final style = AppType.section.copyWith(color: AppColors.white);
    final tp = TextPainter(text: TextSpan(text: firstTakeCoachText, style: style), textDirection: TextDirection.ltr, textAlign: TextAlign.center, textScaler: mq.textScaler)..layout();
    final content = Size(tp.width, tp.height + Space.m + Space.hit);
    final textH = tp.height;
    tp.dispose();
    final zone = Offset(screen.width / 2, screen.height - mq.padding.bottom - RemoveZone.lift);
    final l = takeCoachLayout(screen: screen, target: widget.target, zone: zone, content: content, top: widget.top, blocked: widget.blocked);
    final hole = RRect.fromRectAndRadius(widget.target.inflate(FirstBookCoach.holePad), const Radius.circular(FirstBookCoach.holeRadius));
    return Stack(children: [
      Positioned.fill(
        child: IgnorePointer(
          child: CustomPaint(
            painter: _CoachPainter(hole: hole, from: l.from, control: l.control, to: l.to, press: widget.target.center, loop: mq.disableAnimations ? null : _loop),
          ),
        ),
      ),
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        height: mq.padding.bottom + RemoveZone.lift * 2,
        child: IgnorePointer(child: ExcludeSemantics(child: RemoveZone(active: false, centerFromBottom: mq.padding.bottom + RemoveZone.lift))),
      ),
      Positioned.fromRect(
        rect: l.box,
        child: Column(children: [
          SizedBox(
            height: textH,
            child: IgnorePointer(
              child: Semantics(
                liveRegion: true,
                label: firstTakeCoachText.replaceAll('\n', ' '),
                excludeSemantics: true,
                child: FittedBox(fit: BoxFit.scaleDown, child: Text(firstTakeCoachText, softWrap: false, textAlign: TextAlign.center, style: style)),
              ),
            ),
          ),
          const SizedBox(height: Space.m),
          SizedBox(
            height: Space.hit,
            child: FittedBox(fit: BoxFit.scaleDown, child: Btn(label: '다음에 할게요', kind: 'glassDark', size: 'small', onPress: widget.onSkip)),
          ),
        ]),
      ),
    ]);
  }
}

class _CoachPainter extends CustomPainter {
  _CoachPainter({required this.hole, required this.from, required this.control, required this.to, this.press, this.loop}) : super(repaint: loop);
  final RRect hole;
  final Offset from, control, to;

  /// 되풀이해 보여 줄 흰 점(책 빼기): 꾹 누르는 자리와 한 바퀴의 때
  final Offset? press;
  final Animation<double>? loop;

  /// 흰 점 반지름
  static const _dot = 12.0;

  /// 화살표 선 굵기 · 촉 길이 · 촉 벌림
  static const _stroke = 2.0, _head = 10.0, _spread = 0.5;

  @override
  void paint(Canvas canvas, Size size) {
    final scrim = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(hole);
    canvas.drawPath(scrim, Paint()..color = AppColors.coachScrim);
    final line = Paint()
      ..color = AppColors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(Path()
      ..moveTo(from.dx, from.dy)
      ..quadraticBezierTo(control.dx, control.dy, to.dx, to.dy), line);
    // 촉: 끝에서 곡선 방향 반대로 두 획
    final d = to - control;
    final back = d.distance == 0 ? const Offset(0, -1) : -d / d.distance;
    Offset turn(Offset v, double a) => Offset(v.dx * math.cos(a) - v.dy * math.sin(a), v.dx * math.sin(a) + v.dy * math.cos(a));
    canvas.drawPath(Path()
      ..moveTo(to.dx + turn(back, _spread).dx * _head, to.dy + turn(back, _spread).dy * _head)
      ..lineTo(to.dx, to.dy)
      ..lineTo(to.dx + turn(back, -_spread).dx * _head, to.dy + turn(back, -_spread).dy * _head), line);
    if ((press, loop) case (final p?, final t?)) _paintDot(canvas, p, t.value);
  }

  /// 흰 점: 책 위에 나타나 꾹 누르고(둘레 테가 좁아진다) 곡선을 따라 내려가 X에 닿으면 사라진다
  void _paintDot(Canvas canvas, Offset p, double t) {
    const hold = 0.35, gone = 0.85;
    final k = Curves.easeInOutCubic.transform(((t - hold) / (gone - hold)).clamp(0.0, 1.0));
    final at = k < 0.15 ? Offset.lerp(p, from, k / 0.15)! : _onCurve((k - 0.15) / 0.85);
    final alpha = t < 0.1 ? t / 0.1 : t > gone ? 1 - (t - gone) / (1 - gone) : 1.0;
    final squeeze = 1 - (t / hold).clamp(0.0, 1.0);
    // 밝은 책 위에서도 보이게 둘레에 덮개색 그늘을 깐다(흰 책 위의 흰 점이 안 보였다, 2026-12-18 에뮬)
    canvas.drawCircle(at, _dot + Space.s + Space.m * squeeze, Paint()..color = AppColors.coachScrim.withValues(alpha: AppColors.coachScrim.a * alpha));
    canvas.drawCircle(at, _dot, Paint()..color = AppColors.white.withValues(alpha: 0.95 * alpha));
    canvas.drawCircle(at, _dot + Space.xs + Space.m * squeeze, Paint()
      ..color = AppColors.white.withValues(alpha: 0.7 * alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke);
  }

  Offset _onCurve(double t) => from * ((1 - t) * (1 - t)) + control * (2 * t * (1 - t)) + to * (t * t);

  @override
  bool shouldRepaint(_CoachPainter old) => old.hole != hole || old.from != from || old.control != control || old.to != to || old.press != press || old.loop != loop;
}
