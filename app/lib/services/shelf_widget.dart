// 홈 화면 책장 위젯(Android · iOS 17+, 2026-12-23 사용자 'ios랑 안드로이드 둘 다 통일해야지'): 책장 위 칸들의 그림을 위젯에 넘긴다.
// 그림은 ui/widget_row_art.dart가 만들고(벽까지 · 판과 책만), 네이티브(Android ShelfWidgetChannel, iOS AppDelegate ShelfWidgetBridge)는
// 받아 둔 칸을 위젯 크기에 맞춰 이어 붙이고 모서리를 다듬기만 한다.
// 칸 열쇠: 그림이 같은지 가린다(같은 칸은 다시 그리지도 넘기지도 않는다). 칸 수가 줄면 네이티브가 그 아래 칸을 버린다
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../ui/widget_row_art.dart';

/// 마지막으로 위젯에 넘긴 칸들의 책 id(위에서부터). 읽는 책 위젯(services/reading_widget.dart)이 이 책들의 제목 · 표지 · 갈피를 넘긴다
final shelfWidgetBookIds = ValueNotifier<List<String>>(const []);

/// 위젯 칸 수 상한(안드로이드 4단, 아이폰은 가장 큰 위젯이 두 단)
int get widgetRowsMax => Platform.isIOS ? 2 : 4;

bool get _hasWidget => Platform.isAndroid || Platform.isIOS;

const _channel = MethodChannel('app.covebook/shelf_widget');

/// 짧은 해시(djb2를 36진수로)
String widgetHash(String s) {
  var h = 5381;
  for (final c in s.codeUnits) {
    h = ((h << 5) + h + c) & 0xFFFFFFFF;
  }
  return h.toRadixString(36);
}

/// 위젯이 지금 가진 칸 열쇠(위에서부터). null이면 아직 묻지 않았다(앱을 켤 때마다 같은 칸을 다시 그리지 않게 한 번 묻는다)
List<String>? _sent;
bool _busy = false;

/// 로그아웃 · 탈퇴로 지운 횟수: 그리던 그림이 지운 뒤에 도착해 앞 계정 책장을 되살리지 않게
int _cleared = 0;

/// 위젯에 보일 칸들(keys: 위에서부터 열쇠, bookIds: 그 칸들의 책)을 넘긴다. 바뀐 칸만 shoot(칸 번호들)으로 그린다.
/// shoot: 그 칸들을 그려 둔 것(책장이 그사이 바뀌어 그릴 수 없으면 null). 놓인 위젯 수(넘길 것이 없거나 못 했으면 null)
Future<int?> sendShelfWidget(List<String> keys, List<String> bookIds, Future<Map<int, WidgetRowShots>?> Function(List<int> changed) shoot) async {
  if (!_hasWidget || keys.isEmpty || _busy) return null;
  _busy = true;
  final gen = _cleared;
  try {
    final had = _sent ??= (await _channel.invokeListMethod<String>('keys')) ?? const [];
    if (listEquals(had, keys)) {
      shelfWidgetBookIds.value = bookIds;
      return null;
    }
    final changed = [
      for (var i = 0; i < keys.length; i++)
        if (i >= had.length || had[i] != keys[i]) i,
    ];
    final shots = changed.isEmpty ? const <int, WidgetRowShots>{} : await shoot(changed);
    if (shots == null) return null;
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/shelf-widget');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final rows = <Map<String, Object>>[];
    for (final MapEntry(key: i, value: s) in shots.entries) {
      final art = await finishWidgetRow(s);
      final wide = File('${dir.path}/row$i-$stamp.png'), cut = File('${dir.path}/rowcut$i-$stamp.png');
      await wide.writeAsBytes(await _png(await art.wideImage()), flush: true);
      await cut.writeAsBytes(await _png(await art.cutImage()), flush: true);
      rows.add({
        'index': i,
        'path': wide.path,
        'cut': cut.path,
        'key': keys[i],
        'height': art.height,
        'safe': art.safe,
        'hits': jsonEncode([for (final h in art.hits) [h.id, h.l.round(), h.t.round(), h.r.round(), h.b.round()]]),
      });
    }
    if (gen != _cleared) return null;
    final n = await _channel.invokeMethod<int>('updateRows', {'rows': rows, 'keys': keys});
    if (gen != _cleared) return null;
    _sent = keys;
    shelfWidgetBookIds.value = bookIds;
    debugPrint('[widget] rows ${keys.length} changed $changed placed ${n ?? 0} ${DateTime.now().millisecondsSinceEpoch - stamp}ms');
    return n;
  } catch (e) {
    debugPrint('[widget] failed $e');
    return null;
  } finally {
    _busy = false;
  }
}

/// 그림 → PNG(그림은 버린다)
Future<Uint8List> _png(ui.Image img) async {
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return data!.buffer.asUint8List();
}

/// 위젯에 남은 책장 그림을 지운다(로그아웃 · 탈퇴: 앞 계정 책 표지가 홈 화면에 남았다, 2026-12-17 QA)
Future<void> clearShelfWidget() async {
  if (!_hasWidget) return;
  _cleared++;
  _sent = const [];
  shelfWidgetBookIds.value = const [];
  try {
    await _channel.invokeMethod<int>('updateRows', const <String, Object?>{'rows': <Object>[], 'keys': <String>[]});
  } catch (_) {
    // 위젯이 없는 기기 · 시험
  }
}

/// 가상 아이폰 점검(services/widget_backdrop.dart watchQaBackdrop)이 잠긴 모양을 찍은 뒤 푼다. 시험 서재 빌드에서만 켜진다
bool qaUnlockWidget = false;

/// 투명 위젯은 구독(플러스) 혜택이다. 구독하지 않은 사람의 투명 위젯은 잠금 모양(흐린 책과 자물쇠)이고 누르면 스토어가 열린다(위젯 쪽이 그린다, 2026-12-16).
/// 아이폰도 같다(2026-12-23 사용자 '유료로 바꾸고', ios/ReadingWidget/ShelfWidget.swift).
/// locked: 결제를 켠 빌드에서 구독하지 않았는지. 같은 값을 다시 보내도 위젯은 다시 그리지 않는다
Future<void> setShelfWidgetLocked(bool locked) async {
  if (!_hasWidget) return;
  if (qaUnlockWidget) locked = false;
  try {
    await _channel.invokeMethod<bool>('setCutLocked', {'locked': locked});
  } catch (_) {
    // 위젯은 꾸밈이다. 알리지 못해도 앱은 그대로 쓴다(다음에 구독 상태가 바뀌거나 앱을 켤 때 다시 알린다)
  }
}
