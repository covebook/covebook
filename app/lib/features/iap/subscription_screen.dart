// 구독 관리(내 정보 > 구독 관리). 문구는 docs/legal/notice-templates.md T11을 따른다.
// 법이 요구하는 것(ADR-0003): 설정 첫 화면에서 한 번에 닿는다. 해지 버튼을 누르면 스토어 구독 관리로 바로 간다.
// 해지 앞에 설문, 혜택 재안내, 재확인 팝업을 두지 않는다. 날짜는 스토어가 준 값을 그대로 보여 준다(앱에서 더하지 않는다).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/iap.dart';
import '../../store/entitlement_store.dart';
import '../../ui/feedback.dart' show showToast;
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../settings/terms.dart' show openTermsPage;
import 'notice.dart' show kIapMinorNote;
import 'plan_screen.dart' show openPlans;

Future<void> openSubscription(BuildContext context) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/me/subscription'), builder: (_) => const SubscriptionScreen()));

/// 결제한 스토어의 이름
String storeName(String route) => route == 'apple' ? 'App Store' : 'Google Play';

/// 스토어의 구독 관리 화면 주소. 해지는 스토어에서 한다
Uri storeManageUrl(String route, String productId) => route == 'apple'
    ? Uri.parse('https://apps.apple.com/account/subscriptions')
    : Uri.parse('https://play.google.com/store/account/subscriptions?package=app.covebook&sku=${Uri.encodeQueryComponent(productId)}');

/// 스토어의 구독 관리를 연다(해지는 스토어에서 한다).
/// 아이폰에서 App Store 구독이면 StoreKit의 구독 관리 시트를 앱 위에 띄운다: 앱을 떠나지 않고 해지할 수 있고,
/// TestFlight·샌드박스 구독도 여기에는 나온다(웹 주소의 목록에는 실제 구독만 나온다, 2026-12-09 실기기 시험).
/// 시트를 띄우지 못하면 스토어 주소로 간다. 다른 스토어에서 구독한 계정은 늘 그 스토어 주소로 간다
Future<void> openStoreManage(String route, String productId) async {
  if (route == 'apple' && iapRoute == 'apple') {
    try {
      await InAppPurchase.instance.getPlatformAddition<InAppPurchaseStoreKitPlatformAddition>().showManageSubscriptions();
      return;
    } catch (_) {
      // 아래 주소로 간다
    }
  }
  await launchUrl(storeManageUrl(route, productId), mode: LaunchMode.externalApplication).then((_) {}, onError: (_) {});
}

/// 스토어의 환불 신청 주소
Uri storeRefundUrl(String route) => route == 'apple' ? Uri.parse('https://reportaproblem.apple.com') : Uri.parse('https://play.google.com/store/account/orderhistory');

/// 구독 중인 요금제의 스토어 가격. 요금제를 가려낼 수 없으면 null(틀린 금액을 보이느니 보이지 않는다)
String? iapPriceOf(IapService iap, IapSubscription sub) {
  final plans = [for (final p in iap.plans) if (p.details.id == sub.productId) p];
  if (plans.isEmpty) return sub.planId.isEmpty ? iap.details[sub.productId]?.price : null;
  if (sub.planId.isEmpty) return plans.length == 1 ? plans.first.price : null;
  return plans.where((p) => p.planId == sub.planId).firstOrNull?.price;
}

/// 다음 결제일부터 바뀔 요금제(애플 요금제 변경 예약). 바뀔 것이 없거나 그 요금제를 가려낼 수 없으면 null.
/// 애플은 요금제마다 상품이 따로라 상품 ID로 하나가 정해진다
IapPlan? iapNextPlanOf(IapService iap, IapSubscription sub) {
  if (sub.nextProductId.isEmpty || !sub.autoRenew) return null;
  final plans = [for (final p in iap.plans) if (p.details.id == sub.nextProductId) p];
  return plans.length == 1 ? plans.first : null;
}

/// 내 구독의 요금제 이름. 어느 요금제인지 모르면 스토어 상품 이름
String iapPlanNameOf(IapService iap, IapSubscription sub) {
  final plans = [for (final p in iap.plans) if (p.details.id == sub.productId) p];
  final plan = sub.planId.isEmpty ? (plans.length == 1 ? plans.first : null) : plans.where((p) => p.planId == sub.planId).firstOrNull;
  return plan != null ? '책장한켠 플러스 ${plan.name}' : iap.details[sub.productId]?.title ?? '책장한켠 플러스';
}

