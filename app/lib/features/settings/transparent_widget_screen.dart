// 투명 위젯(내 정보 › 투명 위젯, 아이폰만, 2026-12-23): 투명형 책장 위젯 뒤에 깔 배경을 홈 화면 캡처 두 장으로 맞춘다.
// 이 화면이 열려 있는 동안 위젯은 한 가지 색이 되고(자리를 찾으려고), 나가거나 맞추면 책장으로 돌아온다. 홈 화면으로 나갔다 오는 동안에는 그대로다
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:image_picker/image_picker.dart';

import '../../services/widget_backdrop.dart';
import '../../store/entitlement_store.dart';
import '../../ui/feedback.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../iap/store_screen.dart' show openStore;

Future<void> openTransparentWidget(BuildContext context) => Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(settings: const RouteSettings(name: '/me/widget'), builder: (_) => const TransparentWidgetScreen()),
    );

const backdropSteps = [
  '홈 화면에 책장한켠 위젯의 투명형을 놓아요.',
  '분홍색이나 파란색으로 바뀐 위젯이 보이는 홈 화면을 캡처해요.',
  '홈 화면을 길게 누른 채 맨 끝 빈 화면으로 넘겨 한 장 더 캡처해요.',
  '아래 단추를 눌러 캡처 두 장을 골라요.',
];

String backdropProblemText(BackdropProblem p) => switch (p) {
      BackdropProblem.size => '같은 아이폰에서 찍은 캡처 두 장을 골라 주세요.',
      BackdropProblem.noWidget => '색이 바뀐 위젯을 찾지 못했어요. 위젯이 보이는 화면을 다시 캡처해 주세요.',
      BackdropProblem.sameTwo => '두 장 모두 위젯이 보여요. 한 장은 빈 홈 화면으로 골라 주세요.',
      BackdropProblem.notEmpty => '빈 홈 화면 캡처가 아니에요. 앱 보관함이 보이면 한 화면 되돌아가 캡처해 주세요.',
    };

class TransparentWidgetScreen extends StatefulWidget {
  const TransparentWidgetScreen({super.key});

  @override
  State<TransparentWidgetScreen> createState() => _TransparentWidgetScreenState();
}

class _TransparentWidgetScreenState extends State<TransparentWidgetScreen> with WidgetsBindingObserver {
  bool _done = false, _busy = false;

  /// 투명 위젯은 플러스 혜택이다(2026-12-23 사용자 '유료로 바꾸고'). 구독하지 않았으면 순서만 보여 주고 색을 칠하지 않는다
  late bool _locked = _lockedNow;
  static bool get _lockedNow => iapOn && !EntitlementStore.instance.plus;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    EntitlementStore.instance.addListener(_entitlement);
    if (!_locked) calibrateBackdrop(true);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    EntitlementStore.instance.removeListener(_entitlement);
    if (!_locked) calibrateBackdrop(false);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  void _entitlement() {
    if (!mounted || _locked == _lockedNow) return;
    setState(() => _locked = _lockedNow);
    calibrateBackdrop(!_locked);
  }

  Future<void> _refresh() async {
    final s = await backdropState();
    if (mounted && s != null) setState(() => _done = s.done.isNotEmpty);
  }

  Future<void> _pick() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final two = await ImagePicker().pickMultiImage(limit: 2);
      if (!mounted || two.isEmpty) return;
      if (two.length != 2) return showToast(context, '캡처 두 장을 함께 골라 주세요.');
      final (_, problem) = await applyBackdrops(await two[0].readAsBytes(), await two[1].readAsBytes());
      if (!mounted) return;
      if (problem != null) return showToast(context, backdropProblemText(problem));
      showToast(context, '투명 위젯을 맞췄어요. 홈 화면에서 확인해 보세요.');
      Navigator.pop(context);
    } on PlatformException {
      if (mounted) showToast(context, '사진을 열지 못했어요. 기기 설정에서 사진 권한을 확인해 주세요.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    await clearBackdrops();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) => Screen(
        title: '투명 위젯',
        footer: _locked ? Btn(label: '스토어 보기', size: 'xlarge', onPress: () => openStore(context)) : Btn(label: _done ? '다시 맞추기' : '캡처 두 장 고르기', size: 'xlarge', busy: _busy, onPress: _pick),
        children: [
          const SizedBox(height: Space.s),
          Text('아이폰은 위젯 뒤를 비울 수 없어요. 홈 화면 배경을 위젯 뒤에 깔아 투명하게 보이도록 맞춰요.', style: AppType.body),
          if (_locked) ...[
            const SizedBox(height: Space.s),
            Text('투명 위젯은 플러스에서 쓸 수 있어요.', style: AppType.sub),
          ],
          const SizedBox(height: Space.xl),
          for (final (i, s) in backdropSteps.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: Space.l),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${i + 1}', style: AppType.rowStrong.copyWith(color: AppColors.accent)),
                const SizedBox(width: Space.m),
                Expanded(child: Text(s, style: AppType.body)),
              ]),
            ),
          Text('배경화면을 바꾸거나 위젯을 옮기면 다시 맞춰 주세요. 홈 화면을 투명으로 꾸몄다면 맞추지 않아도 비쳐요.', style: AppType.secondary.copyWith(color: AppColors.inkSoft)),
          if (_done) TextLink(label: '맞춘 배경 지우기', onPress: _clear),
        ],
      );
}
