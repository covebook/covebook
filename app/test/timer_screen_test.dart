// 타이머 화면(2026-12-16 사용자 시안): 책 표지 + 무음이 기본, 옆으로 넘기면 비 오는 창가 · 벽난로와 그 소리, 스피커로 켜고 끄기,
// 배경을 누르면 영상 멈춤(2026-12-13), 표지를 누르면 책 바꾸기, 갈피는 아래에서 올라오는 시트
import 'dart:io';

import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/reading.dart';
import 'package:chaekjang/features/bookmark/new_bookmark_screen.dart';
import 'package:chaekjang/features/reading/reading_screen.dart';
import 'package:chaekjang/features/reading/timer_backdrop.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/store/reading_store.dart';
import 'package:chaekjang/store/settings_store.dart';
import 'package:chaekjang/store/timer_scene.dart';
import 'package:chaekjang/ui/feedback.dart' show showToast;
import 'package:chaekjang/ui/kit.dart' show showSheet;
import 'package:chaekjang/ui/theme.dart' show AppColors;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

const t1 = '2026-11-16T01:00:00.000Z';

/// 보이는 쪽 영상이 도는가
bool playing(WidgetTester t) => t.widgetList<SceneVideo>(find.byType(SceneVideo)).any((v) => v.play);

/// 멈춘 독서로 시작한다(재는 중이면 소리 플레이어를 부른다: 시험에는 없다)
void begin({bool running = false, int ms = 1350000, String? book = 'bk1'}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  ReadingStore.instance.active = Active(id: 'ss1', myBookId: book, startedAt: isoOf(now - ms), accumulatedMs: ms, runningSince: running ? now : null, lastBeat: now, startPage: null);
  SettingsStore.instance.set({'timerScene': null, 'scene': 'rain', 'reduceMotion': 'off'});
}

Future<void> open(WidgetTester t, {Size size = const Size(390, 844), double text = 1}) async {
  t.view.physicalSize = size * 3;
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)), child: child!),
    home: const ReadingScreen(),
  ));
  await t.pump();
}

/// 설정 · 진행 중 독서는 화면이 기다리지 않고 저장한다. 시험이 끝나기 전에 그 저장을 마저 보낸다: 남아 있으면 sqflite의 '오래 잠겨 있다'
/// 경고 타이머(10초)가 함께 남아, Flutter 3.50부터 '시험 끝난 뒤 타이머가 남았다'로 모두 실패했다(2026-12-17 범수)
void screenTest(String name, Future<void> Function(WidgetTester t) body) => testWidgets(name, (t) async {
      await body(t);
      for (var i = 0; i < 3; i++) {
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pump();
      }
    });

