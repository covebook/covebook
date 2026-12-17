// 실제 홈 머리줄에서 스토어와 알림함으로 들어가는 길, 내 정보의 '알림' 줄.
// 결제 화면과 동기화 서버가 켜진 빌드에서만 '알림' 줄이 있어서, 두 값을 켜고 돌린다:
//   IAP_SHOTS=1 flutter test test/iap_entry_test.dart --dart-define=IAP=true --dart-define=SYNC_URL=http://localhost
import 'dart:io';
import 'dart:ui' as ui;

import 'package:chaekjang/domain/layout.dart' show ShelfLayout;
import 'package:chaekjang/domain/types.dart' show Shelf;
import 'package:chaekjang/features/home/home_screen.dart' show homeHeaderForTest;
import 'package:chaekjang/features/iap/notices_screen.dart' show NoticesScreen;
import 'package:chaekjang/features/iap/plan_screen.dart' show PlanScreen;
import 'package:chaekjang/features/settings/settings_screen.dart';
import 'package:chaekjang/features/settings/terms.dart' show paidArticles, openTermsPage, termsArticles;
import 'package:chaekjang/services/cover_colors.dart' show shelfRefresh;
import 'package:chaekjang/services/iap.dart';
import 'package:chaekjang/services/popup.dart' show newsUnread;
import 'package:chaekjang/services/sync.dart' show SyncService;
import 'package:chaekjang/store/entitlement_store.dart';
import 'package:chaekjang/store/placement_store.dart' show PlacementStore;
import 'package:chaekjang/ui/kit.dart' show Btn, Choice, Space;
import 'package:chaekjang/ui/theme.dart' show AppColors;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart' show ProductDetails;

final _shots = Platform.environment['IAP_SHOTS'] == '1';
final _shotDir = Platform.environment['IAP_SHOT_DIR'] ?? '../docs/screenshots/2026-11-19-iap';
final _root = GlobalKey();

Future<void> _fonts() async {
  for (final (family, file) in [
    ('PretendardRegular', 'Pretendard-Regular.otf'),
    ('PretendardMedium', 'Pretendard-Medium.otf'),
    ('PretendardSemiBold', 'Pretendard-SemiBold.otf'),
    ('PretendardBold', 'Pretendard-Bold.otf'),
  ]) {
    final l = FontLoader(family)..addFont(Future.value(ByteData.sublistView(File('assets/fonts/$file').readAsBytesSync())));
    await l.load();
  }
}

Future<void> _pump(WidgetTester t, Widget home, {double width = 1080 / 2.625, double height = 2340 / 2.625}) async {
  t.view.physicalSize = Size(width, height) * 2.625;
  t.view.devicePixelRatio = 2.625;
  addTearDown(t.view.reset);
  await t.pumpWidget(RepaintBoundary(key: _root, child: MaterialApp(debugShowCheckedModeBanner: false, home: home)));
  await t.pumpAndSettle();
}

