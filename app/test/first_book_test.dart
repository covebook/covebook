// 첫 안내(2026-11-27 · 12-18 사용자): 꽂기 시트 표지 누르기 · 끌기, 안내 겹(글 · 화살표 자리), 안내 상태(첫 책 → 꾸미기 → 첫 갈피 → 책 빼기 → 끝), 꾸미기 · 첫 갈피 시트,
// 읽기 탭은 따로 안내 없음, 독서를 끝낸 알림('오늘 N분 읽었어요' · 오른쪽 '달력에서 보기'), 갈피 빈 화면 한 줄
import 'dart:io';
import 'dart:ui' as ui;

import 'package:chaekjang/app/app_nav.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/reading.dart' show FinishDraft;
import 'package:chaekjang/features/bookmark/bookmark_empty.dart';
import 'package:chaekjang/features/home/first_book_coach.dart';
import 'package:chaekjang/features/home/first_mark_sheet.dart';
import 'package:chaekjang/features/home/place_sheet.dart';
import 'package:chaekjang/features/reading/finish_screen.dart' show showReadSaved;
import 'package:chaekjang/features/reading/read_list.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/store/mini_timer_store.dart' show MiniTimerPlace;
import 'package:chaekjang/store/onboarding_store.dart';
import 'package:chaekjang/store/reading_store.dart';
import 'package:chaekjang/store/settings_store.dart';
import 'package:chaekjang/ui/kit.dart' show Btn, Space;
import 'package:chaekjang/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

const t1 = '2026-11-16T05:00:00.000Z', t2 = '2026-11-20T05:00:00.000Z';

Library lib({bool read = false}) => Library(
      editions: {
        for (final (id, title) in const [('e1', '가호'), ('e2', '싯다르타')]) id: Edition(id: id, title: title, authors: const ['작가'], source: 'photo', createdAt: t1, updatedAt: t1),
      },
      books: {
        'b1': MyBook(id: 'b1', editionId: 'e1', status: ReadStatus.want, createdAt: t1, updatedAt: t1),
        'b2': MyBook(id: 'b2', editionId: 'e2', status: ReadStatus.want, createdAt: t2, updatedAt: t2),
      },
      sessions: {
        if (read) 's1': Session(id: 's1', startedAt: t1, endedAt: t1, durationMs: 600000, createdAt: t1, updatedAt: t1, myBookId: 'b2'),
      },
    );

/// 기기 키 · 값 저장(sqflite) 대신 빈 결과(안내 상태를 적는 쓰기는 버린다)
void fakeDb() {
  databaseFactory = databaseFactorySqflitePlugin;
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => Directory.systemTemp.path);
  m.setMockMethodCallHandler(const MethodChannel('com.tekartik.sqflite'), (c) async {
    final sql = ((c.arguments as Map?)?['sql'] as String?) ?? '';
    return switch (c.method) {
      'openDatabase' => 1,
      'query' => sql.contains('user_version') ? {'columns': ['user_version'], 'rows': [[10]]} : {'columns': <String>[], 'rows': <List<Object?>>[]},
      _ => null,
    };
  });
}

