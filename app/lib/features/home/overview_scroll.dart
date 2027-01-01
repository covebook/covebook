// 모아 보기(year_pager)로 줄이는 만큼 책장을 맨 위로 올린다.
// 2027-01-01 사용자: 책장을 아래로 내려 둔 채 줄였더니 그 책장만 위로 밀려 맨 윗줄이 잘리고 새긴 해와 겹쳤다(다른 해 책장은 맨 위라 서로 어긋났다)
library;

import 'package:flutter/widgets.dart';

class OverviewScroll {
  OverviewScroll(this.scroll);
  final ScrollController scroll;
  double _from = 0;
  bool _on = false;

  /// t: 0 = 한 쪽 보기, 1 = 모아 보기. 줄이다 말면 보던 자리로 돌아오고, 모아 보기까지 갔으면 맨 위에 남는다.
  /// 그리는 중(build)에 부르지 않는다(스크롤 알림이 나간다)
  void follow(double t) {
    if (t <= 0) {
      _on = false;
      return;
    }
    if (!scroll.hasClients) return;
    if (!_on) {
      _on = true;
      _from = scroll.offset;
    }
    if (t >= 1) _from = 0;
    final to = _from * (1 - t);
    if ((scroll.offset - to).abs() > 0.01) scroll.jumpTo(to);
  }
}
