// 곱하기 · 닷지처럼 밑그림을 읽는 섞기 모드를 쓰기 전에 그리는 자리를 좁힌다. 이 모드를 쓰는 곳은 모두 여기를 거친다.
//
// 밑그림을 바로 읽지 못하는 그래픽(에뮬레이터, 아드레노 630 이하, PowerVR)에서 Impeller는 지금 잘라 둔 네모를 통째로 떠서 섞은 뒤 도로 붙인다.
// 이때 네모 크기의 소수점 아래를 버려(blend_filter_contents.cc, ISize) 한 번에 한 화소까지 줄어든다. 갈피는 줄 전체를 잘라 둔 채로 그려서
// 갈피 하나마다 두 번씩 줄이 통째로 줄었고, 갈피가 많은 줄일수록 오른쪽 벽과 판이 왼쪽 위로 밀렸다(2026-12-24, 3번 줄 8화소).
library;

import 'dart:ui' as ui;

/// 화소 경계에서 바깥으로 더 여는 폭(화소). 계산 오차로 크기가 자연수보다 아주 조금 작아지면 한 화소가 버려진다
const _slack = 1 / 256;

/// bounds(지금 캔버스 좌표)를 덮는 화소 네모로 자른다. 캔버스가 돌아가 있으면 돌리기 전에 부른다
void clipForBlend(ui.Canvas canvas, ui.Rect bounds) {
  final t = canvas.getTransform();
  // 화면에 바로 그릴 때는 화면 밀도가 캔버스 밖에서 곱해진다. 그림으로 굳힐 때는 이미 캔버스에 들어 있다
  final k = (t[0] - 1).abs() < 1e-6 ? ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1.0 : 1.0;
  canvas.clipRect(pixelRect(bounds, t[0] * k, t[5] * k, t[12] * k, t[13] * k));
}

/// 화소 = 좌표 × (sx, sy) + (tx, ty)일 때 bounds를 덮는 화소 네모를 도로 좌표로
ui.Rect pixelRect(ui.Rect bounds, double sx, double sy, double tx, double ty) => ui.Rect.fromLTRB(
      ((bounds.left * sx + tx).floorToDouble() - _slack - tx) / sx,
      ((bounds.top * sy + ty).floorToDouble() - _slack - ty) / sy,
      ((bounds.right * sx + tx).ceilToDouble() + _slack - tx) / sx,
      ((bounds.bottom * sy + ty).ceilToDouble() + _slack - ty) / sy,
    );
