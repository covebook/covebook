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

/// 두 캡처에서 위젯 바로 바깥 둘레가 같은 배경인지. 빈 홈 화면이면 거의 같고(가상 아이폰에서 평균 0.1), 앱 보관함은 배경이 흐려져 다르다(11).
/// 다르면 빈 화면이 아니라 다른 화면을 고른 것이다. 둥근 모서리와 위젯 아래 이름은 보지 않는다
bool sameAround(Uint8List a, Uint8List b, int w, int h, PxRect r) {
  final inset = r.w ~/ 7, near = r.w ~/ 170, far = r.w ~/ 70;
  var sum = 0, n = 0;
  void at(int x, int y) {
    if (x < 0 || y < 0 || x >= w || y >= h) return;
    final i = (y * w + x) * 4;
    for (var c = 0; c < 3; c++) {
      sum += (a[i + c] - b[i + c]).abs();
      n++;
    }
  }

  for (var d = near; d <= far; d += 2) {
    for (var y = r.y + inset; y < r.y + r.h - inset; y += 4) {
      at(r.x - d, y);
      at(r.x + r.w - 1 + d, y);
    }
    for (var x = r.x + inset; x < r.x + r.w - inset; x += 4) {
      at(x, r.y - d);
    }
  }
  return n == 0 || sum / n < 4;
}

/// 빈 화면에서 위젯 자리를 잘라 낸 화소(RGBA). 아이폰은 모든 위젯 위에 흰빛을 옅게 얹어(가상 아이폰 iOS 27에서 위 12% → 아래 5%) 그대로 깔면
/// 위젯 자리만 밝게 뜬다. 칠한 색에는 0인 채널이 있어 색칠 캡처의 그 채널이 곧 얹힌 흰빛의 양이다. 줄마다 안내 글이 없는 양옆에서 재서
/// 미리 그만큼 뺀다. 아주 어두운 배경은 0 아래로 뺄 수 없어 조금 밝게 남는다
Uint8List cutBackdrop(Uint8List marked, Uint8List empty, int w, PxRect r, String slot) {
  final color = backdropMarks[slot]!.color;
  final zero = const [16, 8, 0].indexWhere((s) => (color >> s) & 0xFF == 0);
  final from = r.w ~/ 7, side = r.w ~/ 9; // 둥근 모서리와 가운데 글을 피한 양옆 두 토막
  final out = Uint8List(r.w * r.h * 4), row = Uint8List(side * 2);
  for (var y = 0, o = 0; y < r.h; y++) {
    final base = ((r.y + y) * w + r.x) * 4;
    for (var x = 0; x < side; x++) {
      row[x] = marked[base + (from + x) * 4 + zero];
      row[side + x] = marked[base + (r.w - 1 - from - x) * 4 + zero];
    }
    row.sort();
    final add = row[row.length ~/ 2].clamp(0, 51); // 20%를 넘으면 흰빛이 아니라 다른 것
    for (var x = 0; x < r.w; x++, o += 4) {
      for (var c = 0; c < 3; c++) {
        out[o + c] = ((empty[base + x * 4 + c] - add) * 255 / (255 - add)).round().clamp(0, 255);
      }
      out[o + 3] = 255;
    }
  }
  return out;
}
