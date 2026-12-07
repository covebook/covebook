// 앱 정보(내 정보 › 앱 정보, 2026-12-08): 빗소리 반복 음원(George Papargyris, CC BY 4.0)의 저작자 표시를 사용자가 준 문구 그대로 보인다.
// 음원 곁의 출처 기록(assets/sounds/provenance.json)과 문구가 같아야 한다
import 'dart:convert';
import 'dart:io';

import 'package:chaekjang/features/settings/settings_screen.dart' show openAppInfoPage;
import 'package:chaekjang/services/ambient.dart' show scenes;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _credit = '창가의 빗소리 · George Papargyris · 원본 음원 · CC BY 4.0 · 반복 재생을 위해 구간 편집 및 크로스페이드 적용';

void main() {
  test('빗소리 장면은 사용자가 준 크레딧 문구를 갖고, 출처 기록과 같다', () {
    final rain = scenes.firstWhere((s) => s.id == 'rain');
    expect(rain.credit, _credit);
    final prov = jsonDecode(File('assets/sounds/provenance.json').readAsStringSync()) as Map<String, dynamic>;
    expect((prov['rain.wav'] as Map<String, dynamic>)['credit'], rain.credit);
  });

  testWidgets('앱 정보 화면: 버전과 음원 출처 문구 그대로, 이용 허락 보기 줄', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      home: Builder(builder: (ctx) => Scaffold(body: Center(child: TextButton(onPressed: () => openAppInfoPage(ctx, '0.2.0'), child: const Text('열기'))))),
    ));
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
    expect(find.text('앱 정보'), findsOneWidget);
    expect(find.text('0.2.0'), findsOneWidget);
    expect(find.text('음원 출처'), findsOneWidget);
    expect(find.textContaining('George Papargyris'), findsOneWidget);
    expect(find.text('CC BY 4.0 이용 허락 보기'), findsOneWidget);
  });
}
