// 홈 팝업을 서버에 묻고 알리기(2026-12-17 사용자 '홈 화면에 팝업창을 백엔드로 띄울 수 있게, 관리자 페이지에서 몇 번 보이게 할 건지').
// 운영자가 관리자 화면(admin.html 홈 팝업)에서 만들고 켠다. 누구에게 몇 번 · 언제까지 보일지는 서버가 정하고(server popups.go), 앱은 받은 것을 띄운다.
// 언제 띄울지 · 모양은 features/home/home_popup.dart
// 팝업은 '알림'에도 남는다(2026-12-17 사용자 '종 아이콘에 빨간 점, 알림에 기록, 누르면 페이지 따로'): 목록은 features/iap/notices_screen.dart,
// 누르면 열리는 페이지는 features/home/news_screen.dart, 안 읽은 수는 [newsUnread]
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;

import '../db/kv_store.dart';
import 'sync.dart' show ApiError, SyncService, api, syncBase, syncTokenKey;

/// detail: 페이지에서 body 아래로 이어지는 자세한 글. image: 그림 번호(없으면 빈 글). link: page(이 안내의 페이지) · 앱 안 화면 이름 · https 주소.
/// at: 올린 때. unread: 알림에 남고 아직 안 읽었다. again: 닫아도 또 보일 수 있는지
typedef HomePopup = ({int id, String title, String body, String detail, String image, String button, String link, DateTime? at, bool unread, bool again});

/// 알림에 남은 안 읽은 안내 수(서버 값). 책장 머리 종의 빨간 점과 내 정보 '새 알림 N개'가 결제 고지 수와 더해 쓴다
final newsUnread = ValueNotifier<int>(0);

void _setUnread(Object? r) {
  final n = r is Map ? r['unread'] : null;
  if (n is num) newsUnread.value = n.toInt();
}

/// 서버 답 {"popup": null | {...}}을 읽는다. 제목이 없으면 띄우지 않는다
HomePopup? popupOf(Object? r) => r is Map ? _popup(r['popup']) : null;

HomePopup? _popup(Object? m) {
  if (m is! Map) return null;
  final id = (m['id'] as num?)?.toInt() ?? 0;
  String s(String k) => '${m[k] ?? ''}'.trim();
  if (id <= 0 || s('title').isEmpty) return null;
  return (
    id: id,
    title: s('title'),
    body: s('body'),
    detail: s('detail'),
    image: s('image'),
    button: s('button'),
    link: s('link'),
    at: DateTime.tryParse(s('at')),
    unread: m['unread'] == true,
    again: m['again'] == true,
  );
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
  final r = await api('GET', '/popups/next?platform=$_platform', token);
  _setUnread(r);
  return popupOf(r);
}

String get _platform => Platform.isIOS ? 'ios' : 'android';

/// 알림에 남은 안내(최근에 올린 것부터). 로그인하지 않았거나 서버 없는 빌드면 빈 목록. 서버에 닿지 못하면 던진다
Future<List<HomePopup>> fetchNews() async {
  final sync = SyncService.instance;
  if (syncBase.isEmpty || !sync.loggedIn || sync.paused) return const [];
  final token = await KvStore.get(syncTokenKey);
  if (token == null) return const [];
  await _flush(token);
  try {
    final r = await api('GET', '/popups?platform=$_platform', token);
    _setUnread(r);
    return [for (final m in r is Map && r['items'] is List ? r['items'] as List : const []) ?_popup(m)];
  } on ApiError catch (e) {
    if (e.status == 404) return const []; // 옛 서버
    rethrow;
  }
}

/// 이미 읽음으로 친 안내(앱을 켜 둔 동안): 팝업에서 누르고 알림에서 또 봐도 안 읽은 수를 두 번 빼지 않는다
final _read = <int>{};

/// 이 안내를 읽은 것으로 친다(점을 바로 끈다). 서버에는 부르는 쪽이 알린다(click · hide · read)
void markNewsSeen(HomePopup p) {
  if (p.unread && _read.add(p.id) && newsUnread.value > 0) newsUnread.value--;
}

/// 계정이 바뀌거나 로그아웃할 때 비운다
void clearNews() {
  _read.clear();
  newsUnread.value = 0;
}

/// 팝업에서 일어난 일을 알린다: shown 띄웠다 · click 단추를 눌렀다 · hide 다시 보지 않기 · read 알림에서 봤다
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
