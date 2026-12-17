// 그리는 도중의 알림을 프레임 뒤로 미룬다.
// 화면이 사라지며(dispose) 저장소에 알리면, 듣던 위젯의 setState가 이번 프레임에도 다음 프레임에도 그려지지 않고 '그릴 것이 있다'는 표시만 남는다.
// 그러면 그 뒤의 setState도 새 프레임을 부르지 않아, 무엇이든 움직일 때까지 화면이 옛 모습으로 멈춘다(개발 빌드는 'Build scheduled during frame' 오류).
// 2026-12-17 에뮬: 갈피 보기에서 '수정'을 열면 아래 단추 줄이 사라지며 작은 타이머에 자리를 알려, 이어 쓰던 글이 25초 넘게 보이지 않았다
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// 화면의 dispose · build에서도 부를 수 있는 저장소가 섞어 쓴다(앱이 켜져 있는 동안 살아 있는 하나뿐인 것만)
mixin LateNotify on ChangeNotifier {
  bool _late = false;

  @override
  void notifyListeners() {
    final b = SchedulerBinding.instance;
    if (b.schedulerPhase != SchedulerPhase.persistentCallbacks) return super.notifyListeners();
    if (_late) return;
    _late = true;
    b.addPostFrameCallback((_) {
      _late = false;
      super.notifyListeners();
    });
  }
}
