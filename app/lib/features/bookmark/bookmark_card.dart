// 갈피 카드(지금 앱 BookmarkCard.tsx): 얇은 흰 종이에 문장을 붙여 둔 모양. 뒤 종이 한 장(갈피 색을 옅게)을 살짝 돌려 네 모서리가 조금씩 보이고,
// 문장 갈피는 오른쪽 위에 한지 테이프, 사진 갈피는 인화 사진. 아래에 출처(표지·제목·저자·날짜), 목록에서는 오른쪽 아래 '아껴두기'
// 쪽 표기는 'p. 118' 하나로(2026-11-16 QA). 사진이 있는 갈피는 글이 있어도 사진 카드(사진 위 크게, 글은 아래 작게, '사진 갈피' 글자 없음):
// 11-16 QA 은서 F11로 문장 갈피 + 작은 원본 사진으로 바꿨다가 2026-12-12 사용자 비교('B가 낫고')로 되돌림.
// F13: 줄바꿈이 있는 글(시)은 화면 폭 때문에 접힌 줄을 들여 써 진짜 줄바꿈과 구분하고, 목록에서 줄 수를 넘으면 끝에 '…'
// 카드의 글자 크기·색·여백 숫자는 옛 앱 화소 값 그대로(시안 99% 맞춤, docs/design/DESIGN.md 16장 예외)
// 2026-11-24 사용자 3단계: 갈피 상세에서만 출처(표지·제목·저자)를 누르면 그 책 화면(onBook). 모양은 그대로, 화면 읽기는 '○○ 책 정보' 단추
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../../services/qa_probe.dart';
import '../../domain/color.dart';
import '../../ui/keep_all.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'bookmark_paper.dart';
import 'bookmark_tape.dart';
import 'mark_text.dart';
import 'photo_plate.dart';

const cardPaper = Color(0xFFFFFFFF);

/// 갈피 카드 종이 그림자(CSS 값 그대로, 시안 토큰 shadow.bookmarkCard)
final bookmarkCardShadow = [cssShadow(const Color.fromRGBO(60, 50, 45, 0.06), 0, 1, 2), cssShadow(const Color.fromRGBO(60, 50, 45, 0.05), 0, 3, 10)];
const _coverRatio = 40 / 56;
const _deg = math.pi / 180;

class BookmarkCardData {
  const BookmarkCardData({required this.text, required this.title, required this.date, this.author, this.page, this.memo, this.color, this.coverUri, this.bookId, this.bookColor, this.photoUri, this.photoRatio});
  final String text, title, date;
  final String? author, memo, color, coverUri, photoUri;
  final num? page, photoRatio;
  /// 연결된 책(뒤 종이 색 씨앗)과 그 책 색(대체 표지)
  final String? bookId, bookColor;
}

/// 문장 길이에 맞춘 글자 크기·줄 높이(상세). 2026-11-30 사용자 '본문 폰트 사이즈 너무 큼': 27.5 · 25 · 22 · 19에서 한 단계씩 작게
({double size, double lh}) quoteType(String text) {
  final n = text.replaceAll(RegExp(r'\s+'), '').length;
  if (n <= 36) return (size: 22, lh: 37);
  if (n <= 80) return (size: 20, lh: 34);
  if (n <= 160) return (size: 18, lh: 31);
  return (size: 17, lh: 29);
}

/// 목록 카드 문장(2026-11-30 사용자: 25/38이 너무 컸다)
const listQuoteType = (size: 19.0, lh: 31.0);

/// 목록 카드에서 접어 두는 줄 수: 넘으면 '…'과 '더보기'(누르면 그 자리에서 아래로 펼친다, 2026-11-30 사용자)
const listQuoteLines = 5;


// 연 안 줄바꿈(빈 줄이 아닌 줄바꿈)이 있는 글
final _verse = RegExp(r'[^\n]\n[^\n]');

/// 낱말 단위 줄바꿈 글자
class WordWrap extends StatelessWidget {
  const WordWrap(this.text, {super.key, required this.style, this.maxLines, this.hang, this.tail});
  final String text;
  final TextStyle style;
  final int? maxLines;

  /// 글 끝에 이어 붙이는 누르는 말(목록 카드 '… 더보기' · '접기', 2026-11-30 사용자 댓글 '… 끝에 … 더보기 이런 식으로').
  /// 줄 수가 정해져 있으면 넘쳐 잘렸을 때만 '…' 뒤에 붙이고(그 자리만큼 글을 덜 보인다), 줄 수가 없으면 늘 끝에 붙인다
  final ({String label, TextStyle style, VoidCallback onTap})? tail;

