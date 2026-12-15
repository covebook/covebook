// 스토어(2026-12-15 사용자 시안): 위에는 지금 책장, 아래 흰 판에는 '책장 꾸미기 | 칸 추가'.
// - 책장 꾸미기: 선반 · 벽지를 누르면 위 책장에 바로 보인다. 무료 모양은 그대로 저장하고, 구독(플러스) 모양은 보여 주기만 한다(저장하지 않는다.
//   보는 동안 구독하면 그때 저장). '책장 위젯'을 펼치면 기본 위젯과 투명 위젯을 나란히 견준다(안드로이드만: 아이폰에는 책장 위젯이 없다).
// - 칸 추가: 올해 책장에 선반을 더한다. 상품을 미리 골라 두지 않고, 고르기 전에는 단추가 눌리지 않는다(다크패턴 규제). 조건 전문은 확인 시트와 '구매 안내'에 있다.
// - 가격은 스토어가 준 현지 가격 문자열 그대로(앱에 가격을 적지 않는다, ADR-0002 D22).
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import '../../scene_config/skin.dart';
import '../../services/cover_colors.dart' show shelfRefresh;
import '../../services/iap.dart';
import '../../store/entitlement_store.dart';
import '../../store/placement_store.dart';
import '../../store/skin_store.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../home/decorate_panel.dart' show SkinChips;
import '../home/home_screen.dart' show dropHomeSnapshot;
import '../home/locked_rows.dart' show allowedShelfSlots, openableShelfCount, purchasableShelfCount;
import '../home/shelf_access.dart' show showShelfAccess;
import 'plan_screen.dart' show openPlans;
import 'purchase_confirm.dart';
import 'store_frame.dart';
import 'store_shelf.dart';
import 'subscription_screen.dart' show openSubscription, storeName;
import 'widget_compare.dart';

enum StoreTab { skins, shelves }

/// 그 해 책장에서 살 수 있는 선반 상품(칸 수가 적은 것부터). 이미 산 칸과 합쳐 유료 칸 최대(3칸)를 넘는 상품은 뺀다.
/// 그래서 3칸 묶음은 그 해에 산 칸이 없을 때만 보인다(ADR-0002 D1)
List<IapProduct> shelfOffers(Iterable<IapProduct> products, {required int paid}) => [
      for (final p in products)
        if (p.kind == 'product' && p.shelves > 0 && paid + p.shelves <= paidShelfMax) p,
    ]..sort((a, b) => a.shelves.compareTo(b.shelves));

/// 이 기기의 스토어에서 그 해 책장에 살 수 있는 선반 상품. 가격을 받지 못한 상품은 뺀다
List<IapProduct> shelfProducts(int year) {
  final iap = IapService.instance;
  final e = EntitlementStore.instance;
  return shelfOffers([for (final p in e.products) if (p.route == iapRoute && iap.details.containsKey(p.productId)) p], paid: e.shelvesFor(year));
}

/// 스토어를 연다. 스토어에서 고른 모양이 저장됐으면 닫을 때 책장을 다시 굽는다.
/// decorating: 꾸미기에서 열었다(다시 굽기는 꾸미기를 마칠 때 한다)
Future<void> openStore(BuildContext context, {StoreTab tab = StoreTab.skins, bool decorating = false}) async {
  final before = skinChoice;
  await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(settings: const RouteSettings(name: '/store'), builder: (_) => StoreScreen(tab: tab)),
  );
  if (decorating || skinChoice == before) return;
  await dropHomeSnapshot();
  shelfRefresh.value++;
}

class StoreScreen extends StatefulWidget {
  const StoreScreen({super.key, this.tab = StoreTab.skins});
  final StoreTab tab;

  @override
  State<StoreScreen> createState() => _StoreScreenState();
}

class _StoreScreenState extends State<StoreScreen> {
  final _iap = IapService.instance;
  final _e = EntitlementStore.instance;
  late StoreTab _tab = widget.tab;

  /// 위 책장에 보이는 모양. 구독 모양을 미리 보는 동안은 저장된 모양(skinChoice)과 다르다
  late SkinChoice _shown = skinChoice;

