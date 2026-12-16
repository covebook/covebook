// 스토어 화면들의 공통 틀(2026-12-15 사용자 시안): 위 줄 · 책장 미리 보기 · 그 위로 올라온 흰 판 · 아래 단추.
// 미리 보기와 전환 칸은 고정이고 흰 판 안만 스크롤한다: 고른 색이 책장에 바로 보여야 한다(DESIGN 16장 예외, 1장 '위 줄은 함께 스크롤'과 다름)
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../scene_config/skin.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'store_shelf.dart';

class StoreFrame extends StatelessWidget {
  const StoreFrame({super.key, required this.title, required this.skin, required this.child, this.pinned, this.footer, this.scroll, this.center = false});
  final String title;

  /// 미리 보기 책장의 모양
  final SkinChoice skin;

  /// 흰 판 맨 위에 고정할 것(전환 칸)
  final Widget? pinned;
  final Widget child;
  final Widget? footer;
  final ScrollController? scroll;

  /// 내용이 짧으면 세로 가운데로(결제 완료)
  final bool center;

  /// 전환 칸과 내용 사이
  static const gap = Space.l;

  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.viewPaddingOf(context).bottom;
    return Screen(
      title: title,
      scroll: false,
      fixedHead: true,
      // 위 줄 뒤도 미리 보기의 벽 색으로 잇는다(벽지가 위에서 끊기지 않게, 책장 화면과 같은 규칙)
      background: Color(0xFF000000 | wallSkins[skin.wall]!.color),
      footer: footer,
      children: [
        Expanded(
          child: Bleed(
            child: LayoutBuilder(builder: (context, box) {
              // 낮은 화면 · 큰 글씨에서는 흰 판이 먼저다: 미리 보기는 남는 높이의 45%까지
              final shelf = storeShelfHeight(box.maxWidth);
              final top = math.min(shelf, box.maxHeight * 0.45);
              return Stack(children: [
                Positioned(left: 0, right: 0, top: 0, height: top + Shape.sheet, child: ClipRect(child: OverflowBox(alignment: Alignment.topCenter, maxHeight: double.infinity, child: StoreShelfPreview(skin: skin, height: shelf + Shape.sheet)))),
                Positioned(
                  left: 0,
                  right: 0,
                  top: top,
                  bottom: 0,
                  child: Container(
                    decoration: const BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.vertical(top: Radius.circular(Shape.sheet))),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      if (pinned != null) Padding(padding: const EdgeInsets.fromLTRB(Space.page, Space.m, Space.page, 0), child: pinned),
                      Expanded(
                        child: Stack(children: [
                          Positioned.fill(
                            child: LayoutBuilder(
                              builder: (context, area) {
                                final bottom = footer == null ? math.max(safe, Space.ctaBottom) : Space.s;
                                return SingleChildScrollView(
                                  controller: scroll,
                                  padding: EdgeInsets.fromLTRB(Space.page, gap, Space.page, bottom),
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(minHeight: math.max(0, area.maxHeight - gap - bottom)),
                                    child: center ? Center(child: child) : child,
                                  ),
                                );
                              },
                            ),
                          ),
                          if (footer != null)
                            const Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              height: Space.s,
                              child: IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x00FFFFFF), AppColors.bg])))),
                            ),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ]);
            }),
          ),
        ),
      ],
    );
  }
}

/// 화면 아래 '구매 안내 | 구매 복원'(시안): 조건 전문과 복원을 늘 같은 자리에 둔다
class PurchaseHelpLinks extends StatelessWidget {
  const PurchaseHelpLinks({super.key, required this.onGuide, required this.onRestore});
  final VoidCallback onGuide;
  final VoidCallback? onRestore;

  @override
  Widget build(BuildContext context) => Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.l,
        children: [
          TextLink(label: '구매 안내', soft: true, start: true, onPress: onGuide),
          const MetaBar(),
          TextLink(label: '구매 복원', soft: true, start: true, disabled: onRestore == null, onPress: onRestore ?? () {}),
        ],
      );
}
