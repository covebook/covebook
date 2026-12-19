// 읽는 중 · 멈춰 둔 독서도 통계에 바로 보인다(2026-12-19 사용자 '읽기에서 읽은직후에 바로 달력에 반영이 안 되는데').
// 읽기 탭의 '오늘 N분'과 책 정보의 '지금 읽는 중' 줄은 재는 시간을 더하는데 통계만 저장한 기록을 셌다
import 'package:chaekjang/db/library_write.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/reading.dart';
import 'package:chaekjang/features/stats/session_edit_screen.dart';
import 'package:chaekjang/features/stats/stats_screen.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/store/reading_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const t1 = '2026-11-01T01:00:00.000Z';
const min = 60000;

Library lib({Map<String, Session> sessions = const {}, Map<String, Bookmark> bookmarks = const {}}) => Library(
      editions: {'ed1': Edition(id: 'ed1', title: '소년이 온다', authors: const ['한강'], source: 'photo', pageCount: 216, createdAt: t1, updatedAt: t1)},
      books: {'bk1': MyBook(id: 'bk1', editionId: 'ed1', status: ReadStatus.reading, createdAt: t1, updatedAt: t1)},
      sessions: {...sessions},
      bookmarks: {...bookmarks},
    );

/// 지금부터 [ms]만큼 읽은 독서. 자정 바로 뒤에 시험해도 오늘이 되게 시작 시각은 지금으로 두고 읽은 시간만 쌓는다
Active active(num ms, {required bool running, String? book = 'bk1', DateTime? at}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return Active(id: 'ss1', myBookId: book, startedAt: (at ?? DateTime.now()).toUtc().toIso8601String(), accumulatedMs: ms, runningSince: running ? now : null, lastBeat: now);
}

Finder plainHas(String s) => find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().replaceAll('\u2060', '').contains(s));
Finder todayCell(String tail) => find.bySemanticsLabel(RegExp('^${DateTime.now().day}일, .*$tail'));

void set(Active? a) {
  ReadingStore.instance.active = a;
  // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
  ReadingStore.instance.notifyListeners();
}

Future<void> pumpStats(WidgetTester t, Library l, {bool tab = true, String? book}) async {
  final m = LibraryModel.instance;
  m.useForTest(l);
  m.writeChanges = (_) async {};
  addTearDown(() {
    m.writeChanges = applyLocalChanges;
    ReadingStore.instance.active = null;
  });
  t.view.physicalSize = const Size(1080, 2400);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(home: StatsScreen(tab: tab, initialBook: book)));
  await t.pumpAndSettle();
}

void main() {
  group('재는 독서를 얹은 기록(liveSession)', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    test('재는 중 · 멈춤 모두 지금까지 읽은 시간으로', () {
      for (final running in [true, false]) {
        final s = liveSession(lib(), active(12 * min, running: running), now)!;
        expect(s.durationMs, closeTo(12 * min, 1000), reason: 'running $running');
        expect(s.myBookId, 'bk1');
        expect(sessionDay(s), today());
      }
    });
    test('1분이 안 되면 끝내도 기록하지 않으므로 얹지 않는다. 그동안 갈피를 남겼으면 얹는다', () {
      expect(liveSession(lib(), active(59 * 1000, running: false), now), isNull);
      final withMark = lib(bookmarks: {'bm1': Bookmark(id: 'bm1', myBookId: 'bk1', sessionId: 'ss1', text: '한 줄', createdAt: t1, updatedAt: t1)});
      expect(liveSession(withMark, active(59 * 1000, running: false), now), isNotNull);
    });
    test('재는 독서가 없거나 이미 저장한 기록이면 얹지 않는다, 지운 책이면 책 없이', () {
      expect(liveSession(lib(), null, now), isNull);
      final a = active(5 * min, running: false);
      final saved = addSessionTo(lib(), SessionInput(id: 'ss1', myBookId: 'bk1', startedAt: a.startedAt, endedAt: a.startedAt, durationMs: 5 * min), t1).lib;
      expect(liveSession(saved, a, now), isNull);
      expect(liveSession(lib(), active(5 * min, running: false, book: 'gone'), now)!.myBookId, isNull);
    });
  });

  testWidgets('통계를 켜 둔 채 읽기를 시작 · 멈춤 · 끝내면 달력 오늘 칸과 그날 기록이 바로 바뀐다', (t) async {
    final sem = t.ensureSemantics();
    await pumpStats(t, lib());
    expect(todayCell('기록 없음'), findsOneWidget);

    set(active(12 * min, running: true));
    await t.pump();
    expect(todayCell('소년이 온다, 12분'), findsOneWidget, reason: '재는 중에도 오늘 칸에 책과 시간');
    expect(plainHas('지금 읽는 중'), findsOneWidget);

    set(active(15 * min, running: false));
    await t.pumpAndSettle();
    expect(todayCell('소년이 온다, 15분'), findsOneWidget, reason: '멈춰 두어도 그대로');
    expect(plainHas('일시정지'), findsOneWidget);
    expect(plainHas('지금 읽는 중'), findsNothing);

    // 끝내 저장하면 같은 시간이 기록 줄로(두 번 세지 않는다)
    final a = ReadingStore.instance.active!;
    await LibraryModel.instance.addSession(SessionInput(id: a.id, myBookId: 'bk1', startedAt: a.startedAt, endedAt: a.startedAt, durationMs: 15 * min));
    set(null);
    await t.pumpAndSettle();
    expect(todayCell('소년이 온다, 15분'), findsOneWidget);
    expect(plainHas('일시정지'), findsNothing);
    sem.dispose();
  });

  testWidgets('재는 동안 1분마다 다시 센다', (t) async {
    final sem = t.ensureSemantics();
    await pumpStats(t, lib());
    set(active(59 * 1000 + 900, running: true));
    await t.pump();
    expect(todayCell('기록 없음'), findsOneWidget);
    // 시험 시계는 빨리 감아도 DateTime.now는 실제 시각이라 실제로 조금 기다린다
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await t.pump(const Duration(seconds: 1));
    expect(todayCell('소년이 온다, 1분'), findsOneWidget);
    set(null);
    await t.pumpAndSettle();
    sem.dispose();
  });

  testWidgets('재는 줄을 누르면 기록 수정이 아니다(아직 저장한 기록이 없다). 분석 숫자 · 한 책 독서 기록에도 들어간다', (t) async {
    await pumpStats(t, lib());
    set(active(12 * min, running: false));
    await t.pumpAndSettle();
    await t.tap(find.text('분석'));
    await t.pumpAndSettle();
    expect(find.text('12분'), findsWidgets);
    expect(find.text('1회'), findsWidgets);
    expect(find.byType(SessionEditScreen), findsNothing);

    await t.pumpWidget(const SizedBox());
    await pumpStats(t, lib(), tab: false, book: 'bk1');
    set(active(12 * min, running: false));
    await t.pumpAndSettle();
    expect(plainHas('일시정지'), findsOneWidget);
  });
}
