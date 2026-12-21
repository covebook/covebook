// 몇 초만 읽어도 기록한다(2026-12-19 사용자 '장애나는 거 고쳐 기록 안 되는거'). 2026-12-17에 넣은 '1분이 안 되면 기록하지 않기' 때문에
// 짧게 읽고 ■를 누르면 달력에도 기록에도 남지 않아 장애로 보였다(운영에서 그 뒤로 타이머를 연 대부분이 저장되지 않았다)
import 'dart:convert';

import 'package:chaekjang/db/library_write.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/reading.dart';
import 'package:chaekjang/features/reading/reading_screen.dart';
import 'package:chaekjang/store/finish_reading.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/store/reading_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';

import 'all_books_select_toast_test.dart' show fakeDb;

const t1 = '2026-11-01T01:00:00.000Z';

LibraryModel useLib() {
  final m = LibraryModel.instance;
  m.useForTest(Library(
    editions: {'ed1': Edition(id: 'ed1', title: '소년이 온다', authors: const ['한강'], source: 'photo', createdAt: t1, updatedAt: t1)},
    books: {'bk1': MyBook(id: 'bk1', editionId: 'ed1', status: ReadStatus.reading, createdAt: t1, updatedAt: t1)},
  ));
  m.writeChanges = (_) async {};
  addTearDown(() => m.writeChanges = applyLocalChanges);
  return m;
}

Active active(num ms, {required bool running}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return Active(id: 'ss1', myBookId: 'bk1', startedAt: DateTime.now().toUtc().toIso8601String(), accumulatedMs: ms, runningSince: running ? now : null, lastBeat: now);
}

void main() {
  setUpAll(fakeDb);

  test('짧아도 기록한다. 1초가 안 되는 것만 기록할 시간이 없다', () async {
    final m = useLib();
    final at = DateTime.now().toUtc().toIso8601String();
    FinishDraft draft(String id, int ms) => FinishDraft(id: id, startedAt: at, endedAt: at, durationMs: ms, myBookId: 'bk1');
    expect(await saveDraftAsIs(draft('칠초', 7000)), isTrue);
    expect(await saveDraftAsIs(draft('사십이초', 42000)), isTrue);
    expect(await saveDraftAsIs(draft('영점구초', 900)), isFalse);
    expect({for (final s in m.lib.sessions.values) s.id: s.durationMs}, {'칠초': 7000, '사십이초': 42000});
  });

  // 작은 타이머에서 멈춘 채 앱이 꺼진 독서: 전에는 1분이 안 되면 켤 때 조용히 지웠다
  test('7초 읽고 멈춘 채 앱을 다시 켜면 거기까지 기록한다', () async {
    final m = useLib();
    // 가짜 DB는 늘 비어 있다: 멈춘 채 꺼진 저장본만 돌려준다
    final kept = jsonEncode({'version': 2, 'active': active(7000, running: false).toJson(), 'pending': null});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.tekartik.sqflite'), (c) async {
      if (c.method == 'query' && '${c.arguments}'.contains('reading-state:v2')) return {'columns': ['value'], 'rows': [[kept]]};
      return switch (c.method) { 'openDatabase' => 1, 'query' => {'columns': <String>[], 'rows': <List<Object?>>[]}, _ => null };
    });
    addTearDown(fakeDb);
    final rs = ReadingStore.instance;
    await rs.load();
    expect(rs.active?.accumulatedMs, 7000);
    final saved = await settleLeftoverReading();
    expect(saved.single.durationMs, 7000);
    expect(m.lib.sessions['ss1']?.durationMs, 7000);
    expect(rs.active, isNull);
    expect(rs.pending, isNull);
  });

  testWidgets('타이머에서 7초 만에 ■를 눌러도 바로 기록되고, 오늘 읽은 시간을 알린다', (t) async {
    final m = useLib();
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    ReadingStore.instance.active = active(7000, running: true);
    addTearDown(() => ReadingStore.instance.active = null);
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () => openReadingScene(c), child: const Text('열기'))))));
    await t.tap(find.text('열기'));
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    await t.tap(find.bySemanticsLabel('독서 끝내기'));
    for (var i = 0; i < 12; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(m.lib.sessions['ss1']?.durationMs, greaterThanOrEqualTo(7000));
    expect(find.textContaining('읽었어요', findRichText: true), findsWidgets);
    expect(find.textContaining('기록하지 않았어요', findRichText: true), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 8));
  });
}
