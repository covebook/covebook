// 사업자 정보(내 정보 > 사업자 정보, ADR-0003 L14). 전자상거래법이 요구하는 표시 항목을 한 화면에 보여 준다.
// 값은 서버 설정에서 온다(공개 저장소라 앱 코드에 적지 않는다). 서버가 주지 않은 항목은 줄을 내지 않는다.
library;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../store/entitlement_store.dart';
import '../../ui/kit.dart';

/// 표시 순서와 이름(전자상거래법 제10조·제13조, 시행령 제11조의4의 표시 항목)
const sellerFields = [
  ('name', '상호'),
  ('owner', '대표자'),
  ('address', '주소'),
  ('phone', '전화번호'),
  ('email', '전자우편'),
  ('bizNo', '사업자등록번호'),
  ('saleNo', '통신판매업 신고번호'),
  ('host', '호스팅서비스 제공자'), // 전자상거래법 시행령 제11조의4
];

/// 공정거래위원회 사업자정보 공개 페이지 주소(전자상거래법 시행규칙 제7조 제2항: 사업자 정보를 확인할 수 있게 연결).
/// 사업자등록번호가 숫자 10자리가 아니면 null이다(줄을 내지 않는다). 번호의 '-'와 공백은 뺀다
Uri? ftcSellerUrl(String? bizNo) {
  final digits = (bizNo ?? '').replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.length != 10) return null;
  return Uri.https('www.ftc.go.kr', '/bizCommPop.do', {'wrkr_no': digits});
}

bool get hasSellerInfo => EntitlementStore.instance.seller.isNotEmpty;

Future<void> showSellerSheet(BuildContext context) {
  final seller = EntitlementStore.instance.seller;
  return showSheet<void>(
    context,
    title: '사업자 정보',
    scroll: true,
    builder: (ctx) {
      final ftc = ftcSellerUrl(seller['bizNo']);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        ListGroup(children: [
          for (final (key, label) in sellerFields)
            if (seller[key] != null) ListItem(label: label, sub: seller[key]),
        ]),
        if (ftc != null) ...[
          const SizedBox(height: Space.item),
          TextLink(label: '공정거래위원회에서 사업자 정보 확인', start: true, onPress: () => launchUrl(ftc, mode: LaunchMode.externalApplication).then((_) {}, onError: (_) {})),
        ],
      ]);
    },
  );
}
