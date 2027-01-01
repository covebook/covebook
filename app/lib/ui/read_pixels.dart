// 그림 → 화소 값. 그래픽에서 화소를 읽어 오지 못하는 기기가 있다: 그때는 오류를 던지지 않고 null을 준다.
// 2026-12-31 안드로이드 17 새 설치에서 읽기가 늘 실패해(글이 빈 Exception) 책장 그리기가 통째로 멈추고 다시 하기만 되풀이했다.
// 책장을 그리는 길에서는 읽은 값이 없어도 그릴 수 있게(갈피 빛 · 표지 여백을 기본값으로) 이 함수로만 읽는다
library;

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

/// 시험에서 화소를 못 읽는 기기를 흉내 낸다
@visibleForTesting
bool readPixelsFailsForTest = false;

Future<ByteData?> readPixels(ui.Image img, {ui.ImageByteFormat format = ui.ImageByteFormat.rawStraightRgba}) async {
  try {
    if (readPixelsFailsForTest) throw Exception('');
    return await img.toByteData(format: format);
  } catch (e) {
    debugPrint('[pixels] ${img.width}x${img.height} 읽지 못함 $e');
    return null;
  }
}
