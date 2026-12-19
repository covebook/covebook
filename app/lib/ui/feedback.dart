// 피드백 공용: 짧은 알림(토스트)과 실패 문구. 언제 무엇을 쓰는지는 docs/design/DESIGN.md '피드백' 장
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart' show Material, MaterialType;
import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

export '../services/error_text.dart';
import '../services/error_text.dart';
import '../services/safe_link.dart';
import '../services/share_image.dart' show ShareImageError, shareErrorTitle;
import '../store/mini_timer_store.dart' show MiniTimerPlace;
import '../store/settings_store.dart';
import 'alert.dart';
import 'josa.dart';
import 'kit.dart';
import 'tap_settle.dart';
import 'theme.dart';

/// 토스트를 얼마나 보이나 = TDS Toast duration: 짧은 확인은 기본 3초, 되돌리기(단추)가 있으면 5초(theme.dart Motion)
const toastShort = Motion.toast, toastWithAction = Motion.toastAction;

/// 토스트 시간을 셀 때 한 프레임으로 치는 가장 긴 시간(멈춘 화면은 시간에 넣지 않는다)
const _frameCap = Duration(milliseconds: 100);

_ToastHandle? _current;

/// 짧은 알림 한 줄(되돌리기 하나까지). 어느 화면(밀어 넣은 화면 · 시트 위)에서도 맨 위 겹에 떠서 보인다.
/// 맨 밑에 뜨되 하단 탭이나 아래 단추 줄이 보이면 그 위라 막지 않고([ToastAvoid]), 새 알림이 오면 앞 것을 바로 걷는다. 화면 읽기에는 글을 읽어 준다
/// 왼쪽이나 오른쪽으로 밀면 시간이 남았어도 바로 치운다(2026-12-16 사용자 '우측이나 좌측으로 밀어서 없애게'). 단추가 하는 일은 하지 않는다
/// oneLine: 글이 조금 길어도 줄을 나누지 않고 글자를 조금 줄여 한 줄로(2026-12-16 사용자 '책 읽으면 밑에 알림 뜨는 거 2줄 말고 한 줄로'). 큰 글씨에서는 줄을 나눈다
void showToast(BuildContext context, String text, {String? action, VoidCallback? onAction, bool oneLine = false}) {
  final overlay = Navigator.maybeOf(context, rootNavigator: true)?.overlay ?? Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  _current?.remove();
  final handle = _ToastHandle();
  final entry = OverlayEntry(builder: (_) => _Toast(text: text, action: action, onAction: onAction, oneLine: oneLine, handle: handle));
  handle.entry = entry;
  _current = handle;
  overlay.insert(entry);
  // 앞 알림의 단추를 두드리던 손가락이 새 알림의 단추를 누르지 않게('기록하기' → '달력에서 보기', 2026-12-17 QA 민혁)
  if (action != null) TapSettle.changed();
  SemanticsService.sendAnnouncement(View.of(context), action == null ? text : '$text $action 단추가 있어요', Directionality.of(context));
  HapticFeedback.selectionClick();
}

/// 아래 알림이 떠 있는 동안(첫 안내의 책 빼기 차례가 알림과 겹치지 않게 기다린다)
bool get toastShowing => _current != null;

class _ToastHandle {
  OverlayEntry? entry;
  void remove() {
    entry?.remove();
    entry = null;
    if (identical(_current, this)) _current = null;
  }
}

class _Toast extends StatefulWidget {
  const _Toast({required this.text, required this.action, required this.onAction, required this.handle, this.oneLine = false});
  final String text;
  final String? action;
  final bool oneLine;
  final VoidCallback? onAction;
  final _ToastHandle handle;

  @override
  State<_Toast> createState() => _ToastState();
}

class _ToastState extends State<_Toast> with SingleTickerProviderStateMixin {
  bool _shown = false;
  late final Ticker _clock = createTicker(_tick);
  Duration _last = Duration.zero, _seen = Duration.zero;

  /// 손가락으로 민 거리 · 지금 밀고 있나 · 걷히는 중인가
  double _dx = 0;
  bool _held = false, _leaving = false;

