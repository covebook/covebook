// 안내 페이지(화면 목록 414): 홈 팝업을 '알림'에서 누르거나 팝업의 '자세히'를 눌렀을 때 열리는 그 안내만의 화면
// (2026-12-17 사용자 '알람에 기록되고 누르면 페이지 따로 생기고'). 글 · 그림 · 단추는 운영자가 관리자 화면에서 팝업과 따로 정한다(게시물, services/popup.dart NewsPage)
library;

import 'package:flutter/material.dart';

import '../../app/app_link.dart';
import '../../services/popup.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../iap/subscription_screen.dart' show iapDate;

Future<void> openNews(BuildContext context, HomePopup p) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/me/notices/news'), builder: (_) => NewsScreen(p)));

class NewsScreen extends StatelessWidget {
  const NewsScreen(this.news, {super.key, this.image});
  final HomePopup news;

  /// 시험에서 서버 없이 넣는 그림
  final ImageProvider? image;

  @override
  Widget build(BuildContext context) {
    final p = news.page;
    // 이 앱이 모르는 곳을 여는 단추는 두지 않는다
    final go = p.button.isNotEmpty && appLinkKnown(p.link);
    return Screen(
      title: '알림',
      footer: go
          ? Btn(
              label: p.button,
              onPress: () {
                logPopup(news.id, 'click').ignore();
                openAppLink(context, p.link);
              })
          : null,
      children: [
        if (p.image.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: Space.l), child: _Picture(image ?? NetworkImage(popupImageUrl(p.image)))),
        Semantics(header: true, child: WordText(p.title, style: AppType.title)),
        if (news.at case final at?) Padding(padding: const EdgeInsets.only(top: Space.xs), child: Text(iapDate(at), style: AppType.caption)),
        if (p.body.isNotEmpty) Padding(padding: const EdgeInsets.only(top: Space.l), child: WordText(p.body, style: AppType.body)),
        const SizedBox(height: Space.item),
      ],
    );
  }
}

/// 폭 가득, 그림 비율 그대로(팝업처럼 자르지 않는다). 받는 동안은 3:2 빈칸, 못 받으면 두지 않는다
class _Picture extends StatelessWidget {
  const _Picture(this.image);
  final ImageProvider image;

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(Shape.card),
        child: Image(
          image: image,
          width: double.infinity,
          fit: BoxFit.fitWidth,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : const AspectRatio(aspectRatio: 1.5, child: ColoredBox(color: AppColors.surface)),
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      );
}
