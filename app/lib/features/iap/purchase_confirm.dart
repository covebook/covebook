// 결제 직전 확인 시트(2026-12-15 사용자 시안): 무엇을 · 오늘 얼마 · 결제 조건 · 약관 링크 · 결제 단추.
// - 구독 확인: 조건 요약은 docs/legal/notice-templates.md T1, 선반 추가: T2. 핵심 조건은 단추 위에 작은 회색 글로 둔다(2026-12-16 사용자).
//   길면 조건만 스크롤하고 약관 링크와 단추는 늘 보인다.
// - 머리 오른쪽에 닫기 X가 늘 보인다. 닫아도 다시 띄우지 않는다(다크패턴 규제, ADR-0003 L2).
// - 가격은 스토어가 준 문자열 그대로.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../scene_config/skin.dart';
import '../../services/iap.dart';
import '../../services/push.dart' show Push;
import '../../services/renewal_reminder.dart' show askRenewalPermission, syncRenewalReminder;
import '../../store/entitlement_store.dart';
import '../../ui/feedback.dart' show showToast;
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'notice.dart' show kIapMinorNote;
import 'plan_done_screen.dart';
import 'purchase_legal_links.dart';
import 'subscription_screen.dart' show iapDate, openStoreManage, storeName;

/// 오늘 결제하면 다음 결제일: 한 달(한 해) 뒤 같은 날, 그날이 없는 달은 말일(두 스토어의 갱신 규칙과 같다).
/// 결제 전 안내에만 쓴다. 결제한 뒤의 날짜는 늘 서버가 준 값이다
DateTime nextBillingDay(DateTime from, String period) {
  final y = from.year + (period == 'year' ? 1 : 0), m = from.month + (period == 'year' ? 0 : 1);
  return DateTime(y, m, math.min(from.day, DateTime(y, m + 1, 0).day));
}

/// 구독 조건(고지 문구 T1). auto: 결제 주기(매월 · 매년. 구매 안내에서 고르기 전이면 둘 다)
List<String> planTerms(String store, {required String auto}) => [
      '$auto 자동으로 결제됩니다.',
      '자동 갱신을 끄려면 $store의 구독 관리에서 해지해 주세요. 앱의 내 정보 › 구독 관리에서도 이동할 수 있어요.',
      '해지하면 다음 결제가 중단되고, 이미 결제한 기간까지 플러스를 이용할 수 있어요.',
      // 청약철회 제한 표시(전자상거래법 제17조 제6항)
      '결제하면 바로 이용이 시작됩니다. 이용을 시작한 유료 서비스는 청약철회가 제한될 수 있으며, 환불은 $store의 환불 절차를 따릅니다.',
      kIapMinorNote,
    ];

/// 선반 추가 확인 시트의 조건 요약(고지 문구 T2). '한 번 결제하면 …' 줄은 시트의 가운데 글이 한다
List<String> shelfSummary(int year, String store) => [
      '$year년 책장에만 열려요. 계정에 기록돼 기기를 바꿔도 남아요.',
      '결제 즉시 선반이 열려 청약철회가 제한돼요. 환불은 $store의 환불 절차를 따라요.',
      kIapMinorNote,
    ];

/// 선반 조건 전문(고지 문구 T2, 구매 안내)
List<String> shelfTerms(int year, String store) => [
      '$year년 책장에 선반을 엽니다. 다른 해의 책장에는 열리지 않습니다.',
      '한 번 결제하면 이 책장에서 계속 쓸 수 있습니다.',
      '구매한 선반은 로그인한 계정에 기록되어 기기를 바꿔도 유지됩니다.',
      // 청약철회 제한 표시(T2). 시험 사용은 잠긴 선반 미리보기(locked_rows)
      '결제하면 바로 선반이 열려 청약철회가 제한됩니다. 환불은 $store의 환불 절차를 따릅니다.',
      kIapMinorNote,
    ];

/// 결제 안내는 본문, 확인 시트 요약은 설명 크기로 표시한다.
class TermLines extends StatelessWidget {
  const TermLines(this.lines, {super.key, this.summary = false});
  final bool summary;
  final List<String> lines;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        for (final t in lines) Padding(padding: const EdgeInsets.only(bottom: Space.s), child: WordText(t, style: summary ? AppType.sub : AppType.body)),
      ]);
}

