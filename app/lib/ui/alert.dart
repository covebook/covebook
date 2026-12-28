// 앱이 직접 그리는 확인창(지금 앱 ui/alert.tsx) = TDS Dialog.
//  - 단추 하나(알림 확인): 제목 · 설명 · 폭 가득 단추 하나(primary large). TDS AlertDialog의 오른쪽 글자 단추는 2026-11-20 사용자 지적으로 쓰지 않는다
//  - 단추 둘 = ConfirmDialog: 왼쪽 취소 단추(dark weak large) · 오른쪽 확인 단추(primary fill large). 글자가 길면 세로로 쌓고 단추마다 전체 폭
//  - 셋 이상(TDS에 없음 → 우리 값): 세로로 쌓고 취소는 맨 아래 글자 단추
// 제목 t4 Bold grey800 · 설명 t6 Medium grey600(AlertDialog/ConfirmDialog.Title · Description 기본값).
// 바깥(딤) 누르기 · 뒤로 가기는 닫기(closeOnDimmerClick · closeOnBackEvent 기본 true): 취소 단추가 있으면 취소로, 단추 하나면 그 단추로 닫는다.
// 닫을 수 없는 확인창(cancelable false이거나 고를 것이 둘 이상인데 취소가 없음)은 바깥을 누르면 좌우로 흔든다(closeOnDimmerClick false의 Wiggle)
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'kit.dart';
import 'theme.dart';

enum AlertStyle { normal, cancel, destructive }

/// 회색 글자 단추(SubAction, 누르는 자리 48) 안에서 글자 줄(AppType.subLink 22.5) 아래 빈 곳: 창 맨 아래가 글자 단추면 아래 여백에서 뺀다
final textButtonInset = (Space.hit - TypeSpecs.subLink.line) / 2;

class AlertButton {
  const AlertButton(this.text, {this.onPress, this.style = AlertStyle.normal});
  final String text;
  final VoidCallback? onPress;
  final AlertStyle style;
}

/// stacked: 버튼을 늘 세로로 쌓는다(지금 앱 Dialog처럼: 주요 → 보조 → 맨 아래 글자 버튼)
/// top: 제목 위에 두는 작은 그림(결제 완료의 체크 표시). 화면 읽기는 건너뛴다. 그림이 있으면 그림·제목·본문을 가운데로 모은다
Future<void> appAlert(BuildContext context, String title, [String? message, List<AlertButton>? buttons, bool cancelable = true, bool stacked = false, Widget? top]) async {
  final list = buttons == null || buttons.isEmpty ? const [AlertButton('확인')] : buttons;
  final cancel = list.where((b) => b.style == AlertStyle.cancel).firstOrNull;
  final dismissTo = cancel ?? (list.length == 1 ? list.first : null);
  final closable = cancelable && dismissTo != null;
  final picked = await showGeneralDialog<AlertButton>(
    context: context,
    // 딤 누르기는 아래 _AlertPage가 직접 받는다(닫거나 흔들기)
    barrierDismissible: false,
    barrierLabel: dismissTo?.text ?? '닫기',
    barrierColor: AppColors.scrim,
    transitionDuration: const Duration(milliseconds: 180),
    transitionBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    pageBuilder: (ctx, _, _) => _AlertPage(title: title, message: message, list: list, cancel: cancel, dismissTo: dismissTo, closable: closable, stacked: stacked, top: top),
  );
  (picked ?? dismissTo)?.onPress?.call();
}

/// 운영자가 띄우는 안내(홈 팝업, features/home/home_popup.dart): 확인창과 같은 판에 맨 위 그림(판 폭 가득)과 맨 아래 회색 글자 단추('다시 보지 않기')를 더할 수 있다.
/// action이 없으면 '확인' 하나, 있으면 왼쪽 '닫기' · 오른쪽 action. 바깥 누르기 · 뒤로 가기는 늘 닫기다(sub로 치지 않는다)
/// left: 왼쪽 회색 단추를 운영자가 정한 것(2026-12-18). cancel 모양이면 이름만 바꾼 닫기, 아니면 어딘가 여는 단추라
/// 맨 아래에 '닫기'를 따로 둔다(늘 닫을 수 있게, sub가 있으면 그 오른쪽 반에). action이 없으면 쓰지 않는다
/// picture: 그림 파일 대신 앱이 그리는 맨 위 그림(새해 책장 안내의 예시 책장)
Future<void> appNotice(BuildContext context, {required String title, String? message, ImageProvider? image, Widget? picture, AlertButton? action, AlertButton? left, AlertButton? sub}) async {
  const close = AlertButton('닫기', style: AlertStyle.cancel);
  final goes = action != null && left != null && left.style != AlertStyle.cancel;
  final dismiss = action == null ? const AlertButton('확인') : goes ? close : left ?? close;
  final picked = await showGeneralDialog<AlertButton>(
    context: context,
    barrierDismissible: false,
    barrierLabel: dismiss.text,
    barrierColor: AppColors.scrim,
    transitionDuration: const Duration(milliseconds: 180),
    transitionBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    pageBuilder: (ctx, _, _) => _AlertPage(
      title: title,
      message: message,
      list: goes ? [left, action] : [dismiss, ?action],
      cancel: action == null || goes ? null : dismiss,
      dismissTo: dismiss,
      closable: true,
      stacked: false,
      image: image,
      picture: picture,
      sub: sub,
      close: goes ? close : null,
    ),
  );
  picked?.onPress?.call();
}

