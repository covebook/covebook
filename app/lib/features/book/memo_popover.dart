// 책의 메모 아이콘을 누르면 뜨는 작은 상자: 내 책 목록 줄 · 책장 책 시트(2026-12-17)가 같이 쓴다
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../bookmark/bookmark_detail_screen.dart' show openBookmark;
import 'all_books.dart';
import 'book_screen.dart' show openBook;
import 'labels.dart' show dateShort;

/// 메모 작은 상자: 아이콘 옆에서 뜬다(화면 아래쪽 아이콘이면 위로). '책 메모'와 '갈피 메모'를 나눠 보인다(2026-12-16 사용자
/// '책 목록에서 메모 누르면 책 메모랑 갈피 메모 구분할 수 있게'). 독서 기록에 적은 메모는 책 메모 아래 날짜와 함께.
/// 갈래마다 최근 다섯 개, 누르면 적은 곳(책 메모는 책 정보 › 평가, 독서 기록은 내 기록, 갈피는 그 갈피)으로
/// page: 누른 뒤 화면을 열 곳(시트 안 아이콘이면 시트 밖 화면), leave: 열기 전에 할 일(시트 닫기), canOpen: 열 수 있는 책인가(지난 책장의 숨긴 책은 읽기만)
Future<void> showBookMemos(BuildContext iconContext, String bookId, List<BookMemo> memos, {BuildContext? page, VoidCallback? leave, bool canOpen = true}) {
  final from = page ?? iconContext;
  final box = iconContext.findRenderObject()! as RenderBox;
  final at = box.localToGlobal(Offset.zero) & box.size;
  final screen = MediaQuery.sizeOf(iconContext);
  final below = at.center.dy < screen.height * 0.6;
  const boxW = 268.0, edge = 16.0, arrow = 12.0;
  final right = math.max(edge, screen.width - at.right);
  final arrowRight = math.max(10.0, screen.width - at.center.dx - right - arrow / 2);
  final groups = [
    ('책 메모', [for (final m in memos) if (m.kind != MemoKind.mark) m]),
    ('갈피 메모', [for (final m in memos) if (m.kind == MemoKind.mark) m]),
  ];
  return showGeneralDialog<void>(
    context: iconContext,
    barrierDismissible: true,
    barrierLabel: '메모 닫기',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 140),
    pageBuilder: (ctx, _, _) => const SizedBox.shrink(),
    transitionBuilder: (ctx, anim, _, _) {
      final t = Curves.easeOutCubic.transform(anim.value);
      void open(VoidCallback go) {
        Navigator.pop(ctx);
        leave?.call();
        go();
      }

      return Stack(children: [
        Positioned(
          right: right,
          top: below ? at.bottom + 2 : null,
          bottom: below ? null : screen.height - at.top + 2,
          width: boxW,
          child: Opacity(
            opacity: t,
            child: Transform.scale(
              scale: 0.9 + 0.1 * t,
              alignment: below ? Alignment.topRight : Alignment.bottomRight,
              child: Material(
                color: Colors.transparent,
                child: Stack(clipBehavior: Clip.none, children: [
                  Positioned(
                    right: arrowRight,
                    top: below ? -arrow / 2 + 1 : null,
                    bottom: below ? null : -arrow / 2 + 1,
                    child: Transform.rotate(angle: math.pi / 4, child: Container(width: arrow, height: arrow, color: AppColors.bg)),
                  ),
                  Container(
                    constraints: BoxConstraints(maxHeight: math.min(360, screen.height * 0.45)),
                    decoration: BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.circular(Shape.card), boxShadow: [cssShadow(const Color(0x2E191F28), 0, 6, 20)]),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: Space.m, vertical: Space.xs),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        for (final (gi, (name, list)) in groups.where((g) => g.$2.isNotEmpty).indexed) ...[
                          if (gi > 0) const Padding(padding: EdgeInsets.symmetric(vertical: Space.xs), child: AppDivider()),
                          Padding(
                            padding: const EdgeInsets.only(top: Space.s),
                            child: Semantics(header: true, child: Text(name, style: AppType.caption.copyWith(color: AppColors.ink, fontWeight: FontWeight.w600))),
                          ),
                          for (final m in list.take(5)) _memoItem(m, canOpen ? () => open(() => _openMemo(from, bookId, m)) : null),
                          if (list.length > 5 && canOpen) _memoRest(list.length - 5, () => open(() => openBook(from, bookId))),
                        ],
                      ]),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ]);
    },
  );
}

/// 메모를 적은 곳으로
void _openMemo(BuildContext context, String bookId, BookMemo m) => switch (m.kind) {
      MemoKind.book => openBook(context, bookId, view: 'rate'),
      MemoKind.session => openBook(context, bookId),
      MemoKind.mark => openBookmark(context, m.id),
    };

/// 작은 상자의 메모 한 개: 글 네 줄까지, 아래 날짜(책 메모는 날짜가 없다)
Widget _memoItem(BookMemo m, VoidCallback? onPress) {
  final when = [if (m.at.isNotEmpty) dateShort(m.at), if (m.kind == MemoKind.session) '독서 기록'].join(metaSep);
  return Semantics(
    button: onPress != null,
    label: [m.text, if (when.isNotEmpty) when, if (onPress != null) '눌러서 열기'].join(', '),
    excludeSemantics: true,
    onTap: onPress,
    child: _tap(
      onPress,
      Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.s),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(m.text, maxLines: 4, overflow: TextOverflow.ellipsis, style: AppType.sub.copyWith(color: AppColors.ink)),
          if (when.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 3), child: MetaText(when, style: AppType.caption)),
        ]),
      ),
    ),
  );
}

Widget _tap(VoidCallback? onPress, Widget child) => onPress == null ? child : Pressable(onPress: onPress, child: child);

Widget _memoRest(int rest, VoidCallback onPress) => Semantics(
      button: true,
      label: '그 밖에 메모 $rest개, 책 정보에서 모두 보기',
      excludeSemantics: true,
      onTap: onPress,
      child: Pressable(
        onPress: onPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.s),
          child: MetaText(['그 밖에 $rest개', '책 정보에서 모두 보기'].join(metaSep), style: AppType.caption),
        ),
      ),
    );
