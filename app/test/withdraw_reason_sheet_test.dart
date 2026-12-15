// 회원탈퇴 이유 시트(2026-12-14): 고르지 않아도 탈퇴할 수 있고(ADR-0003 L4), 미리 고른 것이 없고, 열쇠 이름이 서버와 같다
import 'dart:io';

import 'package:chaekjang/features/settings/withdraw_reason_sheet.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _open(WidgetTester t, void Function(String?) done, {double scale = 1, Size size = const Size(320, 568)}) async {
  t.view.physicalSize = size * 3;
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
    home: Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () async => done(await showWithdrawReasonSheet(c)), child: const Text('열기')))),
  ));
  await t.tap(find.text('열기'));
  await t.pumpAndSettle();
}

void main() {
  test('이유 열쇠는 모두 서버(admin_churn.go churnReasonKeys)가 받는 이름', () {
    final go = File('../server/internal/server/admin_churn.go').readAsStringSync();
    final line = RegExp(r'churnReasonKeys = \[\]string\{([^}]*)\}').firstMatch(go)!.group(1)!;
    final keys = [for (final m in RegExp('"([a-z]+)"').allMatches(line)) m.group(1)];
    for (final r in withdrawReasons) {
      expect(keys, contains(r.key));
    }
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('고르지 않고 계속: 작은 화면 · 글자 ×$scale 에서도 바로 보이고, 미리 고른 줄이 없다', (t) async {
      String? got = 'unset';
      await _open(t, (v) => got = v, scale: scale);
      final skip = find.widgetWithText(Btn, '고르지 않고 계속');
      expect(skip.hitTestable(), findsOneWidget);
      expect(t.getRect(skip).bottom, lessThanOrEqualTo(568));
      for (final i in t.widgetList<ListItem>(find.byType(ListItem))) {
        expect(i.selected, isNot(true));
      }
      await t.tap(skip);
      await t.pumpAndSettle();
      expect(got, '');
      expect(t.takeException(), isNull);
    });
  }

  for (final (name, size, close) in <(String, Size, Future<void> Function(WidgetTester))>[
    ('바깥 누르기', const Size(390, 844), (t) => t.tapAt(const Offset(195, 10))),
    ('뒤로(작은 화면)', const Size(320, 568), (t) => t.binding.handlePopRoute()),
  ]) {
    testWidgets('한 줄을 누르면 그 열쇠, $name 로 닫으면 그만두기(null)', (t) async {
      String? got = 'unset';
      await _open(t, (v) => got = v, size: size);
      await t.tap(find.text('쓰기 어렵거나 불편해요'));
      await t.pumpAndSettle();
      expect(got, 'hard');
      await t.tap(find.text('열기'));
      await t.pumpAndSettle();
      await close(t);
      await t.pumpAndSettle();
      expect(got, isNull);
    });
  }
}
