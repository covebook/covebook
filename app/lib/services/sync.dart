// 서버 동기화(지금 앱 services/sync.ts). 앱은 서버 없이도 모두 동작하는 '로컬 우선' 구조이고, 서버 주소(SYNC_URL)가 있을 때만 동기화한다.
// 흐름: 첫 연결 때 기기 계정을 만들어 토큰을 받고, 서재 전체를 올린다 → 이후에는 바뀐 것만 올리고(push) 서버의 변경을 받는다(pull).
// 사진은 파일 API로 따로 올리고 받는다. 충돌은 updatedAt이 더 새로운 쪽이 이긴다(domain/sync).
// 켠 뒤 첫 동기화는 받기부터 한다: 새 폰의 빈 책장이나 오래 안 켠 기기의 낡은 책장이 서버 것을 앞서지 않게(2026-12-17 QA).
// 한 항목 · 한 사진이 걸려도 나머지는 올리고 받는다: 서버가 rejected로 알려 준 항목만 올릴 표시를 남기고, 못 받은 사진은 적어 두었다 다시 받는다.
// 서버 주소는 빌드 때 --dart-define=SYNC_URL=... 로 준다(시험 서재가 운영 서버에 올라가지 않게 기본은 꺼 둔다)
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/widgets.dart';

import '../db/kv_store.dart';
import '../db/library_write.dart';
import '../domain/bookcase.dart';
import '../domain/sync.dart';
import '../store/account_prefs.dart';
import '../store/adopt_prefs.dart';
import '../store/bookcase_store.dart';
import '../store/files.dart' show imageDir, photosArrived;
import '../store/library_model.dart';
import '../domain/sample_cleanup.dart' show exampleLayoutAt;
import '../store/library_store.dart' show beginLayoutWait, endLayoutWait, layoutState, layoutWaiting, markBookcasesSynced, readBookcases, unsyncedBookcaseIds, writeBookcase;
import '../store/local_reset.dart';
import '../store/placement_store.dart';
import 'api_error.dart';
import 'auth_link.dart';
import 'error_log.dart';
import 'error_text.dart';
import 'native_login.dart';
import 'photo_size.dart';

export 'api_error.dart';

const syncBase = String.fromEnvironment('SYNC_URL');

const _tokenKey = 'sync-token:v1';

/// 서버 토큰이 저장된 자리(결제 서비스가 같은 토큰으로 서버를 부른다)
const syncTokenKey = _tokenKey;
const _revKey = 'sync-rev:v1';
const _epochKey = 'sync-epoch:v1';
const _filesKey = 'sync-files:v1'; // 이미 올린 파일 id
const _wantKey = 'sync-files-want:v1'; // 받아야 하는데 아직 못 받은 사진 id(다음 동기화에 다시 받는다)
const _accountKey = 'account:v1'; // 소셜 연결 여부·닉네임(화면 표시용 사본)
const _pauseKey = 'sync-paused:v1';
const _relinkKey = 'sync-relink:v1'; // 카카오 · Apple 설정에서 연결을 끊은 계정(SyncService.relink)


String get _base => syncBase.replaceAll(RegExp(r'/+$'), '');

/// 서버 오류 본문({"error": {"code", "message", "files"?}})을 ApiError로. JSON이 아니면 상태 번호로
ApiError apiErrorOf(int status, String text) {
  var code = 'http', message = '서버 응답 $status';
  var files = const <String>[];
  try {
    final e = (jsonDecode(text) as Map)['error'] as Map?;
    code = (e?['code'] as String?) ?? code;
    message = (e?['message'] as String?) ?? message;
    files = [for (final f in (e?['files'] as List?) ?? const []) '$f'];
  } catch (_) {
    // 서버가 JSON 오류 본문을 보내지 않을 수 있다
  }
  return ApiError(status, code, message, files: files);
}

/// 사진 올리기 실패: 서버가 보낸 까닭(사진 저장 공간이 가득 참 등, 2026-12-02 기록 한도)을 그대로, 없으면 상태 번호
ApiError uploadError(int status, String text) {
  try {
    final e = (jsonDecode(text) as Map)['error'] as Map?;
    final m = e?['message'] as String?;
    if (m != null && m.isNotEmpty) return ApiError(status, (e?['code'] as String?) ?? 'upload', m);
  } catch (_) {
    // 서버가 JSON 오류 본문을 보내지 않을 수 있다
  }
  return ApiError(status, 'upload', '사진을 올리지 못했어요($status)');
}

/// wait: 응답을 기다리는 시간. 큰 서재의 올리기 · 받기는 서버가 오래 걸려 길게 준다
Future<Object?> api(String method, String path, String? token, [Object? body, Duration wait = const Duration(seconds: 15)]) async {
  if (_base.isEmpty) throw StateError('서버 주소가 설정되지 않았어요');
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.openUrl(method, Uri.parse('$_base$path')).timeout(const Duration(seconds: 15));
    if (token != null) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
    }
    final res = await req.close().timeout(wait);
    final text = await res.transform(utf8.decoder).join().timeout(wait);
    if (res.statusCode < 200 || res.statusCode >= 300) throw apiErrorOf(res.statusCode, text);
    if (res.statusCode == 204 || res.statusCode == 202 || text.isEmpty) return null;
    return jsonDecode(text);
  } on TimeoutException {
    throw StateError('서버 응답 시간이 초과됐어요. 다시 시도해 주세요.');
  } finally {
    client.close();
  }
}

enum SyncState { off, idle, syncing, error }

class SyncService extends ChangeNotifier with WidgetsBindingObserver {
  SyncService._();
  static final instance = SyncService._();

  bool get available => _base.isNotEmpty;

  /// 서버가 있는 빌드는 로그인해야 앱을 쓴다(2026-11-16 사용자: 시작할 때 무조건 로그인). 서버 없는 시험 빌드는 지금처럼 바로 쓴다
  bool get loginRequired => available;

  /// 카카오·Apple·Google 중 하나라도 연결됐는지(이 기기에 남긴 사본 기준이라 오프라인에서도 안다)
  bool get loggedIn => account.kakao || account.apple || account.google;

  /// 동기화가 도는 계정인지(서버가 있는 빌드 · 로그인함 · 중지하지 않음)
  bool get active => available && loggedIn && !paused;

  /// 서버에서 로그인 수단 목록을 받았는지
  bool get providersKnown => _providersChecked;
  SyncState state = _base.isEmpty ? SyncState.off : SyncState.idle;
  String? lastAt, lastError;
  int pending = 0;
  bool paused = false, deletionPending = false;

  /// 카카오 · Apple 설정에서 이 앱의 연결을 끊었다(서버 401 relink_*): 'kakao' · 'apple'은 그 계정으로 다시 로그인해야 하고, 'any'는 카카오 계정 자체가
  /// 없어져 어느 로그인이든 된다. null이면 연결됨. 값이 있는 동안 앱을 막고(features/auth AuthGate) 이 폰의 기록은 그대로 둔다
  /// (2026-12-17 사용자 '다시 연결하라고 하고 앱 사용 못 하게 해')
  String? relink;
  ({bool kakao, bool google, bool apple, String nickname}) account = (kakao: false, google: false, apple: false, nickname: '');
  ({bool kakao, bool google, bool apple, bool accountDeletion}) providers = (kakao: false, google: false, apple: false, accountDeletion: false);

