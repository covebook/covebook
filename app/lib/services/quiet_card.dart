// 소리 없이 읽는 동안의 '읽는 중' 알림(안드로이드, 2026-12-16): 타이머가 무음으로 시작하게 바뀌어(사용자 '기본 타이머는 무음') 소리 서비스의 알림이 안 뜬다.
// 같은 모양(nowreading/NowReadingCard.kt)으로 흐르는 시간 · 책 제목 · 시작/정지를 보인다. 소리를 켜면 거두고 소리 서비스 알림이 대신한다.
// 시간은 알림의 시계가 스스로 센다. 앱이 꺼진 채 단추를 누르면 네이티브가 저장을 직접 고친다(ReadingWidgetStore, 홈 화면 위젯과 같은 길)
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../domain/reading.dart';
import '../store/library_model.dart';
import 'ambient.dart' show nowReadingChanged;

const _channel = MethodChannel('app.covebook/now_reading');

/// 알림에 넘기는 값: 둘째 줄은 책 제목(책 없이 읽으면 '책 없이 읽기')
Map<String, Object> quietCardData({String? book, required bool running, required num elapsedMs, required int now}) => {
      'sub': book ?? '책 없이 읽기',
      'reading': true,
      'running': running,
      'since': now - elapsedMs.round(),
      'elapsed': elapsedMs.round(),
    };

class QuietCard {
  QuietCard._();
  static final instance = QuietCard._();

  /// 알림 단추(pause · play). 앱 틀이 채운다
  Future<void> Function(String action)? _onAction;
  set onAction(Future<void> Function(String action)? f) {
    _onAction = f;
    if (_on) {
      _channel.setMethodCallHandler((call) async {
        if (call.method != 'action' || _onAction == null) throw MissingPluginException();
        await _onAction!(call.arguments as String);
        return true;
      });
    }
  }

  static bool get _on => !kIsWeb && Platform.isAndroid;

  Map<String, Object>? _sent;
  bool _known = false; // 처음에는 지난번에 남은 알림이 있는지 모른다: 한 번은 거둔다

  /// 지금 독서에 맞춘다(독서가 없으면 거둔다). 같은 내용이면 다시 보내지 않는다
  Future<void> sync(Active? active, {required num elapsedMs}) async {
    if (!_on) return;
    if (active == null) return hide();
    final lib = LibraryModel.instance.lib;
    final book = lib.books[active.myBookId];
    final ed = book == null ? null : lib.editions[book.editionId];
    final now = DateTime.now().millisecondsSinceEpoch;
    final d = quietCardData(book: ed?.title, running: active.runningSince != null, elapsedMs: elapsedMs, now: now);
    final old = _sent;
    if (old != null && !nowReadingChanged(old, d)) return;
    _sent = d;
    _known = true;
    try {
      await _channel.invokeMethod<void>('show', d);
    } catch (_) {
      // 알림을 못 띄워도 타이머는 간다
    }
  }

  /// 지금 알림이 떠 있는지(앱을 켤 때: 앱이 꺼진 동안 알림 단추로 움직인 시계를 읽은 시간으로 센다)
  static Future<bool> shown() async {
    if (!_on) return false;
    try {
      return await _channel.invokeMethod<bool>('shown') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 알림 권한을 막 허락받았다: 허락 전에 띄운 알림은 보이지 않았으니 다시 띄운다(안드로이드 13부터, 2026-12-17 QA: 첫 독서에는 알림이 안 떴다)
  Future<void> again() async {
    final d = _sent;
    if (!_on || d == null) return;
    try {
      await _channel.invokeMethod<void>('show', d);
    } catch (_) {
      // 알림을 못 띄워도 타이머는 간다
    }
  }

  Future<void> hide() async {
    if (!_on || (_known && _sent == null)) return;
    _known = true;
    _sent = null;
    try {
      await _channel.invokeMethod<void>('hide');
    } catch (_) {
      // 알림이 없는 기기 · 시험
    }
  }
}
