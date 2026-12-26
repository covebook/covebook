// 새해 책장 안내 창(화면 목록 423 · 424): 책장 탭이 다 떠 있을 때 안내마다 한 번(store/year_notice). 닫아도 '알림'에 남는다
library;

import 'package:flutter/material.dart';

import '../../app/app_nav.dart';
import '../../store/year_notice.dart';
import '../../ui/alert.dart';
import '../../ui/engraved_year.dart';
import '../../ui/kit.dart';
import '../auth/login_screen.dart' show loginShelfAsset;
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
      picture: YearShelfPicture(year: n.year),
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

/// 안내 맨 위 예시 책장: 벽에 새긴 해 아래 책이 꽂힌 책장 한 채(2026-12-25 사용자 '책장 사진도 알람에 넣어야지 예시사진').
/// 책장은 로그인 · 시작 화면과 같은 그림이고 해는 그 자리에서 새긴다. 지난해 책장을 열었을 때의 모습(해가 가운데)과 같다
class YearShelfPicture extends StatelessWidget {
  const YearShelfPicture({super.key, required this.year});
  final int year;

  static const _yearSize = 24.0, _shelfHeight = 200.0;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: Space.l),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          EngravedYear(label: '$year', size: _yearSize),
          const SizedBox(height: Space.xs),
          Image.asset(loginShelfAsset, height: _shelfHeight, fit: BoxFit.contain, filterQuality: FilterQuality.medium, gaplessPlayback: true, errorBuilder: (_, _, _) => const SizedBox.shrink()),
        ]),
      );
}
