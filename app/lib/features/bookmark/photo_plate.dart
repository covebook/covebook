// 사진 갈피의 사진(지금 앱 PhotoPlate.tsx): 흰 테두리를 두른 인화 사진을 한지 테이프로 붙인 모양.
// 세로로 긴 사진은 틀에 맞춰 위아래를 자르고(cover), 눌러서 원본 비율 그대로 크게 볼 수 있다(손가락으로 벌려 확대).
// 테이프는 옛 앱처럼 틀 위 끝을 덮는다(2026-11-20 사용자. 2026-11-16 QA 은서 F9로 테두리만 덮게 했던 것을 되돌림). whole이면 잘라 내지 않고 사진 전체를 보인다(읽은 글과 견줄 때)
// 인화지 색·여백 숫자는 옛 앱 화소 값 그대로(테이프는 2026-12-12부터 흰 한지)(docs/design/DESIGN.md 16장 예외). 테이프 각도 · 재질은 2026-11-21에 바꿨다(일부러 틀어 붙인 한지 띠)
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../services/cover_cache.dart';
import '../../store/files.dart' show photosArrived;
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'bookmark_tape.dart';
import 'paper_grain.dart' show tapeStrip;

/// 카드 사진틀의 가로 ÷ 세로. 세로로 긴 사진은 0.9까지(위아래를 자른다), 가로로 긴 사진은 자르지 않는다
/// (한 문단만 길게 자른 사진의 양옆 글자가 잘렸다, 2026-12-17 QA. 전에는 1.5까지)
double photoFrameRatio(num? r) => (r != null && r > 0 ? r.toDouble() : 1.35).clamp(0.9, _widest);

/// 가장 납작한 사진틀(한 줄만 자른 사진에도 테이프 아래로 사진이 보이게). 이보다 길면 위아래를 비우고 사진을 다 보인다
const _widest = 4.0;

const _deg = math.pi / 180;

/// 갈피 사진 한 장(내 기기 파일 또는 주소)
class BookmarkPhoto extends StatefulWidget {
  const BookmarkPhoto({super.key, required this.uri, this.fit = BoxFit.cover});
  final String uri;
  final BoxFit fit;

  @override
  State<BookmarkPhoto> createState() => _BookmarkPhotoState();
}

class _BookmarkPhotoState extends State<BookmarkPhoto> {
  ui.Image? _remote;

  bool get _local => !widget.uri.startsWith('http');

  @override
  void initState() {
    super.initState();
    if (!_local) {
      final u = widget.uri;
      final hit = coverInMemory(u);
      if (hit != null) {
        _remote = hit;
      } else {
        loadCover(u).then((img) {
          if (mounted && img != null) setState(() => _remote = img);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_local) {
      final path = widget.uri.startsWith('file://') ? Uri.parse(widget.uri).toFilePath() : widget.uri;
      // 동기화가 나중에 받은 사진이면 그때 다시 읽는다(열쇠를 바꿔 새로 연다)
      return ValueListenableBuilder(
        valueListenable: photosArrived,
        builder: (_, n, _) => Image.file(File(path), key: ValueKey('$path|$n'), fit: widget.fit, gaplessPlayback: true, errorBuilder: (_, _, _) => const SizedBox.shrink(), semanticLabel: '페이지 사진'),
      );
    }
    return _remote == null ? const SizedBox.shrink() : RawImage(image: _remote, fit: widget.fit);
  }
}

/// 갈피 사진 크게 보기: 원본 비율 그대로, 두 손가락으로 벌려 확대(읽은 글과 견주기 좋게). 바깥이나 닫기를 누르면 닫는다
void showBookmarkPhoto(BuildContext context, String uri) {
  showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '닫기',
    barrierColor: const Color.fromRGBO(18, 14, 10, 0.92),
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (ctx, _, _) {
      final insets = MediaQuery.paddingOf(ctx);
      final size = MediaQuery.sizeOf(ctx);
      return Stack(children: [
        Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => Navigator.pop(ctx))),
        Center(
          child: SizedBox(
            width: size.width,
            height: size.height * 0.82,
            // 가볍게 누르면 전처럼 닫히고, 벌리거나 끌면 확대·이동
            child: GestureDetector(onTap: () => Navigator.pop(ctx), child: InteractiveViewer(maxScale: 5, child: BookmarkPhoto(uri: uri, fit: BoxFit.contain))),
          ),
        ),
        Positioned(
          top: insets.top + 12,
          right: 22,
          child: IconBtn(label: '닫기', onPress: () => Navigator.pop(ctx), child: const LucideIcon('X', color: AppColors.white)),
        ),
      ]);
    },
    transitionBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
  );
}

class PhotoPlate extends StatelessWidget {
  const PhotoPlate({super.key, required this.uri, required this.width, required this.seed, this.ratio, this.compact = false, this.whole = false, this.lightTape = false});
  final String uri;
  final num? ratio;
  final double width;
  final String seed;
  final bool compact;

  /// 잘라 내지 않고 사진 전체(틀을 사진 비율로)
  final bool whole;

