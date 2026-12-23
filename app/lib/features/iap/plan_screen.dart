// 책장한켠 플러스(구독) 화면(2026-12-15 사용자 시안). 고지 문구는 docs/legal/notice-templates.md T1.
// - 구독으로 쓰는 것, 요금제, 구독 단추. 결제 조건 전문은 단추를 누르면 나오는 '구독 확인' 시트가 결제 단추 바로 위에 본문 크기로 적고(ADR-0003),
//   이 화면의 '구매 안내'에서도 본다.
// - 요금제를 미리 골라 두지 않는다. 고르기 전에는 버튼이 눌리지 않는다(다크패턴 규제: 특정 옵션의 사전 선택 금지).
// - 가격은 스토어가 준 현지 가격 문자열 그대로. 월로 나눈 값이나 할인율을 앱이 계산해 적지 않는다.
// - 이미 구독 중인 계정에는 구독 버튼 대신 구독 중임을 알린다(ADR-0002 D16: 두 스토어에서 겹쳐 결제하지 않게).
library;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../../scene_config/skin.dart';
import '../../services/iap.dart';
import '../../store/entitlement_store.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'purchase_confirm.dart';
import 'store_frame.dart';
import 'subscription_screen.dart' show openSubscription, plusGrantUntil, storeName;

/// skin: 위 책장에 보일 모양(미리 보던 모양을 이어 보인다). back: 결제 완료 화면의 돌아가기 단추 글
Future<void> openPlans(BuildContext context, {SkinChoice? skin, String back = '돌아가기'}) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/me/plans'), builder: (_) => PlanScreen(skin: skin, back: back)));

/// 요금제 목록에서 고른 것을 다시 찾는다: refresh가 목록을 새 객체로 바꿔도 고른 것을 잃지 않게
IapPlan? planStill(List<IapPlan> plans, IapPlan? picked) => picked == null
    ? null
    : plans.where((x) => x.details.id == picked.details.id && x.planId == picked.planId && x.period == picked.period).firstOrNull;

/// 월간 · 연간 고르기(플러스 화면과 꾸미기가 같이 쓴다). 미리 골라 두지 않는다
class PlanChoices extends StatelessWidget {
  const PlanChoices({super.key, required this.plans, required this.picked, required this.onPick});
  final List<IapPlan> plans;
  final IapPlan? picked;
  final ValueChanged<IapPlan>? onPick;

  @override
  Widget build(BuildContext context) => IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final (i, plan) in plans.indexed) ...[
            if (i > 0) const SizedBox(width: Space.m),
            Expanded(child: Choice(card: true, label: plan.name, sub: '${plan.periodLabel} ${plan.price}', selected: identical(plan, picked), onPress: () => onPick?.call(plan))),
          ],
        ]),
      );
}

class PlanScreen extends StatefulWidget {
  const PlanScreen({super.key, this.skin, this.back = '돌아가기'});
  final SkinChoice? skin;
  final String back;

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  final _e = EntitlementStore.instance;
  final _iap = IapService.instance;
  late final _skin = widget.skin ?? skinChoice;

  /// 고른 요금제. 처음에는 아무것도 고르지 않은 상태다
  IapPlan? _picked;
  bool _restoring = false;

  @override
  void initState() {
    super.initState();
    _e.addListener(_changed);
    _iap.addListener(_changed);
    _iap.clearResult(); // 이전 작업의 결과가 이 화면의 결과처럼 보이지 않게
    _iap.refresh(); // 다른 기기에서 이미 구독했으면 '구독 중'으로 바뀐다(2026-12-17 QA: 켜 둔 앱에서 또 결제할 수 있었다)
  }

  @override
  void dispose() {
    _e.removeListener(_changed);
    _iap.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// 이미 구독한 사람이 이 화면에서 바로 되살린다(애플 결제 화면 요건: 기존 구독자의 복원 수단, 구독 관리 화면과 같은 동작)
  Future<void> _restore() async {
    setState(() => _restoring = true);
    await restoreWithToast(context);
    if (mounted) setState(() => _restoring = false);
  }

  @override
  Widget build(BuildContext context) {
    final sub = _e.subscription;
    final active = sub != null && sub.active;
    final grant = active ? null : _e.grantFor(plusEntitlement);
    final plans = active ? const <IapPlan>[] : _iap.plans;
    final p = planStill(plans, _picked);
    final store = storeName(iapRoute);
    final Widget body;
    if (active) {
      body = WordText(sub.route == iapRoute ? '지금 구독하고 있어요.' : '${storeName(sub.route)}에서 구독하고 있는 계정이에요. 이 기기에서도 그대로 쓸 수 있어요.', style: AppType.body);
    } else if (plans.isEmpty) {
      body = _iap.loading ? const Center(child: Loading()) : WordText('지금은 구독할 수 없어요. 잠시 뒤 다시 시도해 주세요.', style: AppType.body);
    } else {
      body = PlanChoices(plans: plans, picked: p, onPick: _iap.busy ? null : (v) => setState(() => _picked = v));
    }
    return StoreFrame(
      title: '책장한켠 플러스',
      skin: _skin,
      footer: active
          ? Btn(label: '구독 관리', kind: 'secondary', onPress: () => openSubscription(context))
          : plans.isEmpty
              ? null
              : Btn(
                  label: p == null ? '구독하기' : '${p.name} 구독하기',
                  disabled: p == null || _iap.busy,
                  onPress: () => buyPlus(context, p!, skin: _skin, doneBack: widget.back, replace: true),
                ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        for (final b in plusBenefits(android: defaultTargetPlatform == TargetPlatform.android)) _Benefit(b),
        const SizedBox(height: Space.l),
        // 운영자가 준 플러스를 쓰는 중이면 알려 준다(구독은 그대로 할 수 있다)
        if (grant != null) ...[
          WordText('운영자가 준 플러스를 쓰고 있어요(${plusGrantUntil(grant)}).', style: AppType.sub),
          const SizedBox(height: Space.s),
        ],
        body,
        const SizedBox(height: Space.l),
        WordText(kPlusFreeNote, textAlign: TextAlign.center, style: AppType.subLink),
        if (!active) ...[
          const SizedBox(height: Space.s),
          PurchaseHelpLinks(
            onGuide: () => showPurchaseGuide(context, planTerms(store, auto: p?.periodLabel ?? '매월 또는 매년')),
            onRestore: _restoring || _iap.busy ? null : _restore,
          ),
        ],
      ]),
    );
  }
}