  /// 이번에 그린 아래 단추 줄 높이([toastFloor])와 토스트 아래 끝 자리
  double _floor = 0, _bottom = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _shown = true);
      _clock.start();
    });
  }

  /// 보인 시간은 화면이 실제로 넘어간 프레임으로 센다(한 프레임은 최대 [_frameCap]). 시계 시간으로 세면 책장을 다시 굽는 동안
  /// (GPU가 몇 초 바빠 화면이 멈춘 동안) 3초가 다 흘러, 토스트가 한 번도 그려지지 않고 걷혔다
  /// (2026-11-20 에뮬: 내 책 고르기 2권 진열 · 삭제 토스트가 다섯 번 모두 안 보임. 첫 프레임 뒤부터 세도 같았다)
  void _tick(Duration t) {
    final dt = t - _last;
    _last = t;
    // 자판이 내려가며 아래 줄이 옮겨 갔으면 따라 옮긴다(그 순간의 자리로 굳어 단추를 덮었다, 2026-12-17 QA 영숙 F5)
    if ((toastFloor(MediaQuery.sizeOf(context).height) - _floor).abs() > 0.5) setState(() {});
    // 작은 타이머가 이 위로 비키게
    if (!_leaving) MiniTimerPlace.instance.setToast(_bottom + (context.size?.height ?? 0));
    // 잡고 있는 동안은 세지 않는다(밀던 알림이 손 밑에서 사라지지 않게)
    if (_held) return;
    _seen += dt > _frameCap ? _frameCap : dt;
    if (_seen >= (widget.action != null ? toastWithAction : toastShort)) {
      _clock.stop();
      _hide();
    }
  }

  @override
  void dispose() {
    // 새 토스트로 바뀐 것이면 그 토스트가 자리를 알린다
    if (_current == null) MiniTimerPlace.instance.setToast(0);
    _clock.dispose();
    super.dispose();
  }

  void _hide() {
    if (!mounted || _leaving) return;
    _leaving = true;
    MiniTimerPlace.instance.setToast(0);
    setState(() => _shown = false);
    Timer(const Duration(milliseconds: 200), widget.handle.remove);
  }

  /// 민 쪽으로 화면 밖까지 보내고 걷는다
  void _swipeOut(double side) {
    if (!mounted || _leaving) return;
    _leaving = true;
    MiniTimerPlace.instance.setToast(0);
    _clock.stop();
    setState(() {
      _held = false;
      _dx = side.sign * MediaQuery.sizeOf(context).width;
    });
    Timer(const Duration(milliseconds: 200), widget.handle.remove);
  }

  /// 손을 뗐다: 폭의 1/4을 넘게 밀었거나 그쪽으로 빠르게 튕겼으면 치우고, 아니면 제자리로
  void _release(double speed) {
    if (_leaving) return;
    final w = context.size?.width ?? MediaQuery.sizeOf(context).width;
    final flung = speed.abs() > 400 && (_dx == 0 || speed.sign == _dx.sign);
    if (flung || (_dx.abs() > w / 4 && speed.abs() <= 400)) return _swipeOut(flung ? speed : _dx);
    setState(() {
      _held = false;
      _dx = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final s = SettingsStore.instance;
    final still = s.reduceMotion == 'on' || (s.reduceMotion == 'system' && mq.disableAnimations);
    final ms = still ? 0 : 180;
    Widget actionButton() => Pressable(
      onPress: () {
        // 걷히는 동안 또 눌러도 한 번만(되돌리기를 빠르게 두 번 누르면 그 앞의 변경까지 되돌아갔다, 2026-12-17 QA)
        if (_leaving) return;
        _clock.stop();
        _hide();
        // 걷힌 알림 밑의 단추가 이어 누른 손가락에 눌리지 않게(저장이 느리면 새 알림이 뜨기 전에 밑의 '읽기'가 눌렸다)
        TapSettle.changed();
        Timer(const Duration(milliseconds: 200), TapSettle.changed);
        widget.onAction?.call();
      },
      child: Semantics(
        button: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: Space.hit, minWidth: Space.hit),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.m),
            child: Center(widthFactor: 1, child: Text(widget.action!, style: AppType.toastAction)),
          ),
        ),
      ),
    );
    return Positioned(
      left: TabBarStyle.side,
      right: TabBarStyle.side,
      // 맨 밑. 맨 위 화면에 하단 탭이나 아래 단추 줄(ToastAvoid)이 보이면 그 위, 키보드가 열리면 키보드 위.
      // 2026-12-17 사용자 '알림이 왜 저 위치에 나오는 거야, 맨 밑이 맞지 않나': 하단 탭이 없는 화면에서도 탭 높이만큼 떠 있었다
      bottom: _bottom = math.max(math.max(mq.viewInsets.bottom, mq.viewPadding.bottom), _floor = toastFloor(mq.size.height)) + Space.s,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: sheetMax),
          child: AnimatedOpacity(
            // 멀리 밀수록 옅어진다
            opacity: _shown ? 1 - math.min(1, _dx.abs() / mq.size.width) : 0,
            duration: Duration(milliseconds: _held ? 0 : ms),
            child: AnimatedSlide(
              offset: _shown ? Offset.zero : const Offset(0, 0.25),
              duration: Duration(milliseconds: ms),
              curve: Curves.easeOutCubic,
              // 맨 위 겹(오버레이)은 화면의 Material 밖이라 글자 바탕을 따로 깐다(없으면 글자 밑에 노란 줄)
              child: AnimatedContainer(
                duration: Duration(milliseconds: _held ? 0 : ms),
                curve: Curves.easeOutCubic,
                transform: Matrix4.translationValues(_dx, 0, 0),
                child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onHorizontalDragStart: _leaving ? null : (_) => setState(() => _held = true),
                onHorizontalDragUpdate: _leaving ? null : (d) => setState(() => _dx += d.delta.dx),
                onHorizontalDragEnd: _leaving ? null : (d) => _release(d.velocity.pixelsPerSecond.dx),
                onHorizontalDragCancel: () {
                  if (_held) _release(0);
                },
                child: Material(
                type: MaterialType.transparency,
                child: Semantics(
                container: true,
                liveRegion: true,
                // 화면 읽기에서도 밀지 않고 닫을 수 있게
                onDismiss: () {
                  _clock.stop();
                  _hide();
                },
                child: DecoratedBox(
                  decoration: const BoxDecoration(color: AppColors.toast, borderRadius: BorderRadius.all(Radius.circular(Shape.button)), boxShadow: [Shape.floatShadow]),
                  child: Padding(
                    padding: EdgeInsets.only(left: Space.l, right: widget.action == null ? Space.l : Space.xs, top: Space.xs, bottom: Space.xs),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: ControlSize.buttonM - Space.xs * 2),
                      child: Row(children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: Space.s),
                            child: widget.oneLine && mq.textScaler.scale(10) <= 13
                                ? FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(widget.text, maxLines: 1, style: AppType.toast))
                                : WordText(widget.text, style: AppType.toast),
                          ),
                        ),
                        if (widget.action != null) actionButton(),
                      ]),
                    ),
                  ),
                ),
              ),
              ),
              ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 앱 밖(웹 · 메일 · 스토어)을 연다. 열지 못하면 확인창으로 알린다(DESIGN 10장: 조용히 끝나지 않게)
