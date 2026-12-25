// 기기 알림 예약(앱을 열지 않아도 정한 때에 뜬다): 구독 갱신 전 알림(renewal_reminder) · 새해 책장 안내(year_notice) · 독서 알림(reading_reminder)이 같이 쓴다.
// 권한은 사용자가 무엇을 켜거나 산 때만 묻는다([askNoticePermission]). 알림을 받지 않는 폰이면 조용히 넘어간다(기준은 앱 안 '알림')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

final localNotices = FlutterLocalNotificationsPlugin();
Future<bool>? _ready;

/// 이 앱이 띄운 알림을 눌렀을 때(실어 둔 글이 있을 때만). 앱이 열려 있을 때 온 푸시가 쓴다(services/push.dart)
void Function(String payload)? onLocalNoticeTap;

Future<bool> initLocalNotices() => _ready ??= () async {
      try {
        // 초기화만으로는 권한을 묻지 않는다(묻는 때는 renewal_reminder askRenewalPermission)
        await localNotices.initialize(
          settings: const InitializationSettings(
            android: AndroidInitializationSettings('@mipmap/ic_launcher'),
            iOS: DarwinInitializationSettings(requestAlertPermission: false, requestSoundPermission: false, requestBadgePermission: false),
          ),
          onDidReceiveNotificationResponse: (r) {
            if (r.payload case final p?) onLocalNoticeTap?.call(p);
          },
        );
        return true;
      } catch (e) {
        debugPrint('local notice init: $e');
        return false;
      }
    }();

/// 알림 권한을 묻고 받을 수 있는지 돌려준다. 이미 고른 사람에게는 기기가 다시 묻지 않는다
Future<bool> askNoticePermission() async {
  if (!await initLocalNotices()) return false;
  final android = localNotices.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  // 안드로이드 12까지는 물을 것이 없다: 기기 설정에서 껐는지만 본다
  if (android != null) return await android.requestNotificationsPermission() ?? await android.areNotificationsEnabled() ?? false;
  final ios = localNotices.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
  return await ios?.requestPermissions(alert: true, sound: true) ?? false;
}

/// [at]에 알림을 건다(같은 번호면 바꾼다). [daily]면 그때부터 날마다 같은 시각
Future<void> scheduleNotice({required int id, required DateTime at, required String title, required String body, required AndroidNotificationChannel channel, bool daily = false}) => localNotices.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: tz.TZDateTime.from(at.toUtc(), tz.UTC),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(channel.id, channel.name, channelDescription: channel.description, styleInformation: BigTextStyleInformation(body)),
        iOS: const DarwinNotificationDetails(),
      ),
      // 정확한 시각 알람 권한을 쓰지 않는다. 몇 분 늦어도 되는 안내다
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: daily ? DateTimeComponents.time : null,
    );