/// 구독하지 않아도 되는 것을 함께 적는다(기록과 진열은 무료)
const kPlusFreeNote = '책을 기록하고 진열하는 기능은\n구독하지 않아도 그대로 쓸 수 있어요.';

/// 구독으로 쓰는 것: 아이콘, 이름, 색 견본. 실제로 잠겨 있는 것만 적는다(없는 혜택을 적지 않는다).
/// 투명 책장 위젯: 아이폰은 iOS 17부터 위젯을 놓을 수 있어 함께 적는다(앱은 iOS 15부터)
List<(String icon, String text, List<int> colors)> plusBenefits({required bool android}) {
  (String, List<int>) of(Map<String, SkinPart?> table, Set<String> paid) {
    final parts = [for (final e in table.entries) if (paid.contains(e.key) && e.value != null) e.value!];
    return (parts.map((p) => p.name).join(', '), [for (final p in parts) p.color]);
  }

  final (planks, plankColors) = of(plankSkins, paidPlanks);
  final (walls, wallColors) = of(wallSkins, paidWalls);
  return [
    ('ShelvingUnit', '$planks 선반', plankColors),
    ('PaintRoller', '$walls 벽지', wallColors),
    ('LayoutGrid', android ? '투명 책장 위젯' : '투명 책장 위젯(iOS 17부터)', const []),
  ];
}

class _Benefit extends StatelessWidget {
  const _Benefit(this.item);
  final (String icon, String text, List<int> colors) item;

  @override
  Widget build(BuildContext context) {
    final (icon, text, colors) = item;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.rowS),
      child: Row(children: [
        LucideIcon(icon, size: IconSize.back, color: AppColors.inkSub),
        const SizedBox(width: Space.m),
        Expanded(child: WordText(text, style: AppType.row)),
        for (final c in colors)
          Container(
            width: Space.l + Space.xs,
            height: Space.l + Space.xs,
            margin: const EdgeInsets.only(left: Space.xs),
            decoration: BoxDecoration(color: Color(0xFF000000 | c), shape: BoxShape.circle, border: Border.all(color: AppColors.line, width: Hairline.of(context))),
          ),
      ]),
    );
  }
}

/// 꾸미기에서 잠긴 선반 · 벽지를 눌렀을 때 고르기 칸 아래에 나오는 안내(2026-12-15 사용자: '거기서 연간 또는 월간 구독 …
/// 좌측 회색 테두리 버튼엔 스토어, 우측 갈색 버튼엔 결제하기'). 창을 띄우지 않는다: 거절한 사람에게 같은 창을 다시 띄우지 않고(다크패턴 규제),
/// 고른 색이 책장에 그대로 보이게. '결제하기'는 조건이 적힌 구독 확인 시트를 연다
class PlusUnlock extends StatefulWidget {
  const PlusUnlock({super.key, required this.skin, required this.onStore});
  final SkinChoice skin;
  final VoidCallback onStore;

  @override
  State<PlusUnlock> createState() => _PlusUnlockState();
}

class _PlusUnlockState extends State<PlusUnlock> {
  final _iap = IapService.instance;
  IapPlan? _picked;

  @override
  void initState() {
    super.initState();
    _iap.addListener(_changed);
    _iap.refresh(); // 다른 기기에서 이미 구독했으면 '구독 중'으로 바뀐다(2026-12-17 QA: 켜 둔 앱에서 또 결제할 수 있었다)
  }

  @override
  void dispose() {
    _iap.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final plans = _iap.plans;
    final p = planStill(plans, _picked);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      const SizedBox(height: Space.s),
      Semantics(liveRegion: true, child: WordText('잠긴 모양을 미리 보고 있어요. 플러스에서 쓸 수 있어요.', style: AppType.sub)),
      const SizedBox(height: Space.s),
      if (plans.isNotEmpty) ...[
        PlanChoices(plans: plans, picked: p, onPick: _iap.busy ? null : (v) => setState(() => _picked = v)),
        const SizedBox(height: Space.s),
      ],
      Row(children: [
        Expanded(child: Btn(label: '스토어', kind: 'secondary', onPress: widget.onStore)),
        if (plans.isNotEmpty) ...[
          const SizedBox(width: Space.s),
          Expanded(child: Btn(label: '결제하기', disabled: p == null || _iap.busy, onPress: () => buyPlus(context, p!, skin: widget.skin, doneBack: '꾸미기로 돌아가기'))),
        ],
      ]),
    ]);
  }
}