  /// 로그인마다 공급자가 확인해 준 이메일(계정 화면에서 어느 계정인지 보여 준다, 2026-11-18). 키는 kakao·google·apple
  Map<String, String> emails = const {};

  /// 서버가 앱 안 로그인(/auth/<공급자>/native)을 받는지. 재배포 전 서버면 브라우저 흐름만 쓴다
  bool nativeLoginServer = false;

  Future<void>? _pauseLoaded;
  bool _running = false, _again = false, _linking = false, _accountChecked = false, _providersChecked = false, _bookcasesSupported = false, _started = false;

  /// 서버가 긴 감상을 아는지(V19부터: 받기 응답에 'essays'가 있다). 모르는 서버(재배포 전)에는 감상을 보내지 않고 올릴 표시를 남겨 둔다
  bool _essaysSupported = false;

  /// 서버가 계정에 저장하는 꾸미기 · 목록을 아는지(V41부터: 받기 응답에 'prefs'가 있다)
  bool _prefsSupported = false;
  Completer<void>? _runningDone;
  Timer? _timer;
  String? _verifiedToken;
  String? _dir;

  /// 이번 실행에서 서버 것을 한 번 끝까지 받았는지. 받기 전에는 올리기보다 받기를 먼저 한다
  bool _pulled = false;

  /// 부모가 서버에 없어 서재 전체를 다시 올려 봤는지(이번 실행에 한 번만)
  bool _refilled = false;

  /// 새 폰 · 다시 로그인: 서버의 서재를 처음으로 받는 중. 홈이 '첫 책 꽂기' 대신 가져오는 중임을 보인다
  bool firstPull = false;

  /// 서버에서 책을 받을 때마다 하나씩 올린다(앱이 듣고 받은 책의 표지 색 · 두께를 맞춘다)
  final booksPulled = ValueNotifier<int>(0);

  Future<String> _imageDir() async => _dir ??= Uri.directory((await imageDir()).path).toString();

  void _set({SyncState? state, String? lastAt, Object? error = _keep}) {
    if (state != null) this.state = state;
    if (lastAt != null) this.lastAt = lastAt;
    if (!identical(error, _keep)) lastError = error as String?;
    notifyListeners();
  }

  Future<void> _refreshPending() async {
    final p = await readPending();
    final l = await layoutState();
    pending = p.length + (l.dirty ? 1 : 0) + (_prefsSupported ? AccountPrefs.instance.unsent.length : 0);
    notifyListeners();
  }

  Future<void> _loadPause() => _pauseLoaded ??= KvStore.get(_pauseKey).then((v) {
        deletionPending = v == 'delete-pending';
        paused = v == '1' || deletionPending;
        notifyListeners();
      }).catchError((Object e) {
        _pauseLoaded = null;
        throw e;
      });

  Future<void> _pauseCloud({bool deleting = false}) async {
    paused = true;
    deletionPending = deleting;
    _timer?.cancel();
    _timer = null;
    _again = false;
    _set(state: SyncState.off);
    await KvStore.set(_pauseKey, deleting ? 'delete-pending' : '1');
  }

  Future<void> _setRelink(String? v) async {
    if (relink == v) return;
    relink = v;
    notifyListeners();
    await (v == null ? KvStore.remove(_relinkKey) : KvStore.set(_relinkKey, v));
  }

  Future<void> _refreshProviders() async {
    try {
      final a = (await api('GET', '/auth/providers', null) as Map?) ?? const {};
      providers = (google: a['google'] == true, apple: a['apple'] == true, kakao: a['kakao'] == true, accountDeletion: a['accountDeletion'] == true);
      nativeLoginServer = a['native'] == true;
      _providersChecked = true;
      notifyListeners();
    } catch (_) {
      _providersChecked = false;
    }
  }

  /// 로그인 화면이 부른다: 로그인 수단을 다시 받는다(받았으면 true)
  Future<bool> refreshProviders() async {
    if (_base.isEmpty) return false;
    await _refreshProviders();
    return _providersChecked;
  }

  /// 앱을 켤 때 화면보다 먼저: 이 기기에 남긴 계정 사본과 중지 상태를 읽는다(로그인 화면을 띄울지 정한다)
  Future<void> loadLocalState() async {
    if (_base.isEmpty) return;
    try {
      final raw = await KvStore.get(_accountKey);
      if (raw != null) {
        final a = jsonDecode(raw) as Map;
        account = (kakao: a['kakao'] == true, google: a['google'] == true, apple: a['apple'] == true, nickname: (a['nickname'] as String?) ?? '');
        emails = _emailsOf(a['emails']);
      }
      relink = await KvStore.get(_relinkKey);
      lastLogin = await KvStore.get(lastLoginKey);
      // 이 값이 생기기 전에 로그인한 폰: 연결된 로그인이 하나뿐이면 그것이다
      final linked = [if (account.kakao) 'kakao', if (account.google) 'google', if (account.apple) 'apple'];
      if (lastLogin == null && linked.length == 1) await _rememberLogin(linked.single);
      await _loadPause();
      // 로그아웃 · 탈퇴로 폰을 비우다 앱이 꺼졌으면 마저 비운다. 탈퇴는 서버가 받아들인 뒤라 토큰이 없고 중지 표시만 남아 있었다
      // (2026-12-17 QA: 그 상태로는 '동기화가 중지되어 있어요'만 나와 다시 로그인할 수 없었고 앞 계정 기록도 폰에 남았다)
      if (await wipePending() || (loginRequired && paused && !deletionPending && await KvStore.get(_tokenKey) == null)) {
        await wipeLocalData();
        _forgetAccount();
      }
      firstPull = loggedIn && await layoutWaiting();
    } catch (_) {
      // 읽지 못하면 로그인 화면이 뜬다(다시 로그인하면 계정 사본이 새로 생긴다)
    }
  }

  /// 이 폰에서 마지막에 쓴 로그인(로그인 화면의 '최근에 로그인했어요'). 로그아웃해도 남고 회원탈퇴하면 지운다
  String? lastLogin;

  Future<void> _rememberLogin(String? provider) async {
    lastLogin = provider;
    await (provider == null ? KvStore.remove(lastLoginKey) : KvStore.set(lastLoginKey, provider));
  }

  /// 이 폰에 남은 계정 · 중지 상태를 처음으로(폰을 비운 뒤)
  void _forgetAccount() {
    paused = false;
    deletionPending = false;
    relink = null;
    _pauseLoaded = null;
    _verifiedToken = null;
    _accountChecked = false;
    _pulled = false;
    _refilled = false;
    firstPull = false;
    lastAt = null;
    pending = 0;
    account = (kakao: false, google: false, apple: false, nickname: '');
    emails = const {};
  }

