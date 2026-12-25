// 운영자가 올린 안내(홈 팝업 · 알림 페이지)의 단추가 여는 곳: 앱 안 화면 이름이나 https 주소(server popups.go popupLinks와 같은 이름).
// 하단 탭은 밀어 넣은 화면을 모두 닫고 간다(openAllBooks와 같다)
library;

import 'package:flutter/material.dart';

import '../features/iap/notices_screen.dart' show openNotices;
import '../features/iap/store_screen.dart' show openStore;
import '../features/settings/inquiry_screen.dart' show openInquiry;
import '../ui/feedback.dart' show openExternal;
import 'app_nav.dart';

const _tabs = {'books': AppTab.books, 'read': AppTab.read, 'records': AppTab.records, 'stats': AppTab.stats};

/// 이 앱이 아는 곳인가. 모르는 이름이면(새 서버 · 옛 앱) 단추를 두지 않는다
bool appLinkKnown(String link) => _tabs.containsKey(link) || link == 'store' || link == 'inquiry' || link == 'notices' || link.startsWith('https://');

void openAppLink(BuildContext context, String link) {
  final tab = _tabs[link];
  if (tab != null) {
    Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
    AppNav.instance.goTab(tab);
  } else if (link == 'store') {
    openStore(context);
  } else if (link == 'inquiry') {
    openInquiry(context);
  } else if (link == 'notices') {
    openNotices(context);
  } else if (link.startsWith('https://')) {
    openExternal(context, link);
  }
}
