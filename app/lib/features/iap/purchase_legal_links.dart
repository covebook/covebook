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
  Widget build(BuildContext context) => Wrap(
        spacing: Space.l,
        alignment: center ? WrapAlignment.center : WrapAlignment.start,
        children: [
          if (onSubscriptionTerms case final onPress?)
            TextLink(label: '구독·해지 상세', soft: true, underline: true, start: true, onPress: onPress),
          TextLink(
            label: onSubscriptionTerms == null ? '환불 안내' : '청약철회·환불 안내',
            soft: true,
            underline: true,
            start: true,
            onPress: () => showRefundSheet(context, route, showWithdrawal: onSubscriptionTerms != null),
          ),
          TextLink(label: '이용약관', soft: true, underline: true, start: true, onPress: () => openTermsPage(context)),
          TextLink(label: '개인정보 처리방침', soft: true, underline: true, start: true, onPress: () => openExternal(context, privacyUrl, what: '개인정보 처리방침')),
        ],
      );
}