Future<bool> openExternal(BuildContext context, String url, {String what = '페이지'}) async {
  final u = safeLink(url);
  final ok = u != null && await launchUrl(u, mode: LaunchMode.externalApplication).catchError((_) => false);
  // 조사는 이름 끝소리로('처리방침를'이었다, 2026-11-20)
  if (!ok && context.mounted) appAlert(context, '${eulReul(what)} 열 수 없어요', '인터넷 연결이나 기본 브라우저를 확인하고 다시 시도해 주세요.');
  return ok;
}

/// 공유 · 사진첩 저장 실패 창(책 공유 · 갈피 공유 · 지난 책장 공유가 같은 모양). 본문은 앱이 만든 안내(이미지 · 기기 안 됨)는 그대로,
/// 그 밖 예외는 사람 문장(DESIGN 9장). 기기가 못 하는 경우 말고는 취소 · 다시 시도(2026-11-20 QA: 갈피 공유 시트 · 지난 책장은 '확인' 하나였다)
void shareFailAlert(BuildContext context, Object e, VoidCallback retry) {
  final again = !(e is ShareImageError && e.stage == 'unavailable');
  final body = e is ShareImageError && (e.stage == 'image' || e.stage == 'unavailable') ? e.message : errorText(e);
  appAlert(context, shareErrorTitle(e), body, [
    if (again) const AlertButton('취소', style: AlertStyle.cancel),
    AlertButton(again ? '다시 시도' : '확인', onPress: again ? retry : null),
  ]);
}