class _AlertPage extends StatefulWidget {
  const _AlertPage({required this.title, required this.message, required this.list, required this.cancel, required this.dismissTo, required this.closable, required this.stacked, this.top, this.image, this.picture, this.sub, this.close});
  final String title;
  final String? message;
  final List<AlertButton> list;
  final AlertButton? cancel, dismissTo;
  final bool closable, stacked;
  final Widget? top;

  /// 맨 위 그림(판 폭 가득, 길면 잘라 [_imageMax]까지)
  final ImageProvider? image;

  /// 맨 위 그림을 앱이 그릴 때(높이는 그림이 정한다)
  final Widget? picture;

  /// 단추 아래 회색 글자 단추
  final AlertButton? sub;

  /// 단추 아래 회색 글자 '닫기'(두 단추가 다 어딘가 열 때). sub와 함께면 한 줄을 반씩 나눈다('다시 보지 않기' · '닫기')
  final AlertButton? close;

  @override
  State<_AlertPage> createState() => _AlertPageState();
}

/// 안내 그림의 가장 큰 높이
const _imageMax = 260.0;

class _AlertPageState extends State<_AlertPage> with SingleTickerProviderStateMixin {
  late final _wiggle = AnimationController(vsync: this, duration: Motion.wiggle);

  @override
  void dispose() {
    _wiggle.dispose();
    super.dispose();
  }

  /// 바깥 누르기: 닫을 수 있으면 닫고(취소 · 단추 하나), 아니면 흔든다
  void _outside() {
    if (widget.closable) {
      Navigator.pop(context, widget.dismissTo);
    } else {
      _wiggle.forward(from: 0);
    }
  }