  void _setAccount(({bool kakao, bool google, bool apple, String nickname}) a, {Map<String, String>? mails}) {
    account = a;
    if (mails != null) emails = mails;
    KvStore.set(_accountKey, jsonEncode({'kakao': a.kakao, 'google': a.google, 'apple': a.apple, 'nickname': a.nickname, 'emails': emails})).ignore();
    notifyListeners();
  }

  static Map<String, String> _emailsOf(Object? v) => {
    if (v is Map)
      for (final e in v.entries)
        if (e.value is String && (e.value as String).isNotEmpty) '${e.key}': e.value as String,
  };

  /// 만드는 중인 기기 계정(동시에 여러 곳이 부르면 하나만 만든다: 동기화 · 문의 남은 수 · 내 문의가 함께 불러 계정이 두 개 생겼다, 2026-11-30)
  Future<String>? _creatingToken;

  Future<String> _ensureToken() async {
    if (paused) throw StateError('서버 동기화가 중지되어 있어요');
    final saved = await KvStore.get(_tokenKey);
    if (saved != null) return saved;
    return _creatingToken ??= _createToken().whenComplete(() => _creatingToken = null);
  }

  Future<String> _createToken() async {
    final created = (await api('POST', '/auth/device', null))! as Map;
    // 토큰을 마지막에 기록한다. 중간에 앱이 꺼져도 다음 시작 때 전체 올리기를 다시 준비한다
    final model = LibraryModel.instance;
    await model.load();
    await model.flushPending();
    await queueAllChanges(fullDirty(model.lib));
    await AccountPrefs.instance.queueAll();
    await KvStore.set(_revKey, '0');
    await KvStore.set(_filesKey, '[]');
    await KvStore.set(_tokenKey, created['token']! as String);
    return created['token']! as String;
  }

  /// 커뮤니티 API도 같은 서버 계정 토큰을 쓴다(동기화가 중지되어 있으면 쓰지 않는다)
  Future<String> serverToken() async {
    if (_base.isEmpty) throw StateError('이 빌드에는 서버 주소가 없어요');
    await _loadPause();
    return _ensureToken();
  }

  // ---------- 사진 ----------
  Future<Set<String>> _doneFiles() async => {for (final x in jsonDecode((await KvStore.get(_filesKey)) ?? '[]') as List) '$x'};

  String _mime(String id) => RegExp(r'\.png$', caseSensitive: false).hasMatch(id)
      ? 'image/png'
      : RegExp(r'\.webp$', caseSensitive: false).hasMatch(id)
          ? 'image/webp'
          : 'image/jpeg';

  Future<File> _fileOf(String id) async => File('${(await imageDir()).path}/$id');

  Future<Set<String>> _wanted() async => {for (final x in jsonDecode((await KvStore.get(_wantKey)) ?? '[]') as List) '$x'};

  /// 사진을 올린다. 서버가 받지 않은 사진(저장 공간 가득 참 등)은 건너뛰고 까닭과 함께 돌려준다(그 사진이 붙은 기록만 이번에 올리지 않는다).
  /// 연결이 끊기거나 멎으면 던진다. 한 장 올릴 때마다 적어 둬 다음에 처음부터 다시 올리지 않는다
  Future<Map<String, ApiError>> _uploadFiles(String token, List<String> ids) async {
    final failed = <String, ApiError>{};
    if (ids.isEmpty) return failed;
    final done = await _doneFiles();
    for (final id in ids) {
      if (done.contains(id)) continue;
      final f = await _fileOf(id);
      if (!f.existsSync()) continue; // 이 기기에 파일이 없으면(지워짐) 올릴 수 없다
      // 서버 한 장 한도를 넘는 사진(사진 줄이기 전에 남긴 것)은 그 자리에서 줄여 올린다. 못 줄이면 그대로 보내 서버 안내를 받는다
      if (f.lengthSync() > photoUploadMaxBytes) await _shrinkInPlace(f);
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
      try {
        // 느린 연결(초당 40KB)로도 다 올릴 시간은 준다. 그보다 멎어 있으면 끊는다(동기화 · 로그아웃이 끝나지 않았다)
        await () async {
          final req = await client.putUrl(Uri.parse('$_base/files/${Uri.encodeComponent(id)}'));
          req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
          req.headers.set(HttpHeaders.contentTypeHeader, _mime(id));
          await req.addStream(f.openRead());
          final res = await req.close();
          final text = await res.transform(utf8.decoder).join();
          if (res.statusCode < 200 || res.statusCode >= 300) throw uploadError(res.statusCode, text);
        }()
            .timeout(Duration(seconds: 30 + f.lengthSync() ~/ 40000));
      } on ApiError catch (e) {
        if (e.status == 401 || e.status >= 500) rethrow;
        failed[id] = e;
        continue;
      } on TimeoutException {
        throw StateError('사진을 올리는 동안 연결이 멎었어요. 다시 시도해 주세요.');
      } finally {
        client.close(force: true);
      }
      done.add(id);
      await KvStore.set(_filesKey, jsonEncode(done.toList()));
    }
    return failed;
  }

  /// 큰 사진을 같은 이름 그대로 줄인 JPEG로 바꾼다(가로세로 비율은 같아 갈피의 사진 비율은 그대로다)
  Future<void> _shrinkInPlace(File f) async {
    final tmp = '${f.path}.small';
    if (await shrinkPhoto(f.path, tmp) != null) await File(tmp).rename(f.path);
  }