  /// 줄바꿈이 있는 글(시)에서 화면 폭 때문에 접힌 줄을 이만큼 들여 쓴다(진짜 줄바꿈과 구분, QA 은서 F13)
  final double? hang;

  bool get _halfJoin => (style.letterSpacing ?? 0) != 0;

  // 단어 붙임 문자(U+2060)에도 Flutter는 자간을 다 붙이고 지금 앱(Android)은 반쯤 붙는다(에뮬 실측: 9개에 −5px, 자간 −1.18px).
  // 붙임 문자만 자간을 반으로 해 줄 폭을 맞춘다
  List<TextSpan> _spans(String t) {
    final half = TextStyle(letterSpacing: (style.letterSpacing ?? 0) / 2);
    final spans = <TextSpan>[];
    var run = StringBuffer();
    for (final ch in t.split('')) {
      if (ch != '\u2060') {
        run.write(ch);
        continue;
      }
      if (run.isNotEmpty) spans.add(TextSpan(text: run.toString()));
      run = StringBuffer();
      spans.add(TextSpan(text: ch, style: half));
    }
    if (run.isNotEmpty) spans.add(TextSpan(text: run.toString()));
    return spans;
  }

  // 화면 읽기에는 단어 이음표(U+2060)를 뺀 원문을 준다(넣은 채면 글자마다 끊어 읽을 수 있다, 2026-11-15 QA)
  Widget _line(String t, {String? label}) {
    final overflow = maxLines != null ? TextOverflow.ellipsis : null;
    if (!_halfJoin || !t.contains('\u2060')) return Text(t, style: style, maxLines: maxLines, overflow: overflow, semanticsLabel: label);
    return Text.rich(TextSpan(style: style, children: _spans(t)), maxLines: maxLines, overflow: overflow, semanticsLabel: label);
  }

  TextPainter _painter(BuildContext context, String t, {int? lines, bool withTail = false}) => TextPainter(
        text: TextSpan(style: DefaultTextStyle.of(context).style.merge(style), children: [
          ...(_halfJoin ? _spans(t) : [TextSpan(text: t)]),
          if (withTail && tail != null) TextSpan(text: keepAll(tail!.label), style: tail!.style),
        ]),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: lines,
      );

  // 줄 수를 넘으면 보이는 마지막 줄 끝에서 자르고 '…'. 마지막 줄이 줄바꿈으로 끝나면 Flutter 말줄임이 붙지 않아
  // 시가 거기서 끝난 것처럼 보였다(QA 은서 F13).
  // 2026-11-18 속도: 예전에는 한 글자씩 빼며 최대 24번 다시 배치해 기록 탭 첫 진입에 카드들 합쳐 약 106ms(에뮬레이터)가 들었다.
  // 이제 마지막 줄에서 '…' 폭만큼 앞 자리를 바로 찾고(배치 2번) 모자랄 때만 한 글자씩 뺀다. 같은 글·폭·글자 배율이면 결과를 기억한다
  String _fit(BuildContext context, String t, double w) {
    final scaler = MediaQuery.textScalerOf(context);
    final key = '${style.hashCode}|${scaler.scale(100)}|$maxLines|${w.toStringAsFixed(1)}|${tail?.label}|$t';
    final hit = _fitMemo[key];
    if (hit != null) return hit;
    final tp = _painter(context, t, lines: maxLines)..layout(maxWidth: w);
    String out;
    try {
      if (!tp.didExceedMaxLines) {
        out = t;
      } else {
        final lines = tp.computeLineMetrics();
        final last = lines[math.min(maxLines!, lines.length) - 1];
        // 붙일 말이 있으면 '… 더보기'만큼 자리를 비운다
        final ell = _painter(context, tail == null ? '…' : '$_ell ', withTail: true)..layout();
        final room = ell.width;
        ell.dispose();
        final y = last.baseline - last.ascent / 2;
        final end = tp.getLineBoundary(tp.getPositionForOffset(Offset(0, y))).end;
        final at = tp.getPositionForOffset(Offset(math.max(0, w - room - 1), y)).offset;
        var cut = t.substring(0, math.min(at, end)).trimRight();
        for (var k = 0; k < 24 && cut.isNotEmpty; k++) {
          final probe = _painter(context, tail == null ? '$cut…' : '$cut$_ell ', lines: maxLines, withTail: true)..layout(maxWidth: w);
          final over = probe.didExceedMaxLines;
          probe.dispose();
          if (!over) break;
          cut = String.fromCharCodes(cut.runes.toList()..removeLast()).trimRight();
        }
        out = '$cut…';
      }
    } finally {
      tp.dispose();
    }
    if (_fitMemo.length > 300) _fitMemo.remove(_fitMemo.keys.first);
    _fitMemo[key] = out;
    return out;
  }

