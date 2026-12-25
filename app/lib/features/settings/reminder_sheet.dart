// 독서 알림 시트(화면 목록 450, 내 정보 › 독서 환경 › 독서 알림): 스위치 하나와 시각. 고치는 대로 바뀐다(DESIGN 12장)
library;

import 'package:flutter/material.dart';

import '../../store/reading_reminder.dart';
import '../../store/settings_store.dart';
import '../../ui/feedback.dart' show errorText;
import '../../ui/kit.dart';

/// 내 정보 줄에 보이는 값
String reminderRowValue(SettingsStore s) => s.reminderOn ? hmLabel(s.reminderTime) : '끔';

Future<void> showReminderSheet(BuildContext context) => showSheet<void>(
      context,
      title: '독서 알림',
      description: '매일 고른 시각에 책 읽을 시간을 알려요. 기기에 따라 한 시간쯤 늦게 올 수 있어요.',
      builder: (_) => const _ReminderBody(),
    );

class _ReminderBody extends StatefulWidget {
  const _ReminderBody();

  @override
  State<_ReminderBody> createState() => _ReminderBodyState();
}

class _ReminderBodyState extends State<_ReminderBody> {
  final _s = SettingsStore.instance;
  bool _busy = false;

  /// 켜지 못한 까닭. 권한을 거절한 것은 사용자가 고른 일이라 회색, 실패는 빨강(DESIGN 11장)
  ({String text, bool error})? _note;

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      await job();
    } catch (e) {
      _note = (text: '알림을 바꾸지 못했어요. ${errorText(e)}', error: true);
    }
    if (mounted) setState(() => _busy = false);
  }

  void _toggle(bool on) => _run(() async {
        if (!on) return turnOffReadingReminder();
        if (!await turnOnReadingReminder()) _note = (text: '알림 권한이 꺼져 있어요. 기기 설정에서 켜 주세요.', error: false);
      });

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        ListItem(label: '매일 알림', right: Toggle(label: '매일 알림', value: _s.reminderOn, onChange: _toggle)),
        if (_note != null) NoticeText(_note!.text, error: _note!.error),
        if (_s.reminderOn) ...[
          const SizedBox(height: Space.s),
          TimeField(label: '알림 시각', value: _s.reminderTime, onChange: (v) => _run(() => setReadingReminderTime(v))),
        ],
      ]);
}