Future<void> _shot(WidgetTester t, String name) async {
  if (!_shots) return;
  await t.runAsync(() async {
    // 아이콘 그림(애셋)이 다 풀린 뒤에 찍는다
    for (final e in find.byType(Image).evaluate()) {
      await precacheImage((e.widget as Image).image, e);
    }
  });
  await t.pumpAndSettle();
  await t.runAsync(() async {
    final boundary = _root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2.625);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    Directory(_shotDir).createSync(recursive: true);
    File('$_shotDir/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  final on = iapOn && SyncService.instance.available;
  setUpAll(_fonts);
  tearDown(() => EntitlementStore.instance.setUnread(0));

  for (final width in [320.0, 390.0]) {
    testWidgets('홈 머리줄 ${width.toInt()}dp: 실제 누르는 자리와 화면 읽기', (t) async {
      var added = 0;
      await _pump(t, Scaffold(
        backgroundColor: const Color(0xFFF4F3F2),
        body: Align(alignment: Alignment.topCenter, child: homeHeaderForTest(year: 2026, onDecorate: () {}, onAdd: () => added++)),
      ), width: width);
      expect(t.getSemantics(find.bySemanticsLabel('나의 책장, 2026')), isSemantics(label: '나의 책장, 2026', isHeader: true));
      final icons = [if (on) '스토어', '꾸미기', '책장에 꽂기', if (on) '알림', '내 정보'];
      var previousRight = 0.0;
      for (final label in icons) {
        final icon = find.bySemanticsLabel(label);
        expect(t.getSemantics(icon), isSemantics(label: label, isButton: true, hasTapAction: true));
        final rect = t.getRect(icon);
        expect(rect.size, const Size.square(Space.hit));
        expect(rect.left, greaterThanOrEqualTo(previousRight));
        expect(rect.right, lessThanOrEqualTo(width));
        previousRight = rect.right;
      }
      // 아이콘 모두 한 벌 그림(같은 37칸)이고 전부 오른쪽에 붙는다(맨 끝 가운데가 화면 끝에서 36)
      final art = find.byWidgetPredicate((w) => w is Image && w.image is AssetImage && (w.image as AssetImage).assetName.startsWith('assets/header/'));
      expect(art, findsNWidgets(icons.length));
      for (var i = 0; i < icons.length; i++) {
        expect(t.getSize(art.at(i)), const Size.square(37));
      }
      expect(width - t.getCenter(find.bySemanticsLabel(icons.last)).dx, closeTo(36, 0.5));
      await t.tapAt(t.getRect(find.bySemanticsLabel('책장에 꽂기')).topCenter + const Offset(0, 1));
      expect(added, 1);
      // 운영자 안내(홈 팝업)만 안 읽었어도 점이 켜진다(2026-12-17)
      newsUnread.value = 1;
      await t.pump();
      expect(find.bySemanticsLabel('알림, 새 알림 있음'), on ? findsOneWidget : findsNothing);
      newsUnread.value = 0;
      await t.pump();
      expect(find.bySemanticsLabel('알림, 새 알림 있음'), findsNothing);
      EntitlementStore.instance.setUnread(1);
      await t.pump();
      expect(find.bySemanticsLabel('내 정보'), findsOneWidget);
      if (on) {
        final bell = find.bySemanticsLabel('알림, 새 알림 있음');
        expect(t.getSemantics(bell), isSemantics(label: '알림, 새 알림 있음', isButton: true, hasTapAction: true));
        if (width == 390) await _shot(t, '23-header-unread-dot');
        await t.tapAt(t.getRect(find.bySemanticsLabel('스토어')).center);
        await t.pumpAndSettle();
        expect(find.text('스토어'), findsOneWidget);
        expect(find.text('책장 꾸미기'), findsOneWidget);
        expect(find.text('칸 추가'), findsOneWidget);
        if (width == 390) await _shot(t, '27-store');
        Navigator.of(t.element(find.text('스토어'))).pop();
        await t.pumpAndSettle();
        await t.tapAt(t.getRect(bell).center);
        await t.pumpAndSettle();
        expect(find.byType(NoticesScreen), findsOneWidget);
      } else {
        expect(find.bySemanticsLabel('스토어'), findsNothing);
        expect(find.bySemanticsLabel(RegExp('^알림')), findsNothing);
      }
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('스토어: 열 수 있는 칸이 남았으면 먼저 알리고, 사고 나면 바로 열기로 이어진다', (t) async {
    final e = EntitlementStore.instance;
    final iap = IapService.instance;
    final placement = PlacementStore.instance;
    final previousLayout = placement.layout;
    addTearDown(() {
      placement.layout = previousLayout;
      e.apply({'products': const [], 'unitsByTarget': const <String, int>{}}, save: false);
      iap.reset();
    });
    void setShelves(int count) {
      placement.layout = ShelfLayout([for (var i = 0; i < count; i++) Shelf('$i', i)], []);
      shelfRefresh.value++;
    }
    ProductDetails details(String id) => ProductDetails(id: id, title: id, description: '', price: '스토어 가격', rawPrice: 0, currencyCode: 'KRW');
    e.apply({
      'unitsByTarget': {'${liveShelfYear() - 1}': 3},
      'products': [
        {'route': iapRoute, 'productId': 'shelf1', 'kind': 'product', 'units': 1},
        {'route': iapRoute, 'productId': 'shelf3', 'kind': 'product', 'units': 3},
      ],
    }, save: false);
    iap.details = {for (final id in ['shelf1', 'shelf3']) id: details(id)};
    iap.plans = [IapPlan(details: details('plus'), period: 'month')];
    setShelves(2);
    await _pump(t, Scaffold(body: Align(alignment: Alignment.topCenter, child: homeHeaderForTest(year: liveShelfYear()))), width: 320);
    await t.tapAt(t.getCenter(find.bySemanticsLabel('스토어')));
    await t.pumpAndSettle();
    await t.tap(find.text('플러스 보기'));
    await t.pumpAndSettle();
    expect(find.byType(PlanScreen), findsOneWidget);
    Navigator.of(t.element(find.byType(PlanScreen))).pop();
    await t.pumpAndSettle();

    await t.tap(find.text('칸 추가'));
    await t.pumpAndSettle();
    expect(find.textContaining('지금 바로 열 수 있는 선반이 1칸'), findsOneWidget);
    await t.tap(find.text('선반 열기'));
    await t.pumpAndSettle();
    expect(find.text('선반 한 칸 더 열기'), findsOneWidget);
    Navigator.of(t.element(find.text('선반 한 칸 더 열기'))).pop();
    await t.pumpAndSettle();

    setShelves(3);
    await t.pumpAndSettle();
    expect(find.textContaining('지금 바로 열 수 있는'), findsNothing);
    expect(t.widgetList<Choice>(find.byType(Choice)).map((c) => (c.label, c.selected)), [('1칸 추가', false), ('3칸 추가', false)]);
    expect(t.widget<Btn>(find.widgetWithText(Btn, '구매하기')).disabled, isTrue);
    await t.tap(find.bySemanticsLabel('1칸 추가, 스토어 가격'));
    await t.pumpAndSettle();
    await t.tap(find.text('1칸 추가하기'));
    await t.pumpAndSettle();
    expect(find.text('결제하기'), findsOneWidget);
    e.apply({'unitsByTarget': {'${liveShelfYear()}': 1}}, save: false);
    await t.pumpAndSettle();
    expect(find.text('결제하기'), findsNothing);
    expect(find.text('선반 한 칸 더 열기'), findsOneWidget);
    Navigator.of(t.element(find.text('선반 한 칸 더 열기'))).pop();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }, skip: !on);

  testWidgets('내 정보: 알림 줄에 새 알림 개수', (t) async {
    EntitlementStore.instance.setUnread(1);
    await _pump(t, const SettingsScreen());
    expect(find.text('알림'), findsOneWidget);
    expect(find.text('새 알림 1개'), findsOneWidget);
    await _shot(t, '24-profile-notices-row');
    // 다 읽으면 개수가 사라진다
    EntitlementStore.instance.setUnread(0);
    await t.pumpAndSettle();
    expect(find.text('새 알림 1개'), findsNothing);
  }, skip: !on);

  testWidgets("회원탈퇴 줄은 내 정보 첫 화면에 없고, 거기서 한 번에 닿는 '계정 및 동기화' 맨 아래에 위험 색으로 있다(2026-12-06, ADR-0003 L4)", (t) async {
    await _pump(t, const SettingsScreen());
    expect(find.text('회원탈퇴'), findsNothing);
    await t.tap(find.text('계정 및 동기화'));
    await t.pumpAndSettle();
    final row = find.text('회원탈퇴');
    await t.scrollUntilVisible(row, 300, scrollable: find.byType(Scrollable).last);
    expect(row, findsOneWidget);
    expect(t.widget<Text>(row).style?.color, AppColors.danger);
  }, skip: !SyncService.instance.available);

  test('결제를 켠 빌드의 약관: 유료 조가 서비스 변경 조 앞에 들어가고 번호가 이어진다', () {
    final titles = [for (final a in termsArticles) a.$1];
    expect(titles.length, 10 + paidArticles.length);
    expect(titles[6], '제7조 (유료 서비스)');
    expect(titles[8], '제9조 (유료 서비스에 관한 알림)');
    expect(titles[10], '제11조 (서비스 중지와 장애 보상)');
    expect(titles[12], '제13조 (서비스의 변경과 중단)');
    expect(titles.last, '제16조 (문의)');
    expect(termsArticles[3].$2.last, contains('결제 기록은 관계 법령에 따라'));
  }, skip: !iapOn);

  testWidgets('결제를 켠 빌드의 약관 화면: 유료 서비스 조', (t) async {
    await _pump(t, Builder(builder: (c) => Scaffold(body: Center(child: Btn(label: '열기', onPress: () => openTermsPage(c))))));
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('제7조 (유료 서비스)'), 300, scrollable: find.byType(Scrollable).last);
    // 제7조 제목을 화면 맨 위로
    Scrollable.ensureVisible(t.element(find.text('제7조 (유료 서비스)')));
    await t.pumpAndSettle();
    expect(find.text('제8조 (구독의 자동 갱신과 해지)'), findsOneWidget);
    await _shot(t, '25-terms-paid');
  }, skip: !iapOn);
}
