// 통계 그래프 막대: 위만 둥글고 바닥은 반듯하게(2026-12-02 사용자 '맨 밑부분은 모서리에 곡선 없는 게 낫지 않나')
import 'dart:ui';

import 'package:chaekjang/features/stats/stats_widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('위 두 모서리만 둥글고 아래 두 모서리는 0', () {
    final r = statsBarShape(10, 20, 12, 80, 6);
    expect((r.left, r.top, r.right, r.bottom), (10, 20, 22, 100));
    expect((r.tlRadius, r.trRadius), (const Radius.circular(6), const Radius.circular(6)));
    expect((r.blRadius, r.brRadius), (Radius.zero, Radius.zero));
  });

  test('막대가 둥근 정도보다 낮으면 높이만큼만 둥글게', () {
    final r = statsBarShape(0, 0, 12, 3, 6);
    expect(r.tlRadius, const Radius.circular(3));
  });
}
