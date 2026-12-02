// iOS 읽는 책 위젯: 위젯에서 누른 재생 · 멈춤을 앱이 누른 시각대로 따라 한다(ReadingStore.toggleAt, 2026-12-02)
import 'package:chaekjang/domain/reading.dart';
import 'package:chaekjang/store/reading_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sentence_pick_test.dart' show fakeDb;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(fakeDb);

  test('시작 → 멈춤 → 이어 하기를 누른 시각으로', () async {
    final rs = ReadingStore.instance;
    await rs.discardAll();
    rs.toggleAt('b1', 120, 1000);
    expect((rs.active!.myBookId, rs.active!.runningSince, rs.active!.startPage, rs.active!.startedAt), ('b1', 1000, 120, isoOf(1000)));
    rs.toggleAt('b1', 120, 1000 + 5 * 60000);
    expect((rs.active!.runningSince, rs.active!.accumulatedMs), (null, 5 * 60000));
    rs.toggleAt('b1', 120, 1000 + 20 * 60000);
    expect(rs.active!.runningSince, 1000 + 20 * 60000);
    expect(elapsedMs(rs.active!, 1000 + 30 * 60000), 15 * 60000);
    await rs.discardAll();
  });

  test('책 없이 시작하면 시작 쪽은 비운다', () async {
    final rs = ReadingStore.instance;
    await rs.discardAll();
    rs.toggleAt(null, 120, 0);
    expect((rs.active!.myBookId, rs.active!.startPage), (null, null));
    await rs.discardAll();
  });
}
