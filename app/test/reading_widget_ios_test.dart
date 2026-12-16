// 읽는 책 위젯: 위젯에서 누른 재생 · 멈춤을 앱이 누른 시각대로 따라 한다(finish_reading widgetToggle, 2026-12-02 · 2026-12-17)
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/reading.dart';
import 'package:chaekjang/store/finish_reading.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/store/reading_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sentence_pick_test.dart' show fakeDb;

const t0 = '2026-12-01T00:00:00.000Z';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final rs = ReadingStore.instance;
  setUp(() async {
    fakeDb();
    LibraryModel.instance
      ..useForTest(Library(
        editions: {'e': Edition(id: 'e', title: '책', authors: const ['저자'], source: 'photo', createdAt: t0, updatedAt: t0)},
        books: {'b1': MyBook(id: 'b1', editionId: 'e', status: ReadStatus.reading, createdAt: t0, updatedAt: t0)},
      ))
      ..writeChanges = (_) async {};
    await rs.discardAll();
  });
  tearDown(() => rs.discardAll());

  test('시작 → 멈춤 → 이어 하기를 누른 시각으로', () async {
    await widgetToggle(book: 'b1', page: 120, at: 1000);
    expect((rs.active!.myBookId, rs.active!.runningSince, rs.active!.startPage, rs.active!.startedAt), ('b1', 1000, 120, isoOf(1000)));
    await widgetToggle(book: 'b1', page: 120, at: 1000 + 5 * 60000);
    expect((rs.active!.runningSince, rs.active!.accumulatedMs), (null, 5 * 60000));
    await widgetToggle(book: 'b1', page: 120, at: 1000 + 20 * 60000);
    expect(rs.active!.runningSince, 1000 + 20 * 60000);
    expect(elapsedMs(rs.active!, 1000 + 30 * 60000), 15 * 60000);
  });

  test('책 없이 시작하면 시작 쪽은 비운다', () async {
    await widgetToggle(page: 120, at: 0);
    expect((rs.active!.myBookId, rs.active!.startPage), (null, null));
  });

  test('위젯에 보이던 상태와 앱이 이미 같으면 뒤집지 않는다(멈춤을 눌렀는데 다시 재던 문제)', () async {
    await widgetToggle(book: 'b1', at: 1000, run: true);
    expect(rs.running, isTrue);
    await widgetToggle(book: 'b1', at: 2000, run: true);
    expect(rs.running, isTrue);
    await widgetToggle(book: 'b1', at: 1000 + 60000, run: false);
    expect(rs.running, isFalse);
    await widgetToggle(book: 'b1', at: 1000 + 120000, run: false);
    expect((rs.running, rs.active!.accumulatedMs), (false, 60000));
  });

  test('날을 넘겨 이어 하면 어제 읽은 시간은 어제 기록으로 남는다', () async {
    final start = DateTime(2026, 12, 10, 22).millisecondsSinceEpoch;
    await widgetToggle(book: 'b1', page: 10, at: start);
    await widgetToggle(book: 'b1', at: start + 20 * 60000);
    await widgetToggle(book: 'b1', at: DateTime(2026, 12, 11, 9).millisecondsSinceEpoch);
    final saved = LibraryModel.instance.lib.sessions.values.single;
    expect((sessionDay(saved), saved.durationMs), ('2026-12-10', 20 * 60000));
    expect((rs.active!.accumulatedMs, rs.running), (0, true));
  });

  test('기기 시계를 뒤로 돌려도 끝난 때가 시작 + 읽은 시간보다 빠르지 않다', () {
    final a = Active(id: 'a', myBookId: 'b1', startedAt: isoOf(10 * 60000), accumulatedMs: 5 * 60000, runningSince: null, lastBeat: 0);
    final d = finishActive(a, 0);
    expect(DateTime.parse(d.endedAt).millisecondsSinceEpoch, 15 * 60000);
  });
}
