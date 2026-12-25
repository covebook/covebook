// 업데이트 안내 창(화면 목록 452): 스토어에 새 버전이 나오면 책장 탭에서 버전마다 한 번. 늘 닫을 수 있고, 닫으면 그 버전은 다시 띄우지 않는다
library;

import 'package:flutter/material.dart';

import '../../services/app_update.dart';
import '../../ui/alert.dart';
import '../../ui/feedback.dart' show openExternal;

bool _open = false;

/// 띄웠으면 true(그날 다른 안내 창을 이어 띄우지 않게)
Future<bool> offerUpdate(BuildContext context, {required bool Function() free, AppUpdate? update}) async {
  final u = update ?? AppUpdate.instance;
  if (_open || !free()) return false;
  _open = true;
  try {
    await u.check();
    final v = await u.due();
    if (v == null || !context.mounted || !free()) return false;
    await u.markShown(v);
    if (!context.mounted) return false;
    await appNotice(
      context,
      title: '새 버전이 나왔어요',
      message: '$v 버전으로 업데이트할 수 있어요. 책장과 기록은 그대로 있어요.',
      action: AlertButton('업데이트', onPress: () => openExternal(context, storeUrl, what: '스토어')),
    );
    return true;
  } catch (_) {
    return false; // 알리지 못해도 앱은 그대로 쓴다
  } finally {
    _open = false;
  }
}
