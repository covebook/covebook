// 전화를 실제로 받았는지(2026-12-17: 벨만 울리고 받지 않았는데 읽던 독서가 끝났다). 안드로이드는 휴대폰 소리 상태(AudioManager.mode)를 물어본다(권한 없이 된다).
// 아이폰은 알 길이 없어 늘 '모름'이다: 소리가 끊긴 시간으로만 가린다
library;

import 'dart:io';

import 'package:flutter/services.dart';

const _app = MethodChannel('app.covebook/app');

/// 통화 상태: none(통화 아님 · 벨만 울림) · phone(전화 통화 중) · voip(카카오톡 · 줌 같은 앱 통화 중) · 모르면 null
enum CallState { none, phone, voip }

/// 시험에서 바꾼다
Future<CallState?> Function() askCallState = _ask;

Future<CallState?> _ask() async {
  if (!Platform.isAndroid) return null;
  try {
    return switch (await _app.invokeMethod<int>('audioMode')) { null => null, 2 => CallState.phone, 3 => CallState.voip, _ => CallState.none };
  } catch (_) {
    return null;
  }
}
