// 독서 알림(2026-12-25 사용자 '푸쉬 알림도 있어야 하는거 아니야?'): 사용자가 켜면 매일 고른 시각에 책 읽을 시간을 알린다.
//  - 서버 없이 폰에 예약한다(services/local_notice). 기본은 꺼짐
//  - 권한은 켤 때만 묻는다. 거절하면 켜지 않는다(켜진 것처럼 보이는데 울리지 않는 일이 없게)
//  - 값은 이 폰의 설정이라 로그아웃해도 남는다. 걸어 둔 알림은 로그아웃하면 지우고, 다시 로그인하면 건다
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart' show AndroidNotificationChannel;

import '../services/local_notice.dart';
import 'settings_store.dart';

const _id = 41021;
const _channel = AndroidNotificationChannel('reading-reminder', '독서 알림', description: '정한 시각에 책 읽을 시간을 알려요');
const readingReminderTitle = '책 읽을 시간이에요';
const readingReminderBody = '오늘 읽을 책을 펼쳐 볼까요?';

/// 처음 켤 때의 시각
const defaultReminderTime = '21:00';

/// 고른 시각의 다음 때(이미 지났으면 내일)
DateTime nextReminderAt(String hhmm, DateTime now) {
  final p = hhmm.split(':');
  final h = int.parse(p[0]), m = int.parse(p[1]);
  final today = DateTime(now.year, now.month, now.day, h, m);
  return today.isAfter(now) ? today : DateTime(now.year, now.month, now.day + 1, h, m);
}

/// 폰에 알림을 걸고 지우는 일. 시험에서만 바꾼다
class ReminderPort {
  const ReminderPort({this.ask = askNoticePermission, this.schedule = _schedule, this.cancel = _cancel});
  final Future<bool> Function() ask;
  final Future<void> Function(DateTime at) schedule;
  final Future<void> Function() cancel;

  static Future<void> _schedule(DateTime at) async {
    if (!await initLocalNotices()) throw StateError('알림을 준비하지 못했어요');
    await scheduleNotice(id: _id, at: at, title: readingReminderTitle, body: readingReminderBody, channel: _channel, daily: true);
  }

  static Future<void> _cancel() async {
    if (await initLocalNotices()) await localNotices.cancel(id: _id);
  }
}

@visibleForTesting
ReminderPort reminderPort = const ReminderPort();

/// 켠다. 알림을 받지 않는 폰이면 켜지 않고 false
Future<bool> turnOnReadingReminder({DateTime? now}) async {
  if (!await reminderPort.ask()) return false;
  final s = SettingsStore.instance;
  await reminderPort.schedule(nextReminderAt(s.reminderTime, now ?? DateTime.now()));
  s.set({'reminderOn': true});
  return true;
}

Future<void> turnOffReadingReminder() async {
  SettingsStore.instance.set({'reminderOn': false});
  await reminderPort.cancel();
}

Future<void> setReadingReminderTime(String hhmm, {DateTime? now}) async {
  final s = SettingsStore.instance;
  // 걸지 못했으면 시각도 그대로 둔다(화면과 실제로 울리는 때가 같게)
  if (s.reminderOn) await reminderPort.schedule(nextReminderAt(hhmm, now ?? DateTime.now()));
  s.set({'reminderTime': hhmm});
}

/// 앱을 켤 때마다 다시 건다: 다시 로그인했거나 폰의 시간대가 바뀌었을 수 있다. 실패해도 앱은 그대로 연다
Future<void> syncReadingReminder({DateTime? now}) async {
  final s = SettingsStore.instance;
  try {
    await s.load();
    if (s.reminderOn) await reminderPort.schedule(nextReminderAt(s.reminderTime, now ?? DateTime.now()));
  } catch (e) {
    debugPrint('reading reminder: $e');
  }
}

/// 로그아웃 · 탈퇴: 걸어 둔 것만 지운다(설정은 남는다)
Future<void> cancelReadingReminder() => reminderPort.cancel();