  // 시: 인쇄 줄마다 따로 놓고, 폭이 모자라 접힌 뒷부분만 hang만큼(줄 앞 공백이 있으면 그만큼 더) 들여 쓴다
  Widget _hanging(BuildContext context, double w) {
    double widthOf(String s) {
      final a = _painter(context, 'x${s}x')..layout();
      final b = _painter(context, 'xx')..layout();
      final d = a.width - b.width;
      a.dispose();
      b.dispose();
      return d;
    }

    final rows = <Widget>[];
    for (final raw in text.split('\n')) {
      final t = keepAll(raw);
      if (raw.trim().isEmpty) {
        rows.add(_line(' '));
        continue;
      }
      final tp = _painter(context, t)..layout(maxWidth: w);
      final folded = tp.computeLineMetrics().length > 1;
      final at = folded ? tp.getLineBoundary(const TextPosition(offset: 0)).end : t.length;
      tp.dispose();
      if (!folded || at <= 0 || at >= t.length) {
        rows.add(_line(t));
        continue;
      }
      final lead = RegExp(r'^[ \u3000]*').stringMatch(raw) ?? '';
      rows.add(_line(t.substring(0, at).trimRight()));
      rows.add(Padding(padding: EdgeInsets.only(left: hang! + (lead.isEmpty ? 0 : widthOf(lead))), child: _line(t.substring(at).trimLeft())));
    }
    return Semantics(label: text, excludeSemantics: true, child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: rows));
  }

  @override
  Widget build(BuildContext context) {
    final t = keepAll(text);
    if (maxLines != null) {
      return LayoutBuilder(builder: (context, c) {
        final fit = c.maxWidth.isFinite ? qaTime('fit', () => _fit(context, t, c.maxWidth)) : t;
        final line = _line(fit, label: text);
        if (tail == null || fit == t) return line;
        return _TailText(spans: _halfJoin ? _spans('$fit ') : [TextSpan(text: '$fit ')], style: style, tail: tail!, label: text);
      });
    }
    if (tail != null) return _TailText(spans: _halfJoin ? _spans('$t ') : [TextSpan(text: '$t ')], style: style, tail: tail!, label: text);
    if (hang != null && _verse.hasMatch(text)) return LayoutBuilder(builder: (context, c) => c.maxWidth.isFinite ? _hanging(context, c.maxWidth) : _line(t, label: text));
    return _line(t, label: text);
  }
}

/// 말줄임 결과 기억(글·폭·글자 배율·줄 수가 같으면 다시 재지 않는다)
final _fitMemo = <String, String>{};

/// 붙일 말 앞 말줄임(_fit이 이 글자로 끝낸다)
const _ell = '…';

/// 글 + 끝에 이어 붙인 누르는 말(그 말만 눌린다). 화면 읽기는 원문 한 덩어리 + 그 말 이름의 동작
class _TailText extends StatefulWidget {
  const _TailText({required this.spans, required this.style, required this.tail, required this.label});
  final List<InlineSpan> spans;
  final TextStyle style;
  final ({String label, TextStyle style, VoidCallback onTap}) tail;
  final String label;

  @override
  State<_TailText> createState() => _TailTextState();
}

class _TailTextState extends State<_TailText> {
  late final _tap = TapGestureRecognizer()..onTap = () => widget.tail.onTap();

  @override
  void dispose() {
    _tap.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
        customSemanticsActions: {CustomSemanticsAction(label: widget.tail.label): widget.tail.onTap},
        child: Text.rich(
          // 말 안에서는 줄을 바꾸지 않는다('접 / 기'로 갈렸다)
          TextSpan(style: widget.style, children: [...widget.spans, TextSpan(text: keepAll(widget.tail.label), style: widget.tail.style, recognizer: _tap)]),
          semanticsLabel: widget.label,
        ),
      );
}