/// 구매 안내(화면 아래 링크): 조건 전문과 약관 링크
Future<void> showPurchaseGuide(BuildContext context, List<String> lines, {String title = '구매 안내', Widget? action}) => showSheet<void>(
      context,
      title: title,
      scroll: true,
      builder: (_) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        TermLines(lines),
        ?action,
        PurchaseLegalLinks(route: iapRoute),
      ]),
    );

/// 구매 복원: 결과를 토스트로 알린다(스토어 · 플러스 화면)
Future<void> restoreWithToast(BuildContext context) async {
  await IapService.instance.restorePurchases();
  final m = IapService.instance.lastMessage;
  if (m != null && context.mounted) showToast(context, m);
}

/// 구독을 이 계정으로 옮기면 생기는 일(고지 문구 T1). 먼저 쓰던 계정의 플러스가 꺼지므로 누르기 전에 늘 보인다
const kMoveNote = '다른 책장한켠 계정에서 쓰고 있었다면 그 계정에서는 플러스를 쓸 수 없게 돼요. 책과 기록은 두 계정에 그대로 있어요.';
const kMoveAction = '이 계정으로 옮기기';

/// 이 기기의 스토어 계정에 이용 중인 구독이 이미 있을 때, 결제 대신 옮길지 묻는다(2026-12-24). 저절로 옮기지 않는다.
/// 구독 중이 되면 스스로 닫힌다
class _MoveBody extends StatefulWidget {
  const _MoveBody({required this.onMove, required this.done});
  final VoidCallback onMove;
  final bool Function() done;

  @override
  State<_MoveBody> createState() => _MoveBodyState();
}

class _MoveBodyState extends State<_MoveBody> {
  final _iap = IapService.instance;
  final _e = EntitlementStore.instance;

  @override
  void initState() {
    super.initState();
    _iap.clearResult(); // 이전 작업의 문구가 처음부터 보이지 않게
    _iap.addListener(_changed);
    _e.addListener(_changed);
  }

  @override
  void dispose() {
    _iap.removeListener(_changed);
    _e.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    _closeWhenDone(context, widget.done);
    final message = widget.done() ? null : _iap.lastMessage;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      WordText('이 기기의 ${storeName(iapRoute)} 계정으로 이미 책장한켠 플러스를 구독하고 있어요. 새로 결제하지 않고 지금 로그인한 계정으로 옮겨 쓸 수 있어요.', style: AppType.body),
      const SizedBox(height: Space.s),
      WordText(kMoveNote, style: AppType.sub),
      if (message != null) Padding(padding: const EdgeInsets.only(top: Space.s), child: WordText(message, style: AppType.sub.copyWith(color: AppColors.danger))),
      Padding(
        padding: const EdgeInsets.only(top: Space.item),
        child: Btn(label: _iap.busy ? '옮기는 중' : kMoveAction, busy: _iap.busy, disabled: _iap.busy || widget.done(), onPress: widget.onMove),
      ),
    ]);
  }
}

/// done이 참이 되면 시트를 닫는다(위에 다른 화면을 열어 두었으면 그 화면을 사용자가 닫은 뒤)
void _closeWhenDone(BuildContext context, bool Function() done) {
  if (!done() || ModalRoute.isCurrentOf(context) != true) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (context.mounted && done() && ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).maybePop();
  });
}

/// '3칸 → 4칸'(칸 추가 머리 · 확인 시트)
class ShelfGrowth extends StatelessWidget {
  const ShelfGrowth({super.key, required this.from, required this.to, required this.style, this.toStyle});
  final int from, to;
  final TextStyle style;
  final TextStyle? toStyle;

  @override
  Widget build(BuildContext context) => Semantics(
        label: '$from칸에서 $to칸으로',
        excludeSemantics: true,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text('$from칸', style: style),
          Padding(padding: const EdgeInsets.symmetric(horizontal: Space.s), child: LucideIcon('ArrowRight', size: IconSize.small, color: style.color ?? AppColors.ink)),
          Text('$to칸', style: toStyle ?? style),
        ]),
      );
}