  /// 고른 선반 상품. 미리 골라 두지 않는다. 목록이 새 객체로 바뀌어도 잃지 않게 상품 ID로 든다
  String? _picked;
  bool _restoring = false;

  bool _widgetOpen = false;
  double _widgetMin = 0;
  final _widgetKey = GlobalKey();
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _iap.addListener(_changed);
    _e.addListener(_changed);
    shelfRefresh.addListener(_changed);
    if (_iap.details.isEmpty) _iap.refresh();
  }

  @override
  void dispose() {
    _iap.removeListener(_changed);
    _e.removeListener(_changed);
    shelfRefresh.removeListener(_changed);
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    // 미리 보던 중에 구독했으면 보던 모양이 곧 고른 모양이다
    if (_shown != skinChoice && !skinLocked(_shown)) _apply(_shown);
    setState(() {});
  }

  void _apply(SkinChoice c) {
    setSkin(c);
    saveSkin(c);
  }

  void _pick(SkinChoice next) {
    setState(() => _shown = next);
    if (!skinLocked(next)) _apply(next);
  }

  void _setTab(StoreTab t) {
    if (t == _tab) return;
    setState(() => _tab = t);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  /// 책장 위젯 펼치기: 펼친 칸이 전환 칸 바로 아래로 올라온다
  void _toggleWidget() {
    setState(() {
      _widgetOpen = !_widgetOpen;
      _widgetMin = _widgetOpen && _scroll.hasClients ? math.max(0, _scroll.position.viewportDimension - StoreFrame.gap - Space.s) : 0;
    });
    if (!_widgetOpen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final box = _widgetKey.currentContext?.findRenderObject();
      if (!mounted || box == null || !_scroll.hasClients) return;
      final at = RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset - StoreFrame.gap;
      final to = at.clamp(0.0, _scroll.position.maxScrollExtent);
      if (MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(to);
      } else {
        _scroll.animateTo(to, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
      }
    });
  }

  Future<void> _restore() async {
    setState(() => _restoring = true);
    await restoreWithToast(context);
    if (mounted) setState(() => _restoring = false);
  }

  List<Widget> _skins() {
    final locked = iapOn && !_e.plus;
    Widget title(String t) => Semantics(header: true, child: Text(t, style: AppType.section));
    return [
      SkinChips(title: title('선반'), table: plankSkins, locked: locked ? paidPlanks : const {}, value: _shown.plank, onPick: (k) => _pick(_shown.copyWith(plank: k))),
      const SizedBox(height: Space.section),
      SkinChips(title: title('벽지'), table: wallSkins, locked: locked ? paidWalls : const {}, value: _shown.wall, onPick: (k) => _pick(_shown.copyWith(wall: k))),
      if (defaultTargetPlatform == TargetPlatform.android) ...[
        // 제목 줄이 누르는 자리 48이라 위 여백을 그만큼 덜어 다른 구역과 같은 간격으로 보인다
        const SizedBox(height: Space.m),
        ConstrainedBox(
          key: _widgetKey,
          constraints: BoxConstraints(minHeight: _widgetMin),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Semantics(
              container: true,
              button: true,
              expanded: _widgetOpen,
              label: '책장 위젯',
              onTap: _toggleWidget,
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _toggleWidget,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: Space.hit),
                  child: Row(children: [
                    Expanded(child: Text('책장 위젯', style: AppType.section)),
                    LucideIcon(_widgetOpen ? 'ChevronUp' : 'ChevronDown', size: IconSize.back, color: AppColors.inkSoft),
                  ]),
                ),
              ),
            ),
            // 전환 칸 아래 한 화면에 휴대폰과 이름이 함께 들어오게
            if (_widgetOpen) WidgetCompare(skin: _shown, locked: locked, height: _widgetMin - Space.hit),
          ]),
        ),
      ],
    ];
  }

  List<Widget> _shelves(int year, List<IapProduct> products, IapProduct? picked) {
    final paid = _e.shelvesFor(year);
    final now = allowedShelfSlots(paid);
    final open = PlacementStore.instance.layout?.shelves.length;
    final openable = open == null ? 0 : openableShelfCount(open, paid);
    final soft = AppType.secondary.copyWith(color: AppColors.inkSoft);
    final full = purchasableShelfCount(paid) == 0;
    return [
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.m,
        children: [
          Semantics(header: true, child: Text('$year년 책장', style: AppType.heading)),
          if (picked == null) Text('현재 $now칸', style: soft) else ShelfGrowth(from: now, to: now + picked.shelves, style: soft, toStyle: AppType.link),
        ],
      ),
      const SizedBox(height: Space.l),
      // 이미 쓸 수 있는 칸이 남아 있으면 사기 전에 먼저 알린다
      if (openable > 0) ...[
        WordText('지금 바로 열 수 있는 선반이 $openable칸 있어요.', style: AppType.body),
        const SizedBox(height: Space.m),
        Btn(label: '선반 열기', kind: 'secondary', size: 'large', onPress: () => showShelfAccess(context)),
        const SizedBox(height: Space.section),
      ],
      if (full)
        WordText('선반 $now칸을 모두 쓸 수 있어요. 책장에 없는 책은 내 책에 그대로 보관돼요.', style: AppType.body)
      else if (products.isEmpty && _iap.loading)
        const Padding(padding: EdgeInsets.symmetric(vertical: Space.section), child: Loading())
      else if (products.isEmpty)
        WordText('지금은 선반을 구매할 수 없어요. 잠시 뒤 다시 시도해 주세요.', style: AppType.body)
      else ...[
        IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, p) in products.indexed) ...[
              if (i > 0) const SizedBox(width: Space.m),
              Expanded(
                child: Choice(
                  card: true,
                  label: '${p.shelves}칸 추가',
                  sub: _iap.details[p.productId]!.price,
                  selected: p.productId == _picked,
                  onPress: _iap.busy ? () {} : () => setState(() => _picked = p.productId),
                  child: ExcludeSemantics(child: StorePlankArt(count: p.shelves, skin: _shown)),
                ),
              ),
            ],
          ]),
        ),
        const SizedBox(height: Space.section),
        Center(child: MetaText('이 책장 전용${metaSep}1회 결제', textAlign: TextAlign.center, style: soft)),
      ],
      const SizedBox(height: Space.l),
      PurchaseHelpLinks(
        onGuide: () => showPurchaseGuide(context, shelfTerms(year, storeName(iapRoute), once: true)),
        onRestore: _restoring || _iap.busy ? null : _restore,
      ),
    ];
  }

  Future<void> _buyShelf(int year, IapProduct p) async {
    final bought = await showShelfConfirm(context, year: year, product: p, now: allowedShelfSlots(_e.shelvesFor(year)));
    if (!mounted || !bought) return;
    setState(() => _picked = null);
    // 산 칸은 바로 열 수 있다: 이어서 '선반 한 칸 더 열기'를 보인다
    if (liveShelfYear() == year) await showShelfAccess(context);
  }

  @override
  Widget build(BuildContext context) {
    final year = liveShelfYear();
    final skins = _tab == StoreTab.skins;
    final products = skins ? const <IapProduct>[] : shelfProducts(year);
    final picked = products.where((p) => p.productId == _picked).firstOrNull;
    final footer = skins
        ? (_e.plus
            ? Btn(label: '구독 관리', onPress: () => openSubscription(context))
            : Btn(label: '플러스 보기', onPress: () => openPlans(context, skin: _shown, back: '스토어로 돌아가기')))
        : products.isEmpty
            ? null
            : Btn(label: picked == null ? '구매하기' : '${picked.shelves}칸 추가하기', disabled: picked == null, onPress: () => _buyShelf(year, picked!));
    return StoreFrame(
      title: '스토어',
      skin: _shown,
      scroll: _scroll,
      pinned: Segmented<StoreTab>(items: const [(StoreTab.skins, '책장 꾸미기'), (StoreTab.shelves, '칸 추가')], value: _tab, onChange: _setTab),
      footer: footer,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: skins ? _skins() : _shelves(year, products, picked)),
    );
  }
}
