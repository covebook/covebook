// 구매 내역(내 정보 > 구매 내역, ADR-0003 L17). 유저가 자기 결제 기록을 앱에서 보고 따로 남길 수 있게 한다.
// 기준은 서버 원장(GET /iap/purchases)이다. 날짜는 스토어가 준 시각 그대로. 금액은 서버가 가진 줄에만 있다
// (구글은 구매 조회에 금액을 주지 않는다). 없으면 스토어 주문 내역에서 보라고 안내한다.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/iap.dart';
import '../../store/entitlement_store.dart';
import '../../ui/feedback.dart' show showToast;
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'subscription_screen.dart' show iapDate, storeName, storeRefundUrl;

Future<void> openPurchaseHistory(BuildContext context) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/me/purchases'), builder: (_) => const PurchaseHistoryScreen()));

/// 일부 환불의 비율(1000분의 1퍼센트, 40% = 40000)을 '40%'로. 소수는 한 자리까지(일부 환불이라 0%나 100%로는 적지 않는다)
String refundRate(int milliPercent) => '${((milliPercent / 100).round().clamp(1, 999) / 10).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}%';

/// 구매 내역 한 줄의 책장한켠 말. 데이터와 서버 읽기는 결제 키트(IapHistoryItem, fetchIapPurchases)에 있다
extension CovebookHistory on IapHistoryItem {
  /// 서버 키트의 수량(units)이 칸 수, 대상(target)이 연도 책장이다
  int get shelves => units;

  /// 추가 선반을 연 연도 책장(서버가 주지 않으면 null)
  int? get year => int.tryParse(target);

  String get name => kind == 'subscription' ? '책장한켠 플러스' : year == null ? '추가 선반 $shelves칸' : '$year년 책장 추가 선반 $shelves칸';
  String get stateLabel => partiallyRefunded ? '일부 환불됨' : refunded ? '환불됨' : '결제 완료';

  /// 환불일 줄. 일부만 환불됐으면 비율과, 선반이면 남은 칸 수
  String get refundLine => [
        '환불일 ${iapDate(revokedAt!)}',
        if (partiallyRefunded) '결제 금액의 ${refundRate(refundMilliPercent!)} 환불',
        if (partiallyRefunded && kind == 'product') '남은 선반 ${unitsKept ?? 0}칸',
      ].join(', ');

  /// 따로 남길 때의 한 줄
  String get line => [iapDate(purchasedAt), name, ?price, storeName(route), stateLabel, if (revokedAt != null) refundLine].join(', ');
}

class PurchaseHistoryScreen extends StatefulWidget {
  const PurchaseHistoryScreen({super.key, this.items});

  /// 시험에서 서버 없이 넣는 목록
  final List<IapHistoryItem>? items;

  @override
  State<PurchaseHistoryScreen> createState() => _PurchaseHistoryScreenState();
}

class _PurchaseHistoryScreenState extends State<PurchaseHistoryScreen> {
  List<IapHistoryItem>? _items;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _items = widget.items;
    if (_items == null) _load();
  }

  Future<void> _load() async {
    setState(() => _failed = false);
    try {
      final items = await fetchIapPurchases();
      if (mounted) setState(() => _items = items);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _copy(List<IapHistoryItem> items) async {
    await Clipboard.setData(ClipboardData(text: ['책장한켠 구매 내역', for (final i in items) i.line].join('\n')));
    if (!mounted) return;
    showToast(context, '구매 내역을 복사했어요.');
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final store = storeName(iapRoute);
    // 구매 복원으로 다른 계정에서 옮겨 온 구독(ADR-0002 D8): 지난 결제는 결제했던 계정의 원장에 남고, 옮긴 뒤의 갱신부터 이 계정에 쌓인다.
    // 구독은 있는데 구독 결제가 한 줄도 없으면 그 경우로 보고 까닭을 알린다(2026-12-18 사용자 결정: 기록은 옮기지 않고 안내만)
    final moved = items != null && EntitlementStore.instance.subscription != null && !items.any((i) => i.kind == 'subscription');
    return Screen(title: '구매 내역', children: [
      if (items == null && !_failed)
        const Padding(padding: EdgeInsets.only(top: Space.section), child: Loading())
      else if (items == null) ...[
        Padding(padding: const EdgeInsets.only(top: Space.s, bottom: Space.item), child: WordText('구매 내역을 불러오지 못했어요.', style: AppType.body)),
        Btn(label: '다시 시도', kind: 'secondary', size: 'l', onPress: _load),
      ] else if (items.isEmpty)
        Padding(padding: const EdgeInsets.only(top: Space.s, bottom: Space.item), child: WordText('구매한 것이 없어요.', style: AppType.body))
      else ...[
        for (final i in items)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.s),
            child: OutlineBox(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  Expanded(child: WordText(i.name, style: AppType.rowStrong)),
                  WordText(i.stateLabel, style: AppType.sub.copyWith(color: i.refunded ? AppColors.danger : AppColors.inkSoft)),
                ]),
                const SizedBox(height: 4),
                MetaText([iapDate(i.purchasedAt), storeName(i.route), ?i.price].join(metaSep), style: AppType.sub),
                if (i.revokedAt != null) WordText(i.refundLine, style: AppType.sub),
              ]),
            ),
          ),
        const SizedBox(height: Space.s),
        Btn(label: '내역 복사', kind: 'secondary', size: 'l', onPress: () => _copy(items)),
      ],
      if (moved)
        Padding(
          padding: const EdgeInsets.only(top: Space.s),
          child: WordText('구매 복원으로 옮겨 온 구독이에요. 지난 결제는 결제했던 계정의 구매 내역에 있어요.', style: AppType.sub),
        ),
      const SizedBox(height: Space.item),
      WordText('영수증과 결제 금액은 $store 주문 내역에서도 볼 수 있어요.', style: AppType.sub),
      TextLink(label: '$store 주문 내역 열기', start: true, onPress: () => launchUrl(storeRefundUrl(iapRoute), mode: LaunchMode.externalApplication).then((_) {}, onError: (_) {})),
    ]);
  }
}