  /// 사진 한 장을 받는다. 다 받은 뒤에만 제 이름으로 바꾼다
  /// (2026-12-17 QA: 받다가 앱이 꺼지면 반쪽 파일이 남아 계속 깨진 사진이었고, 그 기록을 고치면 서버 사진까지 반쪽으로 덮였다)
  Future<void> _download(String token, String id, File f) async {
    const wait = Duration(seconds: 20);
    final part = File('${f.path}.part');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse('$_base/files/${Uri.encodeComponent(id)}')).timeout(wait);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final res = await req.close().timeout(wait);
      if (res.statusCode != 200) {
        await res.drain<void>().timeout(wait);
        throw ApiError(res.statusCode, 'download', '사진을 받지 못했어요(${res.statusCode})');
      }
      await res.timeout(wait).pipe(part.openWrite());
      final n = part.lengthSync();
      if (n == 0 || (res.contentLength >= 0 && res.contentLength != n)) throw StateError('사진을 다 받지 못했어요');
      part.renameSync(f.path);
    } finally {
      client.close(force: true);
      if (part.existsSync()) part.deleteSync();
    }
  }

  /// 사진을 네 장씩 받는다. 못 받은 사진은 적어 두고(_wantKey) 넘어간다: 한 장 때문에 서재를 못 받지 않게. 새로 받은 수를 돌려준다
  Future<int> _downloadFiles(String token, Iterable<String> ids) async {
    final todo = <(String, File)>[];
    for (final id in {...ids}) {
      final f = await _fileOf(id);
      if (!f.existsSync()) todo.add((id, f));
    }
    if (todo.isEmpty) return 0;
    final got = <String>{}, gone = <String>{};
    var next = 0, misses = 0;
    Future<void> worker() async {
      while (next < todo.length && misses < 4) {
        final (id, f) = todo[next++];
        try {
          await _download(token, id, f);
          got.add(id);
          misses = 0;
        } on ApiError catch (e) {
          if (e.status == 401) rethrow;
          if (e.status == 404) gone.add(id); // 서버에 없는 사진은 다시 받지 않는다
        } catch (_) {
          misses++; // 연결이 안 좋으면 이번에는 그만 받는다
        }
      }
    }

    try {
      await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    } finally {
      // 서버에 있는 파일이니 다시 올리지 않는다
      if (got.isNotEmpty) await KvStore.set(_filesKey, jsonEncode({...await _doneFiles(), ...got}.toList()));
      final want = {...await _wanted(), for (final (id, _) in todo) id}..removeAll(got)..removeAll(gone);
      await KvStore.set(_wantKey, jsonEncode(want.toList()));
    }
    return got.length;
  }

  /// 지난번에 못 받은 사진을 다시 받는다
  Future<void> _downloadWanted(String token) async {
    final want = await _wanted();
    if (want.isEmpty) return;
    final used = _filesIn(buildPush(LibraryModel.instance.lib, fullDirty(LibraryModel.instance.lib), await _imageDir()).body).toSet();
    final ids = want.intersection(used);
    if (ids.length != want.length) await KvStore.set(_wantKey, jsonEncode(ids.toList()));
    if (await _downloadFiles(token, ids) > 0) photosArrived.value++;
  }

  // 서버는 지운 기록의 사진을 지운다. 다른 기기가 그 기록을 나중에 고쳐 되살리면 서버가 그 사진 id를 돌려준다:
  // 올린 표시를 지워 다음 올리기에서 기기에 있는 사진을 다시 올린다(기기에도 없으면 _dropMissingFiles가 연결을 뺀다)
  Future<void> _forgetUploaded(List<String> ids) async {
    if (ids.isEmpty) return;
    final done = await _doneFiles()..removeAll(ids);
    await KvStore.set(_filesKey, jsonEncode(done.toList()));
  }

  List<String> _filesIn(Map<String, Object?> body) => {
        for (final x in (body['bookmarks'] as List?) ?? const []) (x as Map)['photoFileId'],
        for (final x in (body['editions'] as List?) ?? const []) (x as Map)['coverFileId'],
        for (final x in (body['bindings'] as List?) ?? const []) ...[(x as Map)['coverArtFileId'], x['spineArtFileId']],
        for (final x in (body['essays'] as List?) ?? const [])
          for (final p in ((x as Map)['photos'] as List?) ?? const []) (p as Map)['fileId'],
      }.whereType<String>().toList();

  // 기기에서 지워져 올릴 수 없는 사진은 연결을 뺀다(서버 외래키에 걸려 동기화가 통째로 막히지 않게)
  Future<void> _dropMissingFiles(Map<String, List<Wire>> body) async {
    // 서버에는 있는데 아직 못 받은 사진은 빼지 않는다(빼면 서버가 그 사진을 지운다)
    final known = {...await _doneFiles(), ...await _wanted()};
    final gone = <String>{};
    for (final id in _filesIn(body)) {
      if (!known.contains(id) && !(await _fileOf(id)).existsSync()) gone.add(id);
    }
    if (gone.isEmpty) return;
    void clear(String kind, List<String> keys) {
      for (final x in body[kind] ?? const <Wire>[]) {
        for (final k in keys) {
          if (gone.contains(x[k])) x.remove(k);
        }
      }
    }

    clear('bookmarks', ['photoFileId']);
    clear('editions', ['coverFileId']);
    clear('bindings', ['coverArtFileId', 'spineArtFileId']);
    for (final x in body['essays'] ?? const <Wire>[]) {
      final photos = x['photos'];
      if (photos is! List) continue;
      final kept = [for (final p in photos) if (!gone.contains((p as Map)['fileId'])) p];
      if (kept.isEmpty) {
        x.remove('photos');
      } else {
        x['photos'] = kept;
      }
    }
  }

  // ---------- 올리기·받기 ----------
  /// 올리기 한 번의 결과: 서버가 받지 않은 항목(키 "kind:id" → 까닭)
  Future<Map<String, ApiError>> _pushBatch(String token, Map<String, Object?> body) async {
    final r = await api('POST', '/sync/push', token, {...body, 'partial': true}, const Duration(seconds: 90)) as Map?;
    // 서버의 최신 값이 이긴 항목은 이전 커서 밖에 있을 수 있다. 확인 표시 전에 처음부터 다시 읽는다
    if ((r?['skipped'] as List?)?.isNotEmpty ?? false) await KvStore.set(_revKey, '0');
    return {
      for (final x in (r?['rejected'] as List?) ?? const [])
        if (x is Map) '${x['id']}': ApiError(400, '${x['code']}', (x['message'] as String?) ?? '저장할 수 없는 기록이에요'),
    };
  }

  /// 사진을 먼저 올리고 묶음을 올린다. 못 올린 사진이 붙은 기록은 이번 묶음에서 빼고 걸린 것으로 돌려준다
  Future<Map<String, ApiError>> _pushWithFiles(String token, Map<String, List<Wire>> rows, [Map<String, Object?> more = const {}]) async {
    final failed = await _uploadFiles(token, _filesIn(rows));
    final held = <String, ApiError>{};
    final body = failed.isEmpty
        ? rows
        : {
            for (final e in rows.entries)
              e.key: [
                for (final w in e.value)
                  if (_filesIn({e.key: [w]}).where(failed.containsKey).firstOrNull case final id?) ...() {
                    held['${e.key}:${w['id']}'] = failed[id]!;
                    return const <Wire>[];
                  }() else w,
              ],
          };
    if (more.isEmpty && !body.values.any((l) => l.isNotEmpty)) return held;
    return {...held, ...await _pushBatch(token, {...body, ...more})};
  }

  /// 계정에 저장하는 꾸미기 · 목록(store/account_prefs). 바뀐 것이 있을 때만 따로 보낸다. 서버가 받지 않은 값은 다시 보내도 같아 올린 것으로 친다
  Future<Map<String, ApiError>> _pushPrefs(String token) async {
    final rejected = <String, ApiError>{};
    await AccountPrefs.instance.load();
    while (_prefsSupported) {
      final rows = Map.fromEntries(AccountPrefs.instance.unsent.entries.take(1000));
      if (rows.isEmpty) break;
      rejected.addAll(await _pushBatch(token, {
        'prefs': [for (final e in rows.entries) {'key': e.key, 'value': e.value.value, 'updatedAt': e.value.at}],
      }));
      await AccountPrefs.instance.sent(rows);
    }
    return rejected;
  }

  Future<Map<String, ApiError>> _pushOnce(String token) async {
    final model = LibraryModel.instance;
    await model.load();
    await model.flushPending();
    var pendingRows = await readPending();
    final dirty = {for (final e in pendingRows.entries) e.key: (deleted: e.value.deleted, at: e.value.at)};
    final dir = await _imageDir();
    final built = buildPush(model.lib, dirty, dir);
    if (built.count != dirty.length) {
      // 서재에 이미 없는 항목의 올릴 표시는 보낼 것이 없다(다른 기기가 지운 항목): 치우고 나머지를 올린다
      final have = {for (final e in built.body.entries) for (final w in e.value) '${e.key}:${w['id']}'};
      final stale = {for (final e in pendingRows.entries) if (!have.contains(e.key)) e.key: e.value};
      await acknowledgePending(stale, null);
      pendingRows = {for (final e in pendingRows.entries) if (have.contains(e.key)) e.key: e.value};
    }
    // 감상을 모르는 서버에는 감상을 빼고 보낸다. 보내지 않은 감상은 확인하지 않아 서버가 알게 되면 그때 올라간다
    final body = _essaysSupported ? built.body : withoutEssays(built.body);
    final ackable = _essaysSupported ? pendingRows : ackableWithoutEssays(pendingRows);
    await _dropMissingFiles(body);
    final saved = await layoutState();
    // 예시 책장 자리(exampleLayoutAt)는 올리지 않는다: 새 폰에서 로그인하면 받기 전에 올라가 진짜 책장을 덮을 수 있다
    final layout = saved.dirty && saved.json != null && saved.at != exampleLayoutAt ? {'layoutJson': saved.json, 'version': 2, 'updatedAt': saved.at ?? DateTime.now().toUtc().toIso8601String()} : null;
    final layoutRevision = saved.dirty ? saved.revision : null;
    // 연도 책장은 그 책·장정과 같은 요청이나 그 뒤 요청에 보낸다(서버 외래키). 연도 책장을 모르는 서버(재배포 전)에는 보내지 않는다
    final unsynced = _bookcasesSupported ? await unsyncedBookcaseIds() : <String>{};
    final cases = unsynced.isEmpty ? <Bookcase>[] : [for (final c in await readBookcases()) if (unsynced.contains(c.id)) c];
    final bookcases = cases.isEmpty ? null : [for (final c in cases) bookcaseToWire(c)];
    final more = {'layout': ?layout, 'bookcases': ?bookcases};
    final rejected = <String, ApiError>{};
    // 서버가 받은 항목만 확인한다. 걸린 항목은 올릴 표시를 남겨 다음에 다시 올린다
    Future<void> ack(Iterable<MapEntry<String, ({bool deleted, String at, int revision})>> rows, {bool rest = true}) async {
      // 책이 걸렸으면 서버 책장에는 그 책 자리가 빠져 있다: 배치도 다음에 다시 올린다
      final shelfDone = !rejected.keys.any((k) => k == 'layout' || k.startsWith('books:'));
      await acknowledgePending({for (final e in rows) if (!rejected.containsKey(e.key)) e.key: e.value}, rest && shelfDone ? layoutRevision : null);
      if (rest) await markBookcasesSynced([for (final c in cases) if (!rejected.containsKey('bookcases:${c.id}')) c.id]);
    }

    // 보낼 것이 없거나 감상뿐인데 서버가 감상을 모르면 빈 요청을 보내지 않는다
    if (!body.values.any((l) => l.isNotEmpty) && more.isEmpty) {
      await ack(ackable.entries);
      return rejected;
    }
    // 서버는 종류별 한 요청에 1,000개까지만 받는다. 큰 서재는 참조 순서대로 나눠 보내고 성공한 묶음만 확인한다
    const kinds = ['editions', 'books', 'bindings', 'rounds', 'sessions', 'bookmarks', 'essays'];
    if (kinds.any((k) => (body[k]?.length ?? 0) > 1000)) {
      for (final kind in kinds) {
        final items = body[kind] ?? const <Wire>[];
        for (var off = 0; off < items.length; off += 1000) {
          final chunk = items.sublist(off, (off + 1000).clamp(0, items.length));
          rejected.addAll(await _pushWithFiles(token, {kind: chunk}));
          final sent = {for (final it in chunk) '$kind:${it['id']}'};
          await ack(pendingRows.entries.where((e) => sent.contains(e.key)), rest: false);
        }
      }
      if (more.isNotEmpty) rejected.addAll(await _pushBatch(token, more));
      await ack(const []);
      return rejected;
    }
    rejected.addAll(await _pushWithFiles(token, body, more));
    await ack(ackable.entries);
    return rejected;
  }

  /// 지워질 뻔한 책을 되살렸으면 true(바로 다시 올려야 한다)
  Future<bool> _pullAll(String token) async {
    var since = int.tryParse((await KvStore.get(_revKey)) ?? '0') ?? 0;
    var epoch = int.tryParse((await KvStore.get(_epochKey)) ?? '0') ?? 0;
    // 처음부터 받는 동안은 연도 책장을 남기지 않는다. 끝까지 받으면 지운다
    if (since == 0) await KvStore.set(pullAllKey, '1');
    final model = LibraryModel.instance;
    await model.load();
    final dir = await _imageDir();
    var booksChanged = false, revived = false;
    try {
      for (var guard = 0; guard < 200; guard++) {
        final p = (await api('GET', '/sync/pull?since=$since&limit=500', token, null, const Duration(seconds: 45)))! as Map<String, Object?>;
        if (p['bookcases'] is List) _bookcasesSupported = true;
        if (serverKnowsEssays(p)) _essaysSupported = true;
        if (p['prefs'] case final List<Object?> prefs) {
          _prefsSupported = true;
          await adoptPrefs(prefs);
        }
        // 새 서버에서 예전 커서가 놓쳤을 수 있는 기록을 한 번 처음부터 다시 받는다
        if (((p['syncEpoch'] as num?) ?? 0) >= 2 && epoch < 2) {
          await KvStore.set(_revKey, '0');
          await KvStore.set(_epochKey, '2');
          epoch = 2;
          if (since != 0) {
            since = 0;
            await KvStore.set(pullAllKey, '1');
            continue;
          }
        }
        final tried = <String>{};
        var applied = false;
        for (var retry = 0; retry < 20; retry++) {
          await model.flushPending();
          final pendingRows = await readPending();
          final m = mergeRemote(model.lib, p, dir, {for (final e in pendingRows.entries) e.key: (deleted: e.value.deleted, at: e.value.at)});
          final files = [for (final id in m.files) if (!tried.contains(id)) id];
          if (files.isNotEmpty) {
            await _downloadFiles(token, files); // 사진을 먼저 받아 두고 서재에 반영한다(못 받은 사진은 적어 두고 나중에)
            tried.addAll(files);
            continue; // 받는 동안 바뀐 로컬 기록을 다시 비교한다
          }
          if (m.writes.isNotEmpty || m.erases.isNotEmpty) {
            await model.applyRemote(m.writes, m.erases, seen: pendingRows.values.fold<int>(0, (a, p) => p.revision > a ? p.revision : a));
            booksChanged = true;
          }
          if (m.revives.isNotEmpty) {
            revived = true;
            final at = nowIso();
            await model.revive([
              for (final r in m.revives) (kind: r.kind, id: r.id, item: renewedItem(r.item, at)),
            ]);
          }
          applied = true;
          break;
        }
        if (!applied) throw StateError('변경을 받아오지 못했어요. 다시 시도해 주세요');
        // 받은 배치는 저장과 화면을 한 번에 바꾼다(placement_store adoptRemote)
        if (p['layout'] case final Map<String, Object?> l?) await PlacementStore.instance.adoptRemote(l['layoutJson']! as String, l['updatedAt']! as String);
        if (p['bookcases'] case final List<Object?> list when list.isNotEmpty) {
          final unsynced = await unsyncedBookcaseIds();
          for (final c in list.map(bookcaseFromWire).whereType<Bookcase>()) {
            // 이 기기에서 고치고 아직 못 올린 지난해 책장이 더 새로우면 지킨다(곧 올라간다)
            final mine = unsynced.contains(c.id) ? BookcaseStore.instance.of(c.year) : null;
            if (mine != null && mine.updatedAt != mine.createdAt && DateTime.parse(mine.updatedAt).isAfter(DateTime.parse(c.updatedAt))) continue;
            await writeBookcase(keepNotes(c, BookcaseStore.instance.of(c.year)), synced: true);
          }
          await BookcaseStore.instance.load();
        }
        since = ((p['rev'] as num?) ?? since).toInt();
        await KvStore.set(_revKey, '$since');
        if (p['more'] != true) {
          await KvStore.remove(pullAllKey);
          await endLayoutWait();
          break;
        }
      }
    } finally {
      // 받은 책·배치로 책장을 다시 그린다. 중간에 끊겨도 받은 데까지 보인다
      if (booksChanged) await PlacementStore.instance.reload(remote: true);
    }
    if (booksChanged) booksPulled.value++;
    _pulled = true;
    if (firstPull) {
      firstPull = false;
      notifyListeners();
    }
    // 받는 동안 이 기기에서 꽂은 책은 받은 책장의 빈자리에 다시 꽂는다
    await PlacementStore.instance.placeStrays();
    await _downloadWanted(token);
    return revived;
  }

  Future<void> _requireSafeServer(String token) async {
    if (_verifiedToken == token) return;
    final r = (await api('GET', '/sync/pull?since=0&limit=1', token))! as Map;
    if (r['bookcases'] is List) _bookcasesSupported = true;
    if (serverKnowsEssays(r)) _essaysSupported = true;
    if (r['prefs'] is List) _prefsSupported = true;
    // 낮은 revision이 나중에 커밋되면 변경을 놓칠 수 있는 구 서버에는 쓰지 않는다
    if (((r['syncEpoch'] as num?) ?? 0) < 2) throw StateError('서버 동기화 업데이트가 필요해요. 기록은 기기에 보관하고 있어요.');
    _verifiedToken = token;
  }

  Future<void> syncNow() async {
    if (_base.isEmpty) return;
    if (loginRequired && !loggedIn) return; // 로그인 전: 로그인 화면이 계정을 만든다
    try {
      await _loadPause();
    } catch (e) {
      _set(state: SyncState.error, error: '$e');
      return;
    }
    if (paused) return;
    if (_linking || _running) {
      _again = true;
      return;
    }
    _running = true;
    BookcaseStore.instance.syncBusy = true;
    _runningDone = Completer<void>();
    _set(state: SyncState.syncing, error: null);
    try {
      final token = await _ensureToken();
      // 올리기와 받기 가운데 하나가 서버에서 거절돼도 다른 하나는 한다(2026-12-17 QA: 올리기가 걸리면 받기까지 영영 멈췄다). 연결 문제 · 인증 만료는 바로 그만둔다
      ApiError? failed;
      Future<void> tolerate(Future<void> Function() f) async {
        try {
          await f();
        } on ApiError catch (e) {
          if (e.status == 401) rethrow;
          failed ??= e;
        }
      }

      var rejected = const <String, ApiError>{};
      try {
        await _requireSafeServer(token);
        if (_prefsSupported) await AccountPrefs.instance.fullOnce(() => KvStore.set(_revKey, '0'));
        // 켠 뒤 처음이거나, 해가 바뀌어 지난해 책장을 남겨야 하면 받기부터
        if (!_pulled || await BookcaseStore.instance.dueYear() != null) {
          _pulled = false;
          await tolerate(() => _pullAll(token));
        }
        // 해가 바뀌었으면 그해 책장을 남긴다: 가장 최근 모습을 받은 뒤, 올리기 전에
        if (_pulled) {
          await BookcaseStore.instance.checkYear(afterPull: true).catchError((Object e, StackTrace st) {
            ErrorLog.instance.capture(e, st);
            return null;
          });
        }
        Future<void> push() => tolerate(() async {
          for (var attempt = 0; attempt < 2; attempt++) {
            try {
              rejected = {...await _pushOnce(token), ...await _pushPrefs(token)};
              if (attempt > 0 || _refilled || !rejected.values.any((e) => e.code == 'missing_reference')) return;
            } on ApiError catch (e) {
              if (attempt > 0 || (e.code != 'missing_files' && e.code != 'missing_reference')) rethrow;
              if (e.code == 'missing_files') {
                await _forgetUploaded(e.files); // 서버가 정리한 사진을 되살린 기록이 쓴다 → 다시 올린다
                continue;
              }
            }
            _refilled = true;
            await queueAllChanges(fullDirty(LibraryModel.instance.lib)); // 부모가 서버에 없다 → 전부 올려 참조를 채운다
          }
        });
        await push();
        var revived = false;
        await tolerate(() async => revived = await _pullAll(token));
        // 되살린 책의 책 정보 · 장정은 바로 올린다: 늦으면 다른 기기에 제목도 표지도 없는 책으로 보인다(2026-12-17 QA)
        if (revived && failed == null) await push();
      } on ApiError catch (e) {
        if (e.status == 401) {
          // 연결만 끊긴 계정: 멈추지 않고 앱을 막는다. 다른 폰에서 다시 연결하면 다음 동기화에서 저절로 풀린다
          if (e.code.startsWith('relink_')) {
            await _setRelink(e.code.substring('relink_'.length));
            rethrow;
          }
          if (!deletionPending) await _pauseCloud();
          throw StateError('계정 인증이 만료됐거나 삭제되어 동기화를 중지했어요. 기기의 기록은 남아 있어요.');
        }
        rethrow;
      }
      await _setRelink(null); // 서버가 이 계정을 받아 주었다
      if (failed != null) throw failed!;
      // 서버가 받지 않은 항목: 나머지는 다 올렸다. 까닭을 동기화 화면에 보이고(올리지 못한 변경 수와 함께) 무엇이 걸리는지 오류 기록으로 남긴다
      if (rejected.isNotEmpty) {
        lastError = rejected.values.first.message;
        for (final c in {for (final e in rejected.entries) '${e.key.split(':').first} ${e.value.code}'}) {
          ErrorLog.instance.capture(StateError('push rejected $c'), null);
        }
      }
      _set(state: SyncState.idle, lastAt: DateTime.now().toUtc().toIso8601String());
      if (!_providersChecked) _refreshProviders();
      if (!_accountChecked) {
        _accountChecked = true;
        _refreshAccount(token);
      }
    } catch (e) {
      _set(state: paused ? SyncState.off : SyncState.error, error: errorText(e));
      _schedule(const Duration(minutes: 1)); // 연결이 안 되면 1분 뒤 다시
    } finally {
      _running = false;
      BookcaseStore.instance.syncBusy = false;
      await _refreshPending().catchError((_) {});
      _runningDone?.complete();
      _runningDone = null;
      if (_again) {
        _again = false;
        _schedule(const Duration(seconds: 1));
      }
    }
  }

  /// 새해에 지난해 책장을 남기기 전에 서버의 가장 최근 모습부터 받는다(store/bookcase_store). 동기화가 켜져 있으면 true(받은 뒤 syncNow가 남긴다)
  Future<bool> pullForYear() async {
    if (!active) return false;
    await syncNow();
    return true;
  }

  /// 서버 계정만 삭제한다. 요청 전에 동기화를 영구 중지하고, 진행 중인 쓰기가 끝난 뒤 요청한다.
  /// reason: 고른 탈퇴 이유(withdraw_reason_sheet.dart의 열쇠, 고르지 않았으면 빈 글자). 서버는 계정 번호 없이 통계로만 남긴다
  Future<void> deleteCloudAccount({String reason = ''}) async {
    if (_base.isEmpty) throw StateError('서버 주소가 설정되지 않았어요');
    if (_linking) throw StateError('로그인 처리가 끝난 뒤 다시 시도해 주세요');
    _linking = true;
    try {
      await _loadPause();
      final token = await KvStore.get(_tokenKey);
      if (token == null) throw StateError('삭제할 서버 계정 인증이 없어요');
      final retry = deletionPending;
      await _pauseCloud(deleting: true);
      await _runningDone?.future;
      try {
        await api('DELETE', '/me', token, {'confirmation': 'DELETE', if (reason.isNotEmpty) 'reason': reason});
      } on ApiError catch (e) {
        // 다시 요청했는데 서버가 이 계정을 모른다: 지난 요청이 받아들여졌고 응답만 잃은 것이다
        if (!(retry && e.status == 401)) rethrow;
      }
      // 서버 접수 확인을 먼저 기록한다. 이후 정리 도중 종료돼도 삭제 대기 상태로 갇히지 않는다(폰 비우기가 남았으면 다음에 켤 때 마저 한다)
      if (loginRequired) await markWipe();
      await KvStore.set(_pauseKey, '1');
      deletionPending = false;
      await KvStore.remove(_tokenKey);
      await KvStore.remove(_revKey);
      await KvStore.remove(_filesKey);
      _verifiedToken = null;
      _accountChecked = false;
      await _rememberLogin(null);
      _setAccount((kakao: false, google: false, apple: false, nickname: ''));
      if (loginRequired) {
        // 로그인 없이는 앱을 쓰지 않으므로 이 폰의 기록도 지우고 로그인 화면으로 돌아간다
        await wipeLocalData();
        _forgetAccount();
        _set(state: SyncState.idle, error: null);
      } else {
        _set(state: SyncState.off, error: null);
      }
    } finally {
      _linking = false;
    }
  }

  /// 로그아웃 전에: 올리지 못한 변경을 지금 올려 보고, 그래도 남은 수를 돌려준다
  Future<int> flushBeforeLogout() async {
    await _loadPause();
    if (!paused) {
      await syncNow();
      await _runningDone?.future;
    }
    await _refreshPending();
    return pending;
  }

  /// 로그아웃: 이 폰의 기록·사진·토큰을 지우고 로그인 화면으로(서버 기록은 그대로라 다시 로그인하면 받아 온다)
  Future<void> logout() async {
    if (_linking) throw StateError('로그인 처리가 끝난 뒤 다시 시도해 주세요');
    _linking = true;
    try {
      _timer?.cancel();
      _timer = null;
      _again = false;
      await _runningDone?.future;
      final token = await KvStore.get(_tokenKey);
      await wipeLocalData(); // 토큰·계정 사본·중지 표시도 함께 지운다
      _forgetAccount();
      // 서버에서도 이 폰의 토큰을 못 쓰게 한다. 폰을 먼저 비워, 실패해도 로그아웃은 끝난다(한 해 동안 쓰지 않은 토큰은 서버가 받지 않는다)
      if (token != null) api('POST', '/auth/logout', token).ignore();
      _set(state: SyncState.idle, error: null);
    } finally {
      _linking = false;
    }
  }

  /// 사용자가 명시적으로 원할 때만 새 서버 계정을 만들고 이 기기의 기록을 다시 올린다
  Future<void> resumeCloudSync() async {
    await _loadPause();
    if (deletionPending) throw StateError('계정 삭제 요청을 먼저 완료해 주세요.');
    if (_linking || _running) throw StateError('진행 중인 작업이 끝난 뒤 다시 시도해 주세요.');
    // 중지 표시를 먼저 지운다: 토큰만 지우고 꺼지면 다음에 켤 때 탈퇴한 폰으로 보고 기록을 비운다(loadLocalState)
    for (final k in [_pauseKey, _tokenKey, _revKey, _filesKey]) {
      await KvStore.remove(k);
    }
    paused = false;
    _verifiedToken = null;
    _accountChecked = false;
    _pulled = false;
    _refilled = false;
    _setAccount((kakao: false, google: false, apple: false, nickname: ''));
    _set(state: SyncState.idle, error: null);
    await syncNow();
  }

  // ---------- 소셜 로그인(선택) ----------
  // 공급자의 코드는 서버에서 교환한다. 앱은 기기 토큰에 묶인 일회용 티켓만 받는다

  Future<({bool ok, bool cancelled, bool switched, String message})> linkKakao() => _linkSocial('kakao');
  Future<({bool ok, bool cancelled, bool switched, String message})> linkApple() => _linkSocial('apple');
  Future<({bool ok, bool cancelled, bool switched, String message})> linkGoogle() => _linkSocial('google');

  Future<({bool ok, bool cancelled, bool switched, String message})> _linkSocial(String provider) async {
    ({bool ok, bool cancelled, bool switched, String message}) fail(String m, {bool cancelled = false}) => (ok: false, cancelled: cancelled, switched: false, message: m);
    if (_base.isEmpty) return fail('이 빌드에는 서버 주소가 없어요');
    if (_linking) return fail('로그인 처리 중이에요');
    _linking = true;
    var syncAfter = false;
    try {
      // 기존 계정의 받기 커서가 새 계정에 기록되지 않도록 동기화와 계정 변경을 겹치지 않는다
      await _runningDone?.future;
      await _loadPause();
      if (paused) throw StateError('동기화가 중지되어 있어요. 먼저 동기화를 다시 시작해 주세요.');
      // 앱 안 로그인(SDK) 창을 먼저 띄운다. 서버 계정은 로그인이 된 뒤에 만든다: 먼저 만들면 창을 그냥 닫은 사람도 서버에 빈 계정으로 남아
      // 가입한 사람처럼 보였다(2026-12-17 사용자 '로그인 창을 닫으면 회원가입이 안 된 걸로 봐야 되는 거 아닌가').
      // SDK가 실패하면(설정·기기 문제) 브라우저 흐름으로 넘어간다
      Map<String, String>? cred;
      if (nativeLoginServer && nativeLoginAvailable(provider)) {
        try {
          cred = await nativeLogin(provider);
        } on NativeLoginCancelled {
          return fail('로그인을 취소했어요', cancelled: true);
        } catch (e) {
          debugPrint('[login] $provider 앱 안 로그인 실패, 브라우저로: $e');
        }
      }
      final saved = await KvStore.get(_tokenKey);
      var token = await _ensureToken();
      // 지난 로그인의 응답만 잃었으면(끊김 · 시간 초과) 남아 있는 기기 토큰은 서버에서 이미 지워졌다: 새로 만들어 이어 간다
      // (2026-12-17 QA: 누를 때마다 인증 오류가 나고 앱 데이터를 지우기 전에는 풀 길이 없었다)
      if (saved != null && !loggedIn) {
        try {
          await api('GET', '/me', token);
        } on ApiError catch (e) {
          if (e.status != 401) rethrow;
          for (final k in [_tokenKey, _revKey, _filesKey, _wantKey]) {
            await KvStore.remove(k);
          }
          token = await _ensureToken();
        }
      }
      // 앱 안 로그인으로 받은 토큰은 서버가 확인한다
      Map? c;
      if (cred != null) c = (await api('POST', '/auth/$provider/native', token, {...cred, 'accountLifecycle': '1'}))! as Map;
      if (c == null) {
        final returnUrl = 'chaekjang://auth/$provider';
        final start = (await api('POST', '/auth/$provider/start', token, {'returnUrl': returnUrl, 'accountLifecycle': '1'}))! as Map;
        final back = await openAuthSession(start['url']! as String);
        if (back != null && (back.scheme != 'chaekjang' || back.host != 'auth' || back.path != '/$provider')) return fail('로그인 응답 주소가 올바르지 않아요');
        if (back == null) return fail('로그인을 취소했어요', cancelled: true);
        final q = back.queryParameters;
        if (q['error'] == 'mismatch') return fail('처음 쓰던 계정이 아니에요. 전에 로그인한 계정으로 다시 연결해 주세요');
        // expired: 로그인 창을 오래 열어 두어 서버의 로그인 요청이 끝났다(서버 안내 페이지의 '앱으로 돌아가기')
        if (q['error'] != null) {
          return fail(switch (q['error']) {
            'denied' => '로그인을 취소했어요',
            'expired' => '로그인 시간이 지났어요. 다시 시도해 주세요',
            _ => '로그인을 마치지 못했어요. 잠시 뒤 다시 시도해 주세요',
          }, cancelled: q['error'] == 'denied');
        }
        final ticket = q['ticket'];
        if (ticket == null) return fail('로그인 응답을 읽지 못했어요');
        c = (await api('POST', '/auth/$provider/claim', token, {'ticket': ticket}))! as Map;
      }
      final switched = c['switched'] == true;
      final nickname = (c['nickname'] as String?) ?? '';
      if (switched) {
        // 다른 계정으로 바뀌었다: 처음부터 받고, 이 기기 기록을 모두 올린다
        await KvStore.set(_revKey, '0');
        await KvStore.set(_filesKey, '[]');
        await LibraryModel.instance.flushPending();
        await queueAllChanges(fullDirty(LibraryModel.instance.lib));
        await AccountPrefs.instance.queueAll();
      }
      // 빈 폰으로 로그인했다: 서버의 책장을 다 받을 때까지 이 폰의 책장이 앞서지 않게 하고, 홈은 가져오는 중임을 보인다
      if (!loggedIn && LibraryModel.instance.lib.books.isEmpty) {
        await beginLayoutWait();
        firstPull = true;
      }
      final newToken = c['token']! as String;
      await KvStore.set(_tokenKey, newToken);
      await _setRelink(null);
      await _rememberLogin(provider);
      _verifiedToken = null;
      _pulled = false;
      _refilled = false;
      _setAccount(
        switched
            ? (kakao: provider == 'kakao', google: provider == 'google', apple: provider == 'apple', nickname: nickname)
            : (kakao: account.kakao || provider == 'kakao', google: account.google || provider == 'google', apple: account.apple || provider == 'apple', nickname: nickname),
        mails: switched ? const {} : null,
      );
      // 연결된 로그인·이메일을 서버에서 다시 받는다
      _refreshAccount(newToken).ignore();
      syncAfter = true;
      return (ok: true, cancelled: false, switched: switched, message: nickname);
    } catch (e) {
      return fail(errorText(e));
    } finally {
      _linking = false;
      if (syncAfter || _again) {
        _again = false;
        _schedule(const Duration(milliseconds: 500));
      }
    }
  }

  Future<void> _refreshAccount(String token) async {
    try {
      final me = (await api('GET', '/me', token))! as Map;
      if (await KvStore.get(_tokenKey) != token) return;
      final a = (kakao: me['kakao'] == true, google: me['google'] == true, apple: me['apple'] == true, nickname: (me['nickname'] as String?) ?? '');
      final m = _emailsOf(me['emails']);
      if (a != account || !mapEquals(m, emails)) _setAccount(a, mails: m);
    } catch (_) {
      // 표시용이라 실패해도 동기화는 계속한다
    }
  }

  void _schedule(Duration d) {
    if (_base.isEmpty || paused) return;
    _timer?.cancel();
    _timer = Timer(d, () {
      _timer = null;
      syncNow();
    });
  }

  /// 앱 시작 때 한 번: 바뀔 때마다 4초 뒤 묶어 올리고, 앱이 다시 앞으로 오면 받아 온다
  void start() {
    if (_started || _base.isEmpty) return;
    _started = true;
    BookcaseStore.instance.pullFirst = pullForYear;
    _refreshProviders();
    _loadPause().catchError((Object e) => _set(state: SyncState.error, error: '$e'));
    _refreshPending().catchError((_) {});
    KvStore.get(_accountKey).then((raw) {
      try {
        if (raw == null) return;
        final a = jsonDecode(raw) as Map;
        account = (kakao: a['kakao'] == true, google: a['google'] == true, apple: a['apple'] == true, nickname: (a['nickname'] as String?) ?? '');
        emails = _emailsOf(a['emails']);
        notifyListeners();
      } catch (_) {
        // 깨진 값은 무시
      }
    });
    localDataChanged.addListener(() {
      _refreshPending().catchError((_) {});
      _schedule(const Duration(seconds: 4));
    });
    WidgetsBinding.instance.addObserver(this);
    _schedule(const Duration(milliseconds: 1500));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _refreshProviders();
    _schedule(const Duration(milliseconds: 500));
  }
}

const _keep = Object();
