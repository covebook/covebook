// 독서 알림(450): 켤 때만 권한을 묻고, 거절하면 켜지지 않고, 시각을 바꾸면 다시 건다
import 'package:chaekjang/features/settings/reminder_sheet.dart';
import 'package:chaekjang/store/reading_reminder.dart';
import 'package:chaekjang/store/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sentence_pick_test.dart' show fakeDb, settleIo;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final s = SettingsStore.instance;
  var allow = true, broken = false, asked = 0, canceled = 0;
  final at = <DateTime>[];

  setUp(() async {
    fakeDb();
    await s.load();
    s.set({'reminderOn': false, 'reminderTime': defaultReminderTime});
    (allow, broken, asked, canceled) = (true, false, 0, 0);
    at.clear();
    reminderPort = ReminderPort(
      ask: () async {
        asked++;
        return allow;
      },
      schedule: (t) async {
        if (broken) throw StateError('x');
        at.add(t);
      },
      cancel: () async => canceled++,
    );
  });
  tearDown(() => reminderPort = const ReminderPort());

  test('다음 때: 아직이면 오늘, 지났거나 지금이면 내일(달 · 해 넘김)', () {
    expect(nextReminderAt('21:00', DateTime(2026, 12, 31, 20, 59)), DateTime(2026, 12, 31, 21));
    expect(nextReminderAt('21:00', DateTime(2026, 12, 31, 21)), DateTime(2027, 1, 1, 21));
    expect(nextReminderAt('00:05', DateTime(2026, 11, 30, 23)), DateTime(2026, 12, 1, 0, 5));
  });

  test('저장된 시각이 깨졌으면 처음 시각', () {
    s.set({'reminderTime': '99:99'});
    expect(s.reminderTime, defaultReminderTime);
  });

  test('앱을 켤 때: 켜 둔 사람만 다시 걸고 권한은 묻지 않는다. 로그아웃하면 걸린 것만 지운다', () async {
    final now = DateTime(2026, 12, 25, 10);
    await syncReadingReminder(now: now);
    expect((at.length, asked), (0, 0));
    s.set({'reminderOn': true, 'reminderTime': '07:30'});
    await syncReadingReminder(now: now);
    expect(at, [DateTime(2026, 12, 26, 7, 30)]);
    expect(asked, 0);
    await cancelReadingReminder();
    expect((canceled, s.reminderOn), (1, true));
    // 걸지 못해도 앱은 그대로 연다
    broken = true;
    await syncReadingReminder(now: now);
  });

  Future<void> open(WidgetTester t, {double scale = 1}) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
      home: Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () => showReminderSheet(c), child: const Text('열기')))),
    ));
    await t.tap(find.text('열기'));
    await t.pumpAndSettle();
  }

  testWidgets('켜면 시각이 보이고 걸린다, 끄면 지운다(작은 화면 · 큰 글씨)', (t) async {
    await open(t, scale: 1.6);
    expect(reminderRowValue(s), '끔');
    expect(asked, 0); // 열기만 해서는 묻지 않는다
    expect(find.text('알림 시각'), findsNothing);
    await t.tap(find.text('매일 알림'));
    await t.pumpAndSettle();
    expect((asked, at.length, s.reminderOn, reminderRowValue(s)), (1, 1, true, '오후 9:00'));
    expect(find.text('알림 시각'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.text('매일 알림'));
    await t.pumpAndSettle();
    expect((canceled, s.reminderOn), (1, false));
    await settleIo(t); // 설정 저장이 끝나기를 기다린다
  });

  testWidgets('권한을 거절하면 켜지지 않고 켜는 법을 알린다', (t) async {
    allow = false;
    await open(t);
    await t.tap(find.text('매일 알림'));
    await t.pumpAndSettle();
    expect((s.reminderOn, at.length), (false, 0));
    expect(find.text('알림 권한이 꺼져 있어요. 기기 설정에서 켜 주세요.'), findsOneWidget);
  });

  testWidgets('걸지 못하면 켜진 것처럼 보이지 않고 알린다', (t) async {
    broken = true;
    await open(t);
    await t.tap(find.text('매일 알림'));
    await t.pumpAndSettle();
    expect(s.reminderOn, isFalse);
    expect(find.textContaining('알림을 바꾸지 못했어요'), findsOneWidget);
  });
}
