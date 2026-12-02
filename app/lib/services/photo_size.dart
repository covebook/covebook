// 사진 크기 한도(2026-12-02 사용자 '제한을 걸어야 하는 건 맞는 거 같아'):
// 앱에 남기는 사진(갈피 · 표지 · 감상)은 긴 변 photoKeepSide · 파일 photoKeepBytes 안으로 줄여 JPEG로 남긴다.
// 갈피 카메라는 최대 해상도로 찍어(5천만 화소 이상 폰은 한 장 10MB 넘음) 서버 한 장 한도(10MB)에 걸리면 동기화가 통째로 멈췄다.
// 글자 인식은 줄이기 전 사진으로 한다(남길 때만 줄인다).
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:image/image.dart' as img;

/// 남기는 사진의 긴 변(화면 꽉 차게 키워 봐도 글자가 또렷한 크기)
const photoKeepSide = 2560;

/// 남기는 사진의 파일 크기(긴 변이 작아도 이보다 크면 다시 저장한다: 큰 PNG 화면 캡처 등)
const photoKeepBytes = 3 * 1024 * 1024;

/// 서버가 받는 사진 한 장 크기(server/internal/server/files.go)
const photoUploadMaxBytes = 10 * 1024 * 1024;

/// src 사진이 긴 변 maxSide · 파일 maxBytes를 넘으면 줄인 JPEG를 dest에 쓰고 원본 대비 가로 · 세로 배율을 돌려준다.
/// 넘지 않으면(그대로 써도 되면) null. 기기 디코더가 돌림 정보를 따라 줄여 푼다(큰 사진도 메모리를 적게 쓴다).
/// 풀지 못하는 사진이면 null(그대로 쓴다)
Future<({double sx, double sy})?> shrinkPhoto(String src, String dest, {int maxSide = photoKeepSide, int maxBytes = photoKeepBytes, int quality = 85}) async {
  ui.ImmutableBuffer? buf;
  ui.ImageDescriptor? desc;
  try {
    final bytes = await File(src).readAsBytes();
    buf = await ui.ImmutableBuffer.fromUint8List(bytes);
    desc = await ui.ImageDescriptor.encoded(buf);
    // 디코더가 알려 주는 가로 · 세로는 돌림 정보를 따른 값이고, 그 크기로 줄여 풀면 모양이 그대로다(시험 photo_size_test)
    final w0 = desc.width, h0 = desc.height;
    final scale = math.min(1.0, maxSide / math.max(w0, h0));
    if (scale >= 1 && bytes.length <= maxBytes) return null;
    final w = math.max(1, (w0 * scale).round()), h = math.max(1, (h0 * scale).round());
    final codec = await desc.instantiateCodec(targetWidth: w, targetHeight: h);
    final frame = await codec.getNextFrame();
    codec.dispose();
    final image = frame.image;
    final raw = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    image.dispose();
    if (raw == null) return null;
    final rgba = raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
    final jpg = await Isolate.run(() => _jpeg(rgba, w, h, quality));
    await File(dest).writeAsBytes(jpg, flush: true);
    return (sx: w / w0, sy: h / h0);
  } catch (e) {
    debugPrint('[photo] 줄이지 못함 $e');
    return null;
  } finally {
    desc?.dispose();
    buf?.dispose();
  }
}

Uint8List _jpeg(Uint8List rgba, int w, int h, int quality) =>
    img.encodeJpg(img.Image.fromBytes(width: w, height: h, bytes: rgba.buffer, bytesOffset: rgba.offsetInBytes, numChannels: 4), quality: quality);