/// 확인 시트 몸통. done이 참이 되면 스스로 닫힌다(위에 약관 · 환불 안내를 열어 두었으면 그 화면을 사용자가 닫은 뒤)
class _ConfirmBody extends StatefulWidget {
  const _ConfirmBody({required this.rows, required this.price, this.note, required this.terms, this.onSubscriptionTerms, required this.action, required this.onPay, this.onMove, required this.done});

  /// 이름과 값
  final List<(String, Widget)> rows;
  final String price;

  /// 금액 아래 가운데 글
  final Widget? note;
  final List<String> terms;
  final VoidCallback? onSubscriptionTerms;
  final String action;
  final VoidCallback onPay;

  /// 구독만: 결제했더니 다른 계정에 연결된 구독이면 결제 단추가 이 일로 바뀐다(다시 결제하지 않게)
  final VoidCallback? onMove;
  final bool Function() done;

  @override
  State<_ConfirmBody> createState() => _ConfirmBodyState();
}

class _ConfirmBodyState extends State<_ConfirmBody> {
  final _iap = IapService.instance;
  final _e = EntitlementStore.instance;

  @override
  void initState() {
    super.initState();
    _iap.clearResult(); // 이전 작업의 오류 문구가 처음부터 보이지 않게
    _iap.addListener(_changed);
    _e.addListener(_changed);
  }

  @override
  void dispose() {
    _iap.removeListener(_changed);
    _e.removeListener(_changed);
    super.dispose();
  }

  /// 옮기기로 바뀐 상태. 옮기다 연결이 끊겨도 그대로 두고(다시 누를 수 있게), 옮길 구독이 없다고 나오면 푼다
  bool _move = false;

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (widget.onMove != null && _iap.lastMovable) _move = true;
      if (_iap.lastResult == IapResult.inactive) _move = false;
    });
  }

  Widget _row(String label, Widget value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.rowS),
        // 이름과 값이 한 줄에 안 들어가면(큰 글씨 · 좁은 화면) 값이 아래 줄로 내려간다: 날짜가 '2027 / 년 / 12월'처럼 좁은 칸에서 꺾이지 않게(2026-12-17 아이폰 SE 큰 글씨)
        child: Wrap(alignment: WrapAlignment.spaceBetween, spacing: Space.l, runSpacing: Space.xs, children: [
          Text(label, style: AppType.row.copyWith(color: AppColors.inkSoft)),
          value,
        ]),
      );

  @override
  Widget build(BuildContext context) {
    _closeWhenDone(context, widget.done);
    final result = _iap.lastResult, message = _iap.lastMessage;
    final failed = _iap.lastMovable && _move
        ? '이 구독은 다른 책장한켠 계정에 연결돼 있어요.'
        : result == IapResult.retryLater || result == IapResult.rejected || result == IapResult.inactive
            ? message
            : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      // 조건이 길어 다 보이지 않으면 아래 끝이 흐려져 더 있음을 알린다(약관 링크와 단추는 늘 보인다)
      Flexible(
        child: Stack(children: [
          SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              for (final (label, value) in widget.rows) _row(label, value),
              const Padding(padding: EdgeInsets.symmetric(vertical: Space.m), child: Hairline()),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.rowS),
                child: Row(children: [
                  Text('오늘 결제 금액', style: AppType.rowStrong),
                  const SizedBox(width: Space.l),
                  Expanded(child: Text(widget.price, textAlign: TextAlign.right, style: AppType.heading.tnum)),
                ]),
              ),
              if (widget.note case final note?)
                Padding(padding: const EdgeInsets.only(top: Space.s, bottom: Space.l), child: Center(child: note))
              else
                const SizedBox(height: Space.s),
              TermLines(widget.terms, summary: true),
              // 마지막 문장이 아래쪽 그라데이션에 가리지 않게 한다.
              const SizedBox(height: Space.l - Space.s),
            ]),
          ),
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: Space.l,
            child: IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x00FFFFFF), AppColors.bg])))),
          ),
        ]),
      ),
      PurchaseLegalLinks(route: iapRoute, center: true, onSubscriptionTerms: widget.onSubscriptionTerms),
      if (failed != null) Padding(padding: const EdgeInsets.only(top: Space.xs), child: WordText(failed, style: AppType.sub.copyWith(color: AppColors.danger))),
      if (_move) Padding(padding: const EdgeInsets.only(top: Space.xs), child: WordText(kMoveNote, style: AppType.sub)),
      // 결제 대기(편의점 결제, 보호자 승인 등): 실패가 아니라 기다리는 중이라고 알린다
      if (result == IapResult.pending && message != null) Padding(padding: const EdgeInsets.only(top: Space.xs), child: WordText(message, style: AppType.body)),
      Padding(
        padding: const EdgeInsets.only(top: Space.s),
        child: Btn(
          label: _iap.busy ? (_move ? '옮기는 중' : '결제 확인 중') : (_move ? kMoveAction : widget.action),
          busy: _iap.busy,
          disabled: _iap.busy || widget.done(),
          onPress: _move ? widget.onMove! : widget.onPay,
        ),
      ),
    ]);
  }
}

