// 로그인 필수(2026-11-16): 로그인 전에는 로그인 화면, 로그인하면 앱. 로그아웃 때 지울 기기 값과 남길 설정
import 'package:chaekjang/features/auth/login_screen.dart';
import 'package:chaekjang/services/sync.dart';
import 'package:chaekjang/store/local_reset.dart';
import 'package:chaekjang/ui/brand_button.dart';
import 'package:chaekjang/ui/speech_hint.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final s = SyncService.instance;
  tearDown(() {
    s.relink = null;
    s.lastLogin = null;
    s.account = (kakao: false, google: false, apple: false, nickname: '');
    s.providers = (kakao: false, google: false, apple: false, accountDeletion: false);
  });

  Widget app(bool required) => MaterialApp(home: AuthGate(required: required, child: const Text('앱 첫 화면')));

  testWidgets('로그인 전이면 로그인 화면과 세 로그인 단추', (t) async {
    s.providers = (kakao: true, google: true, apple: true, accountDeletion: true);
    await t.pumpWidget(app(true));
    await t.pump();
    expect(find.text('앱 첫 화면'), findsNothing);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.bySemanticsLabel('카카오로 계속하기'), findsOneWidget);
    expect(find.bySemanticsLabel('Apple로 계속하기'), findsOneWidget);
    expect(find.bySemanticsLabel('Google로 계속하기'), findsOneWidget);
  });

  testWidgets('마지막에 쓴 로그인 단추 위에만 말풍선 · 처음이거나 다시 연결할 때는 없다(2026-12-23)', (t) async {
    s.providers = (kakao: true, google: true, apple: true, accountDeletion: true);
    await t.pumpWidget(app(true));
    await t.pumpAndSettle();
    expect(find.byType(SpeechHint), findsNothing);
    for (final (provider, label, before) in [('kakao', '카카오로 계속하기', null), ('apple', 'Apple로 계속하기', '카카오로 계속하기'), ('google', 'Google로 계속하기', 'Apple로 계속하기')]) {
      s.lastLogin = provider;
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(app(true));
      await t.pumpAndSettle();
      final bubble = t.getRect(find.byType(SpeechHint));
      expect(find.text(lastLoginHint), findsOneWidget);
      expect(bubble.bottom, lessThanOrEqualTo(t.getRect(find.text(label)).top));
      // 위 단추를 가리지 않는다
      if (before != null) expect(bubble.top, greaterThan(t.getRect(find.widgetWithText(BrandButton, before)).bottom));
      expect(t.getSemantics(find.bySemanticsLabel(label)).hint, lastLoginHint);
    }
    s.relink = 'google';
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(home: const LoginScreen(relink: 'google')));
    await t.pumpAndSettle();
    expect(find.byType(SpeechHint), findsNothing);
  });

  test('마지막에 쓴 로그인은 로그아웃해도 남는다', () {
    expect(wipesKey(lastLoginKey), isFalse);
  });

  testWidgets('로그인 수단을 못 받으면 다시 시도', (t) async {
    await t.pumpWidget(app(true));
    await t.pump();
    expect(find.text('다시 시도'), findsOneWidget);
  });

  testWidgets('하나라도 연결돼 있으면 앱이 열린다', (t) async {
    s.account = (kakao: false, google: false, apple: true, nickname: '');
    await t.pumpWidget(app(true));
    expect(find.text('앱 첫 화면'), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  testWidgets('계정이 바뀌면 바로 로그인 화면으로(로그아웃)', (t) async {
    s.account = (kakao: true, google: false, apple: false, nickname: '');
    await t.pumpWidget(app(true));
    expect(find.text('앱 첫 화면'), findsOneWidget);
    s.account = (kakao: false, google: false, apple: false, nickname: '');
    s.notifyListeners();
    await t.pump();
    expect(find.byType(LoginScreen), findsOneWidget);
  });

  testWidgets('카카오 연결이 끊기면 열린 화면을 닫고 막는다 · 확인 → 그 로그인만 있는 로그인 화면 · 다시 연결되면 앱(2026-12-17)', (t) async {
    s.providers = (kakao: true, google: true, apple: true, accountDeletion: true);
    s.account = (kakao: true, google: false, apple: false, nickname: '');
    await t.pumpWidget(app(true));
    t.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('갈피 남기기'))));
    await t.pumpAndSettle();
    expect(find.text('갈피 남기기'), findsOneWidget);
    s.relink = 'kakao';
    s.notifyListeners();
    await t.pumpAndSettle();
    expect(find.text('갈피 남기기'), findsNothing);
    expect(find.text('앱 첫 화면'), findsNothing);
    expect(find.text('카카오 연결이 끊겼어요'), findsOneWidget);
    await t.tap(find.text('확인'));
    await t.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.bySemanticsLabel('카카오로 계속하기'), findsOneWidget);
    expect(find.bySemanticsLabel('Google로 계속하기'), findsNothing);
    // 다시 연결하지 않을 사람의 길도 보인다
    expect(find.text('로그아웃'), findsOneWidget);
    expect(find.text('회원탈퇴'), findsOneWidget);
    s.relink = null;
    s.notifyListeners();
    await t.pumpAndSettle();
    expect(find.text('앱 첫 화면'), findsOneWidget);
  });

  testWidgets('카카오 계정 자체가 없어졌으면 어느 로그인으로든 이어 쓴다', (t) async {
    s.providers = (kakao: true, google: true, apple: true, accountDeletion: true);
    s.account = (kakao: true, google: false, apple: false, nickname: '');
    s.relink = 'any';
    await t.pumpWidget(app(true));
    await t.pumpAndSettle();
    expect(find.text('로그인 연결이 끊겼어요'), findsOneWidget);
    await t.tap(find.text('확인'));
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel('카카오로 계속하기'), findsOneWidget);
    expect(find.bySemanticsLabel('Google로 계속하기'), findsOneWidget);
  });

  testWidgets('서버 없는 빌드(시험)는 로그인 없이 앱', (t) async {
    await t.pumpWidget(MaterialApp(home: AuthGate(child: const Text('앱 첫 화면'))));
    expect(find.text('앱 첫 화면'), findsOneWidget);
  });

  test('로그아웃 때 지울 기기 값: 동기화·계정·독서·백업 기록은 지우고 설정은 남긴다', () {
    for (final k in ['sync-token:v1', 'sync-rev:v1', 'sync-files:v1', 'sync-paused:v1', 'sync-relink:v1', 'sync-epoch:v1', 'account:v1', 'reading-state:v2', 'active-reading:v1', 'finished-reading:v1', 'last-backup:v1', 'sync-pulling-all:v1', 'draft:inquiry', 'draft:essay-new:']) {
      expect(wipesKey(k), isTrue, reason: k);
    }
    for (final k in ['app-settings:v1', 'cover-accents-v2', 'yes24-spine-ratios-v1']) {
      expect(wipesKey(k), isFalse, reason: k);
    }
    // 선반 · 벽지 · 책 옆면은 계정에 저장하는 값이라 지운다(2026-12-17)
    for (final k in ['shelf-skin', 'spine-look', 'spine-look-books', 'account-prefs:v1']) {
      expect(wipesKey(k), isTrue, reason: k);
    }
  });
}
