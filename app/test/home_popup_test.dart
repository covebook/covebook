// 홈 팝업(운영자가 켠 안내): 언제 묻고 띄우는지, 닫기 · 단추 · 다시 보지 않기가 무엇을 알리는지, 창 모양(그림 · 긴 글 · 큰 글씨)
import 'dart:async';
import 'dart:convert';

import 'package:chaekjang/app/app_nav.dart';
import 'package:chaekjang/features/home/home_popup.dart';
import 'package:chaekjang/features/home/news_screen.dart';
import 'package:chaekjang/features/iap/notices_screen.dart';
import 'package:chaekjang/services/iap.dart' show IapNotice;
import 'package:chaekjang/services/popup.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

HomePopup popup({int id = 7, String title = '새 책장 위젯이 나왔어요', String body = '위젯이 세 가지로 늘었어요.', String detail = '', String image = '', String button = '', String link = '', DateTime? at, bool unread = false, bool again = false}) =>
    (id: id, title: title, body: body, detail: detail, image: image, button: button, link: link, at: at, unread: unread, again: again);

void main() {
  test('서버 답 읽기: 없으면 null, 제목이 없으면 띄우지 않는다', () {
    expect(popupOf({'popup': null}), isNull);
    expect(popupOf(null), isNull);
    expect(popupOf({'popup': {'id': 3, 'title': ' '}}), isNull);
    final p = popupOf({'popup': {'id': 3, 'title': '안내', 'body': '글', 'image': '', 'button': '보기', 'link': 'books', 'again': true}})!;
    expect((p.id, p.title, p.button, p.link, p.again), (3, '안내', '보기', 'books', true));
    expect((p.detail, p.at, p.unread), ('', null, false)); // 옛 서버 답
    final n = popupOf({'popup': {'id': 4, 'title': '안내', 'detail': ' 긴 글 ', 'at': '2026-12-17T01:00:00Z', 'unread': true}})!;
    expect((n.detail, n.at, n.unread), ('긴 글', DateTime.utc(2026, 12, 17, 1), true));
  });

  test('단추가 여는 곳: 앱이 아는 화면과 https만', () {
    for (final ok in ['page', 'books', 'read', 'records', 'stats', 'store', 'inquiry', 'https://covebook.kodeploy.com']) {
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

  testWidgets('이 안내의 페이지를 여는 단추: 짧은 글 아래 자세한 글, 읽은 것으로 친다. 닫기만 하면 점은 그대로', (t) async {
    addTearDown(clearNews);
    await host(t);
    newsUnread.value = 2;
    final p = popup(detail: '첫 문단\n\n둘째 문단', button: '자세히 보기', link: 'page', at: DateTime(2026, 12, 17), unread: true, again: true);
    unawaited(showHomePopup(ctx, p, open: opened.add, log: log));
    await t.pumpAndSettle();
    await t.tap(find.text('닫기'));
    await t.pumpAndSettle();
    expect(newsUnread.value, 2);
    unawaited(showHomePopup(ctx, p, open: opened.add, log: log));
    await t.pumpAndSettle();
    await t.tap(find.text('자세히 보기'));
    await t.pumpAndSettle();
    expect(find.byType(NewsScreen), findsOneWidget);
    expect(find.text('위젯이 세 가지로 늘었어요.'), findsOneWidget);
    expect(find.text('첫 문단\n\n둘째 문단'), findsOneWidget);
    expect(find.text('2026년 12월 17일'), findsOneWidget);
    expect(find.text('자세히 보기'), findsNothing); // 이미 그 페이지라 단추를 두지 않는다
    expect(opened, isEmpty);
    expect((newsUnread.value, logged.last), (1, (7, 'click')));
    Navigator.of(t.element(find.byType(NewsScreen))).pop();
    await t.pumpAndSettle();
    // 다시 떠도 안 읽은 수를 두 번 빼지 않는다
    unawaited(showHomePopup(ctx, p, open: opened.add, log: log));
    await t.pumpAndSettle();
    await t.tap(find.text('다시 보지 않기'));
    await t.pumpAndSettle();
    expect(newsUnread.value, 1);
  });

  testWidgets('알림 목록: 결제 고지와 날짜 순서로 섞이고, 안내만 눌러서 페이지가 열린다', (t) async {
    final news = [
      popup(id: 1, title: '겨울 벽지가 나왔어요', body: '눈 오는 벽지 두 가지예요.', detail: '내 책장에서 꾸미기를 눌러 주세요.', button: '책장 보기', link: 'books', at: DateTime(2026, 12, 17), unread: true),
      popup(id: 2, title: '점검 안내', body: '긴 안내 글이에요. ' * 30, at: DateTime(2026, 11, 2)),
    ];
    final items = [IapNotice(kind: 'cancel_scheduled', id: 9, createdAt: DateTime(2026, 12, 1), readAt: DateTime(2026, 12, 2))];
    for (final (width, scale) in [(390.0, 1.0), (320.0, 2.0)]) {
      t.view.physicalSize = Size(width, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        key: ValueKey(scale),
        builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
        home: NoticesScreen(items: items, news: news),
      ));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      if (scale == 1) {
        final order = [for (final s in ['겨울 벽지가 나왔어요', '2026년 12월 1일', '점검 안내']) t.getTopLeft(find.text(s)).dy];
        expect(order, orderedEquals([...order]..sort()));
        expect(find.byType(Chevron), findsNWidgets(2));
      }
      final row = find.bySemanticsLabel(RegExp('^새 알림, 겨울 벽지가 나왔어요'));
      expect(t.getSemantics(row), isSemantics(isButton: true, hasTapAction: true));
      await t.tap(find.text('겨울 벽지가 나왔어요'));
      await t.pumpAndSettle();
      expect(find.byType(NewsScreen), findsOneWidget);
      expect(find.text('내 책장에서 꾸미기를 눌러 주세요.'), findsOneWidget);
      expect(find.text('책장 보기').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      // 앱 안 탭으로 보내는 단추는 밀어 넣은 화면을 모두 닫고 간다
      await t.tap(find.text('책장 보기'));
      await t.pumpAndSettle();
      expect(find.byType(NewsScreen), findsNothing);
      expect(AppNav.instance.tab, AppTab.books);
      AppNav.instance.tab = null;
      // 열어 본 안내는 목록에 돌아오면 점이 없다
      expect(find.bySemanticsLabel(RegExp('^새 알림,')), findsNothing);
      expect(find.bySemanticsLabel(RegExp('^겨울 벽지가 나왔어요')), findsOneWidget);
    }
  });

  testWidgets('안내 페이지: 그림은 폭 가득 비율 그대로, 모르는 화면 단추는 두지 않는다', (t) async {
    final img = MemoryImage(base64Decode(_png));
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      ctx = c;
      return const SizedBox.shrink();
    })));
    await t.runAsync(() => precacheImage(img, ctx));
    await t.pumpWidget(MaterialApp(home: NewsScreen(popup(image: 'a', button: '가기', link: 'newscreen'), image: img)));
    await t.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(t.getSize(find.byType(Image)).width, greaterThan(300));
    expect(find.text('가기'), findsNothing);
    expect(t.takeException(), isNull);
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
