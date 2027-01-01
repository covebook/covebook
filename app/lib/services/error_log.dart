// 앱 오류 기록: 앱이 잡은 오류를 모아 서버에 보낸다(POST /errors, 서버 client_errors.go). 운영자가 관리자 화면 '앱 오류'에서 본다.
// - 보내는 것: 오류 종류, 메시지(300자까지), 스택(코드 위치 줄), 앱 버전, OS 종류와 버전, 그때의 화면 이름, 몇 초 전인지
// - 통신이 끊겨 난 오류(SocketException 등)와 그림을 못 받은 오류는 보내지 않는다(고칠 것이 아니고 수만 늘린다)
// - 같은 오류는 앱을 한 번 켠 동안 3번까지만, 모두 합쳐 30번까지만 보낸다(화면을 그릴 때마다 나는 오류가 줄을 채우지 않게)
// - 로그인해 서버 계정이 있을 때만 보낸다. 그 전에 난 오류(로그인 화면의 오류 포함)는 기기에 20개까지 두었다가 로그인 뒤 보낸다
// - 처리방침 '오류 기록' 항목에 적혀 있다. 여기서 보내는 것을 늘리면 그 글도 같이 고친다
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../db/kv_store.dart';
import 'sync.dart';
import 'usage_log.dart' show usageNameOk;

const _queueKey = 'error-log-queue:v1';
const _typeOk = r'^[A-Za-z_][A-Za-z0-9_<>, .]{0,79}$';

/// 통신 상태 때문에 나는 오류: 앱의 결함이 아니라 보내지 않는다
const _networkTypes = {'SocketException', 'HttpException', 'HandshakeException', 'TlsException', 'TimeoutException', 'ClientException', 'NetworkImageLoadException', 'HttpExceptionWithStatus'};

/// 보낼 오류인지(시험에서도 본다). 통신 오류와 서버가 준 오류(ApiError)는 화면이 이미 알린다
bool errorWorthSending(String type, String message) =>
    !_networkTypes.contains(type) && type != 'ApiError' && !message.contains('서버 응답 시간이 초과') && !message.contains('Connection closed') && !message.contains('Failed host lookup');

/// 서버가 받는 OS 글 모양('android 14', 'ios 17.5')으로 줄인다. 기기 이름·제조사는 넣지 않는다
String errorOsLabel({required bool android, required String raw}) {
  final m = (android ? RegExp(r'Android\s+([0-9][0-9A-Za-z._-]{0,23})') : RegExp(r'Version\s+([0-9][0-9A-Za-z._-]{0,23})')).firstMatch(raw);
  final v = m?.group(1);
  return v == null ? '' : '${android ? 'android' : 'ios'} $v';
}

class ErrorLog with WidgetsBindingObserver {
  ErrorLog._();
  static final instance = ErrorLog._();

  /// 지금 열려 있는 화면 이름(UsageObserver가 넣는다). 어느 화면에서 난 오류인지 본다
  String screen = '';

  final _queue = <Map<String, Object?>>[];
  final _seen = <String, int>{};
  int _total = 0;
  Timer? _timer;
  bool _started = false, _sending = false;
  String? _app, _os;

  /// 시험에서 서버 호출을 바꾼다. null이면 실제 서버로 보낸다
  @visibleForTesting
  Future<void> Function(Map<String, Object?> body)? sendForTest;

  /// 시험에서 켠다(평소에는 서버 있는 출시 빌드에서만 켜진다)
  @visibleForTesting
  bool? enabledForTest;

  bool get _enabled => enabledForTest ?? (syncBase.isNotEmpty && !kDebugMode);

  @visibleForTesting
  List<Map<String, Object?>> get queueForTest => List.unmodifiable(_queue);

  @visibleForTesting
  void resetForTest() {
    _timer?.cancel();
    _timer = null;
    _queue.clear();
    _seen.clear();
    _total = 0;
    _sending = false;
    screen = '';
  }

