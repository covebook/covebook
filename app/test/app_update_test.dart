// 업데이트 안내(452 · 453): 스토어에 새 버전이 있을 때만, 버전마다 한 번
import 'package:chaekjang/features/home/update_notice.dart';
import 'package:chaekjang/services/app_update.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Update extends AppUpdate {
  _Update({required super.fetch, required super.current, required super.now});
  String? shown;
  @override
  Future<String?> due() async => version == shown ? null : version;
  @override
  Future<void> markShown(String v) async => shown = v;
}

void main() {
  test('버전 비교: 숫자로 견주고, 같거나 옛것이거나 버전 글이 아니면 새것이 아니다', () {
    expect(isNewer('0.2.10', '0.2.9'), isTrue);
    expect(isNewer('1.0.0', '0.9.9'), isTrue);
    expect(isNewer('0.2.5', '0.2.5'), isFalse);
    // TestFlight · 내부 테스트는 스토어보다 앞선다
    expect(isNewer('0.2.4', '0.2.5'), isFalse);
    expect(isNewer('', '0.2.5'), isFalse);
    expect(isNewer('1038777', '0.2.5'), isFalse);
  });

  var latest = '', asked = 0, now = DateTime(2026, 12, 25);
  _Update make() => _Update(
      fetch: () async {
        asked++;
        if (latest == 'x') throw StateError('끊김');
        return latest;
      },
      current: () async => '0.2.5',
      now: () => now);

  test('여섯 시간에 한 번 묻는다. 실패했거나 서버가 아직 모르면 다음에 다시 묻는다', () async {
    asked = 0;
    final u = make();
    latest = 'x';
    await u.check();
    latest = '';
    await u.check();
    latest = '0.2.6';
    await u.check();
    expect((asked, u.version), (3, '0.2.6'));
    await u.check();
    expect(asked, 3);
    now = now.add(const Duration(hours: 6));
    await u.check();
    expect(asked, 4);
  });

  testWidgets('창은 버전마다 한 번, 닫을 수 있고, 책장을 쓰는 중이면 띄우지 않는다', (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    latest = '0.2.6';
    final u = make();
    late BuildContext c;
    await t.pumpWidget(MaterialApp(
      builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: const TextScaler.linear(1.6)), child: child!),
      home: Builder(builder: (x) {
        c = x;
        return const SizedBox();
      }),
    ));
    expect(await offerUpdate(c, free: () => false, update: u), isFalse);
    expect(u.shown, isNull);
    final done = offerUpdate(c, free: () => true, update: u);
    await t.pumpAndSettle();
    expect(find.text('새 버전이 나왔어요'), findsOneWidget);
    expect(find.textContaining('0.2.6'), findsOneWidget);
    expect(find.text('업데이트'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.text('닫기'));
    await t.pumpAndSettle();
    expect(await done, isTrue);
    expect(await offerUpdate(c, free: () => true, update: u), isFalse);
    expect(find.text('새 버전이 나왔어요'), findsNothing);
  });
}
