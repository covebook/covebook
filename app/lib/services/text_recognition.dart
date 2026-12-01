// 기기 안 문장 인식(지금 앱 modules/text-recognition: Android ML Kit 한국어 모델, MainActivity의 채널. iOS는 Vision, AppDelegate). 사진은 기기 밖으로 보내지 않는다.
// 지원하지 않는 곳에서는 available이 false이고 가짜 결과를 돌려주지 않는다(iOS 16 아래는 채널이 오류를 돌려 실패로 보인다)
library;

import 'dart:io';

import 'package:flutter/services.dart';

import '../domain/ocr_select.dart';
import '../domain/ocr_text.dart';

const _channel = MethodChannel('app.covebook/text_recognition');

bool get textRecognitionAvailable => Platform.isAndroid || Platform.isIOS;

/// 인식하지 못하는 곳에서 보일 안내(지금 앱 ocr.reason)
const textRecognitionReason = '이 기기에서는 문장 인식을 쓸 수 없어요. 사진을 보면서 옮겨 적거나 사진으로 남길 수 있어요.';

/// path: 파일 경로 또는 content:// 주소. 글(블록 · 줄)만
Future<OcrResult> recognizeText(String path) async => (await recognizePage(path)).result;

/// 글과 줄 · 낱말 자리(문장 고르기, 2026-12-01). 자리는 돌려 세운 사진의 화소(Android ML Kit · iOS Vision 둘 다 EXIF 방향을 반영한다)
Future<OcrScan> recognizePage(String path) async {
  if (!textRecognitionAvailable) throw StateError('text recognition unavailable');
  final m = (await _channel.invokeMapMethod<String, Object?>('recognize', path))!;
  return parseScan(m);
}

/// 채널 결과 → OcrScan(시험에서도 쓴다). 꼭짓점이 없거나 넷이 아니면 그 자리는 비운다(줄 상자로 나눈다)
OcrScan parseScan(Map<String, Object?> m) {
  Quad? quad(Object? v) {
    final xs = (v as List?)?.cast<num>();
    if (xs == null || xs.length != 8) return null;
    return [for (var i = 0; i < 8; i += 2) Offset(xs[i].toDouble(), xs[i + 1].toDouble())];
  }

  final blocks = <OcrBlock>[];
  final geometry = <List<OcrLineGeo>>[];
  for (final b in (m['blocks']! as List).cast<Map<Object?, Object?>>()) {
    final lines = <OcrLine>[];
    final geos = <OcrLineGeo>[];
    for (final l in (b['lines']! as List).cast<Map<Object?, Object?>>()) {
      lines.add((
        text: l['text']! as String,
        left: (l['left']! as num).toInt(),
        top: (l['top']! as num).toInt(),
        right: (l['right']! as num).toInt(),
        bottom: (l['bottom']! as num).toInt(),
        confidence: (l['confidence']! as num).toDouble(),
      ));
      final words = <OcrWordBox>[];
      for (final w in ((l['words'] as List?) ?? const []).cast<Map<Object?, Object?>>()) {
        final q = quad(w['corners']);
        if (q == null) {
          words.clear();
          break;
        }
        words.add((text: w['text']! as String, quad: q));
      }
      geos.add((quad: quad(l['corners']), words: words));
    }
    blocks.add((text: b['text']! as String, lines: lines));
    geometry.add(geos);
  }
  return OcrScan((width: (m['width']! as num).toInt(), height: (m['height']! as num).toInt(), blocks: blocks), geometry);
}