/// 선반 추가 확인 시트. 결제가 끝나 그 해 칸이 늘었으면 true
Future<bool> showShelfConfirm(BuildContext context, {required int year, required IapProduct product, required int now}) async {
  final e = EntitlementStore.instance, iap = IapService.instance;
  final before = e.shelvesFor(year);
  bool grown() => e.shelvesFor(year) > before;
  final price = iap.details[product.productId]?.price;
  if (price == null) return false;
  await showSheet<void>(
    context,
    title: '선반 ${product.shelves}칸 추가',
    closeButton: true,
    fit: true,
    builder: (_) => _ConfirmBody(
      rows: [
        ('대상', WordText('$year년 책장', textAlign: TextAlign.right, style: AppType.row)),
        ('추가 후', ShelfGrowth(from: now, to: now + product.shelves, style: AppType.row)),
      ],
      price: price,
      note: WordText('한 번 결제하면 이 책장에서 계속 쓸 수 있어요.', textAlign: TextAlign.center, style: AppType.subLink),
      terms: shelfSummary(year, storeName(iapRoute)),
      action: '결제하기',
      onPay: () => iap.buy(product, target: '$year'),
      done: grown,
    ),
  );
  return grown();
}

/// 구독 결제가 끝났다고 볼 결과인지(결제 완료 화면 T3를 띄울지).
/// granted는 늘. already는 구독하기를 눌러 시작한 결제일 때만: 스토어 알림이 앱 제출보다 먼저 서버에 닿으면
/// 새 결제여도 already로 온다(2026-12-10 실기기, 두 스토어 모두). 누르지 않았는데 온 already(앱을 켤 때 남은 거래를 다시 낸 것 등)는 새 결제가 아니다
bool planPurchaseDone(IapResult? result, {required bool bought}) => result == IapResult.granted || (bought && result == IapResult.already);

/// 팔기 전 확인이 도는 중인지(빨리 두 번 눌러 시트가 둘 뜨지 않게)
bool _checkingStore = false;

