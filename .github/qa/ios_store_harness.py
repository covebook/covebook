# 아이폰 시뮬레이터 점검(ios-sim-check.yml, open=store)에서만 CI 작업 복사본에 덧붙인다. 저장소의 앱 코드는 바꾸지 않는다.
# 스토어와 서버 없이 가짜 상품(금액 0)으로 결제 화면을 20초씩 차례로 연다: 스토어 · 칸 추가 · 플러스 · 칸 추가 확인 · 구독 확인.
import sys

app = sys.argv[1]


def sub(path, pairs):
    p = f'{app}/{path}'
    s = open(p, encoding='utf-8').read()
    for a, b in pairs:
        assert s.count(a) == 1, (path, a, s.count(a))
        s = s.replace(a, b)
    open(p, 'w', encoding='utf-8').write(s)


sub('lib/services/iap.dart', [
    ("library;\n", "library;\n\nimport 'package:in_app_purchase/in_app_purchase.dart' show ProductDetails;\n"),
    ("    enabled: iapOn,\n", "    enabled: false,\n"),
    ("    messages: covebookIapMessages,\n  );\n", """    messages: covebookIapMessages,
  );
  EntitlementStore.instance.apply({
    'accountToken': 'qa', 'capPerTarget': 3, 'sales': true, 'routes': [iapRoute],
    'products': [
      {'route': iapRoute, 'productId': 'plus', 'kind': 'subscription'},
      {'route': iapRoute, 'productId': 'shelf1', 'kind': 'product', 'units': 1},
      {'route': iapRoute, 'productId': 'shelf3', 'kind': 'product', 'units': 3},
    ],
    'entitlements': <String>[], 'unitsByTarget': <String, int>{}, 'subscription': null, 'purchases': <Object>[],
  }, save: false);
  ProductDetails d(String id, String title) => ProductDetails(id: id, title: title, description: '', price: '₩0', rawPrice: 0, currencyCode: 'KRW');
  final s = IapService.instance;
  s.details = {'shelf1': d('shelf1', '추가 선반 1칸'), 'shelf3': d('shelf3', '추가 선반 3칸')};
  s.plans = [
    IapPlan(details: d('plus', '책장한켠 플러스'), period: 'month', planId: 'monthly'),
    IapPlan(details: d('plus', '책장한켠 플러스'), period: 'year', planId: 'yearly'),
  ];
  s.synced = true;
"""),
])
sub('lib/main.dart', [
    ("import 'services/iap.dart' show configureIap;\n", """import 'services/iap.dart' show configureIap, IapService;
import 'features/iap/store_screen.dart';
import 'features/iap/plan_screen.dart';
import 'features/iap/purchase_confirm.dart';
import 'store/entitlement_store.dart';
"""),
    ("  runApp(const ChaekjangApp());\n", """  runApp(const ChaekjangApp());
  // 앞 화면을 연 뒤 20초 지나 다음 화면: 막 켠 시뮬레이터는 알림 예약 지우기(UNUserNotificationCenter)가 1~4분 대답하지 않아 앱이 멈춰 있어, 앱 켠 시각으로 재면 한꺼번에 지나간다
  var step = Future<void>.delayed(const Duration(seconds: 30));
  void next(void Function(NavigatorState nav) f) => step = step.then((_) {
        f(appNavigator.currentState!);
        return Future<void>.delayed(const Duration(seconds: 20));
      });
  void open(NavigatorState nav, Widget w) {
    nav.popUntil((r) => r.isFirst);
    nav.push(MaterialPageRoute<void>(builder: (_) => w));
  }
  next((n) => open(n, const StoreScreen()));
  next((n) => open(n, const StoreScreen(tab: StoreTab.shelves)));
  next((n) => open(n, const PlanScreen()));
  next((n) {
    open(n, const StoreScreen(tab: StoreTab.shelves));
    Future<void>.delayed(const Duration(seconds: 3), () => showShelfConfirm(appNavigator.currentContext!, year: liveShelfYear(), product: EntitlementStore.instance.products.firstWhere((p) => p.productId == 'shelf3'), now: 3));
  });
  next((n) {
    open(n, const PlanScreen());
    Future<void>.delayed(const Duration(seconds: 3), () => buyPlus(appNavigator.currentContext!, IapService.instance.plans.last, skin: wantedSkin, doneBack: '돌아가기'));
  });
"""),
])
print('store harness ok')
