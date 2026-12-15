// 구독 결제 완료 화면(2026-12-15 사용자 시안, 고지 문구 T3). 전에는 확인창(appAlert)이었다.
// 결제 금액 · 결제일 · 다음 결제일 · 해지하는 곳 · 판매자 정보와 철회 기준이 있는 곳을 함께 적는다: 계약 내용 서면(전자상거래법 제13조 제2항)을 겸한다.
// 같은 고지가 알림함과 구매 내역에도 남는다
library;

import 'package:flutter/material.dart';

import '../../scene_config/skin.dart';
import '../../store/entitlement_store.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'notice.dart' show kIapContractNote;
import 'store_frame.dart';
import 'subscription_screen.dart' show iapDate;

class PlanDoneScreen extends StatelessWidget {
  const PlanDoneScreen({super.key, required this.sub, required this.price, required this.name, required this.skin, required this.back});
  final IapSubscription sub;

  /// 스토어가 준 가격 문자열과 요금제 이름(월간 · 연간)
  final String price, name;
  final SkinChoice skin;

  /// 아래 단추 글('스토어로 돌아가기')
  final String back;

  @override
  Widget build(BuildContext context) => StoreFrame(
        title: '책장한켠 플러스',
        skin: skin,
        center: true,
        footer: Btn(label: back, onPress: () => Navigator.of(context).maybePop()),
        child: Padding(
          padding: const EdgeInsets.only(bottom: Space.l),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: Space.hit,
              height: Space.hit,
              decoration: const BoxDecoration(color: AppColors.accent, shape: BoxShape.circle),
              child: const Center(child: LucideIcon('Check', size: IconSize.back, color: AppColors.onAccent, stroke: IconSize.checkStroke)),
            ),
            const SizedBox(height: Space.section),
            Semantics(header: true, liveRegion: true, child: WordText('플러스 구독을 시작했어요', textAlign: TextAlign.center, style: AppType.introTitle)),
            const SizedBox(height: Space.m),
            WordText('다음 결제일은 ${iapDate(sub.expiresAt)}이에요.', textAlign: TextAlign.center, style: AppType.body.copyWith(color: AppColors.inkSoft)),
            const SizedBox(height: Space.section),
            MetaText('$name$metaSep$price', textAlign: TextAlign.center, style: AppType.body),
            const SizedBox(height: Space.section),
            WordText('결제일은 ${iapDate(DateTime.now())}입니다. 해지는 내 정보의 구독 관리에서 할 수 있습니다. $kIapContractNote', textAlign: TextAlign.center, style: AppType.sub),
          ]),
        ),
      );
}