void main() {
  setUp(() async {
    databaseFactory = databaseFactorySqflitePlugin;
    final msg = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    msg.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => Directory.systemTemp.path);
    msg.setMockMethodCallHandler(const MethodChannel('com.tekartik.sqflite'), (c) async {
      final sql = ((c.arguments as Map?)?['sql'] as String?) ?? '';
      return switch (c.method) {
        'openDatabase' => 1,
        'query' => sql.contains('user_version') || sql.contains('journal') ? {'columns': ['user_version'], 'rows': [[10]]} : {'columns': <String>[], 'rows': <List<Object?>>[]},
        _ => null,
      };
    });
    await SettingsStore.instance.load();
    final m = LibraryModel.instance;
    m.lib = Library(
      editions: {
        'ed1': Edition(id: 'ed1', title: '소년이 온다', authors: const ['한강'], source: 'photo', pageCount: 216, createdAt: t1, updatedAt: t1),
        'ed2': Edition(id: 'ed2', title: '아주 긴 제목을 가진 책은 두 줄까지 보이고 그 뒤는 줄임표로 줄어들어야 한다 그리고 더 길다', authors: const ['이름이 아주 긴 지은이', '둘째 지은이'], source: 'photo', createdAt: t1, updatedAt: t1),
      },
      books: {
        'bk1': MyBook(id: 'bk1', editionId: 'ed1', status: ReadStatus.reading, createdAt: t1, updatedAt: t1),
        'bk2': MyBook(id: 'bk2', editionId: 'ed2', status: ReadStatus.reading, createdAt: t1, updatedAt: t1),
      },
    );
    m.loaded = true;
  });
  tearDown(() => ReadingStore.instance.active = null);

  screenTest('처음에는 책 표지 배경과 무음, 시간은 시 · 분 · 초', (t) async {
    begin();
    await open(t);
    expect(find.byType(CoverBackdrop), findsOneWidget);
    expect(playing(t), isFalse);
    expect(find.text('00:22:30'), findsOneWidget);
    expect(find.text('소년이 온다'), findsWidgets);
    expect(find.bySemanticsLabel('소리 꺼짐, 눌러서 창가의 빗소리 켜기'), findsOneWidget);
    expect(find.bySemanticsLabel('배경 멈추기'), findsNothing);
  });

  screenTest('시트가 떠 있는 사이 밖에서 독서가 끝나면(전화) 시트는 두고, 시트가 닫힐 때 타이머 화면도 닫힌다', (t) async {
    begin();
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('시작한 화면')));
    nav.currentState!.push(readingSceneRoute());
    await t.pumpAndSettle();
    nav.currentState!.push(DialogRoute<void>(context: nav.currentContext!, builder: (_) => const Center(child: Text('적던 갈피'))));
    await t.pumpAndSettle();

    ReadingStore.instance.active = null;
    closeReadingScene(nav.currentState!);
    await t.pumpAndSettle();
    expect(find.text('적던 갈피'), findsOneWidget);
    expect(find.byType(ReadingScreen), findsOneWidget);

    nav.currentState!.pop();
    await t.pumpAndSettle();
    expect(find.byType(ReadingScreen), findsNothing);
    expect(find.text('시작한 화면'), findsOneWidget);
  });

  screenTest('책을 고르는 사이에 전화로 독서가 끝나면 고른 책으로 새로 읽고, 고르지 않으면 닫힌다', (t) async {
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('시작한 화면')));
    for (final pick in [true, false]) {
      begin();
      nav.currentState!.push(readingSceneRoute());
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel(RegExp('^책 바꾸기, 소년이 온다')));
      await t.pumpAndSettle();
      ReadingStore.instance.active = null;
      closeReadingScene(nav.currentState!);
      await t.pumpAndSettle();
      expect(find.text('책 고르기'), findsOneWidget);
      if (pick) {
        await t.tap(find.textContaining('아주 긴 제목을 가진 책은').last);
      } else {
        nav.currentState!.pop();
      }
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 500)); // 재는 중이면 끝없이 도는 것이 있어 pumpAndSettle 대신
      }
      expect(ReadingStore.instance.active?.myBookId, pick ? 'bk2' : null);
      expect(find.byType(ReadingScreen), pick ? findsOneWidget : findsNothing);
      if (pick) {
        ReadingStore.instance.finish(); // 시계(주기 타이머)를 멈춘다
        ReadingStore.instance.pending = null;
        closeReadingScene(nav.currentState!);
        await t.pumpAndSettle();
      }
    }
  });

  screenTest('알림은 단추 아래 맨 밑에 뜬다(제목과 시간 사이에 끼었다, 2026-12-17)', (t) async {
    for (final size in const [Size(360, 800), Size(390, 844), Size(412, 915)]) {
      begin();
      await open(t, size: size);
      showToast(t.element(find.byType(ReadingScreen)), '쓰던 글을 임시 저장했어요.', action: '지우기', onAction: () {});
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      final toast = t.getRect(find.byWidgetPredicate((w) => w is DecoratedBox && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).color == AppColors.toast));
      expect(toast.bottom, closeTo(size.height - 8, 0.5), reason: '$size');
      for (final label in ['이어서 읽기', '갈피 추가']) {
        expect(toast.top, greaterThanOrEqualTo(t.getRect(find.bySemanticsLabel(label)).bottom), reason: '$size $label');
      }
      for (var i = 0; i < 60; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }
  });

  screenTest('갈피를 남긴 알림은 시계와 단추를 덮지 않는다(큰 글씨 · 작은 화면, 2026-12-17 QA 영숙 F5)', (t) async {
    for (final text in [1.0, 1.5, 2.0]) {
      begin();
      t.view.physicalSize = const Size(360, 640) * 2;
      t.view.devicePixelRatio = 2;
      t.view.viewPadding = const FakeViewPadding(top: 48, bottom: 48);
      t.view.padding = const FakeViewPadding(top: 48, bottom: 48);
      addTearDown(t.view.reset);
      final nav = GlobalKey<NavigatorState>();
      await t.pumpWidget(MaterialApp(
        key: ValueKey(text),
        navigatorKey: nav,
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)), child: child!),
        home: const Text('시작한 화면'),
      ));
      nav.currentState!.push(readingSceneRoute());
      await t.pumpAndSettle();
      final scene = t.element(find.byType(ReadingScreen));
      showSheet<String>(scene, title: '갈피 남기기', builder: (_) => const Text('적던 갈피')).then((_) => showToast(scene, '갈피를 남겼어요.'));
      await t.pumpAndSettle();
      nav.currentState!.pop('id');
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 300));
      final toast = t.getRect(find.byWidgetPredicate((w) => w is DecoratedBox && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).color == AppColors.toast));
      expect(toast.bottom, lessThan(t.getRect(find.text('00:22:30')).top), reason: '글자 $text배');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }
  });

  screenTest('타이머 화면이 맨 위일 때 밖에서 끝나면 그 화면만 닫힌다', (t) async {
    begin();
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('첫 화면')));
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Text('책 정보')));
    nav.currentState!.push(readingSceneRoute());
    await t.pumpAndSettle();
    ReadingStore.instance.active = null;
    closeReadingScene(nav.currentState!);
    await t.pumpAndSettle();
    expect(find.byType(ReadingScreen), findsNothing);
    expect(find.text('책 정보'), findsOneWidget);
  });

  screenTest('스피커를 누르면 마지막으로 쓴 소리 배경으로 넘어가고, 다시 누르면 배경은 두고 소리만 끈다', (t) async {
    begin();
    await open(t);
    await t.tap(find.bySemanticsLabel('소리 꺼짐, 눌러서 창가의 빗소리 켜기'));
    await t.pumpAndSettle();
    expect(timerScene, (page: 'rain', muted: false));
    expect(find.byType(SceneBackdrop), findsOneWidget);
    expect(playing(t), isTrue);

    await t.tap(find.bySemanticsLabel('창가의 빗소리 켜짐, 눌러서 소리 끄기'));
    await t.pumpAndSettle();
    expect(timerScene, (page: 'rain', muted: true));
    expect(find.byType(SceneBackdrop), findsOneWidget);
    expect(find.bySemanticsLabel('소리 꺼짐, 눌러서 창가의 빗소리 켜기'), findsOneWidget);
  });

  screenTest('손으로 넘기면 배경과 소리가 같이 바뀌고(표지 위에서 밀어도), 마지막으로 쓴 배경을 기억한다', (t) async {
    begin();
    await open(t);
    await t.fling(find.text('00:22:30'), const Offset(-300, 0), 1200);
    await t.pumpAndSettle();
    expect(timerScene.page, 'rain');
    await t.fling(find.bySemanticsLabel('책 바꾸기, 소년이 온다'), const Offset(-300, 0), 1200);
    await t.pumpAndSettle();
    expect(timerScene, (page: 'fire', muted: false));
    expect(SettingsStore.instance.scene, 'fire');

    // 책 표지로 돌아오면 무음(지나온 비 오는 창가는 쓴 것으로 치지 않는다), 거기서 스피커를 누르면 마지막으로 쓴 벽난로로
    await t.fling(find.text('00:22:30'), const Offset(300, 0), 1200);
    await t.pumpAndSettle();
    await t.fling(find.text('00:22:30'), const Offset(300, 0), 1200);
    await t.pumpAndSettle();
    expect(timerScene.page, coverPage);
    await t.tap(find.bySemanticsLabel('소리 꺼짐, 눌러서 벽난로 켜기'));
    await t.pumpAndSettle();
    expect(timerScene, (page: 'fire', muted: false));
  });

  screenTest('새 독서는 다시 책 표지 · 무음, 책을 바꿔 이어 재면 보던 배경 그대로', (t) async {
    begin();
    showTimerPage('fire');
    expect(timerScene.page, 'fire');
    final a = ReadingStore.instance.active!;
    ReadingStore.instance.active = Active(id: 'ss2', myBookId: 'bk2', startedAt: a.startedAt, accumulatedMs: 0, runningSince: null, lastBeat: a.lastBeat, startPage: null);
    expect(timerScene, (page: coverPage, muted: false));
    expect(soundWantedFor('ss2'), isFalse);
    carryTimerScene('ss1');
    expect(timerScene, (page: 'fire', muted: false));
    expect(soundWantedFor('ss2'), isTrue);
  });

  screenTest('위젯의 스피커: 빗소리 → 벽난로 → 꺼짐으로 돌고, 열려 있는 타이머 화면 배경도 따라 바뀐다', (t) async {
    begin();
    await open(t);
    expect(timerSoundNow, isNull);
    setTimerSound(null); // 책 표지는 끌 소리가 없다
    expect(timerScene, (page: coverPage, muted: false));
    setTimerSound('rain');
    await t.pumpAndSettle();
    expect(timerScene, (page: 'rain', muted: false));
    expect(find.bySemanticsLabel('창가의 빗소리 켜짐, 눌러서 소리 끄기'), findsOneWidget);
    setTimerSound('fire');
    await t.pumpAndSettle();
    expect((timerScene, timerSoundNow), ((page: 'fire', muted: false), 'fire'));
    expect(find.bySemanticsLabel('벽난로 켜짐, 눌러서 소리 끄기'), findsOneWidget);
    setTimerSound(null);
    await t.pumpAndSettle();
    expect((timerScene, timerSoundNow), ((page: 'fire', muted: true), null));
    expect(find.bySemanticsLabel('소리 꺼짐, 눌러서 벽난로 켜기'), findsOneWidget);
    // 꺼짐 다음은 마지막으로 쓴 소리가 아니라 다시 빗소리, 모르는 소리는 무시
    setTimerSound('wave');
    expect(timerSoundNow, isNull);
    setTimerSound('rain');
    await t.pumpAndSettle();
    expect(timerSoundNow, 'rain');
  });

  screenTest('소리 배경을 누르면 영상이 멈추고 다시 누르면 움직인다. 단추를 누르는 것은 배경 멈추기가 아니다', (t) async {
    begin();
    showTimerPage('rain');
    await open(t);
    expect(playing(t), isTrue);
    await t.tapAt(const Offset(30, 500));
    await t.pump();
    expect(playing(t), isFalse);
    expect(find.bySemanticsLabel('배경 다시 움직이기'), findsOneWidget);
    await t.tapAt(const Offset(30, 500));
    await t.pump();
    expect(playing(t), isTrue);
    await t.tap(find.bySemanticsLabel('창가의 빗소리 켜짐, 눌러서 소리 끄기'));
    await t.pump();
    expect(playing(t), isTrue);
  });

  screenTest('갈피 추가는 아래에서 올라오는 시트: 타이머는 그대로, 적던 글이 있으면 바깥을 눌러 닫아도 임시 저장한다', (t) async {
    begin();
    await open(t);
    await t.tap(find.bySemanticsLabel('갈피 추가'));
    await t.pumpAndSettle();
    expect(find.byType(NewBookmarkScreen), findsOneWidget);
    expect(find.byType(ReadingScreen), findsOneWidget);
    expect(find.text('갈피 남기기'), findsOneWidget);
    expect(t.getTopLeft(find.text('갈피 남기기')).dy, greaterThan(60));
    await t.enterText(find.byType(TextField).first, '적던 문장');
    await t.pump();
    await t.tapAt(const Offset(200, 20));
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100)); // 알림은 시계로 사라져 pumpAndSettle이면 다 지나간다
    }
    expect(find.text('그만 쓸까요?'), findsNothing);
    expect(find.text('쓰던 글을 임시 저장했어요.'), findsOneWidget);
    expect(find.byType(NewBookmarkScreen), findsNothing);
    expect(find.text('00:22:30'), findsOneWidget);
    await t.pumpAndSettle();
  });

  for (final (name, size, text, book) in [
    ('작은 화면', const Size(320, 568), 1.0, 'bk2'),
    ('낮은 화면 · 큰 글씨', const Size(360, 640), 2.0, 'bk2'),
    ('큰 글씨', const Size(390, 844), 2.0, 'bk1'),
    ('태블릿', const Size(800, 1280), 1.0, 'bk2'),
    ('가로', const Size(844, 390), 1.0, 'bk1'),
    ('책 없이', const Size(390, 844), 1.0, null),
  ]) {
    screenTest('$name: 넘치지 않고 정지 · 스피커 · 갈피가 모두 있다', (t) async {
      begin(book: book);
      await open(t, size: size, text: text);
      expect(t.takeException(), isNull);
      for (final label in ['이어서 읽기', '갈피 추가']) {
        expect(find.bySemanticsLabel(label), findsOneWidget);
      }
      expect(find.textContaining('목표'), findsNothing);
    });
  }
}
