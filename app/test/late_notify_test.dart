// 그리는 도중(화면이 사라지는 순간) 저장소에 알려도, 그 뒤의 setState가 새 프레임을 부른다(store/late_notify.dart).
// 2026-12-17 에뮬: 갈피 보기에서 '수정'을 열면 아래 단추 줄이 사라지며 작은 타이머에 알려, 이어 쓰던 글이 화면을 만질 때까지 보이지 않았다
import 'package:chaekjang/store/mini_timer_store.dart';
import 'package:chaekjang/ui/kit.dart' show FooterReport;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('아래 단추 줄이 사라진 바로 뒤에도 바뀐 글이 저절로 그려진다', (t) async {
    late StateSetter swap, change;
    var footer = true, text = '옛 글', heard = 0;
    void hear() => heard++;
    MiniTimerPlace.instance.addListener(hear);
    addTearDown(() => MiniTimerPlace.instance.removeListener(hear));
    await t.pumpWidget(MaterialApp(
      navigatorObservers: [MiniTimerObserver()],
      home: Column(children: [
        // 실제 앱의 작은 타이머처럼 이 저장소를 듣는 위젯
        ListenableBuilder(listenable: MiniTimerPlace.instance, builder: (_, _) => Text('자리 ${MiniTimerPlace.instance.footer}')),
        StatefulBuilder(builder: (_, set) {
          change = set;
          return Text(text);
        }),
        StatefulBuilder(builder: (_, set) {
          swap = set;
          return footer ? const FooterReport(child: SizedBox(height: 80)) : const SizedBox();
        }),
      ]),
    ));
    await t.pumpAndSettle();
    expect(find.text('자리 80.0'), findsOneWidget);
    heard = 0;

    swap(() => footer = false);
    await t.pumpAndSettle();
    expect(heard, 1);
    expect(find.text('자리 null'), findsOneWidget);

    expect(t.binding.hasScheduledFrame, isFalse);
    change(() => text = '이어 쓰던 글');
    expect(t.binding.hasScheduledFrame, isTrue, reason: '바꾼 글이 새 프레임을 불러야 한다');
    await t.pump();
    expect(find.text('이어 쓰던 글'), findsOneWidget);
  });
}