/// 구독 한 번: 확인 시트 → 스토어 결제 → 결제 완료 화면(플러스 화면과 꾸미기가 같이 쓴다). 구독이 시작됐으면 true.
/// 결제 확인을 기다리는 동안 시트를 닫아도 결과가 올 때까지 지켜본다. doneBack: 완료 화면 단추 글, replace: 완료 화면이 지금 화면을 대신하게
Future<bool> buyPlus(BuildContext context, IapPlan plan, {required SkinChoice skin, required String doneBack, bool replace = false}) async {
  final e = EntitlementStore.instance, iap = IapService.instance;
  if (e.subscription?.active ?? false) return false;
  // 화면을 오래 열어 둔 사이 다른 기기에서 구독했을 수 있다: 확인 시트를 읽는 동안 다시 받고, 구독 중이면 시트가 스스로 닫힌다(두 번 결제하지 않게)
  unawaited(iap.refresh());
  final nav = Navigator.of(context, rootNavigator: true);
  final store = storeName(iapRoute);
  bool active() => e.subscription?.active ?? false;
  // moved: 결제가 아니라 옮기기로 끝났다. 결제 완료 화면(T3) 대신 짧게 알린다
  var bought = false, closed = false, moved = false;
  void move() {
    moved = true;
    unawaited(iap.restorePurchases());
  }

  void tellMoved() {
    if (moved && active() && nav.mounted) showToast(nav.context, '구독을 이 계정으로 옮겼어요. 이제 플러스를 쓸 수 있어요.');
  }

  // 이 스토어 계정의 구독이 다른 책장한켠 계정에 있으면 결제창을 띄우지 않고 옮길지 묻는다
  if (_checkingStore) return false;
  _checkingStore = true;
  final bool held;
  try {
    held = await iap.storeHasSubscription();
  } finally {
    _checkingStore = false;
  }
  if (!context.mounted || active()) return false;
  if (held) {
    await showSheet<void>(context, title: '이미 구독이 있어요', scroll: true, builder: (_) => _MoveBody(onMove: move, done: active));
    tellMoved();
    return false;
  }
  final result = Completer<bool>();
  bool started() => !moved && active() && planPurchaseDone(iap.lastResult, bought: bought);
  void check() {
    if (result.isCompleted) return;
    if (started()) {
      result.complete(true);
    } else if (closed && !iap.busy) {
      result.complete(false);
    }
  }

  e.addListener(check);
  iap.addListener(check);
  try {
    await showSheet<void>(
      context,
      title: '구독 확인',
      closeButton: true,
      fit: true,
      builder: (sheetContext) => _ConfirmBody(
        rows: [
          ('요금제', WordText('책장한켠 플러스 ${plan.name}', textAlign: TextAlign.right, style: AppType.row)),
          ('다음 결제 예정일', WordText(iapDate(nextBillingDay(DateTime.now(), plan.period)), textAlign: TextAlign.right, style: AppType.row)),
        ],
        price: plan.price,
        terms: [
          '${plan.periodLabel} ${plan.price} 자동 결제 · $store에서 해지',
          '결제 즉시 이용이 시작돼 청약철회가 제한될 수 있어요.',
          kIapMinorNote,
        ],
        onSubscriptionTerms: () => showPurchaseGuide(
          sheetContext,
          [
            '책장한켠 플러스 ${plan.name}은 결제하면 바로 이용할 수 있어요. 해지할 때까지 ${plan.periodLabel} ${plan.price}씩 자동으로 결제돼요.',
            '자동 갱신을 끄려면 $store의 구독 관리에서 책장한켠 플러스를 선택하고 해지해 주세요. 앱의 내 정보 › 구독 관리에서도 이동할 수 있어요.',
            '해지하면 다음 결제가 중단되고, 이미 결제한 기간까지 플러스를 이용할 수 있어요.',
          ],
          title: '구독·해지 상세',
          action: Btn(label: '$store 구독 관리 열기', kind: 'secondary', onPress: () => openStoreManage(iapRoute, plan.details.id)),
        ),
        action: '${plan.name} 구독하기',
        onPay: () {
          final product = e.products.where((p) => p.kind == 'subscription' && p.productId == plan.details.id).firstOrNull;
          // 스토어가 준 요금제가 서버 상품 목록에 없다: 말없이 끝내지 않고 알린다
          if (product == null) {
            iap.couldNotStart();
            return;
          }
          bought = true;
          moved = false;
          iap.buy(product, plan: plan);
        },
        onMove: move,
        done: active,
      ),
    );
    closed = true;
    check();
    if (!await result.future) {
      tellMoved();
      return false;
    }
  } finally {
    e.removeListener(check);
    iap.removeListener(check);
  }
  final sub = e.subscription;
  if (sub == null || !nav.mounted) return true;
  final route = MaterialPageRoute<void>(settings: const RouteSettings(name: '/me/plans/done'), builder: (_) => PlanDoneScreen(sub: sub, price: plan.price, name: plan.name, skin: skin, back: doneBack));
  // 꾸미기 잠금 안내는 구독되는 순간 사라지므로 부른 자리가 아니라 화면 전체(nav)에 띄운다. 부른 화면이 이미 닫혔으면 다른 화면을 대신하지 않는다
  await (replace && context.mounted ? nav.pushReplacement<void, void>(route) : nav.push(route));
  // 알림 권한은 이때 한 번만 묻는다(거절해도 알림함에 남는다). 연 구독은 갱신 전 기기 알림을 걸고, 허락했으면 결제 실패 같은 푸시도 켠다
  if (plan.period == 'year' || Push.instance.configured) {
    if (await askRenewalPermission()) await Push.instance.allowedAfterPurchase();
    if (plan.period == 'year') await syncRenewalReminder(price: plan.price);
  }
  return true;
}