  /// ConfirmDialog 두 단추가 나란히 들어가는지(글자가 길면 세로로 쌓는다, ConfirmDialog 절 '긴 버튼 텍스트')
  bool _fits(BuildContext context, double width, List<AlertButton> pair) {
    final scaler = MediaQuery.textScalerOf(context);
    // 단추 하나 폭(두 단추 사이 8)에서 단추 안 좌우 여백(large 20 · 20)을 뺀 글자 자리
    final room = (width - Space.s) / 2 - 20 * 2;
    for (final b in pair) {
      final p = TextPainter(text: TextSpan(text: b.text, style: AppType.button), textDirection: TextDirection.ltr, textScaler: scaler, maxLines: 1)..layout();
      final w = p.width;
      p.dispose();
      if (w > room) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.list, cancel = widget.cancel, sub = widget.sub, close = widget.close;
    final actions = list.where((b) => b != cancel).toList();
    // ConfirmDialog 단추 크기 large(CancelButton · ConfirmButton 기본값). 지우기 확인도 테마색 채움(primary):
    // 2026-11-21 사용자 '이런 거 테마색으로 하라고!!!'(감상 삭제 창의 빨간 채움 단추). 삭제 시트(61)와 같다. 하는 일은 단추 이름('삭제')이 말한다
    Widget btn(AlertButton b, String kind) => Btn(label: b.text, kind: kind, size: 'large', onPress: () => Navigator.pop(context, b));
    String kindOf(AlertButton b, {bool first = true}) => b.style == AlertStyle.destructive || first ? 'primary' : 'secondary';
    String leftKind(AlertButton b) => b.style == AlertStyle.destructive ? 'primary' : 'secondary';

    // 아래 끝이 글자 단추('취소'만 아래에 따로 있는 창)인지: 행동 둘 + 취소, 또는 늘 쌓는 창의 취소. 단추 하나 · 둘(좌우)은 칠한 단추
    final endsWithText = sub != null || close != null || cancel != null && (actions.length >= 2 || widget.stacked);

    Widget body(double width) {
      // 단추 하나: 폭 가득 채운 단추(large). 오른쪽 끝 글자 단추는 자리가 어색하고 창 아래가 비어 보였다(2026-11-20 사용자 '확인 위치가 이상하고 밑으로 너무 길지 않나')
      if (list.length == 1 && !widget.stacked) {
        final b = list.first;
        return btn(b, kindOf(b));
      }
      // ConfirmDialog: 취소(dark weak) 왼쪽 · 확인(primary fill) 오른쪽. 두 단추 높이는 같게(큰 글씨에서 한쪽만 두 줄이어도 어긋나지 않게, 2026-11-16 QA 영숙 F6)
      if (list.length == 2 && !widget.stacked) {
        final left = cancel ?? actions.first;
        final right = cancel != null ? actions.first : actions.last;
        if (_fits(context, width, [left, right])) {
          return IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(child: btn(left, leftKind(left))),
              const SizedBox(width: Space.s),
              Expanded(child: btn(right, kindOf(right))),
            ]),
          );
        }
        // 글자가 길면 세로로: 확인 단추가 위, 취소가 아래, 단추마다 전체 폭
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          btn(right, kindOf(right)),
          const SizedBox(height: Space.s),
          btn(left, leftKind(left)),
        ]);
      }
      // 행동 둘 + 취소(넣기 · 빼기 · 나중에): 행동 둘은 좌우(첫째가 오른쪽 primary), 취소는 아래 글자 단추(2026-11-20 사용자 '굳이 2줄로 놔야 돼? 좌우로')
      if (actions.length == 2 && cancel != null && !widget.stacked && _fits(context, width, actions)) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(child: btn(actions[1], leftKind(actions[1]))),
              const SizedBox(width: Space.s),
              Expanded(child: btn(actions[0], kindOf(actions[0]))),
            ]),
          ),
          // 아래 '취소'는 큰 단추 아래 보조 행동과 같은 부품(SubAction: 위 Space.xs · 옅은 회색 · 누르는 높이 48, 2026-11-21 사용자 '하단 간격이랑 색 연하기가 컨벤션에 안 맞는')
          SubAction(label: cancel.text, onPress: () => Navigator.pop(context, cancel)),
        ]);
      }
      // 셋 이상 · stacked(TDS에 없음 → 우리 값): 주요 → 보조 → 맨 아래 취소 글자 단추
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final (i, b) in actions.indexed) ...[
          if (i > 0) const SizedBox(height: Space.s),
          btn(b, kindOf(b, first: i == 0)),
        ],
        if (cancel != null) SubAction(label: cancel.text, onPress: () => Navigator.pop(context, cancel)),
      ]);
    }

    final card = Material(
      color: AppColors.bg,
      borderRadius: BorderRadius.circular(Shape.dialog),
      clipBehavior: widget.image != null ? Clip.antiAlias : Clip.none,
      child: LayoutBuilder(
        builder: (context, box) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // 설명이 길면 스크롤(AlertDialog · ConfirmDialog '긴 설명 사용하기')
          Flexible(
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (widget.image != null)
                  ExcludeSemantics(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: _imageMax),
                      child: Image(image: widget.image!, width: double.infinity, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => const SizedBox.shrink()),
                    ),
                  ),
                if (widget.picture != null) ExcludeSemantics(child: widget.picture),
                Padding(
                  padding: const EdgeInsets.fromLTRB(Space.page, Space.page + 2, Space.page, 0),
                  child: Column(crossAxisAlignment: widget.top != null ? CrossAxisAlignment.center : CrossAxisAlignment.start, children: [
                    if (widget.top != null) Padding(padding: const EdgeInsets.only(bottom: Space.item), child: ExcludeSemantics(child: widget.top)),
                    Semantics(header: true, child: WordText(widget.title, style: AppType.heading, textAlign: widget.top != null ? TextAlign.center : null)),
                    if (widget.message != null && widget.message!.isNotEmpty)
                      Padding(padding: const EdgeInsets.only(top: Space.s), child: WordText(widget.message!, style: AppType.dialogBody, textAlign: widget.top != null ? TextAlign.center : null)),
                  ]),
                ),
              ]),
            ),
          ),
          Padding(
            // 맨 아래가 글자 단추면 누르는 자리(48) 안 빈 곳만큼 아래 여백을 줄여, 보이는 글자 아래도 다른 창처럼 Space.page
            padding: EdgeInsets.fromLTRB(Space.page, Space.page, Space.page, Space.page - (endsWithText ? textButtonInset : 0)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              body(box.maxWidth - Space.page * 2),
              if (sub != null && close != null)
                Row(children: [
                  for (final b in [sub, close]) Expanded(child: SubAction(label: b.text, onPress: () => Navigator.pop(context, b))),
                ])
              else if (sub ?? close case final b?)
                SubAction(label: b.text, onPress: () => Navigator.pop(context, b)),
            ]),
          ),
        ]),
      ),
    );

    // 뒤로 가기도 바깥 누르기와 같은 규칙(닫을 수 없으면 흔든다)
    return PopScope(
      canPop: widget.closable,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _wiggle.forward(from: 0);
      },
      child: Stack(children: [
        // 딤 영역(바깥) 누르기. 화면 읽기 이름은 닫을 수 있을 때만('취소' · '확인' 등 닫는 단추 이름)
        Positioned.fill(
          child: widget.closable
              ? Semantics(label: widget.dismissTo?.text ?? '닫기', button: true, child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _outside))
              : ExcludeSemantics(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _outside)),
        ),
        SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(Space.page),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: 400, maxHeight: MediaQuery.sizeOf(context).height * 0.86),
                child: AnimatedBuilder(
                  animation: _wiggle,
                  // 좌우로 두 번 흔들고 제자리(폭 · 길이는 공식 없음 → Motion.wiggle · wiggleDx)
                  builder: (_, child) => Transform.translate(
                    offset: Offset(math.sin(_wiggle.value * math.pi * 4) * Motion.wiggleDx * (1 - _wiggle.value), 0),
                    child: child,
                  ),
                  // 판 안의 빈 곳을 눌러도 바깥으로 치지 않게 판이 누름을 받는다(안의 단추가 먼저 받는다)
                  child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () {}, child: card),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}
