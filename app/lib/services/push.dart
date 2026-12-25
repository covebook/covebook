// 푸시(2026-12-25 사용자 '푸쉬알림 일단 결제엔 넣고'): 앱을 열지 않아도 결제 문제 · 문의 답변 · 소식을 알린다. 보내는 쪽은 server push.go
//  - 기본은 꺼짐. 내 정보 › 푸시 알림에서 켜거나, 구독 결제 뒤 한 번 묻는 알림 권한을 허락하면 '결제 · 문의 답변'만 켠다. 소식은 직접 켠 사람에게만
//  - 켜기 전에는 Firebase를 시작하지 않는다(설치 번호도 만들지 않는다)
//  - 고지의 기준은 앱 안 '알림'이다(ADR-0003 L8). 푸시가 실패해도 앱은 그대로 쓴다
//  - 값(FIREBASE_*)이 없는 빌드에는 설정 줄도 없다. 안드로이드는 앱이 꺼져 있을 때도 받도록 android/app/build.gradle.kts가 같은 값을 리소스로 넣는다
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../db/kv_store.dart';
import 'local_notice.dart';
import 'sync.dart' show api, syncBase, syncTokenKey;

const _project = String.fromEnvironment('FIREBASE_PROJECT_ID');
const _sender = String.fromEnvironment('FIREBASE_SENDER_ID');
const _androidApp = String.fromEnvironment('FIREBASE_ANDROID_APP_ID');
const _androidKey = String.fromEnvironment('FIREBASE_ANDROID_API_KEY');
const _iosApp = String.fromEnvironment('FIREBASE_IOS_APP_ID');
const _iosKey = String.fromEnvironment('FIREBASE_IOS_API_KEY');
const _key = 'push:v1';

/// 이 빌드가 푸시를 받을 수 있는지
bool get pushConfigured {
  if (syncBase.isEmpty || _project.isEmpty || _sender.isEmpty) return false;
  if (defaultTargetPlatform == TargetPlatform.android) return _androidApp.isNotEmpty && _androidKey.isNotEmpty;
  return defaultTargetPlatform == TargetPlatform.iOS && _iosApp.isNotEmpty && _iosKey.isNotEmpty;
}

/// 푸시 하나에서 앱이 쓰는 것: 글 번호(서버가 누른 수를 센다)와 여는 곳
typedef PushTap = ({int? id, String link});

PushTap pushTapOf(Map<String, dynamic> data) => (id: int.tryParse('${data['m']}'), link: data['link'] is String ? data['link'] as String : '');

const pushChannels = [
  AndroidNotificationChannel('iap', '결제 안내', description: '구독 갱신처럼 결제와 관련된 안내', importance: Importance.high),
  AndroidNotificationChannel('reply', '문의 답변', description: '문의에 답변이 왔을 때', importance: Importance.high),
  AndroidNotificationChannel('news', '소식', description: '점검과 바뀐 기능 안내'),
];

/// Firebase와 맞닿는 곳. 시험에서만 바꾼다
abstract class PushPort {
  Future<void> init();
  Stream<String> get registered;
  Future<void> register();
  Future<void> unregister();
  Future<PushTap?> openedBy();
  Stream<PushTap> get opened;

  /// 앱을 보고 있을 때 온 푸시(알림은 이쪽이 띄우고, 부르는 쪽은 앱 안 상태를 다시 읽는다)
  Stream<void> get arrived;
}

class FirebasePushPort implements PushPort {
  final _localTaps = StreamController<PushTap>.broadcast();

  @override
  Future<void> init() async {
    if (Firebase.apps.isEmpty) {
      final ios = Platform.isIOS;
      await Firebase.initializeApp(options: FirebaseOptions(projectId: _project, messagingSenderId: _sender, appId: ios ? _iosApp : _androidApp, apiKey: ios ? _iosKey : _androidKey));
    }
    if (Platform.isIOS) return FirebaseMessaging.instance.setForegroundNotificationPresentationOptions(alert: true, sound: true);
    if (!await initLocalNotices()) return;
    final android = localNotices.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    for (final c in pushChannels) {
      await android?.createNotificationChannel(c);
    }
    onLocalNoticeTap = (payload) {
      final data = jsonDecode(payload);
      if (data is Map<String, dynamic>) _localTaps.add(pushTapOf(data));
    };
  }

  @override
  Stream<String> get registered => FirebaseMessaging.instance.onRegistered;
  @override
  Future<void> register() => FirebaseMessaging.instance.register();
  @override
  Future<void> unregister() => FirebaseMessaging.instance.unregister();
  @override
  Future<PushTap?> openedBy() async {
    final m = await FirebaseMessaging.instance.getInitialMessage();
    return m == null ? null : pushTapOf(m.data);
  }

  @override
  Stream<PushTap> get opened async* {
    final all = StreamController<PushTap>();
    final a = FirebaseMessaging.onMessageOpenedApp.listen((m) => all.add(pushTapOf(m.data)));
    final b = _localTaps.stream.listen(all.add);
    try {
      yield* all.stream;
    } finally {
      await a.cancel();
      await b.cancel();
    }
  }

  @override
  Stream<void> get arrived => FirebaseMessaging.onMessage.asyncMap(_show);

