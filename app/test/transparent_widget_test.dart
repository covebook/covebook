// 아이폰 투명 위젯은 플러스 혜택이다(2026-12-23 사용자 '유료로 바꾸고'): 결제를 켠 빌드에서 구독하지 않았으면 '투명 위젯' 화면은 배경만 먼저 맞출 수 있고 잠금은 플러스에서 풀린다고 알린다.
// 스토어의 책장 위젯 칸은 아이폰에서도 보이고 배경을 맞춰 쓴다는 것을 사기 전에 알린다
import 'package:chaekjang/features/iap/store_screen.dart';
import 'package:chaekjang/features/settings/transparent_widget_screen.dart';
import 'package:chaekjang/store/entitlement_store.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ios = TargetPlatformVariant({TargetPlatform.iOS});

  for (final (size, scale) in [(const Size(390, 844), 1.0), (const Size(320, 568), 2.0)]) {
    Future<void> show(WidgetTester t, Widget home) async {
      t.view.physicalSize = size * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
        home: home,
      ));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }

    testWidgets('투명 위젯 화면: 누구나 배경을 맞출 수 있고, 구독하지 않았으면 잠금이 플러스에서 풀린다고 알린다(${size.width.round()} · 글자 $scale배)', variant: ios, (t) async {
      await show(t, const TransparentWidgetScreen());
      final locked = iapOn && !EntitlementStore.instance.plus;
      expect(find.text('배경은 먼저 맞춰 볼 수 있어요. 위젯의 잠금은 플러스를 구독하면 풀려요.'), locked ? findsOneWidget : findsNothing);
      expect(find.widgetWithText(TextLink, '스토어 보기'), locked ? findsOneWidget : findsNothing);
      expect(find.widgetWithText(Btn, '캡처 두 장 고르기'), findsOneWidget);
    });

    testWidgets('스토어: 아이폰에도 책장 위젯 칸이 있고 배경을 맞춰 쓴다고 알린다(${size.width.round()} · 글자 $scale배)', variant: ios, (t) async {
      await show(t, const StoreScreen());
      final note = find.bySemanticsLabel(RegExp('투명형은 홈 화면 캡처 두 장으로 배경을 맞춰 써요. iOS\u00A017부터'));
      await t.scrollUntilVisible(note, 120, scrollable: find.byType(Scrollable).last);
      expect(note, findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
