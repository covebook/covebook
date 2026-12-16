// 홈 팝업을 서버에 묻고 알리기(2026-12-17 사용자 '홈 화면에 팝업창을 백엔드로 띄울 수 있게, 관리자 페이지에서 몇 번 보이게 할 건지').
// 운영자가 관리자 화면(admin.html 홈 팝업)에서 만들고 켠다. 누구에게 몇 번 · 언제까지 보일지는 서버가 정하고(server popups.go), 앱은 받은 것을 띄운다.
// 언제 띄울지 · 모양은 features/home/home_popup.dart
library;

import 'dart:convert';
import 'dart:io';

import '../db/kv_store.dart';
import 'sync.dart' show ApiError, SyncService, api, syncBase, syncTokenKey;

/// image: 그림 번호(없으면 빈 글). link: 앱 안 화면 이름이나 https 주소. again: 닫아도 또 보일 수 있는지
typedef HomePopup = ({int id, String title, String body, String image, String button, String link, bool again});

/// 서버 답 {"popup": null | {...}}을 읽는다. 제목이 없으면 띄우지 않는다
HomePopup? popupOf(Object? r) {
  final m = r is Map ? r['popup'] : null;
  if (m is! Map) return null;
  final id = (m['id'] as num?)?.toInt() ?? 0;
  String s(String k) => '${m[k] ?? ''}'.trim();
  if (id <= 0 || s('title').isEmpty) return null;
  return (id: id, title: s('title'), body: s('body'), image: s('image'), button: s('button'), link: s('link'), again: m['again'] == true);
}

String popupImageUrl(String id) => '${syncBase.replaceAll(RegExp(r'/+$'), '')}/popups/images/$id';

/// 아직 서버에 알리지 못한 일. '다시 보지 않기'를 오프라인에서 눌러도 잊지 않게 남겨 두었다가, 다음에 물어 보기 전에 먼저 보낸다
const _pendingKey = 'popup-events';

/// 지금 띄울 팝업. 로그인하지 않았거나 서버 없는 빌드면 null. 서버에 닿지 못하면 던진다
Future<HomePopup?> nextPopup() async {
  final sync = SyncService.instance;
  if (syncBase.isEmpty || !sync.loggedIn || sync.paused) return null;
  final token = await KvStore.get(syncTokenKey);
  if (token == null) return null;
  await _flush(token);
  return popupOf(await api('GET', '/popups/next?platform=${Platform.isIOS ? 'ios' : 'android'}', token));
}

/// 팝업에서 일어난 일을 알린다: shown 띄웠다 · click 단추를 눌렀다 · hide 다시 보지 않기
Future<void> logPopup(int id, String event) => _chain = _chain.catchError((_) {}).then((_) async {
      await KvStore.set(_pendingKey, jsonEncode([...await _pending(), [id, event]]));
      final token = await KvStore.get(syncTokenKey);
      if (token != null) await _send(token);
    }).catchError((_) {}); // 못 보낸 것은 남아 있다

Future<void> _flush(String token) => _chain = _chain.catchError((_) {}).then((_) => _send(token));

/// 차례로 하나씩(단추를 누르면 shown · click이 잇달아 온다)
Future<void> _chain = Future.value();

Future<List<Object?>> _pending() async {
  try {
    final v = jsonDecode(await KvStore.get(_pendingKey) ?? '[]');
    return v is List ? v.take(50).toList() : const [];
  } catch (_) {
    return const [];
  }
}

Future<void> _send(String token) async {
  var left = await _pending();
  while (left.isNotEmpty) {
    if (left.first case [final num id, final String event]) {
      try {
        await api('POST', '/popups/${id.toInt()}/events', token, {'event': event});
      } on ApiError catch (e) {
        if (e.status >= 500 || e.status == 401 || e.status == 429) rethrow;
        // 그사이 지운 팝업(404)이면 알릴 곳이 없다
      }
    }
    left = left.sublist(1);
    left.isEmpty ? await KvStore.remove(_pendingKey) : await KvStore.set(_pendingKey, jsonEncode(left));
  }
}
