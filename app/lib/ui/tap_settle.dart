// 빨리 두 번 누른 둘째 누르기가, 그사이 바뀐 화면의 단추에 닿지 않게 한다(앱 뿌리 한 겹, main.dart).
// 2026-12-17 QA 민혁: 정지 ■를 두 번 누르면 닫힌 화면 밑의 '읽기'나 잠긴 선반(스토어)이, 알림 '기록하기'를 두 번 누르면 새 알림의 '달력에서 보기'가,
// 꾸미기 '완료'를 두 번 누르면 내 정보가 눌렸다. 화면마다 막지 않고 여기 한 곳에서 막는다.
// 규칙: 화면이 바뀐 것이 보인 지 [seen]이 안 됐으면, 바로 앞에 누른 자리 근처는 받지 않는다(사람이 새 화면을 보고 같은 자리를 다시 누르기에는 너무 짧다).
// 이어서 두드리는 동안에도([again] 안쪽 간격) 받지 않는다. 떨어진 자리는 늘 바로 받는다
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

class TapSettle {
  TapSettle._();

  /// 바뀐 화면이 보이고 나서 같은 자리를 다시 받을 때까지
  static const seen = Duration(milliseconds: 250);

  /// 두드리는 손가락의 간격(이보다 빨리 이어 누르면 한 번의 두드림으로 본다)
  static const again = Duration(milliseconds: 350);

  /// 시험이 바꾸는 시계
  static Duration Function() clock = _watch.call;
  static final _watch = _Clock();

  static Duration? _changedAt;

  /// 눌러서 화면이 바뀌었다(화면 · 시트 열고 닫기는 [TapSettleObserver]가 부른다. 꾸미기 · 알림 · 하단 탭처럼 한 화면 안에서 단추가 갈리는 곳은 직접 부른다)
  static void changed() {
    _changedAt = clock();
    // 바뀐 화면이 실제로 그려진 때부터 잰다(무거운 화면은 첫 프레임이 늦다)
    SchedulerBinding.instance
      ..addPostFrameCallback((_) => _changedAt = clock())
      ..ensureVisualUpdate();
  }

  @visibleForTesting
  static void reset() => _changedAt = null;
}

class _Clock {
  final _w = Stopwatch()..start();
  Duration call() => _w.elapsed;
}

class TapSettleObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => TapSettle.changed();
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => TapSettle.changed();
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => TapSettle.changed();
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => TapSettle.changed();
}

class TapSettleGuard extends SingleChildRenderObjectWidget {
  const TapSettleGuard({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _TapSettleBox();
}

class _TapSettleBox extends RenderProxyBox {
  Offset? _last;
  Duration? _blockedAt;
  bool _block = false;

  bool _tooSoon(Offset p) {
    final last = _last, changed = TapSettle._changedAt;
    if (last == null || changed == null || (p - last).distance > kDoubleTapSlop) return false;
    final now = TapSettle.clock();
    return now - changed < TapSettle.seen || (_blockedAt != null && now - _blockedAt! < TapSettle.again);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    _block = _tooSoon(position);
    if (!_block) super.hitTest(result, position: position);
    result.add(BoxHitTestEntry(this, position));
    return true;
  }

  @override
  void handleEvent(PointerEvent event, covariant BoxHitTestEntry entry) {
    if (event is! PointerDownEvent) return;
    _last = entry.localPosition;
    _blockedAt = _block ? TapSettle.clock() : null;
  }
}