TextStyle _t(String family, double size, double lh, Color color, {double spacing = 0}) => TextStyle(
    fontFamily: AppFonts.family(family),
    fontWeight: AppFonts.weight(family),
    fontSize: size,
    height: lh / size,
    color: color,
    letterSpacing: spacing,
    leadingDistribution: TextLeadingDistribution.even);

// 화면 글꼴은 그릴 때마다 읽는다(휴대폰 글꼴로 바꾸면 바로 따라가게)
TextStyle get _pageTop => _t(AppFonts.ui, 14, 20, AppColors.inkSoft);
TextStyle get _srcTitle => _t(AppFonts.uiBold, 15, 21, AppColors.ink);
TextStyle get _meta => _t(AppFonts.ui, 14, 20, AppColors.inkSoft);

/// 갈피 메모(내 생각): 책 출처 아래, 문장과 같은 명조로 작게
TextStyle get _memoStyle => _t(AppFonts.reading, 16, 28, const Color(0xFF38332D));

/// 사진 카드의 사진 아래 글(11-16 전 옛 앱 값 그대로): 상세 16/27, 목록 15/23
TextStyle get _photoCaption => _t(AppFonts.reading, 16, 27, const Color(0xFF34302C));
TextStyle get _photoCaptionList => _t(AppFonts.reading, 15, 23, const Color(0xFF34302C));

/// 목록 카드 글 끝 '더보기' · '접기': 화면 글꼴 회색(누르는 회색 글자 단추 subLink와 같은 크기 · 색)
TextStyle get _foldStyle => AppFonts.style(AppFonts.ui).copyWith(fontSize: TypeSpecs.subLink.size, color: TypeSpecs.subLink.color, letterSpacing: 0);

class BookmarkCard extends StatelessWidget {
  const BookmarkCard(
      {super.key, required this.data, required this.width, required this.seed, this.showMemo = false, this.compact = false, this.onOpen, this.saved = false, this.onToggleSaved, this.onBook, this.open = false, this.onFold});
  final BookmarkCardData data;
  final double width;
  final String seed;
  final bool showMemo, compact, saved;
  final VoidCallback? onOpen;
  final VoidCallback? onToggleSaved;

  /// 출처(표지·제목·저자)를 누르면: 갈피 상세만 넘긴다(그 책 화면). 기록 탭 목록 · 공유 그림 · 보드는 넘기지 않는다
  final VoidCallback? onBook;

  /// 목록에서 긴 문장을 펼쳤는지와 '더보기' · '접기'(목록이 펼친 갈피를 기억한다). 없으면 잘린 채 '…'만
  final bool open;
  final VoidCallback? onFold;

  /// 표지는 하단의 작은 출처처럼(목록 40×56dp)
  double get _coverW => compact ? 40.0 : 56.0;
  double get _padBottom => compact ? 20.0 : 34.0;
  double get _cardW => compact ? width - 4 : width * 0.857;

