// 읽는 중에 전화가 왔을 때(2026-12-17): 받지 않은 벨 · 잠깐 끊김은 이어 가고, 받은 전화와 오래 안 돌아오는 소리는 끊긴 때까지 기록하고 끝낸다
import 'package:chaekjang/app/call_cut.dart';
import 'package:chaekjang/services/call_watch.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final log = <String>[];
  num now = 0;
  CallState? call;
  var id = 'r', running = false;
  late CallCut cut;

  Future<void> go(WidgetTester t, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      now += 1000;
      await t.pump(const Duration(seconds: 1));
    }
  }

  setUp(() {
    log.clear();
    now = 1000000;
    call = CallState.none;
    id = 'r';
    running = false; // 소리가 끊기면 타이머도 함께 멈춘다
    askCallState = () async => call;
    cut = CallCut(end: (at) => log.add('끝 $at'), resume: (_) => log.add('이어'), state: () => (id: id, running: running), now: () => now);
  });

  testWidgets('받지 않은 벨: 벨이 그치면 이어 읽는다', (t) async {
    cut.interrupted('r', now, brief: true);
    await go(t, 40);
    expect(log, isEmpty);
    cut.returned();
    expect(log, ['이어']);
    await go(t, 120);
    expect(log, ['이어'], reason: '더 보지 않는다');
  });

  testWidgets('전화를 받으면 벨이 울린 때까지 기록하고 끝낸다', (t) async {
    cut.interrupted('r', now, brief: true);
    await go(t, 8);
    call = CallState.phone;
    await go(t, 2);
    expect(log, ['끝 1000000']);
    cut.returned(); // 통화가 끝나 소리가 돌아와도 다시 잇지 않는다
    expect(log, ['끝 1000000']);
  });

  testWidgets('소리가 오래 안 돌아오면 끝내고, 통화를 알 길이 없는 아이폰도 시간으로 가린다', (t) async {
    call = null;
    cut.interrupted('r', now, brief: true);
    await go(t, 92);
    expect(log, ['끝 1000000']);
    // 아이폰: 통화하는 동안 앱이 멈춰 있다가 돌아왔다
    log.clear();
    cut.interrupted('r', now, brief: true);
    final at = now;
    now += 5 * 60 * 1000;
    cut.returned();
    expect(log, ['끝 $at']);
  });

  testWidgets('다른 음악 앱이 소리를 가져가면 바로 끝낸다. 손으로 이어 읽거나 이미 끝냈으면 두지 않는다', (t) async {
    cut.interrupted('r', now, brief: false);
    expect(log, ['끝 1000000']);
    log.clear();
    cut.interrupted('r', now, brief: true);
    await go(t, 1);
    running = true; // ▶를 눌렀다
    await go(t, 100);
    expect(log, isEmpty);
    running = false;
    cut.interrupted('r', now, brief: true);
    id = '다음 독서';
    await go(t, 100);
    cut.returned();
    expect(log, isEmpty);
  });

  testWidgets('소리 없이 읽는 중: 벨에는 그대로, 받으면 받은 때까지. 앱 통화(함께 읽기)와 통화하며 시작한 독서는 끊지 않는다', (t) async {
    running = true;
    cut.watchSilent(true);
    await go(t, 12);
    expect(log, isEmpty);
    call = CallState.voip;
    await go(t, 20);
    expect(log, isEmpty);
    call = CallState.phone;
    await go(t, 6);
    expect(log, hasLength(1));
    final at = num.parse(log.single.split(' ').last);
    expect(now - at, lessThanOrEqualTo(11000));
    log.clear();
    cut.watchSilent(false);
    cut.watchSilent(true); // 통화 중에 시작
    await go(t, 30);
    expect(log, isEmpty);
    cut.watchSilent(false);
  });

  testWidgets('알 길이 없는 기기에서는 소리 없는 독서를 더 묻지 않는다', (t) async {
    var asked = 0;
    askCallState = () async {
      asked++;
      return null;
    };
    cut.watchSilent(true);
    await go(t, 30);
    expect(asked, 1);
    expect(log, isEmpty);
  });
}
