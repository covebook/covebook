// 말풍선 안내: 단추 위에 살짝 떠서 한마디를 알린다(2026-12-23 사용자 '말풍선처럼 살짝 떠서 보이게', 로그인 화면 SCREENS 443).
// 색 · 선 · 그림자는 떠 있는 안내(FloatHint)와 같고 아래에 꼬리만 있다. 누르는 것이 아니다
library;

import 'package:flutter/material.dart';

import 'kit.dart';
import 'theme.dart';

class SpeechHint extends StatelessWidget {
  const SpeechHint(this.text, {super.key});
  final String text;

  static const tail = Size(12, 6);

  @override
  Widget build(BuildContext context) {
    final bubble = CustomPaint(
      painter: _BubblePainter(Hairline.of(context)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(Space.m, Space.xs + 2, Space.m, Space.xs + 2 + tail.height),
        child: Text(text, textAlign: TextAlign.center, style: AppType.caption.copyWith(color: AppColors.ink)),
      ),
    );
    if (MediaQuery.disableAnimationsOf(context)) return bubble;
    // 나타날 때 한 번만 아래에서 살짝 떠오른다
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      builder: (_, v, child) => Opacity(opacity: v, child: Transform.translate(offset: Offset(0, (1 - v) * Space.s), child: child)),
      child: bubble,
    );
  }
}

class _BubblePainter extends CustomPainter {
  const _BubblePainter(this.line);
  final double line;

  @override
  void paint(Canvas canvas, Size size) {
    const t = SpeechHint.tail;
    final body = Rect.fromLTWH(0, 0, size.width, size.height - t.height);
    final x = size.width / 2;
    final path = Path.combine(
      PathOperation.union,
      Path()..addRRect(RRect.fromRectAndRadius(body, Radius.circular(body.height / 2))),
      Path()
        ..moveTo(x - t.width / 2, body.bottom - 1)
        ..lineTo(x, size.height)
        ..lineTo(x + t.width / 2, body.bottom - 1)
        ..close(),
    );
    const s = Shape.floatShadow;
    canvas.drawPath(path.shift(s.offset), s.toPaint());
    canvas.drawPath(path, Paint()..color = AppColors.bg);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = line
        ..color = AppColors.line,
    );
  }

  @override
  bool shouldRepaint(_BubblePainter old) => old.line != line;
}
