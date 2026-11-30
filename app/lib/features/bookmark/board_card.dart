// 갈피 보드의 카드 한 장(지금 앱 BoardCard.tsx, 2026-11-02 사용자 시안): 글은 종이 + 테이프 + 명조 문장, 사진은 인화지 + 테이프.
// 테이프는 왼쪽 위(사진 카드와 같은 쪽), 쪽수는 색 막대 없이 오른쪽 맨 아래. 누르기는 보드가 맡는다(여기서는 터치를 받지 않는다).
// 폭과 최소 높이는 보드가 바깥에서 정한다(손잡이로 끄는 동안 글이 바로 다시 줄 바꿈된다)
// 카드의 글자·색·여백 숫자는 옛 앱 화소 값 그대로(docs/design/DESIGN.md 16장 예외)
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../domain/bookmark_board.dart' show boardMaxLines, boardPhotoRatio;
import '../../domain/color.dart' show paperColors;
import '../../domain/library.dart' show Bookmark;
import '../../ui/theme.dart';
import '../../ui/keep_all.dart';
import 'bookmark_card.dart' show cardPaper;
import 'bookmark_paper.dart';
import 'bookmark_tape.dart';
import 'mark_text.dart' show isPhotoMark, pageLabel;
import 'photo_plate.dart' show BookmarkPhoto;

// 쪽수 글자: 그릴 때마다 읽는다(모듈 값으로 한 번 읽어 두면 화소 맞춤이 꺼진다, theme.dart rnPx)
TextStyle get _soft => AppType.micro;
const _quote = TextStyle(fontFamily: AppFonts.reading, fontSize: 18, height: 29 / 18, color: AppColors.ink, letterSpacing: -0.3);
// 글 카드 좌우 안쪽 여백 합(아래 Padding 18 + 18)
const _padX = 36.0;

/// '더보기' · '접기'(2026-11-30 사용자 '몇 줄 이상이면 뒤는 …으로, 더보기 누르면 밑으로 펴지기' → 12-01 '보드도 목록처럼'):
/// 글 끝에 이어 붙이는 회색 화면 글꼴(목록 카드와 같은 모양). 누르기는 보드가 카드 아래쪽 자리로 가린다(board_screen _onFold)
TextStyle get _fold => AppFonts.style(AppFonts.ui).copyWith(fontSize: TypeSpecs.caption.size, color: TypeSpecs.subLink.color, letterSpacing: 0);

/// 잘린 글 끝을 '… 더보기'로 맞춘 앞부분(…까지). 잘리지 않으면 null. 같은 글 · 폭 · 배율이면 기억한다
String? boardFitText(BuildContext context, String text, double w) {
  final scaler = MediaQuery.textScalerOf(context);
  final key = '${scaler.scale(100)}|${w.toStringAsFixed(1)}|$text';
  if (_fitMemo.containsKey(key)) return _fitMemo[key];
  final base = DefaultTextStyle.of(context).style.merge(_quote);
  TextPainter painter(String t, {bool tail = false}) => TextPainter(
        text: TextSpan(style: base, children: [TextSpan(text: t), if (tail) TextSpan(text: keepAll('더보기'), style: _fold)]),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: boardMaxLines,
      )..layout(maxWidth: math.max(1, w - _padX));
  final tp = painter(text);
  String? out;
  if (tp.didExceedMaxLines) {
    // 마지막 보이는 줄에서 '… 더보기' 폭만큼 앞 자리를 찾고, 모자라면 한 글자씩 뺀다
    final lines = tp.computeLineMetrics();
    final last = lines[math.min(boardMaxLines, lines.length) - 1];
    final room = painter('… ', tail: true).width;
    final y = last.baseline - last.ascent / 2;
    final end = tp.getLineBoundary(tp.getPositionForOffset(Offset(0, y))).end;
    final at = tp.getPositionForOffset(Offset(math.max(0, w - _padX - room - 1), y)).offset;
    var cut = text.substring(0, math.min(at, end)).trimRight();
    for (var k = 0; k < 40 && cut.isNotEmpty; k++) {
      final probe = painter('$cut… ', tail: true);
      final over = probe.didExceedMaxLines;
      probe.dispose();
      if (!over) break;
      cut = String.fromCharCodes(cut.runes.toList()..removeLast()).trimRight();
    }
    out = '$cut…';
  }
  tp.dispose();
  if (_fitMemo.length > 200) _fitMemo.remove(_fitMemo.keys.first);
  _fitMemo[key] = out;
  return out;
}

final _fitMemo = <String, String?>{};

