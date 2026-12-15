import 'package:flutter/material.dart';

import '../../ui/feedback.dart' show openExternal;
import '../../ui/kit.dart' show Space, TextLink;
import '../settings/settings_screen.dart' show privacyUrl;
import '../settings/terms.dart' show openTermsPage;
import 'subscription_screen.dart' show showRefundSheet;

/// 결제 조건 아래에서 약관과 정책의 전문을 여는 보조 링크.
class PurchaseLegalLinks extends StatelessWidget {
  const PurchaseLegalLinks({super.key, required this.route, this.center = false, this.onSubscriptionTerms});

  final String route;

  /// 확인 시트에서는 단추 위 가운데에 모은다
  final bool center;
  final VoidCallback? onSubscriptionTerms;

  @override
  Widget build(BuildContext context) {
    final subscription = onSubscriptionTerms != null;
    Widget link(String label, VoidCallback onPress) =>
        TextLink(label: label, soft: true, underline: true, start: true, compact: subscription, onPress: onPress);

    return Wrap(
      spacing: subscription ? Space.m : Space.l,
      alignment: center ? WrapAlignment.center : WrapAlignment.start,
      children: [
        if (onSubscriptionTerms case final onPress?) link('해지 안내', onPress),
        link('환불 안내', () => showRefundSheet(context, route, showWithdrawal: subscription)),
        link('이용약관', () => openTermsPage(context)),
        link('개인정보 처리방침', () => openExternal(context, privacyUrl, what: '개인정보 처리방침')),
      ],
    );
  }
}