  // 날짜는 부르는 쪽이 정한 모양 그대로(목록 dateShort · 상세 dateLong). 목록에서 'YYYY.MM.DD'를 'N월 N일'로 바꾸던 곳은 쓰는 데가 없어 뺐다(2026-11-19)
  @override
  Widget build(BuildContext context) {
    final hair = 1 / MediaQuery.devicePixelRatioOf(context);
    final tone = paperColors(data.color, data.bookId ?? data.title);
    // 사진이 있으면 사진 카드: 사진을 위에 크게, 글이 있으면 사진 아래 작게(2026-12-12 사용자 'B가 낫고': 11-16 QA F11 전 모양으로 되돌림).
    // 보드 · 걸러 보기의 '사진 갈피'는 그대로 사진만 남긴 갈피(isPhotoMark)
    final photo = (data.photoUri ?? '').isNotEmpty;
    final head = _head(photo);
    final rule = Container(height: hair, color: AppColors.line);

    final body = Padding(
      padding: EdgeInsets.fromLTRB(compact ? 24 : 33, compact ? 22 : 36, compact ? 24 : 33, _padBottom),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ?head,
        ..._content(photo),
        Padding(padding: EdgeInsets.only(top: compact ? 20 : 30, bottom: compact ? 16 : 20), child: rule),
        _source(hair),
        // 갈피 메모: 출처 아래 선을 긋고 명조로(2026-12-18 사용자 '그냥 기존처럼 이렇게 할까 지금 글자 밑에 썼잖아 그러지 말고').
        // 2026-12-17에 문장 바로 밑 회색 화면 글꼴로 옮겼다가 되돌렸다
        if (showMemo && (data.memo ?? '').trim().isNotEmpty) ...[
          Padding(padding: const EdgeInsets.only(top: 18, bottom: 20), child: rule),
          WordWrap(data.memo!, style: _memoStyle),
        ],
      ]),
    );

    final card = Container(
      width: _cardW,
      decoration: BoxDecoration(
        color: cardPaper,
        borderRadius: BorderRadius.circular(8),
        boxShadow: bookmarkCardShadow,
      ),
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned.fill(child: BookmarkPaper(color: cardPaper, radius: 8, seed: '$seed-front')),
        Semantics(
          button: onOpen != null,
          label: onOpen != null ? '${data.text.isNotEmpty ? data.text : '사진 갈피'}, ${data.title}' : null,
          child: Pressable(onPress: onOpen, child: body),
        ),
        // 카드 테두리는 테이프 밑에(지금 앱은 테두리가 바탕 층이라 테이프가 덮는다). foregroundDecoration이면 테이프 위로 그어져
        // 테이프를 붙인 게 아니라 선이 테이프를 뚫고 지나가 보였다(2026-11-16 사용자)
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: AppColors.line, width: hair))),
          ),
        ),
        // 갈피 색 테이프는 사진 카드에도(2026-12-12 사용자 '우측 상단 테이프는 어디 갔어?' → '일단 붙여줘'. 전에는 문장 갈피에만)
        Positioned(
          right: compact ? 20 : 16,
          top: compact ? -16 : -13,
          child: Transform.rotate(
            angle: 0.7 * _deg,
            child: BookmarkTape(color: hexColor(tone.tape), seed: '$seed-tape', width: compact ? 39 : 44, height: compact ? 43 : 45, paperEdge: compact ? 16 : 13),
          ),
        ),
        if (compact && onToggleSaved != null) _saveToggle(),
      ]),
    );

    // 카드와 카드 사이는 넓게(아래 36). 뒷종이는 앞 종이와 중심을 맞춰 살짝 돌린다
    return SizedBox(
      width: width,
      child: Padding(
        padding: EdgeInsets.only(top: compact ? 20 : 37, bottom: compact ? 36 : 38),
        child: Stack(clipBehavior: Clip.none, alignment: Alignment.topCenter, children: [
          Positioned(
            top: (compact ? 18 : 35) - (compact ? 20 : 37),
            bottom: (compact ? 34 : 36) - (compact ? 36 : 38),
            left: (width - _cardW - 4) / 2,
            width: _cardW + 4,
            child: Transform.rotate(
              angle: (compact ? 1.6 : 2) * _deg,
              child: Container(
                decoration: BoxDecoration(color: hexColor(tone.paper), borderRadius: BorderRadius.circular(7)),
                foregroundDecoration: BoxDecoration(borderRadius: BorderRadius.circular(7), border: Border.all(color: const Color.fromRGBO(108, 83, 74, 0.16), width: hair)),
                child: BookmarkPaper(color: hexColor(tone.paper), radius: 7, seed: '$seed-color', kind: PaperKind.colored),
              ),
            ),
          ),
          card,
        ]),
      ),
    );
  }

  /// 머리 줄: 문장 갈피는 '남긴 문장' 또는 쪽. 사진 카드는 쪽이 있을 때만 오른쪽에 쪽(없으면 머리 줄 없이 사진부터).
  /// 사진 카드의 '사진 갈피' 글자와 원본 사진 표시(카메라)는 뺐다(2026-12-12 사용자 '사진 갈피라는 글자도 없애 버려도')
  Widget? _head(bool photo) {
    final page = data.page != null && data.page != 0 ? pageLabel(data.page!) : null;
    if (photo && page == null) return null;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: compact ? 24 : 28),
      child: Row(children: [
        if (photo) ...[const Spacer(), Transform.translate(offset: const Offset(3, 0), child: Text(page!, style: _pageTop))] else Text(page ?? '남긴 문장', style: _pageTop),
      ]),
    );
  }

  /// 본문: 사진 카드는 인화 사진(+ 글이 있으면 사진 아래 작게), 문장 갈피는 문장
  List<Widget> _content(bool photo) {
    if (photo) {
      return [
        Padding(
          padding: EdgeInsets.only(top: compact ? 14 : 26),
          child: Align(alignment: Alignment.centerLeft, child: PhotoPlate(uri: data.photoUri!, ratio: data.photoRatio, width: _cardW - (compact ? 48 : 66) + 3, seed: seed, compact: compact)),
        ),
        // 사진에 곁들인 글: 사진 아래 작게(11-16 전 값 그대로), 목록은 두 줄까지
        if (data.text.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: WordWrap(data.text, style: compact ? _photoCaptionList : _photoCaption, maxLines: compact ? 2 : null),
          ),
      ];
    }
    final qt = compact ? listQuoteType : quoteType(data.text);
    final folded = compact && !open;
    final fold = onFold;
    return [
      Padding(
        padding: EdgeInsets.only(top: compact ? 14 : 33),
        child: WordWrap(data.text,
            style: _t(AppFonts.reading, qt.size, qt.lh, const Color(0xFF292725), spacing: -0.45 * qt.size / 25),
            maxLines: folded ? listQuoteLines : null,
            // 목록은 펼쳐도 글 끝에 '접기'를 이어 붙여 시 줄 들여쓰기(hang)는 상세에서만
            hang: compact ? null : qt.size,
            tail: fold == null || !compact ? null : (label: open ? '접기' : '더보기', style: _foldStyle, onTap: fold)),
      ),
    ];
  }

  /// 출처: 표지 · 제목 · '저자 | 날짜'. 표지·제목·저자는 가깝게 한 묶음. 인용문만 명조이고 책 정보는 고딕, 책 이름만 조금 진하게.
  /// [onBook]이 있으면 줄 전체(표지 높이, 48 넘음)가 그 책 화면 단추(모양은 그대로, 누르는 동안만 옅어진다)
  Widget _source(double hair) {
    final row = _sourceRow(hair);
    final tap = onBook;
    if (tap == null) return row;
    // 카드 글과 합쳐 읽히지 않게 따로 한 칸(container)
    return Semantics(container: true, button: true, label: '${data.title} 책 정보', excludeSemantics: true, onTap: tap, child: Pressable(onPress: tap, child: row));
  }

  /// '저자 | 날짜'. 목록 카드는 한 줄: 모자라면 날짜가 아니라 저자를 줄인다(2026-12-17 QA 지민 F7 · 영숙 F4: '1…'로 날짜가 잘렸다).
  /// 큰 글씨는 저자만으로 줄이 차서 날짜를 아래 줄에
  Widget _authorDate(BuildContext context) {
    final author = data.author ?? '';
    if (!compact || author.isEmpty || data.date.isEmpty) {
      return MetaText([author, data.date].where((s) => s.isNotEmpty).join(metaSep), style: _meta, maxLines: 2, overflow: TextOverflow.ellipsis);
    }
    if (MediaQuery.textScalerOf(context).scale(10) >= 13) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(author, style: _meta, maxLines: 1, overflow: TextOverflow.ellipsis),
        Text(data.date, style: _meta, maxLines: 1, overflow: TextOverflow.ellipsis),
      ]);
    }
    return Row(children: [
      Flexible(child: Text(author, style: _meta, maxLines: 1, overflow: TextOverflow.ellipsis)),
      MetaText('$metaSep${data.date}', style: _meta, maxLines: 1, softWrap: false),
    ]);
  }

  Widget _sourceRow(double hair) => Row(children: [
        Container(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(3), border: Border.all(color: AppColors.line, width: hair)),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: RealCover(uri: data.coverUri, title: data.title, color: data.bookColor ?? data.color ?? RealCover.placeholder, width: _coverW, ratio: _coverRatio),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(right: compact && onToggleSaved != null ? 40 : 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              WordText(data.title, style: _srcTitle, maxLines: compact ? 1 : 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Builder(builder: _authorDate),
            ]),
          ),
        ),
      ]);

  /// 아껴두기: 출처 줄의 오른쪽 끝(표지 높이 가운데). 누르는 자리 48(공통 규칙 8장, 44였다). 아이콘 자리는 그대로(오른쪽 14 → 12)
  Widget _saveToggle() => Positioned(
        right: 14 - (Space.hit - Space.touch) / 2,
        bottom: _padBottom + (_coverW / _coverRatio - Space.hit) / 2,
        child: Semantics(
          button: true,
          selected: saved,
          label: saved ? '아껴둔 갈피에서 빼기' : '갈피 아껴두기',
          child: Pressable(
            onPress: onToggleSaved,
            child: SizedBox(width: Space.hit, height: Space.hit, child: Center(child: LucideIcon('Bookmark', color: AppColors.icon, fill: saved ? AppColors.inkSoft : null))),
          ),
        ),
      );
}
