// 아이폰 투명 위젯의 배경 맞추기(2026-12-23 사용자 '우리가 직접 투명하게는 못 만드나 … 만들어서 보여줘봐'). 아이폰은 위젯 배경을 비우지 못하고
// 흰 바탕을 채운다. 그래서 빈 홈 화면 캡처에서 위젯 자리만큼 잘라 위젯 뒤에 깔면 투명해 보인다.
// 자리는 기종마다 다른 표를 두지 않고 직접 찾는다: 맞추는 동안 위젯을 한 가지 색으로 칠하고, 그 화면 캡처에서 그 색 네모를 찾는다.
// 그래서 어느 아이폰이든 · 위젯을 어디에 놓든 · 아이콘을 크게 하든 맞는다
library;

import 'dart:typed_data';

typedef PxRect = ({int x, int y, int w, int h});

/// 위젯 크기마다 칠하는 색(ios/ReadingWidget/ShelfWidget.swift SWKind.mark와 같아야 한다)과 폭 ÷ 높이의 범위
const backdropMarks = <String, ({int color, double minRatio, double maxRatio})>{
  'cut-m': (color: 0xFFFF00B4, minRatio: 1.9, maxRatio: 2.4),
  'cut-l': (color: 0xFF00C8FF, minRatio: 0.85, maxRatio: 1.1),
};

/// 화면 캡처(RGBA)에서 그 색으로 칠한 위젯의 네모. 없거나 모양이 위젯과 다르면 null.
/// 캡처 색은 화면 색 공간을 옮기며 조금 달라져 넉넉히 견준다. 위젯은 화면 폭을 거의 채우므로 그 색이 반 넘게 이어지는 줄만 센다
PxRect? findMark(Uint8List px, int w, int h, String slot) {
  final m = backdropMarks[slot]!;
  final r0 = (m.color >> 16) & 0xFF, g0 = (m.color >> 8) & 0xFF, b0 = m.color & 0xFF;
  bool hit(int i) => (px[i] - r0).abs() < 70 && (px[i + 1] - g0).abs() < 70 && (px[i + 2] - b0).abs() < 70;
  int count(int y) {
    var n = 0;
    for (var x = 0, i = y * w * 4; x < w; x++, i += 4) {
      if (hit(i)) n++;
    }
    return n;
  }

  // 가장 길게 이어진 줄 묶음(안내 글이 있는 줄도 반은 넘는다)
  var top = -1, bottom = -1, from = -1;
  for (var y = 0; y <= h; y++) {
    final on = y < h && count(y) > w * 0.5;
    if (on && from < 0) from = y;
    if (!on && from >= 0) {
      if (y - from > bottom - top) (top, bottom) = (from, y);
      from = -1;
    }
  }
  if (top < 0) return null;
  // 왼쪽 · 오른쪽 끝은 둥근 모서리를 피해 가운데 줄에서
  final mid = (top + bottom) ~/ 2, base = mid * w * 4;
  var left = 0, right = w - 1;
  while (left < w && !hit(base + left * 4)) {
    left++;
  }
  while (right > left && !hit(base + right * 4)) {
    right--;
  }
  final rect = (x: left, y: top, w: right - left + 1, h: bottom - top);
  final ratio = rect.w / rect.h;
  return ratio >= m.minRatio && ratio <= m.maxRatio ? rect : null;
}
