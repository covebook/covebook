// 새해 책장 안내 창(화면 목록 423 · 424): 책장 탭이 다 떠 있을 때 안내마다 한 번(store/year_notice). 닫아도 '알림'에 남는다
library;

import 'package:flutter/material.dart';

import '../../app/app_nav.dart';
import '../../store/year_notice.dart';
import '../../ui/alert.dart';
import 'home_screen.dart' show showYearOnShelf;

bool _open = false;

/// 띄울 안내가 있고 띄워도 되는 때면 띄운다. 닫힐 때까지 기다린다
Future<void> offerYearNotice(BuildContext context, {required bool Function() free}) async {
  final store = YearNotices.instance, n = store.due;
  if (n == null || _open || !free()) return;
  _open = true;
  try {
    await store.markShown(n);
    if (!context.mounted || !free()) return;
    await appNotice(
      context,
      title: n.title,
      message: n.body,
      action: n.action == null
          ? null
          : AlertButton(n.action!, onPress: () {
              store.markRead();
              goYearShelf(context, n.year);
            }),
    );
  } finally {
    _open = false;
  }
}

/// 그해 책장으로: 위에 뜬 화면을 닫고 책장 탭에서 모아 보기로 길을 보이며 옮겨 간다(home_screen _showYear)
void goYearShelf(BuildContext context, int year) {
  Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
  AppNav.instance.goTab(AppTab.shelf);
  showYearOnShelf.value = year;
}
