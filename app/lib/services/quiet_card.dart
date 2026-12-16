// 소리 없이 읽는 동안의 '읽는 중' 알림(안드로이드, 2026-12-16): 타이머가 무음으로 시작하게 바뀌어(사용자 '기본 타이머는 무음') 소리 서비스의 알림이 안 뜬다.
// 같은 모양(nowreading/NowReadingCard.kt)으로 표지 · 흐르는 시간 · 책 제목 · 멈추기 · 끝내기를 보인다. 소리를 켜면 거두고 소리 서비스 알림이 대신한다.
// 시간은 알림의 시계가 스스로 센다. 앱이 꺼진 채 단추를 누르면 네이티브가 저장을 직접 고친다(ReadingWidgetStore, 홈 화면 위젯과 같은 길)
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../domain/reading.dart';
import '../store/library_model.dart';
import '../store/no_book_photo.dart';
import 'ambient.dart' show nowReadingChanged;
import 'cover_cache.dart';

const _channel = MethodChannel('app.covebook/now_reading');

/// 알림에 넘기는 값: 둘째 줄은 책 제목(책 없이 읽으면 '책 없이 읽기'), 그림은 책 표지 파일(없으면 그림 없이)
Map<String, Object> quietCardData({String? book, String? cover, required bool running, required num elapsedMs, required int now}) => {
      'sub': book ?? '책 없이 읽기',
      'cover': ?cover,
      'reading': true,
      'running': running,
      'since': now - elapsedMs.round(),
      'elapsed': elapsedMs.round(),
    };

class QuietCard {
  QuietCard._();
  static final instance = QuietCard._();

  /// 알림 단추(pause · play · end). 앱 틀이 채운다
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
  int _turn = 0;

  /// 지금 독서에 맞춘다(독서가 없으면 거둔다). 같은 내용이면 다시 보내지 않는다
  Future<void> sync(Active? active, {required num elapsedMs}) async {
    if (!_on) return;
    if (active == null) return hide();
    final turn = ++_turn;
    final lib = LibraryModel.instance.lib;
    final book = lib.books[active.myBookId];
    final ed = book == null ? null : lib.editions[book.editionId];
    final cover = await _coverFile(book == null ? NoBookPhoto.instance.uri : ed?.coverUri);
    if (turn != _turn) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final d = quietCardData(book: ed?.title, cover: cover, running: active.runningSince != null, elapsedMs: elapsedMs, now: now);
    final old = _sent;
    if (old != null && old['cover'] == d['cover'] && !nowReadingChanged(old, d)) return;
    _sent = d;
    _known = true;
    try {
      await _channel.invokeMethod<void>('show', d);
    } catch (_) {
      // 알림을 못 띄워도 타이머는 간다
    }
  }

  Future<void> hide() async {
    _turn++;
    if (!_on || (_known && _sent == null)) return;
    _known = true;
    _sent = null;
    try {
      await _channel.invokeMethod<void>('hide');
    } catch (_) {
      // 알림이 없는 기기 · 시험
    }
  }

  Future<String?> _coverFile(String? uri) async {
    if (uri == null || uri.isEmpty) return null;
    try {
      if (uri.startsWith(RegExp(r'https?://', caseSensitive: false))) return (await coverFileOf(uri))?.path;
      final path = uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri;
      return File(path).existsSync() ? path : null;
    } catch (_) {
      return null;
    }
  }
}
