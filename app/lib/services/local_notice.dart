// 기기 알림 예약(앱을 열지 않아도 정한 때에 뜬다): 구독 갱신 전 알림(renewal_reminder) · 새해 책장 안내(year_notice)가 같이 쓴다.
// 권한은 여기서 묻지 않는다. 알림을 받지 않는 폰이면 조용히 넘어간다(기준은 앱 안 '알림')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

final localNotices = FlutterLocalNotificationsPlugin();
Future<bool>? _ready;

Future<bool> initLocalNotices() => _ready ??= () async {
      try {
        // 초기화만으로는 권한을 묻지 않는다(묻는 때는 renewal_reminder askRenewalPermission)
        await localNotices.initialize(
          settings: const InitializationSettings(
            android: AndroidInitializationSettings('@mipmap/ic_launcher'),
            iOS: DarwinInitializationSettings(requestAlertPermission: false, requestSoundPermission: false, requestBadgePermission: false),
          ),
        );
        return true;
      } catch (e) {
        debugPrint('local notice init: $e');
        return false;
      }
    }();

/// [at]에 알림을 건다(같은 번호면 바꾼다)
Future<void> scheduleNotice({required int id, required DateTime at, required String title, required String body, required AndroidNotificationChannel channel}) => localNotices.zonedSchedule(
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
    );