/// 카드 폭 w에서 글이 [boardMaxLines]줄을 넘어 잘리는지(보드가 '더보기' 자리를 누른 것인지 가릴 때도 쓴다)
bool boardTextCut(BuildContext context, String text, double w) {
  if (text.trim().isEmpty) return false;
  final tp = TextPainter(
    text: TextSpan(text: text, style: DefaultTextStyle.of(context).style.merge(_quote)),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: boardMaxLines,
  )..layout(maxWidth: math.max(1, w - _padX));
  final cut = tp.didExceedMaxLines;
  tp.dispose();
  return cut;
}

List<BoxShadow> _shadow(double a1, double a2, double y2, double b2) => [
      BoxShadow(color: Color.fromRGBO(60, 50, 45, a1), offset: const Offset(0, 1), blurRadius: 2),
      BoxShadow(color: Color.fromRGBO(60, 50, 45, a2), offset: Offset(0, y2), blurRadius: b2),
    ];

class BoardCard extends StatelessWidget {
  const BoardCard({super.key, required this.mark, this.color, this.minHeight = 0, this.width, this.open = false});
  final Bookmark mark;
  final String? color;
  final double minHeight;

  /// 카드 폭(주면 글이 잘리는지 재서 '더보기'를 단다)과 펼쳤는지(보드가 기억한다)
  final double? width;
  final bool open;

  @override
  Widget build(BuildContext context) {
    final hair = 1 / MediaQuery.devicePixelRatioOf(context);
    final tone = paperColors(color, mark.myBookId);
    // 쪽 표기 · 사진 갈피 판정은 갈피 카드와 같은 것(2026-11-19: 'p. N'을 따로 만들고, 사진이 있으면 글이 있어도 사진 카드였다)
    final page = mark.page != null && mark.page != 0 ? pageLabel(mark.page!) : null;
    final border = Border.all(color: AppColors.line, width: hair);
    final photo = isPhotoMark(mark.text, mark.photoUri);
    final w = width;
    // 누르는 것은 보드가 맡는다(쪽수 줄 왼쪽 자리를 누르면 펼치기 · 접기, board_screen _tap)
    // 접힌 글: 일곱째 줄 끝 '… 더보기'(잘리지 않으면 그대로), 펼친 글: 글 끝 '접기'
    final fit = photo || open || w == null ? null : boardFitText(context, mark.text, w);
    if (photo) {
      return Stack(clipBehavior: Clip.none, children: [
        Container(
          constraints: BoxConstraints(minHeight: minHeight),
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(2), border: border, boxShadow: _shadow(0.12, 0.09, 5, 12)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            AspectRatio(
              aspectRatio: boardPhotoRatio(mark.photoRatio),
              child: ColoredBox(color: const Color(0xFFECE9E4), child: BookmarkPhoto(uri: mark.photoUri!)),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(page ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: page != null ? TextAlign.right : TextAlign.left, style: _soft),
            ),
          ]),
        ),
        Positioned(
          left: -4,
          top: -12,
          child: Transform.rotate(angle: -28 * math.pi / 180, child: BookmarkTape(color: hexColor(tone.tape), seed: '${mark.id}-tape', width: 40, height: 30, paperEdge: 10)),
        ),
      ]);
    }
    return Stack(clipBehavior: Clip.none, children: [
      Container(
        constraints: BoxConstraints(minHeight: minHeight),
        decoration: BoxDecoration(color: cardPaper, borderRadius: BorderRadius.circular(3), border: border, boxShadow: _shadow(0.10, 0.07, 4, 10)),
        // passthrough: 카드 최소 높이가 안쪽 글 칸까지 내려가야 쪽수가 맨 아래로 간다
        child: Stack(fit: StackFit.passthrough, children: [
          Positioned.fill(child: BookmarkPaper(color: cardPaper, radius: 3, seed: '${mark.id}-front')),
          // 쪽수는 카드 맨 아래(카드가 글보다 크면 사이가 벌어진다)
          IntrinsicHeight(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 26, 18, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (open)
                  Text.rich(TextSpan(style: _quote, children: [TextSpan(text: '${mark.text} '), TextSpan(text: keepAll('접기'), style: _fold)]))
                else if (fit != null)
                  Text.rich(TextSpan(style: _quote, children: [TextSpan(text: '$fit '), TextSpan(text: keepAll('더보기'), style: _fold)]), maxLines: boardMaxLines)
                else
                  Text(mark.text, maxLines: boardMaxLines, overflow: TextOverflow.ellipsis, style: _quote),
                if (page != null) ...[
                  const Spacer(),
                  Padding(padding: const EdgeInsets.only(top: 8), child: Text(page, textAlign: TextAlign.right, style: _soft)),
                ],
              ]),
            ),
          ),
        ]),
      ),
      Positioned(
        left: 16,
        top: -11,
        child: Transform.rotate(angle: -6 * math.pi / 180, child: BookmarkTape(color: hexColor(tone.tape), seed: '${mark.id}-tape', width: 40, height: 32, paperEdge: 11)),
      ),
    ]);
  }
}
