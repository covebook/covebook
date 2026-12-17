// 새해 책장 안내(2026-12-17 사용자 '일주일 전부터 알림 뜨게 하고 1월 1일에 알림해서 1월 7일까지 수정 가능하게 … 그 해당년도 책장으로 이동하는 버튼도'):
//  - 12월 25일부터: 올해 책장이 1월 1일에 남는다는 것
//  - 1월 1일부터: 지난해 책장을 남겼고 7일까지 고칠 수 있다는 것 + 그 책장으로 가기
// 알리는 곳 셋: 책장 탭의 안내 창(안내마다 한 번, features/home/year_notice_dialog) · '알림' 목록과 종의 점 · 기기 알림(알림을 받는 폰이면, 그날 오전 10시).
// 본 적이 있는지는 이 폰에 둔다(로그아웃하면 지운다)
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart' show AndroidNotificationChannel;

import '../db/kv_store.dart';
import '../domain/bookcase.dart' show bookcaseEditDays, bookcaseEditable;
import '../features/home/locked_rows.dart' show freeShelfSlots;
import '../services/local_notice.dart';
import 'bookcase_store.dart';
import 'entitlement_store.dart';
import 'library_model.dart';

/// kept: 남긴 뒤(1월)인지, 남기기 전(12월)인지. year: 남기는 해
/// shelves: 그해에 산 선반 칸 수(그해 책장에만 열려 새해 책장은 무료 칸으로 시작한다, ADR-0002 D1). 있으면 미리 알린다
class YearNotice {
  const YearNotice({required this.year, required this.kept, this.editable = true, this.shelves = 0});
  final int year, shelves;
  final bool kept, editable;

  String get id => '${kept ? 'kept' : 'soon'}-$year';

  /// 알리기 시작하는 날
  DateTime get from => kept ? DateTime(year + 1) : DateTime(year, 12, 25);
  String get title => kept ? '$year년 책장을 남겼어요' : '$year년 책장이 곧 완성돼요';
  String get body => !kept
      ? ['1월 1일에 지금 책장을 $year년 책장으로 남겨요. 남긴 뒤에도 1월 $bookcaseEditDays일까지 고칠 수 있어요.', if (shelves > 0) '올해 산 선반 $shelves칸은 $year년 책장에 그대로 남고, 새해 책장은 선반 $freeShelfSlots칸으로 시작해요. 새해 책장에 다 꽂지 못한 책은 내 책에 보관돼요.'].join('\n\n')
      : editable
          ? ['1월 $bookcaseEditDays일까지 고칠 수 있어요. 빠뜨린 책을 꽂거나 자리를 바꿔 보세요.', if (shelves > 0) '산 선반 $shelves칸은 $year년 책장에 그대로 있어요. 새해 책장은 선반 $freeShelfSlots칸으로 시작했고, 다 꽂지 못한 책은 내 책에 있어요.'].join('\n\n')
          : '책장을 오른쪽으로 밀면 언제든 볼 수 있어요.';

  /// 지난해 책장으로 가는 단추(남긴 뒤에만)
  String? get action => kept ? '$year년 책장으로 가기' : null;
}

/// 지금 알릴 것: 12월 25일 ~ 31일은 곧 남는다는 것(책이 있을 때), 1월에는 남긴 것(그해 책장이 있을 때)
YearNotice? yearNoticeAt(DateTime now, {required bool hasBooks, required Iterable<int> keptYears, int Function(int year)? shelves}) {
  if (now.month == 12 && now.day >= 25) return hasBooks ? YearNotice(year: now.year, kept: false, shelves: shelves?.call(now.year) ?? 0) : null;
  final last = now.year - 1;
  return now.month == 1 && keptYears.contains(last) ? YearNotice(year: last, kept: true, editable: bookcaseEditable(last, now), shelves: shelves?.call(last) ?? 0) : null;
}

/// 걸어 둘 기기 알림: 앞으로 올 12월 25일과 1월 1일 오전 10시. 이미 창으로 본 것은 뺀다
List<({YearNotice notice, DateTime at})> yearReminders(DateTime now, {required bool hasBooks, Set<String> seen = const {}, int Function(int year)? shelves}) => [
      if (hasBooks)
        for (final n in [for (final (y, kept) in [(now.year - 1, true), (now.year, false), (now.year, true)]) YearNotice(year: y, kept: kept, shelves: shelves?.call(y) ?? 0)])
          if (n.from.add(const Duration(hours: 10)) case final at when at.isAfter(now) && !seen.contains(n.id)) (notice: n, at: at),
    ];

