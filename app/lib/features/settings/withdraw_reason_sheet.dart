// 회원탈퇴 이유 고르기(2026-12-14 사용자 '주마다 이탈 이유랑 연계해서 기록해줘'): 확인창 앞 시트 하나.
// 고르지 않아도 탈퇴할 수 있다(설문에 답해야 진행하는 탈퇴는 다크패턴, ADR-0003 L4): '고르지 않고 계속'이 늘 보이고, 미리 골라 둔 것이 없고, 붙잡는 글도 없다.
// 글은 받지 않는다(정해진 항목만). 열쇠 이름은 서버 admin_churn.go의 churnReasonKeys, 보이는 이름은 관리자 '이탈' 화면과 같다
library;

import 'package:flutter/material.dart';

import '../../store/entitlement_store.dart' show iapOn;
import '../../ui/kit.dart';

const withdrawReasons = [
  (key: 'rarely', label: '잘 쓰지 않게 됐어요'),
  (key: 'missing', label: '필요한 기능이 없어요'),
  (key: 'hard', label: '쓰기 어렵거나 불편해요'),
  (key: 'bugs', label: '오류가 나거나 느려요'),
  if (iapOn) (key: 'price', label: '요금이 부담돼요'),
  (key: 'otherapp', label: '다른 앱을 쓸래요'),
  (key: 'privacy', label: '개인정보가 걱정돼요'),
  (key: 'restart', label: '새 계정으로 다시 시작할래요'),
  (key: 'other', label: '기타'),
];

/// 고른 이유의 열쇠, 고르지 않고 계속이면 빈 글자, 시트를 닫으면(탈퇴 그만두기) null
Future<String?> showWithdrawReasonSheet(BuildContext context) => showSheet<String>(
      context,
      title: '떠나는 이유를 알려 주세요',
      description: '더 나은 앱을 만드는 데만 써요. 고르지 않아도 탈퇴할 수 있어요.',
      fit: true,
      builder: (ctx) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        // 작은 화면 · 큰 글씨에서는 목록만 스크롤되고 아래 단추는 늘 보인다
        Flexible(
          child: SingleChildScrollView(
            child: ListGroup(children: [for (final r in withdrawReasons) ListItem(label: r.label, onPress: () => Navigator.pop(ctx, r.key))]),
          ),
        ),
        const SizedBox(height: Space.m),
        Btn(label: '고르지 않고 계속', kind: 'secondary', onPress: () => Navigator.pop(ctx, '')),
      ]),
    );