  /// 앱을 켤 때 한 번: 잡히지 않은 오류를 받는 곳에 끼어든다. 원래 하던 일(콘솔 출력 등)은 그대로 한다
  void start() {
    if (_started || !_enabled) return;
    _started = true;
    final flutterBefore = FlutterError.onError;
    FlutterError.onError = (details) {
      flutterBefore?.call(details);
      // silent: 틀이 스스로 처리하고 알리기만 하는 오류. 그림 받기 실패도 통신 문제라 뺀다
      if (details.silent || details.library == 'image resource service') return;
      capture(details.exception, details.stack, kind: 'flutter');
    };
    final dartBefore = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stack) {
      capture(error, stack, kind: error is PlatformException || error is MissingPluginException ? 'platform' : 'dart');
      return dartBefore?.call(error, stack) ?? false;
    };
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restore());
  }

  /// 오류 하나를 줄에 넣는다. 잡아서 처리한 오류도 알리고 싶으면 직접 부른다
  void capture(Object error, StackTrace? stack, {String kind = 'dart'}) {
    try {
      if (!_enabled) return;
      var type = error.runtimeType.toString();
      if (!RegExp(_typeOk).hasMatch(type)) type = 'Unknown';
      var message = error.toString();
      if (message.runes.length > 300) message = String.fromCharCodes(message.runes.take(300));
      if (!errorWorthSending(type, message)) return;
      List<String> at(StackTrace? s) => (s?.toString() ?? '').split('\n').where((l) => l.startsWith('#')).take(30).toList();
      var lines = at(stack);
      // 엔진이 나중에 알려 주는 오류(그림 읽기 등)는 코드 위치가 비어 온다: 받은 곳이라도 적는다(2026-12-31 어디서 났는지 알 수 없었다)
      if (lines.isEmpty) lines = [for (final l in at(StackTrace.current)) if (!l.contains('error_log.dart')) l];
      final key = '$kind|$type|${lines.isEmpty ? '' : lines.first}';
      final n = (_seen[key] ?? 0) + 1;
      _seen[key] = n;
      if (n > 3 || _total >= 30) return;
      _total++;
      if (_queue.length >= 20) _queue.removeAt(0);
      _queue.add({
        'kind': kind,
        'type': type,
        'message': message,
        'stack': lines.join('\n'),
        if (usageNameOk(screen)) 'screen': screen,
        'at': DateTime.now().millisecondsSinceEpoch,
      });
      unawaited(_save());
      _timer ??= Timer(const Duration(seconds: 5), flush);
    } catch (_) {
      // 오류를 기록하다 난 오류로 앱을 더 흔들지 않는다
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.resumed) flush();
  }

  Future<void> _restore() async {
    try {
      final raw = await KvStore.get(_queueKey);
      if (raw != null) {
        final old = [for (final e in jsonDecode(raw) as List) if (e is Map) Map<String, Object?>.from(e)];
        _queue.insertAll(0, old.take(20 - _queue.length.clamp(0, 20)));
      }
    } catch (_) {
      // 깨진 저장분은 버린다
    }
    if (_queue.isNotEmpty) _timer ??= Timer(const Duration(seconds: 20), flush);
  }

  Future<void> _save() async {
    try {
      if (_queue.isEmpty) {
        await KvStore.remove(_queueKey);
      } else {
        await KvStore.set(_queueKey, jsonEncode(_queue));
      }
    } catch (_) {
      // 저장하지 못해도 이번 실행 동안은 메모리에 있다
    }
  }

  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    if (_sending || _queue.isEmpty) return;
    _sending = true;
    final batch = _queue.take(10).toList();
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final body = <String, Object?>{
        'app': await _appVersion(),
        'os': await _osLabel(),
        'errors': [
          for (final e in batch)
            {
              'kind': e['kind'],
              'type': e['type'],
              'message': e['message'],
              'stack': e['stack'],
              if (e['screen'] != null) 'screen': e['screen'],
              // 일주일 넘게 기기에 있던 것은 서버가 받지 않는다(그대로 보내 버려지게 둔다)
              'agoSec': ((now - ((e['at'] as num?)?.toInt() ?? now)) ~/ 1000).clamp(0, 8 * 24 * 3600),
            },
        ],
      };
      final send = sendForTest;
      if (send != null) {
        await send(body);
      } else {
        // 서버 계정이 이미 있을 때만(여기서 계정을 새로 만들지 않는다). 없으면 줄에 둔 채 다음 기회를 기다린다
        final token = await KvStore.get(syncTokenKey);
        if (token == null || !SyncService.instance.loggedIn || SyncService.instance.paused) return;
        await api('POST', '/errors', token, body);
      }
      _queue.removeRange(0, batch.length.clamp(0, _queue.length));
      await _save();
      if (_queue.isNotEmpty) _timer ??= Timer(const Duration(seconds: 5), flush);
    } catch (_) {
      // 못 보냈다: 줄에 둔 채 다음 오류·앱 복귀·다음 실행 때 다시 보낸다(여기서 되풀이하지 않는다)
    } finally {
      _sending = false;
    }
  }

  Future<String> _appVersion() async {
    if (_app != null) return _app!;
    try {
      final p = await PackageInfo.fromPlatform();
      return _app = '${p.version}+${p.buildNumber}';
    } catch (_) {
      return '';
    }
  }

  Future<String> _osLabel() async {
    if (_os != null) return _os!;
    var raw = Platform.operatingSystemVersion;
    if (Platform.isAndroid) {
      try {
        raw = await const MethodChannel('app.covebook/app').invokeMethod<String>('deviceInfo') ?? raw;
      } catch (_) {
        // 옛 네이티브 코드면 버전 없이 보낸다
      }
    }
    return _os = errorOsLabel(android: Platform.isAndroid, raw: raw);
  }
}