/// 날짜 표시: 기기 시간대의 날짜만. 스토어가 준 시각을 그대로 옮긴다
String iapDate(DateTime t) {
  final d = t.toLocal();
  return '${d.year}년 ${d.month}월 ${d.day}일';
}

/// 운영자가 준 플러스(결제 키트 운영자 지급, 관리자 화면에서 준다)의 기한. 결제가 없어 해지할 것도 없다
String plusGrantUntil(IapGrant g) {
  final until = g.expiresAt;
  return until == null ? '기한 없음' : '${iapDate(until)}까지';
}

/// 스토어에 환불을 신청하러 간다.
/// 아이폰에서 App Store 구독이면 StoreKit의 환불 요청 시트를 앱 위에 띄운다(TestFlight·샌드박스 구매도 고를 수 있다).
/// 시트를 띄울 거래가 없거나 실패하면 스토어의 환불 주소로 간다. 환불을 요청했으면 true
Future<bool> requestStoreRefund(String route, String? productId) async {
  if (route == 'apple' && iapRoute == 'apple' && productId != null) {
    try {
      final r = await const MethodChannel('app.covebook/iap').invokeMethod<String>('refundRequest', {'productId': productId});
      if (r == 'requested') return true;
      if (r == 'cancelled') return false;
    } catch (_) {
      // 아래 주소로 간다
    }
  }
  await launchUrl(storeRefundUrl(route), mode: LaunchMode.externalApplication).then((_) {}, onError: (_) {});
  return false;
}

/// 환불 안내 시트(구독 관리, 결제 화면이 같이 쓴다). productId는 지금 구독 중인 상품(없으면 스토어 주소로 간다)
Future<void> showRefundSheet(BuildContext context, String route, {String? productId, bool showWithdrawal = false}) => showSheet<void>(
      context,
      title: showWithdrawal ? '청약철회·환불 안내' : '환불 안내',
      scroll: showWithdrawal,
      builder: (ctx) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        if (showWithdrawal) ...[
          WordText('계약 내용을 받은 날부터 보통 7일 이내에 청약철회를 요청할 수 있어요. 이용이 더 늦게 시작됐다면 이용을 시작한 날부터 계산해요.', style: AppType.body),
          const SizedBox(height: Space.item),
          WordText('이미 제공을 시작한 부분은 법에서 정한 요건에 따라 청약철회가 제한될 수 있어요. 나눠서 제공되는 상품의 아직 제공되지 않은 부분이나 안내와 다르게 제공된 경우에는 법에 따라 청약철회를 요청할 수 있어요.', style: AppType.body),
          const SizedBox(height: Space.item),
          WordText(kIapMinorNote, style: AppType.body),
          const SizedBox(height: Space.item),
          WordText('아래 버튼으로 결제한 계정의 구매 내역을 열고 해당 주문의 환불을 요청해 주세요. 요청하기 어렵거나 도움이 필요하면 앱의 내 정보 › 문의하기로 알려 주세요.', style: AppType.body),
          const SizedBox(height: Space.item),
          WordText('구독이 환불되면 플러스 이용이 종료될 수 있어요.', style: AppType.body),
        ] else ...[
          WordText('환불은 ${storeName(route)}의 환불 절차를 따릅니다. 결제와 환불은 ${storeName(route)}가 처리해서, 앱에서 바로 환불해 드릴 수 없어요.', style: AppType.body),
          const SizedBox(height: Space.item),
          WordText('환불이 처리되면 구독이 종료되고, 구매한 선반은 잠겨요. 그 선반에 꽂아 둔 책은 내 책에 보관되고 기록은 그대로 있어요.', style: AppType.body),
        ],
        Padding(
          padding: const EdgeInsets.only(top: Space.item),
          child: ToastAvoid(child: Btn(label: '${storeName(route)}에서 환불 신청하기', kind: 'secondary', onPress: () async {
            final requested = await requestStoreRefund(route, productId);
            if (requested && ctx.mounted) showToast(ctx, '환불을 요청했어요. 결과는 ${storeName(route)}가 알려 줘요.');
          })),
        ),
      ]),
    );

class SubscriptionScreen extends StatefulWidget {
  const SubscriptionScreen({super.key});

  @override
  State<SubscriptionScreen> createState() => _SubscriptionScreenState();
}

class _SubscriptionScreenState extends State<SubscriptionScreen> with WidgetsBindingObserver {
  final _e = EntitlementStore.instance;
  final _iap = IapService.instance;