class YearNotices extends ChangeNotifier {
  YearNotices._();
  static final instance = YearNotices._();

  static const _key = 'year-notice:v1';
  static const _channel = AndroidNotificationChannel('year', '새해 책장 안내', description: '한 해의 책장을 남길 때 알려요');
  static const _ids = {false: 41011, true: 41012};

  /// 지금 '알림'에 두는 안내(없으면 null)
  YearNotice? current;

  /// 안내 창으로 띄운 것 · 알림에서 읽은 것
  final _shown = <String>{}, _read = <String>{};
  Future<void>? _loading;
  bool _watching = false;

  bool get unread => current != null && !_read.contains(current!.id);

  /// 아직 창으로 띄우지 않은 안내
  YearNotice? get due => current != null && !_shown.contains(current!.id) ? current : null;

  Future<void> _load() => _loading ??= () async {
        try {
          final j = jsonDecode(await KvStore.get(_key) ?? '{}') as Map;
          _shown.addAll([for (final x in (j['shown'] as List?) ?? const []) '$x']);
          _read.addAll([for (final x in (j['read'] as List?) ?? const []) '$x']);
        } catch (_) {
          // 깨진 값은 처음처럼
        }
      }();

  /// 앱을 켰을 때 한 번: 서재 · 남긴 책장이 바뀌면 다시 본다
  void start() {
    if (_watching) return;
    _watching = true;
    BookcaseStore.instance.addListener(refresh);
    LibraryModel.instance.addListener(refresh);
    EntitlementStore.instance.addListener(refresh);
    refresh();
  }

  /// 지금 알릴 것을 다시 정한다(앱으로 돌아올 때도 부른다: 날짜가 바뀌었을 수 있다)
  Future<void> refresh({DateTime? now}) async {
    await _load();
    final t = now ?? DateTime.now(), model = LibraryModel.instance;
    if (!model.loaded || !BookcaseStore.instance.loaded) return;
    final hasBooks = model.lib.books.values.any((b) => b.hiddenAt == null);
    final next = yearNoticeAt(t, hasBooks: hasBooks, keptYears: [for (final c in BookcaseStore.instance.bookcases) c.year], shelves: _shelves);
    final changed = next?.id != current?.id || next?.body != current?.body;
    current = next;
    if (changed) notifyListeners();
    await _schedule(t, hasBooks);
  }

  /// 결제를 켠 빌드에서 그해에 산 선반 칸 수
  static int _shelves(int year) => iapOn ? EntitlementStore.instance.shelvesFor(year) : 0;

  String? _scheduled;

  Future<void> _schedule(DateTime now, bool hasBooks) async {
    final want = yearReminders(now, hasBooks: hasBooks, seen: _shown, shelves: _shelves);
    final key = [for (final w in want) '${w.notice.id}@${w.at}|${w.notice.shelves}'].join(',');
    if (key == _scheduled) return;
    _scheduled = key;
    try {
      if (!await initLocalNotices()) return;
      for (final id in _ids.values) {
        await localNotices.cancel(id: id);
      }
      // 같은 종류가 둘이면(1월 1일 아침) 가까운 것만
      for (final w in want.reversed) {
        await scheduleNotice(id: _ids[w.notice.kept]!, at: w.at, title: w.notice.title, body: w.notice.body, channel: _channel);
      }
    } catch (e) {
      debugPrint('year notice: $e');
    }
  }

  Future<void> _save() => KvStore.set(_key, jsonEncode({'shown': _shown.toList(), 'read': _read.toList()}));

  /// 창으로 띄웠다: 다시 띄우지 않는다(알림에는 남는다). 읽은 것으로 치는 것은 단추를 눌렀거나 알림에서 봤을 때
  Future<void> markShown(YearNotice n) async {
    if (_shown.add(n.id)) await _save();
  }

  Future<void> markRead() async {
    final n = current;
    if (n == null || !_read.add(n.id)) return;
    notifyListeners();
    await _save();
  }

  /// 로그아웃: 저장본은 local_reset이 지운다. 걸어 둔 알림과 메모리 사본을 비운다
  Future<void> forget() async {
    _shown.clear();
    _read.clear();
    _loading = null;
    _scheduled = null;
    current = null;
    notifyListeners();
    if (await initLocalNotices()) {
      for (final id in _ids.values) {
        await localNotices.cancel(id: id);
      }
    }
  }
}
