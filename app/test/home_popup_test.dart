// 홈 팝업(운영자가 켠 안내): 언제 묻고 띄우는지, 닫기 · 단추 · 다시 보지 않기가 무엇을 알리는지, 창 모양(그림 · 긴 글 · 큰 글씨)
import 'dart:async';
import 'dart:convert';

import 'package:chaekjang/features/home/home_popup.dart';
import 'package:chaekjang/services/popup.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

HomePopup popup({String body = '위젯이 세 가지로 늘었어요.', String image = '', String button = '', String link = '', bool again = false}) =>
    (id: 7, title: '새 책장 위젯이 나왔어요', body: body, image: image, button: button, link: link, again: again);

void main() {
  test('서버 답 읽기: 없으면 null, 제목이 없으면 띄우지 않는다', () {
    expect(popupOf({'popup': null}), isNull);
    expect(popupOf(null), isNull);
    expect(popupOf({'popup': {'id': 3, 'title': ' '}}), isNull);
    final p = popupOf({'popup': {'id': 3, 'title': '안내', 'body': '글', 'image': '', 'button': '보기', 'link': 'books', 'again': true}})!;
    expect((p.id, p.title, p.button, p.link, p.again), (3, '안내', '보기', 'books', true));
  });

  test('단추가 여는 곳: 앱이 아는 화면과 https만', () {
    for (final ok in ['books', 'read', 'records', 'stats', 'store', 'inquiry', 'https://covebook.kodeploy.com']) {
      expect(popupLinkKnown(ok), isTrue, reason: ok);
    }
    for (final no in ['', 'http://a.com', 'javascript:alert(1)', 'tel:1', 'newscreen']) {
      expect(popupLinkKnown(no), isFalse, reason: no);
    }
  });

  late List<(int, String)> logged;
  late List<String> opened;
  late BuildContext ctx;
  setUp(() {
    logged = [];
    opened = [];
  });
  Future<void> log(int id, String event) async => logged.add((id, event));

  Future<void> host(WidgetTester t, {double scale = 1}) => t.pumpWidget(MaterialApp(
        builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
        home: Builder(builder: (c) {
          ctx = c;
          return const Scaffold(body: SizedBox.expand());
        }),
      ));

  testWidgets('단추가 없는 안내: 확인 하나, 한 번만 보일 팝업에는 다시 보지 않기가 없다', (t) async {
    await host(t);
    unawaited(showHomePopup(ctx, popup(), open: opened.add, log: log));
    await t.pumpAndSettle();
    expect(find.text('새 책장 위젯이 나왔어요'), findsOneWidget);
    expect(find.widgetWithText(Btn, '확인'), findsOneWidget);
    expect(find.text('닫기'), findsNothing);
    expect(find.text('다시 보지 않기'), findsNothing);
    await t.tap(find.text('확인'));
    await t.pumpAndSettle();
    expect(find.text('새 책장 위젯이 나왔어요'), findsNothing);
    expect(logged, [(7, 'shown')]);
    expect(opened, isEmpty);
  });

  testWidgets('단추 · 닫기 · 다시 보지 않기 · 바깥 누르기가 저마다 할 일만 한다', (t) async {
    await host(t);
    final p = popup(button: '보러 가기', link: 'stats', again: true);
    Future<void> show() async {
      logged.clear();
      unawaited(showHomePopup(ctx, p, open: opened.add, log: log));
      await t.pumpAndSettle();
    }

    await show();
    // 닫기는 왼쪽, 다시 보지 않기는 두 단추 아래
    expect(t.getCenter(find.text('닫기')).dx, lessThan(t.getCenter(find.text('보러 가기')).dx));
    expect(t.getTopLeft(find.text('다시 보지 않기')).dy, greaterThan(t.getBottomLeft(find.widgetWithText(Btn, '보러 가기')).dy));
    await t.tap(find.text('보러 가기'));
    await t.pumpAndSettle();
    expect(logged, [(7, 'shown'), (7, 'click')]);
    expect(opened, ['stats']);

    await show();
    await t.tap(find.text('닫기'));
    await t.pumpAndSettle();
    expect(logged, [(7, 'shown')]);

    await show();
    await t.tap(find.text('다시 보지 않기'));
    await t.pumpAndSettle();
    expect(logged, [(7, 'shown'), (7, 'hide')]);

    await show();
    await t.tapAt(const Offset(5, 5));
    await t.pumpAndSettle();
    expect(find.text('보러 가기'), findsNothing);
    expect(logged, [(7, 'shown')]);
    expect(opened, ['stats']);
  });

  testWidgets('이 앱이 모르는 화면으로 보내는 단추는 두지 않는다', (t) async {
    await host(t);
    unawaited(showHomePopup(ctx, popup(button: '가기', link: 'newscreen'), open: opened.add, log: log));
    await t.pumpAndSettle();
    expect(find.text('가기'), findsNothing);
    expect(find.text('확인'), findsOneWidget);
  });

  testWidgets('그림 · 긴 글 · 큰 글씨 · 작은 화면에서도 넘치지 않고 단추가 보인다', (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final scale in [1.0, 2.0]) {
      await host(t, scale: scale);
      final img = MemoryImage(base64Decode(_png));
      await t.runAsync(() => precacheImage(img, ctx));
      unawaited(showHomePopup(ctx, popup(body: '긴 안내 글이에요. ' * 40, button: '자세히 보러 가기', link: 'https://example.com', again: true), image: img, open: opened.add, log: log));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byType(Image), findsOneWidget);
      for (final s in ['닫기', '자세히 보러 가기', '다시 보지 않기']) {
        expect(find.text(s).hitTestable(), findsOneWidget, reason: '$scale배 $s');
      }
      await t.tap(find.text('닫기'));
      await t.pumpAndSettle();
    }
  });

  testWidgets('앱을 여는 동안 한 번만 묻고, 다른 화면이면 들고 있다가, 30분 넘게 떠났다 오면 다시 묻는다', (t) async {
    await host(t);
    var asked = 0, free = true, now = DateTime(2026, 12, 17, 9);
    HomePopup? answer = popup();
    final h = HomePopups(free: () => free, open: opened.add, log: log, now: () => now, fetch: () async {
      asked++;
      return answer;
    });
    Future<void> offer() async {
      unawaited(h.offer(ctx));
      await t.pumpAndSettle();
    }

    // 띄울 수 없는 때(꾸미기 · 읽는 중)에는 묻지도 않는다
    free = false;
    await offer();
    expect(asked, 0);
    free = true;
    await offer();
    expect((asked, find.text('확인').evaluate().length), (1, 1));
    await t.tap(find.text('확인'));
    await t.pumpAndSettle();
    await offer();
    expect((asked, find.text('확인').evaluate().length), (1, 0));
    // 잠깐 나갔다 오면 그대로
    h.left();
    now = now.add(const Duration(minutes: 5));
    h.back();
    await offer();
    expect(asked, 1);
    // 한참 뒤
    h.left();
    now = now.add(const Duration(minutes: 31));
    h.back();
    answer = null;
    await offer();
    await offer();
    expect((asked, find.text('확인').evaluate().length), (2, 0));
  });

  testWidgets('묻는 사이 다른 화면으로 갔으면 띄우지 않고, 책장으로 돌아오면 다시 묻지 않고 띄운다', (t) async {
    await host(t);
    var asked = 0, free = true;
    final got = Completer<HomePopup?>();
    final h = HomePopups(free: () => free, open: opened.add, log: log, fetch: () {
      asked++;
      return got.future;
    });
    unawaited(h.offer(ctx));
    await t.pump();
    free = false;
    got.complete(popup());
    await t.pumpAndSettle();
    expect(find.text('확인'), findsNothing);
    expect(logged, isEmpty);
    free = true;
    unawaited(h.offer(ctx));
    await t.pumpAndSettle();
    expect((asked, find.text('확인').evaluate().length), (1, 1));
  });

  testWidgets('서버에 닿지 못하면 조용히 넘기고, 다음에 책장을 열 때 다시 묻는다', (t) async {
    await host(t);
    var asked = 0;
    final h = HomePopups(free: () => true, open: opened.add, log: log, fetch: () async {
      asked++;
      if (asked == 1) throw StateError('서버 응답 시간이 초과됐어요');
      return popup();
    });
    unawaited(h.offer(ctx));
    await t.pumpAndSettle();
    expect((asked, find.text('확인').evaluate().length), (1, 0));
    unawaited(h.offer(ctx));
    await t.pumpAndSettle();
    expect((asked, find.text('확인').evaluate().length), (2, 1));
  });
}
