// 홈 팝업(화면 목록 411): 운영자가 관리자 화면에서 켠 안내를 책장 탭에 띄운다(2026-12-17 사용자 '홈 화면에 팝업창을 백엔드로 띄울 수 있게').
//  - 앱을 켰을 때와 30분 넘게 떠나 있다 돌아왔을 때 한 번만 서버에 묻고, 한 번에 하나만 띄운다(services/popup.dart)
//  - 책장이 다 뜨고 다른 창 · 꾸미기 · 읽는 중이 아닐 때만. 책이 한 권도 없으면 첫 책 꽂기 안내가 먼저라 띄우지 않는다
//  - 알림에도 남아 종 아이콘에 빨간 점이 켜진다(services/popup.dart newsUnread). 단추나 '다시 보지 않기'를 누르면 읽은 것, 닫기만 하면 점은 남는다
//  - 늘 닫을 수 있고(닫기 · 바깥 · 뒤로), 또 보일 수 있는 팝업이면 '다시 보지 않기'를 둔다(전자상거래법 다크패턴 규제, AGENTS.md 결제 절)
//  - 왼쪽 회색 단추(2026-12-18 사용자 '확인 버튼 말고 좌측에도 회색선 버튼, 각각 어디로 갈 수 있게'): 운영자가 글과 여는 곳을 정한다. 여는 곳이 없으면
//    이름만 바꾼 '닫기'이고, 어딘가 열면 맨 아래에 '닫기'를 따로 둔다('다시 보지 않기'가 있으면 그 옆)
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_link.dart';
import '../../services/popup.dart';
import '../../ui/alert.dart';
import 'news_screen.dart';

/// 단추가 여는 곳(서버 popups.go popupLinks와 같다): 이 안내의 페이지(page) · 앱 안 화면 · https 주소.
/// 이 앱이 모르는 이름이면(새 서버 · 옛 앱) 단추를 두지 않는다
bool popupLinkKnown(String link) => link == 'page' || appLinkKnown(link);

/// 팝업 하나를 띄운다. 닫힐 때까지 기다린다
Future<void> showHomePopup(BuildContext context, HomePopup p, {ImageProvider? image, required void Function(String link) open, Future<void> Function(int id, String event) log = logPopup}) {
  unawaited(log(p.id, 'shown'));
  return appNotice(
    context,
    title: p.title,
    message: p.body.isEmpty ? null : p.body,
    image: image,
    action: p.button.isEmpty || !popupLinkKnown(p.link)
        ? null
        : AlertButton(p.button, onPress: () {
            unawaited(log(p.id, 'click'));
            markNewsSeen(p);
            p.link == 'page' ? openNews(context, p) : open(p.link);
          }),
    // 이 앱이 모르는 곳을 여는 왼쪽 단추는 그 글 대신 '닫기'로 둔다(글만 보고 눌렀는데 닫히면 헷갈린다)
    left: p.leftLink.isNotEmpty && popupLinkKnown(p.leftLink)
        ? AlertButton(p.leftButton, onPress: () {
            unawaited(log(p.id, 'left'));
            markNewsSeen(p);
            p.leftLink == 'page' ? openNews(context, p) : open(p.leftLink);
          })
        : p.leftButton.isNotEmpty && p.leftLink.isEmpty
            ? AlertButton(p.leftButton, style: AlertStyle.cancel)
            : null,
    sub: p.again ? AlertButton('다시 보지 않기', onPress: () {
            unawaited(log(p.id, 'hide'));
            markNewsSeen(p);
          }) : null,
  );
}

class HomePopups {
  HomePopups({required this.free, required this.open, this.fetch = nextPopup, this.log = logPopup, this.now = DateTime.now, this.imageOf = _networkImage});

  /// 지금 책장 탭에 창을 띄워도 되는지(앱 틀이 본다)
  final bool Function() free;
  final void Function(String link) open;
  final Future<HomePopup?> Function() fetch;
  final Future<void> Function(int id, String event) log;
  final DateTime Function() now;
  final ImageProvider Function(String id) imageOf;

  static ImageProvider _networkImage(String id) => NetworkImage(popupImageUrl(id));

  /// 이만큼 떠나 있다 돌아오면 앱을 새로 연 것으로 친다(휴대폰은 앱을 며칠씩 켜 두어, 켤 때만 물으면 거의 안 보인다)
  static const reopen = Duration(minutes: 30);

  bool _asked = false, _busy = false;
  DateTime? _leftAt;

  /// 받아 두었지만 그사이 다른 화면으로 가서 아직 못 띄운 팝업
  HomePopup? _held;

  void left() => _leftAt ??= now();

  void back() {
    final at = _leftAt;
    _leftAt = null;
    if (at == null || now().difference(at) < reopen) return;
    _asked = false;
    _held = null;
  }

  /// 띄울 것이 있고 띄워도 되는 때면 띄운다. 켰을 때 · 돌아왔을 때 · 책장 탭을 열 때 부른다
  Future<void> offer(BuildContext context) async {
    if (_busy || (_asked && _held == null) || !free()) return;
    _busy = true;
    try {
      if (!_asked) {
        _held = await fetch();
        _asked = true;
      }
      final p = _held;
      if (p == null || !context.mounted) return;
      ImageProvider? image;
      if (p.image.isNotEmpty) {
        // 그림을 다 받은 뒤 띄운다(창이 뜬 뒤 그림만큼 커지지 않게). 못 받으면 글만
        final img = imageOf(p.image);
        var ok = true;
        await precacheImage(img, context, onError: (_, _) => ok = false).timeout(const Duration(seconds: 10), onTimeout: () => ok = false);
        if (ok) image = img;
      }
      if (!context.mounted || !free()) return;
      _held = null;
      await showHomePopup(context, p, image: image, open: open, log: log);
    } catch (_) {
      // 인터넷이 없거나 서버가 쉬는 때: 다음에 책장 탭을 열 때 다시 묻는다
    } finally {
      _busy = false;
    }
  }
}