  // 안드로이드는 앱이 열려 있으면 푸시를 보여 주지 않는다: 같은 채널로 직접 띄운다. 아이폰은 init에서 보이게 해 두었다
  static Future<void> _show(RemoteMessage m) async {
    final n = m.notification;
    if (n == null || !Platform.isAndroid || !await initLocalNotices()) return;
    final c = pushChannels.firstWhere((c) => c.id == n.android?.channelId, orElse: () => pushChannels.last);
    await localNotices.show(
      id: 42000 + (pushTapOf(m.data).id ?? 0) % 100000,
      title: n.title,
      body: n.body,
      notificationDetails: NotificationDetails(android: AndroidNotificationDetails(c.id, c.name, channelDescription: c.description, importance: c.importance, styleInformation: BigTextStyleInformation(n.body ?? ''))),
      payload: jsonEncode(m.data),
    );
  }
}

class Push extends ChangeNotifier {
  Push({PushPort? port, bool? configured, this.ask = askNoticePermission, this.send = _send, this.read = KvStore.get, this.write = KvStore.set, this.wait = const Duration(seconds: 20), String? platform})
      : _port = port,
        configured = configured ?? pushConfigured,
        platform = platform ?? (defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android');
  static final instance = Push();

  final bool configured;
  final String platform;
  PushPort? _port;
  final Future<bool> Function() ask;
  final Future<void> Function(String method, String path, Object? body) send;
  final Future<String?> Function(String key) read;
  final Future<void> Function(String key, String value) write;

  /// Firebase가 설치 번호를 주기를 기다리는 시간
  final Duration wait;

  /// 결제 · 문의 답변 / 소식
  bool service = false, news = false;
  bool get on => service || news;

  void Function(PushTap tap)? _open;
  void Function()? _arrived;
  Future<void>? _ready;
  String? _fid;
  var _got = Completer<String>();
  bool _setting = false;

  /// 로그아웃할 때마다 오른다
  int _round = 0;
  final _subs = <StreamSubscription<void>>[];

  static Future<void> _send(String method, String path, Object? body) async {
    final token = await KvStore.get(syncTokenKey);
    if (token != null) await api(method, path, token, body);
  }

  /// 앱 틀이 뜬 뒤 한 번. 켜 둔 사람이면 받을 준비를 하고 서버에 이 기기를 다시 알린다
  Future<void> start({required void Function(PushTap tap) open, void Function()? arrived}) async {
    _open = open;
    _arrived = arrived;
    if (!configured) return;
    try {
      final v = await read(_key);
      final m = v == null ? null : jsonDecode(v);
      if (m is! Map) return;
      service = m['service'] == true;
      news = m['news'] == true;
      notifyListeners();
      if (!on) return;
      await _connect();
      final first = await _port!.openedBy();
      if (first != null) _tapped(first);
    } catch (e) {
      debugPrint('push start: $e');
    }
  }

  Future<void> _connect() => _ready ??= () async {
        try {
          final port = _port ??= FirebasePushPort();
          await port.init();
          // 번호를 듣기 시작한 뒤에 등록한다(먼저 등록하면 놓친다)
          _subs
            ..add(port.registered.listen((fid) {
              _fid = fid;
              if (!_got.isCompleted) _got.complete(fid);
              if (_setting) return; // 켜는 중이면 set이 보내고, 못 보내면 켜지 않는다
              _tell().catchError((Object e) => debugPrint('push device: $e'));
            }))
            ..add(port.opened.listen(_tapped))
            ..add(port.arrived.listen((_) => _arrived?.call()));
          await port.register().timeout(wait);
        } catch (_) {
          await _drop();
          rethrow;
        }
      }();

  Future<void> _drop() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    _ready = null;
    _fid = null;
    _got = Completer<String>();
  }

  Future<void> _tell() async {
    final fid = _fid;
    if (fid == null || !on) return;
    await _put(fid, service, news);
  }

  Future<void> _put(String fid, bool service, bool news) => send('PUT', '/push/device', {'fid': fid, 'platform': platform, 'service': service, 'news': news});

  void _tapped(PushTap t) {
    if (t.id case final id?) send('POST', '/push/opened', {'id': id}).catchError((Object _) {});
    _open?.call(t);
  }

  /// 종류를 켜고 끈다. 켜는데 알림 권한이 없으면 false(켜지 않는다).
  /// 설치 번호를 받아 서버에 적은 뒤에만 켜진다. 번호가 오지 않거나 서버에 닿지 못하면 던지고 전 값 그대로다
  Future<bool> set({bool? service, bool? news}) async {
    final (s, n) = (service ?? this.service, news ?? this.news);
    final round = _round;
    if ((s && !this.service || n && !this.news) && !await ask()) return false;
    _setting = true;
    try {
      if (s || n) {
        await _connect();
        final fid = await _got.future.timeout(wait);
        if (round != _round) return false; // 기다리는 사이 로그아웃했다
        await _put(fid, s, n);
      } else {
        await send('DELETE', '/push/device', null);
        await _stop();
      }
      if (round != _round) return false;
      await write(_key, jsonEncode({'service': s, 'news': n}));
      this.service = s;
      this.news = n;
    } finally {
      _setting = false;
      notifyListeners();
    }
    return true;
  }

  /// 구독 결제 뒤 알림 권한을 막 허락했다: 결제 · 문의 답변을 켠다. 실패해도 구매는 끝났다
  Future<void> allowedAfterPurchase() async {
    if (!configured || service) return;
    try {
      await set(service: true);
    } catch (e) {
      debugPrint('push after purchase: $e');
    }
  }

  Future<void> _stop() async {
    final port = _ready == null ? null : _port;
    await _drop();
    await port?.unregister();
  }

  /// 로그아웃 · 탈퇴로 폰을 비울 때: 떠난 계정의 알림이 오지 않게 이 폰의 등록을 지운다(서버는 끊긴 로그인에 보내지 않는다)
  Future<void> forget() async {
    _round++;
    service = news = false;
    notifyListeners();
    await _stop();
  }
}