void main() {
  setUp(fakeDb);
  tearDown(() => Onboarding.instance.reset(loaded: false));

  group('꽂기 시트', () {
    test('들고 온 책(lead)은 책장에 없으면 맨 앞(최근 넣은 책보다 앞)', () {
      final items = placeItems(lib(), const ['b1', 'b2'], (_) => false, lead: 'b1');
      expect([for (final i in items) i.id], ['b1', 'b2']);
      expect([for (final i in placeItems(lib(), const ['b1', 'b2'], (_) => false)) i.id], ['b2', 'b1'], reason: 'lead가 없으면 최근 넣은 책부터');
    });

    Future<({List<String> events, GlobalKey key})> pumpSheet(WidgetTester t) async {
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      final events = <String>[];
      final key = GlobalKey();
      final l = lib();
      await t.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(360, 800)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: PlaceSheet(
                lib: l,
                items: placeItems(l, const ['b1', 'b2'], (_) => false, lead: 'b1'),
                hidden: false,
                onDragStart: (id, g, ui.Image img, s) {
                  events.add('start:$id');
                  img.dispose();
                },
                onDragMove: (_) {},
                onDragEnd: () => events.add('end'),
                onDragCancel: () => events.add('cancel'),
                onList: () => events.add('list'),
                onClose: () => events.add('close'),
                onPlace: (id) => events.add('place:$id'),
                spot: (id: 'b1', key: key),
              ),
            ),
          ),
        ),
      ));
      await t.pump(const Duration(milliseconds: 300));
      return (events: events, key: key);
    }

    testWidgets('표지를 한 번 누르면 꽂기(끌기 · 들기는 일어나지 않는다)', (t) async {
      final r = await pumpSheet(t);
      await t.tap(find.bySemanticsLabel('가호, 눌러서 꽂거나 위로 끌어 책장에 꽂기'));
      await t.pump(const Duration(milliseconds: 600));
      expect(r.events, ['place:b1']);
    });

    testWidgets('끌면 들기만 하고 누르기로 처리되지 않는다(두 번 꽂히지 않게)', (t) async {
      final r = await pumpSheet(t);
      await t.drag(find.bySemanticsLabel('가호, 눌러서 꽂거나 위로 끌어 책장에 꽂기'), const Offset(0, -200));
      await t.pump(const Duration(milliseconds: 600));
      expect(r.events, ['start:b1', 'end']);
      r.events.clear();
      // 꾹 눌러 들고 놓아도 누르기는 없다
      await t.longPress(find.bySemanticsLabel('싯다르타, 눌러서 꽂거나 위로 끌어 책장에 꽂기'));
      await t.pump(const Duration(milliseconds: 600));
      expect(r.events, ['start:b2', 'end']);
    });

    testWidgets('들고 온 책 표지에 열쇠를 단다(안내 겹이 그 자리를 재어 비운다)', (t) async {
      final r = await pumpSheet(t);
      final box = r.key.currentContext!.findRenderObject()! as RenderBox;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      final cover = t.getRect(find.descendant(of: find.bySemanticsLabel('가호, 눌러서 꽂거나 위로 끌어 책장에 꽂기'), matching: find.byType(RepaintBoundary)).first);
      expect(rect.left, closeTo(cover.left, 0.5));
      expect(rect.width, closeTo(cover.width, 0.5));
      expect(rect.left, closeTo(Space.page, 0.5), reason: '맨 앞(왼쪽 끝) 표지');
    });
  });

  group('안내 겹 자리', () {
    const screen = Size(360, 800);
    const cover = Rect.fromLTWH(24, 640, 68, 100);
    const text = Size(190, 52);

    test('글은 표지보다 위, 시트 위 끝보다 위, 선반 판 띠와 겹치지 않고 그 위 벽에', () {
      final bands = [(top: 248.0, bottom: 276.0), (top: 425.0, bottom: 452.0), (top: 600.0, bottom: 630.0)];
      final l = coachLayout(screen: screen, target: cover, text: text, top: 80, floor: 562, blocked: bands);
      expect(l.text.bottom, lessThanOrEqualTo(562));
      expect(l.text.bottom, lessThan(cover.top));
      for (final b in bands) {
        expect(l.text.bottom <= b.top || l.text.top >= b.bottom, isTrue, reason: '판 띠 $b와 겹침 ${l.text}');
      }
      // 표지에 가장 가까운 벽(셋째 줄 벽 452~562)
      expect(l.text.top, greaterThanOrEqualTo(452));
      // 표지 오른쪽으로 비켜 화면 안
      expect(l.text.left, greaterThan(cover.right));
      expect(l.text.right, lessThanOrEqualTo(screen.width - Space.page));
      // 화살표: 글 아래에서 표지 오른쪽 위 모서리 바로 바깥으로
      expect(l.from.dy, greaterThan(l.text.bottom));
      expect((l.to - Offset(cover.right, cover.top)).distance, lessThan(Space.l));
    });

    test('작은 화면: 판 사이가 좁으면 그중 넓은 벽 가운데(시트 · 표지는 가리지 않는다)', () {
      final bands = [(top: 300.0, bottom: 330.0), (top: 380.0, bottom: 410.0)];
      final l = coachLayout(screen: const Size(320, 600), target: const Rect.fromLTWH(24, 470, 68, 100), text: const Size(180, 52), top: 70, floor: 420, blocked: bands);
      expect(l.text.bottom, lessThanOrEqualTo(420));
      for (final b in bands) {
        expect(l.text.bottom <= b.top || l.text.top >= b.bottom, isTrue);
      }
      expect(l.text.right, lessThanOrEqualTo(320 - Space.page));
    });

    testWidgets('흰 글 두 줄, 누르기는 아래로 지나간다', (t) async {
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      var taps = 0;
      await t.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: screen),
          child: Stack(children: [
            Positioned.fill(child: GestureDetector(onTap: () => taps++, child: const ColoredBox(color: Colors.white))),
            const Positioned.fill(child: FirstBookCoach(target: cover, top: 80, floor: 562)),
          ]),
        ),
      ));
      final txt = find.text(firstBookCoachText);
      expect(txt, findsOneWidget);
      expect(t.widget<Text>(txt).style?.color, AppColors.white);
      await t.tapAt(const Offset(180, 300));
      await t.pump(const Duration(milliseconds: 500));
      await t.tapAt(cover.center);
      await t.pump(const Duration(milliseconds: 500));
      expect(taps, 2);
    });
  });

  group('안내 상태', () {
    test('첫 책을 꽂으면 그 책으로 꾸미기 → 첫 갈피 → 책 빼기 차례, 다 하면 다시 안내하지 않는다', () {
      final o = Onboarding.instance..reset(active: true);
      expect(o.active, isTrue);
      expect(o.nextBook, isNull);
      o.finish('b1');
      expect(o.active, isFalse);
      expect((o.decoBook, o.markBook, o.takeBook), ('b1', null, null));
      // 이미 넘어갔으면 그대로
      o.finish('b2');
      expect(o.nextBook, 'b1');
      // 제 차례가 아닌 것은 건너뛰지 않는다
      o.finishTake();
      expect(o.decoBook, 'b1');
      o.finishDeco();
      expect((o.decoBook, o.markBook, o.takeBook), (null, 'b1', null));
      o.finishMark();
      expect((o.decoBook, o.markBook, o.takeBook), (null, null, 'b1'));
      o.finishTake();
      expect(o.nextBook, isNull);
      expect(o.active, isFalse);
    });

    test('시작 겹: 빈 책장이면 켜지고, 다음에 할게요면 단추만 남고, 첫 책을 꽂으면 없다', () {
      final o = Onboarding.instance..reset(active: true);
      expect(o.start, isTrue);
      o.startLater();
      expect((o.start, o.active), (false, true));
      o.reset(active: true);
      o.finish('b1');
      expect(o.start, isFalse);
      // 책이 있던 서재 · 아직 읽지 않은 서재
      expect((o..reset()).start, isFalse);
      expect((o..reset(loaded: false, active: true)).start, isFalse);
      // 다음 계정은 처음부터
      o
        ..reset(active: true, later: true)
        ..forget()
        ..reset(active: true);
      expect(o.start, isTrue);
    });

    test('그 책이 없어지면 남은 차례도 없다. 첫 책을 아직 안 꽂았으면 그대로', () {
      for (final o in [Onboarding.instance..reset(firstBookId: 'b1', deco: true), Onboarding.instance..reset(firstBookId: 'b1', take: true)]) {
        o.stop();
        expect(o.nextBook, isNull);
      }
      final o = Onboarding.instance..reset(active: true);
      o.stop();
      expect(o.active, isTrue);
    });

    test('다른 길로 여러 권이 생겨 끝나면 다음 차례도 없다', () {
      final o = Onboarding.instance..reset(active: true);
      o.finish();
      expect(o.active, isFalse);
      expect(o.nextBook, isNull);
    });
  });

  group('시작 겹', () {
    final bands = [(top: 248.0, bottom: 276.0), (top: 425.0, bottom: 452.0), (top: 600.0, bottom: 630.0)];

    for (final (name, screen, scale) in const [('보통 화면', Size(360, 800), 1.0), ('작은 화면', Size(320, 568), 1.0), ('큰 글자', Size(360, 800), 2.0)]) {
      testWidgets('$name: 화면 전체를 덮고 단추 둘만 받는다. 글은 단추 위', (t) async {
        t.view.physicalSize = screen * 3;
        t.view.devicePixelRatio = 3;
        addTearDown(t.view.reset);
        var below = 0, start = 0, skip = 0;
        await t.pumpWidget(MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: screen, textScaler: TextScaler.linear(scale)),
            child: Stack(children: [
              Positioned.fill(child: GestureDetector(onTap: () => below++, child: const ColoredBox(color: Colors.white))),
              Positioned.fill(child: FirstStartCoach(top: 80, bottom: 24, blocked: bands, onStart: () => start++, onSkip: () => skip++)),
            ]),
          ),
        ));
        expect(t.takeException(), isNull);
        final scrim = find.byWidgetPredicate((w) => w is ColoredBox && w.color == AppColors.coachScrim);
        expect(t.getSize(scrim), screen);
        final text = t.getRect(find.text(firstStartCoachText)), btn = t.getRect(find.text('첫 책 꽂기'));
        expect(t.widget<Text>(find.text(firstStartCoachText)).style?.color, AppColors.white);
        expect(text.bottom, lessThan(btn.top));
        expect(t.getRect(find.text('다음에 할게요')).bottom, lessThanOrEqualTo(screen.height - 24));
        await t.tapAt(const Offset(40, 120));
        await t.pump(const Duration(milliseconds: 500));
        expect((below, start, skip), (0, 0, 0));
        await t.tap(find.text('첫 책 꽂기'));
        await t.pump(const Duration(milliseconds: 500));
        await t.tap(find.text('다음에 할게요'));
        await t.pump(const Duration(milliseconds: 500));
        expect((below, start, skip), (0, 1, 1));
      });
    }

    testWidgets('글은 선반 판과 겹치지 않는다', (t) async {
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: FirstStartCoach(top: 80, bottom: 24, blocked: bands, onStart: () {}, onSkip: () {})));
      final text = t.getRect(find.text(firstStartCoachText));
      for (final b in bands) {
        expect(text.bottom <= b.top || text.top >= b.bottom, isTrue, reason: '판 띠 $b와 겹침 $text');
      }
    });
  });

  group('책 빼기 안내 겹', () {
    const screen = Size(360, 800);
    const zone = Offset(180, 732);
    final bands = [(top: 248.0, bottom: 276.0), (top: 425.0, bottom: 452.0), (top: 600.0, bottom: 630.0)];

    for (final (name, book) in const [
      ('왼쪽 첫 줄', Rect.fromLTWH(24, 120, 30, 128)),
      ('오른쪽 첫 줄', Rect.fromLTWH(300, 120, 30, 128)),
      ('가운데 둘째 줄', Rect.fromLTWH(165, 300, 30, 125)),
      ('왼쪽 맨 아래 줄', Rect.fromLTWH(24, 470, 30, 130)),
    ]) {
      test('$name 책: 글 · 단추가 화면 안, 책 · 선반 판 · X와 겹치지 않고 곡선은 책 아래에서 X 바깥까지', () {
        final l = takeCoachLayout(screen: screen, target: book, zone: zone, content: const Size(150, 112), top: 80, blocked: bands);
        expect(l.box.left, greaterThanOrEqualTo(Space.page));
        expect(l.box.right, lessThanOrEqualTo(screen.width - Space.page));
        expect(l.box.overlaps(book), isFalse, reason: '${l.box}');
        expect(l.box.bottom, lessThan(zone.dy - Space.hit));
        expect(l.box.top, greaterThanOrEqualTo(80));
        for (final b in bands) {
          expect(l.box.bottom <= b.top || l.box.top >= b.bottom, isTrue, reason: '판 띠 $b와 겹침 ${l.box}');
        }
        expect(l.from.dy, greaterThan(book.bottom));
        expect((l.to - zone).distance, closeTo(Space.hit, 0.01));
      });
    }

    testWidgets('두 줄 글 · 다음에 할게요. 단추만 누르기를 받고 나머지는 아래 책장으로 지나간다', (t) async {
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      var below = 0, skipped = 0;
      const book = Rect.fromLTWH(24, 120, 30, 128);
      await t.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: screen),
          child: Stack(children: [
            Positioned.fill(child: GestureDetector(onTap: () => below++, child: const ColoredBox(color: Colors.white))),
            Positioned.fill(child: FirstTakeCoach(target: book, top: 80, blocked: bands, onSkip: () => skipped++)),
          ]),
        ),
      ));
      expect(find.text(firstTakeCoachText), findsOneWidget);
      // 흰 점은 되풀이해 움직인다(pumpAndSettle을 쓰지 않는다)
      await t.pump(const Duration(milliseconds: 1200));
      expect(t.takeException(), isNull);
      await t.tapAt(book.center);
      await t.pump(const Duration(milliseconds: 500));
      expect((below, skipped), (1, 0));
      await t.tap(find.text('다음에 할게요'));
      await t.pump(const Duration(milliseconds: 500));
      expect((below, skipped), (1, 1));
    });
  });

  group('꾸미기 시트', () {
    testWidgets('꾸며 보기는 참, 다음에 할게요는 건너뛰기', (t) async {
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      final got = <bool?>[];
      await t.pumpWidget(MaterialApp(
        home: Builder(builder: (c) => Scaffold(body: Center(child: TextButton(onPressed: () async => got.add(await showFirstDecoSheet(c)), child: const Text('열기'))))),
      ));
      for (final label in ['꾸며 보기', '다음에 할게요']) {
        await t.tap(find.text('열기'));
        await t.pumpAndSettle();
        expect(find.text('책을 꾸며 볼까요'), findsOneWidget);
        await t.tap(find.text(label));
        await t.pumpAndSettle();
      }
      expect(got, [true, null]);
    });
  });

  group('첫 갈피 시트', () {
    Future<List<FirstMarkPick?>> pump(WidgetTester t) async {
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      final got = <FirstMarkPick?>[];
      await t.pumpWidget(MaterialApp(
        home: Builder(builder: (c) => Scaffold(body: Center(child: TextButton(onPressed: () async => got.add(await showFirstMarkSheet(c, title: '가호')), child: const Text('열기'))))),
      ));
      await t.tap(find.text('열기'));
      await t.pumpAndSettle();
      return got;
    }

    testWidgets('예시 한 줄 셋 · 직접 쓰기 · 다음에 할게요. 한 줄을 누르면 그 글로 끝', (t) async {
      final got = await pump(t);
      expect(find.text('첫 갈피를 꽂아 볼까요'), findsOneWidget);
      expect(find.text('‘가호’에 꽂아 둘 한 줄을 눌러 보세요.'), findsOneWidget);
      for (final line in firstMarkLines) {
        expect(find.text(line), findsOneWidget);
      }
      expect(find.text('직접 쓰기'), findsOneWidget);
      expect(find.text('다음에 할게요'), findsOneWidget);
      await t.tap(find.text(firstMarkLines.first));
      await t.pumpAndSettle();
      expect(got.single?.line, firstMarkLines.first);
      expect(got.single?.write, isFalse);
    });

    testWidgets('직접 쓰기는 쓰기로, 다음에 할게요는 아무것도 꽂지 않는다', (t) async {
      final got = await pump(t);
      await t.tap(find.text('직접 쓰기'));
      await t.pumpAndSettle();
      expect(got.single?.write, isTrue);
      expect(got.single?.line, isNull);
      await t.tap(find.text('열기'));
      await t.pumpAndSettle();
      await t.tap(find.text('다음에 할게요'));
      await t.pumpAndSettle();
      expect(got.last, isNull);
    });
  });

  testWidgets('읽기 탭에는 따로 첫 안내가 없고, 첫 책이 바로 큰 카드로 있다(2026-12-23 사용자 \'온보딩 때 책 추가하면 바로 맨 위에 크게\')', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    Onboarding.instance.reset(firstBookId: 'b1', mark: true);
    LibraryModel.instance.useForTest(lib());
    MiniTimerPlace.instance.setTab('/read');
    // 읽기 목록은 기기 값(진행 중 독서 · 설정)을 불러온다. 가짜 시계 안에서 처음 불러오면 sqflite가 잠금을 기다리며
    // 10초 타이머를 남겨 시험이 끝날 때 'Timer is still pending'으로 실패한다(앞 시험이 DB를 이미 열어 둔 뒤에만 그렇다).
    // 실제 시계에서 먼저 끝까지 불러 두면 화면은 끝난 결과를 받는다
    await t.runAsync(() async {
      await ReadingStore.instance.load();
      await SettingsStore.instance.load();
    });
    await t.pumpWidget(const MediaQuery(data: MediaQueryData(size: Size(360, 800)), child: MaterialApp(home: Scaffold(body: ReadList()))));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('방금 꽂은 책으로 읽기를 시작해 보세요'), findsNothing);
    expect(find.widgetWithText(Btn, '읽기 시작'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('책 정보\$')), findsOneWidget, reason: '큰 카드 표지');
    expect(find.text('책 없이 읽기'), findsNothing);
  });

  group('독서를 끝낸 알림', () {
    Future<void> pump(WidgetTester t, Library l, FinishDraft d) async {
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      LibraryModel.instance.useForTest(l);
      await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => Scaffold(body: Center(child: TextButton(onPressed: () => showReadSaved(Navigator.of(c), d), child: const Text('끝')))))));
      await t.tap(find.text('끝'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
    }

    testWidgets('오늘 읽은 시간을 모두 더해 한 줄로 알리고, 오른쪽 달력에서 보기는 통계 캘린더의 그날로', (t) async {
      // 시작 · 끝을 지금으로 둔다(30분 전으로 두면 0시 ~ 0시 30분에는 어제 기록이 되어 '오늘' 합이 달라졌다, 2026-12-01 CI)
      final now = DateTime.now().toUtc();
      final at = now.toIso8601String(), end = now.toIso8601String();
      final l = lib();
      final day = today();
      final withToday = Library(editions: l.editions, books: l.books, sessions: {
        's1': Session(id: 's1', startedAt: at, endedAt: end, durationMs: 5 * 60000, createdAt: at, updatedAt: at, myBookId: 'b1'),
        's2': Session(id: 's2', startedAt: at, endedAt: end, durationMs: 7 * 60000, createdAt: at, updatedAt: at, myBookId: 'b2'),
      });
      await pump(t, withToday, FinishDraft(id: 's2', startedAt: at, endedAt: end, durationMs: 7 * 60000, myBookId: 'b2'));
      final text = find.text('오늘 12분 읽었어요'), action = find.text('달력에서 보기');
      expect(text, findsOneWidget);
      expect(action, findsOneWidget);
      // 2026-12-16 사용자 '2줄 말고 한 줄로'(전에는 단추가 글 아래 줄)
      expect((t.getCenter(action).dy - t.getCenter(text).dy).abs(), lessThan(1), reason: '단추는 글과 같은 줄');
      expect(t.getTopLeft(action).dx, greaterThan(t.getTopRight(text).dx));
      // 폭은 다른 토스트처럼 화면 가득(양옆 TabBarStyle.side)
      final box = t.getRect(find.ancestor(of: text, matching: find.byType(DecoratedBox)).first);
      expect(box.width, greaterThan(300));
      AppNav.instance.calendarDay = null;
      await t.tap(action);
      await t.pump();
      expect(AppNav.instance.calendarDay, day);
      expect(AppNav.instance.tab, AppTab.stats);
      AppNav.instance
        ..calendarDay = null
        ..tab = null;
      await t.pump(const Duration(seconds: 6));
    });
  });

  testWidgets('갈피 빈 화면: \'책에서 간직하고 싶은 문장을 남겨 보세요\' 한 줄', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(MediaQuery(data: const MediaQueryData(size: Size(360, 800)), child: MaterialApp(home: Scaffold(body: BookmarkEmpty(onAdd: () {})))));
    await t.pump(const Duration(milliseconds: 300));
    // 한 줄에 드는지는 실제 글꼴이라 에뮬레이터에서 본다(시험 글꼴은 글자마다 정사각형)
    final line = find.text('책에서 간직하고 싶은 문장을 남겨 보세요');
    expect(line, findsOneWidget);
    expect(t.widget<Text>(line).style?.fontSize, AppType.section.fontSize);
    expect(find.text('첫 갈피를 남겨 보세요'), findsNothing);
    expect(find.text('갈피 남기기'), findsOneWidget);
  });
}
