// 업데이트 알리기: 안내 창(452) · 권유 창(454) · 강제 화면(455). 어느 것인지는 services/app_update.dart가 정한다
library;

import 'package:flutter/material.dart';

import '../../services/app_update.dart';
import '../../ui/alert.dart';
import '../../ui/feedback.dart' show openExternal;
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../settings/inquiry_screen.dart' show openInquiry;

bool _open = false;

/// 띄웠으면 true(그날 다른 안내 창을 이어 띄우지 않게).
/// free: 안내 · 권유 창을 띄워도 될 때, gate: 강제 화면을 띄워도 될 때(책이 없어도 띄운다. 읽는 중에는 끼어들지 않는다)
Future<bool> offerUpdate(BuildContext context, {required bool Function() free, bool Function()? gate, AppUpdate? update}) async {
  final u = update ?? AppUpdate.instance;
  final gateFree = gate ?? free;
  if (_open || !gateFree()) return false;
  _open = true;
  try {
    await u.check();
    if (!context.mounted) return false;
    if (u.level == UpdateLevel.force) {
      if (!gateFree()) return false;
      await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/update'),
        fullscreenDialog: true,
        builder: (_) => UpdateRequiredScreen(update: u),
      ));
      return true;
    }
    final v = await u.due();
    if (v == null || !context.mounted || !free()) return false;
    final recommend = u.level == UpdateLevel.recommend;
    await u.markShown(v);
    if (!context.mounted) return false;
    await appNotice(
      context,
      title: recommend ? '업데이트를 권해요' : '새 버전이 나왔어요',
      message: '${recommend && u.message.isNotEmpty ? '${u.message}\n' : ''}$v 버전으로 업데이트할 수 있어요. 책장과 기록은 그대로 있어요.',
      left: recommend ? const AlertButton('나중에', style: AlertStyle.cancel) : null,
      action: AlertButton('업데이트', onPress: () => openExternal(context, storeUrl, what: '스토어')),
    );
    return true;
  } catch (_) {
    return false; // 알리지 못해도 앱은 그대로 쓴다
  } finally {
    _open = false;
  }
}

/// 업데이트해야 쓸 수 있는 버전일 때(455). 앱으로 돌아올 때마다 다시 물어, 운영자가 풀었거나 서버에 닿지 않으면 스스로 닫힌다
class UpdateRequiredScreen extends StatefulWidget {
  const UpdateRequiredScreen({super.key, required this.update});
  final AppUpdate update;

  @override
  State<UpdateRequiredScreen> createState() => _UpdateRequiredScreenState();
}

class _UpdateRequiredScreenState extends State<UpdateRequiredScreen> {
  late final _life = AppLifecycleListener(onResume: widget.update.check);

  @override
  void initState() {
    super.initState();
    _life;
    widget.update.addListener(_changed);
  }

  @override
  void dispose() {
    widget.update.removeListener(_changed);
    _life.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (widget.update.level == UpdateLevel.force) return setState(() {});
    // 위에 연 문의 화면이 있으면 같이 닫는다
    final route = ModalRoute.of(context);
    if (route == null) return;
    Navigator.of(context)
      ..popUntil((r) => r == route)
      ..pop();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        child: Screen(
          back: false,
          footer: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Btn(label: '업데이트', onPress: () => openExternal(context, storeUrl, what: '스토어')),
            SubAction(label: '업데이트가 안 되면 문의하기', onPress: () => openInquiry(context)),
          ]),
          children: [
            const SizedBox(height: Space.section),
            Semantics(header: true, liveRegion: true, child: WordText('업데이트하고 이어서 써 주세요', style: AppType.introTitle)),
            const SizedBox(height: Space.m),
            if (widget.update.message.isNotEmpty) ...[
              WordText(widget.update.message, style: AppType.body.copyWith(color: AppColors.inkSoft)),
              const SizedBox(height: Space.s),
            ],
            WordText('지금 버전으로는 앱을 쓸 수 없어요. 책장과 기록은 그대로 있어요.', style: AppType.body.copyWith(color: AppColors.inkSoft)),
          ],
        ),
      );
}