  @override
  void initState() {
    super.initState();
    _e.addListener(_changed);
    _iap.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
    _iap.refresh();
  }

  // 스토어에 다녀오면(해지, 결제 수단 변경) 상태가 바뀌었을 수 있다. 앱이 다시 앞으로 오면 새로 읽는다
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _iap.refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _e.removeListener(_changed);
    _iap.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  // 스토어 구독 관리를 열고, 돌아오면 상태를 새로 읽는다. 스토어 알림이 서버에 닿는 데 몇 초 걸릴 수 있어 한 번 더 읽는다
  Future<void> _manage(String route, String productId) async {
    await openStoreManage(route, productId);
    if (!mounted) return;
    await _iap.refresh();
    await Future<void>.delayed(const Duration(seconds: 5));
    if (mounted) await _iap.refresh();
  }

  Future<void> _restore() async {
    await _iap.restorePurchases();
    if (!mounted) return;
    final m = _iap.lastMessage;
    if (m != null) showToast(context, m);
  }

  @override
  Widget build(BuildContext context) {
    final sub = _e.subscription;
    final route = sub?.route ?? iapRoute;
    final store = storeName(route);
    // 구글은 구독 상품 하나에 요금제가 여럿이다. 상품 ID로 찾으면 다른 요금제의 가격이 나올 수 있어 요금제 ID로 찾는다
    // 요금제 변경 예약(애플): 다음 결제일에는 새 요금제의 가격이 결제된다
    final next = sub == null ? null : iapNextPlanOf(_iap, sub);
    final price = sub == null ? null : next?.price ?? iapPriceOf(_iap, sub);
    final grace = sub?.graceUntil;
    final inGrace = sub != null && sub.active && grace != null && grace.isAfter(sub.expiresAt);
    // 결제 재시도 중(고지 문구 T16): 권한은 없지만 구독은 살아 있다. 결제 수단을 고치면 이어지고, 그대로 두면 나중에 결제될 수 있어
    // 끝난 구독으로 보이지 않고 해지 단추를 둔다(QA 2026-12-17)
    final retry = sub != null && !sub.active && sub.billingRetry;
    final ended = sub == null || (!sub.active && !retry);
    // 서버에 닿지 못해 남은 지난 사본: 결제 키트가 권한은 껐는데 구독은 남겨 지난 날짜가 '다음 결제일'로 보였다(2026-12-24 QA).
    // 날짜만 보지 않는다: 서버가 준 값이면 권한이 함께 있어 여기에 걸리지 않는다(기기 시계가 틀린 폰)
    final stale = sub != null && sub.active && !_e.plus && !iapCachedEntitlementsValid(subscription: sub, now: DateTime.now());
    // 스토어 구독 없이 운영자가 준 플러스: 결제가 없어 해지 단추를 두지 않는다
    final grant = ended ? _e.grantFor(plusEntitlement) : null;
    return Screen(
      title: '구독 관리',
      children: [
        if (grant != null) ...[
          ListGroup(children: [
            const ListItem(label: '요금제', value: '운영자가 준 플러스'),
            ListItem(label: '이용 기한', value: plusGrantUntil(grant)),
          ]),
          Padding(
            padding: const EdgeInsets.only(top: Space.s, bottom: Space.item),
            child: WordText('결제 없이 쓰는 플러스라 결제되지 않고 해지할 것도 없어요.${grant.expiresAt == null ? '' : ' 기한이 지나면 무료로 돌아가요. 만든 책장과 기록은 그대로 있어요.'}', style: AppType.sub),
          ),
        ] else if (ended)
          Padding(
            padding: const EdgeInsets.only(top: Space.s, bottom: Space.item),
            child: WordText(sub == null ? '구독하고 있지 않아요.' : '구독이 끝났어요. 만든 책장과 기록은 그대로 있어요.', style: AppType.body),
          )
        else if (retry) ...[
          ListGroup(children: [
            ListItem(label: '요금제', value: iapPlanNameOf(_iap, sub)),
            ListItem(label: '상태', value: sub.statusLabel),
          ]),
          Padding(
            padding: const EdgeInsets.only(top: Space.s),
            child: WordText('결제가 이뤄지지 않아 이용이 멈췄어요. $store 계정의 결제 수단을 확인해 주세요. $store가 한동안 결제를 다시 시도하고, 결제되지 않으면 구독이 끝나요. 만든 책장과 기록은 그대로 있어요.', style: AppType.sub),
          ),
          const SizedBox(height: Space.section),
          Btn(label: '$store에서 해지하기', kind: 'secondary', size: 'l', onPress: () => _manage(route, sub.productId)),
          const SizedBox(height: Space.s),
        ] else if (stale) ...[
          ListGroup(children: [
            ListItem(label: '요금제', value: iapPlanNameOf(_iap, sub)),
            const ListItem(label: '상태', value: '확인하지 못했어요'),
            ListItem(label: '마지막으로 확인한 기한', value: iapDate(inGrace ? grace : sub.expiresAt)),
          ]),
          Padding(
            padding: const EdgeInsets.only(top: Space.s),
            child: WordText('지금 구독 상태를 불러오지 못했어요. 인터넷 연결과 로그인을 확인하고 다시 시도해 주세요. 구독이 이어지고 있으면 플러스가 바로 다시 열려요.', style: AppType.sub),
          ),
          const SizedBox(height: Space.section),
          Btn(label: '다시 시도', kind: 'secondary', size: 'l', busy: _iap.loading, onPress: _iap.refresh),
          const SizedBox(height: Space.s),
          Btn(label: '$store에서 해지하기', kind: 'secondary', size: 'l', onPress: () => _manage(route, sub.productId)),
          const SizedBox(height: Space.s),
        ] else ...[
          ListGroup(children: [
            // 구글의 상품 이름은 월간 · 연간이 같다: 스토어가 준 요금제로 앱의 이름을 쓴다
            ListItem(label: '요금제', value: iapPlanNameOf(_iap, sub)),
            ListItem(label: '상태', value: sub.statusLabel),
            // 자동 갱신이면 다음 결제일, 해지 예약이면 이용이 끝나는 날, 결제 실패 유예 중이면 유예가 끝나는 날. 스토어가 준 날짜 그대로
            ListItem(label: inGrace ? '이용 가능 기한' : sub.autoRenew ? '다음 결제일' : '이용 종료일', value: iapDate(inGrace ? grace : sub.expiresAt)),
            if (sub.autoRenew && !inGrace && price != null) ListItem(label: '결제 금액', value: price),
          ]),
          if (next != null && !inGrace)
            Padding(
              padding: const EdgeInsets.only(top: Space.s),
              child: WordText('${iapDate(sub.expiresAt)}부터 책장한켠 플러스 ${next.name}으로 바뀌어요. 그때 ${next.price}이 결제돼요.', style: AppType.sub),
            ),
          if (inGrace)
            Padding(
              padding: const EdgeInsets.only(top: Space.s),
              child: WordText('결제가 이뤄지지 않았어요. ${iapDate(grace)}까지는 계속 이용할 수 있어요. $store 계정의 결제 수단을 확인해 주세요.', style: AppType.sub),
            )
          else if (!sub.autoRenew)
            Padding(
              padding: const EdgeInsets.only(top: Space.s),
              child: WordText('자동 갱신이 꺼져 있어요. ${iapDate(sub.expiresAt)}까지 이용할 수 있고, 이후에는 결제되지 않아요.', style: AppType.sub),
            ),
          // 다른 스토어에서 구독한 계정(D16): 해지는 결제한 스토어에서 한다
          if (route != iapRoute)
            Padding(
              padding: const EdgeInsets.only(top: Space.s),
              child: WordText('$store에서 구독한 계정이에요. 해지와 결제 수단 변경은 $store에서 할 수 있어요.', style: AppType.sub),
            ),
          const SizedBox(height: Space.section),
          // 누르면 스토어 구독 관리로 바로 간다. 사이에 아무것도 두지 않는다
          Btn(label: '$store에서 해지하기', kind: 'secondary', size: 'l', onPress: () => _manage(route, sub.productId)),
          const SizedBox(height: Space.s),
        ],
        // 구독하지 않은 계정: 요금제 화면으로 가는 길 하나(구독을 권하는 문장은 두지 않는다)
        if (ended) ...[
          Btn(label: '요금제 보기', kind: 'secondary', size: 'l', onPress: () => openPlans(context)),
          const SizedBox(height: Space.s),
        ],
        Btn(label: '구매 복원', kind: 'secondary', size: 'l', busy: _iap.busy, onPress: _restore),
        const SizedBox(height: Space.section),
        const SectionBand(inset: true),
        ListGroup(children: [
          ListItem(label: '환불 안내', chevron: true, onPress: () => showRefundSheet(context, route, productId: sub?.productId)),
          ListItem(label: '이용약관', chevron: true, onPress: () => openTermsPage(context)),
        ]),
      ],
    );
  }
}