  /// 얇은 테이프, 덜 기울게(갈피 남기기 사진, 2026-12-01 시안 · 댓글 '밤티다': 92×30 · 5~9°가 시안보다 두껍고 진했다). 색은 2026-12-12부터 모두 흰 한지
  final bool lightTape;

  @override
  Widget build(BuildContext context) {
    final border = compact ? 4.0 : 6.0;
    final r = ratio != null && ratio! > 0 ? ratio!.toDouble() : 1.35;
    final frameRatio = whole ? r.clamp(0.5, _widest) : photoFrameRatio(compact ? math.max(r, 1.35) : ratio);
    final innerW = width - border * 2;
    // 테이프 크기 · 걸침은 옛 앱 그대로: 92×30(작게 62×20), 사진틀은 12(작게 8) 내려 테이프가 틀 위 끝을 18 덮는다
    // (2026-11-18 · 20 사용자 '원래 테이프 이렇게 아니었잖아': 테이프를 24로 줄이고 틀을 내려 테두리만 덮었더니 얹어 놓은 듯 보였다)
    final tapeW = compact ? 62.0 : lightTape ? 104.0 : 92.0, tapeH = compact ? 20.0 : lightTape ? 22.0 : 30.0;
    final top = compact ? 8.0 : 12.0;
    // 테이프는 일부러 틀어 붙인다: 사진마다 5~9°(오른쪽이 올라감)와 가로 어긋남이 조금씩 다르다(2026-11-21 사용자 '테이프 일부러 각도 틀게, 재질도 신경 써').
    // 한지 띠: 양 끝은 손으로 찢은 섬유 끝, 비치는 바탕, 사진틀 위 끝을 넘는 자리에 턱(WashiStrip)
    final tapeSeed = '$seed-washi';
    final strip = tapeStrip(tapeSeed, tapeW, tapeH);
    final frameAngle = (compact ? -0.4 : -0.8) * _deg, tapeAngle = strip.angle * (lightTape ? 0.4 : 1) * _deg;
    final tapeLeft = width / 2 - tapeW / 2 + strip.shift;
    // 사진틀 위 끝(틀 가운데를 축으로 돈 선)이 테이프 아래를 지나는 한 점을 테이프 좌표로
    final frameH = innerW / frameRatio + border * 2;
    final edge = Offset(width / 2 + frameH / 2 * math.sin(frameAngle), top + frameH / 2 - frameH / 2 * math.cos(frameAngle));
    final d = edge - Offset(tapeLeft + tapeW / 2, tapeH / 2);
    final join = Offset(tapeW / 2 + d.dx * math.cos(tapeAngle) + d.dy * math.sin(tapeAngle), tapeH / 2 - d.dx * math.sin(tapeAngle) + d.dy * math.cos(tapeAngle));
    return SizedBox(
      width: width,
      child: Stack(clipBehavior: Clip.none, children: [
        Padding(
          padding: EdgeInsets.only(top: top),
          child: Semantics(
            button: true,
            label: '갈피 사진 크게 보기',
            child: GestureDetector(
              onTap: () => showBookmarkPhoto(context, uri),
              child: Transform.rotate(
                angle: (compact ? -0.4 : -0.8) * _deg,
                child: Container(
                  padding: EdgeInsets.all(border),
                  decoration: BoxDecoration(color: const Color(0xFFFFFFFF), boxShadow: [
                    cssShadow(const Color.fromRGBO(90, 66, 40, 0.2), 0, 1, 1.6),
                    cssShadow(const Color.fromRGBO(110, 82, 50, 0.2), 1, 6, 14),
                  ]),
                  child: SizedBox(
                    width: innerW,
                    height: innerW / frameRatio,
                    child: ClipRect(
                      child: ColoredBox(
                        color: const Color(0xFFECE9E4),
                        child: Stack(fit: StackFit.expand, children: [
                          BookmarkPhoto(uri: uri, fit: r > frameRatio ? BoxFit.contain : BoxFit.cover),
                          // 종이 위 사진처럼 가장자리를 아주 조금 어둡게
                          const IgnorePointer(child: CustomPaint(painter: _InsetShadow(Color.fromRGBO(60, 45, 30, 0.16), 14))),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: tapeLeft,
          top: 0,
          width: tapeW,
          height: tapeH,
          child: IgnorePointer(
            child: Transform.rotate(
              angle: tapeAngle,
              // 흰 한지(2026-12-12 사용자 '테이프가 너무 진한데, 흰색 테이프로'. 베이지 회색 E8E4DC · 밝은 F1ECE2였다)
              child: WashiStrip(color: const Color(0xFFFFFFFF), seed: tapeSeed, width: tapeW, height: tapeH, join: join, joinAngle: frameAngle - tapeAngle),
            ),
          ),
        ),
      ]),
    );
  }
}

/// 안쪽 그림자(CSS inset, 흐림 반경 blur)
class _InsetShadow extends CustomPainter {
  const _InsetShadow(this.color, this.blur);
  final Color color;
  final double blur;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    canvas.clipRect(r);
    final frame = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(r.inflate(blur * 2))
      ..addRect(r);
    canvas.drawPath(frame, Paint()
      ..color = color
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur / 2));
  }

  @override
  bool shouldRepaint(_InsetShadow old) => old.color != color || old.blur != blur;
}
