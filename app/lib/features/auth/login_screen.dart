// 로그인 화면과 로그인 문(2026-11-16 사용자: 시작할 때 무조건 로그인).
// 서버가 있는 빌드는 카카오·Apple·Google 중 하나로 로그인해야 책장이 열린다. 서버 없는 시험 빌드는 문을 지나친다.
// 로그인은 기존 계정 연결 흐름(SyncService.link*) 그대로: 기기 계정을 만들고 소셜 계정을 붙인다. 이미 있는 계정이면 그 계정으로 바뀌고 서버 기록을 받아 온다
library;

import 'package:flutter/material.dart';

import '../../services/sync.dart';
import '../../store/finish_reading.dart' show pauseReading;
import '../../store/reading_store.dart';
import '../../ui/alert.dart';
import '../../ui/brand_button.dart';
import '../../ui/kit.dart';
import '../../ui/speech_hint.dart';
import '../../ui/theme.dart';
import '../settings/backup_screen.dart' show startAccountRemoval, startLogout;
import '../settings/settings_screen.dart' show openPrivacyPage;
import '../settings/terms.dart' show openTermsPage;

/// 로그인 화면 맨 위 책장 그림(우리 앱이 그린 책장 사진, tool/make_login_shelf.py). 이 파일만 바꾸면 그림이 바뀐다
const loginShelfAsset = 'assets/login/shelf.webp';

/// 이 폰에서 마지막에 쓴 로그인 단추 위 말풍선(SCREENS 443)
const lastLoginHint = '최근에 로그인했어요';

/// 로그인했을 때만 child(앱)를 보여 준다. required를 주지 않으면 서버가 있는 빌드에서만 막는다.
/// 카카오 · Apple 설정에서 연결을 끊은 계정이면 '다시 연결해 주세요'로 막고, 확인을 누르면 로그인 화면으로 간다(2026-12-17 사용자
/// '다시 연결하라고 하고 앱 사용 못 하게 해 … 확인 누르면 화면 나가지게'). 이 폰의 기록은 그대로다
class AuthGate extends StatefulWidget {
  const AuthGate({super.key, required this.child, this.required});
  final Widget child;
  final bool? required;

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  final _sync = SyncService.instance;
  String? _relink;
  bool _confirmed = false; // '확인'을 눌러 로그인 화면으로 넘어왔는지

  @override
  void initState() {
    super.initState();
    _sync.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    _sync.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final now = _sync.relink;
    if (now != _relink) {
      _relink = now;
      _confirmed = false;
      if (now != null) {
        // 열려 있던 화면 · 시트를 닫고(쓰던 글은 자동 저장) 재던 독서는 멈춰 둔다. 다시 연결하면 이어 읽는다
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _sync.relink == null) return;
          if (ReadingStore.instance.running) pauseReading();
          Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (!(widget.required ?? _sync.loginRequired)) return widget.child;
    if (!_sync.loggedIn) return const LoginScreen();
    final relink = _relink;
    if (relink == null) return widget.child;
    if (_confirmed) return LoginScreen(relink: relink);
    return RelinkNotice(provider: relink, onConfirm: () => setState(() => _confirmed = true));
  }
}

/// 연결이 끊긴 안내(SCREENS 429). 화면 전체 상태(DESIGN 11장 `Empty`)와 같은 모양
class RelinkNotice extends StatelessWidget {
  const RelinkNotice({super.key, required this.provider, required this.onConfirm});
  final String provider;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: Space.page),
              child: Semantics(
                liveRegion: true,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (provider != 'any') ExcludeSemantics(child: brandLogo(provider, size: 48)),
                  Empty(
                    title: switch (provider) { 'kakao' => '카카오 연결이 끊겼어요', 'apple' => 'Apple 연결이 끊겼어요', _ => '로그인 연결이 끊겼어요' },
                    body: '책장한켠을 쓰려면 다시 연결해 주세요. 책장과 기록은 그대로 있어요.',
                    action: '확인',
                    onAction: onConfirm,
                  ),
                ]),
              ),
            ),
          ),
        ),
      );
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, this.relink});

  /// 연결이 끊긴 계정을 다시 연결하는 중이면 그 로그인(SyncService.relink). 그 로그인 단추만 두고, 로그아웃과 회원탈퇴도 여기서 할 수 있다
  final String? relink;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _sync = SyncService.instance;
  bool? _ready; // 로그인 수단을 받았는지(null: 받는 중)
  String? _busy; // 로그인 중인 수단

  @override
  void initState() {
    super.initState();
    final p = _sync.providers;
    _ready = _sync.providersKnown || p.kakao || p.apple || p.google
        ? true
        : null;
    _load();
  }

  Future<void> _load() async {
    if (_ready != true) setState(() => _ready = null);
    final ok = await _sync.refreshProviders();
    final p = _sync.providers;
    if (mounted) {
      setState(() => _ready = ok || _sync.providersKnown || p.kakao || p.apple || p.google);
    }
  }

  // 나이를 묻지 않는다(2026-12-18 사용자: 만 14세 미만도 가입). 계정 제공과 기록 보관에 필요한 정보만 처리해 법정대리인 동의가 필요한 처리가 없다
  // (개인정보 보호법 제22조의2는 동의에 근거한 처리에 적용). 동의가 필요한 처리를 더하면 그 전에 법정대리인 동의 절차를 만든다. 처리방침 '만 14세 미만 아동'
  Future<void> _login(String provider) async {
    setState(() => _busy = provider);
    try {
      final r = await (provider == 'apple'
          ? _sync.linkApple()
          : provider == 'google'
          ? _sync.linkGoogle()
          : _sync.linkKakao());
      if (!mounted) return;
      // 성공하면 계정 사본이 바뀌어 AuthGate가 앱을 연다
      if (!r.ok && !r.cancelled) appAlert(context, '로그인하지 못했어요', r.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// 로그아웃 · 회원탈퇴를 보내는 동안 단추를 막는다
  void _leaving(bool busy) {
    if (mounted) setState(() => _busy = busy ? 'leave' : null);
  }

  /// 아래 묶음: 받는 중이면 돌아가는 원, 못 받았으면 안내 + 다시 시도, 받았으면 로그인 단추들
  Widget _bottom(bool off) {
    final p = _sync.providers;
    bool show(String provider) => widget.relink == null || widget.relink == 'any' || widget.relink == provider;
    // 고를 단추가 하나뿐이면(다시 연결하기) 알릴 것이 없다
    String? hint(String provider) => widget.relink == null && _sync.lastLogin == provider ? lastLoginHint : null;
    final buttons = <(String, Widget)>[
      // 카카오 · Apple · Google 순(2026-11-18 사용자 시안)
      if (p.kakao && show('kakao'))
        ('kakao', BrandButton.kakao(hint: hint('kakao'), onPress: off ? null : () => _login('kakao'))),
      if (p.apple && show('apple'))
        ('apple', BrandButton.apple(hint: hint('apple'), onPress: off ? null : () => _login('apple'))),
      if (p.google && show('google'))
        ('google', BrandButton.google(hint: hint('google'), onPress: off ? null : () => _login('google'))),
    ];
    if (_ready == null) {
      // 앱 공통 작은 원(화면 읽기 이름 '로그인 방법을 불러오는 중', 2026-11-19 규칙)
      return const SizedBox(
        height: 54,
        child: Center(child: Spinner(color: AppColors.accent, label: '로그인 방법을 불러오는 중')),
      );
    }
    if (_ready == false || buttons.isEmpty) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WordText(
            _ready == false
                ? '로그인 방법을 불러오지 못했어요. 인터넷 연결을 확인해 주세요.'
                : '지금은 로그인할 수 없어요. 잠시 뒤 다시 시도해 주세요.',
            textAlign: TextAlign.center,
            style: AppType.sub,
          ),
          const SizedBox(height: Space.m),
          Btn(label: '다시 시도', kind: 'secondary', onPress: _load),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, (provider, button)) in buttons.indexed) ...[
          if (i > 0) const SizedBox(height: Space.s),
          // 글은 단추의 화면 읽기 말에 들어 있다
          if (hint(provider) != null)
            const ExcludeSemantics(
              child: Padding(padding: EdgeInsets.only(bottom: Space.xs), child: Center(child: SpeechHint(lastLoginHint))),
            ),
          button,
        ],
      ],
    );
  }

  /// 바닥 글자 단추(이용약관 · 개인정보 처리방침, 2026-11-18 약관 추가): 둘이 같은 모양
  Widget _footLink(String label, VoidCallback? onPressed) => TextButton(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.inkSoft,
          minimumSize: const Size(Space.hit, Space.hit),
        ),
        onPressed: onPressed,
        child: Text(
          label,
          style: AppType.loginLink,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final off = _busy != null;
    return Scaffold(
      backgroundColor: AppColors.bg,
      // 2026-11-18 사용자 시안: 맨 위에 책장 그림을 화면 폭 가득, 아래 큰 '책장한켠'과 두 줄 소개, 카카오 · Apple · Google 단추, 바닥 글자 단추.
      // 바탕은 책장 그림 아래부터 회색 기운 도는 흰색으로 점점(위는 흰색이라 책장 그림 가장자리와 이어진다), Google 단추는 흰색
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [AppColors.bg, AppColors.bg, AppColors.loginFloor],
            stops: [0, 0.42, 1],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: Space.l),
                  // 위: 책장 그림과 이름·소개. 화면이 낮으면 그림만 줄어들고, 남는 높이는 소개와 단추 사이로 간다
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 책장 그림(우리 앱이 그린 책장을 찍어 자른 것). 바꾸려면 assets/login/shelf.webp만 바꾼다
                        Flexible(
                          child: ExcludeSemantics(
                            child: Image.asset(
                              loginShelfAsset,
                              fit: BoxFit.contain,
                              alignment: Alignment.topCenter,
                              gaplessPlayback: true,
                            ),
                          ),
                        ),
                        const SizedBox(height: Space.xl),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: Space.page,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Semantics(
                                header: true,
                                child: Text(
                                  '책장한켠',
                                  textAlign: TextAlign.center,
                                  style: AppType.hero,
                                ),
                              ),
                              const SizedBox(height: Space.m),
                              WordText(
                                switch (widget.relink) {
                                  null => '읽은 책을 책장에 진열하고,\n읽은 시간과 문장을 남겨요',
                                  'kakao' => '전에 쓰던 카카오 계정으로 로그인하면\n책장과 기록이 그대로 이어져요',
                                  'apple' => '전에 쓰던 Apple 계정으로 로그인하면\n책장과 기록이 그대로 이어져요',
                                  _ => '다시 로그인하면\n책장과 기록이 그대로 이어져요',
                                },
                                textAlign: TextAlign.center,
                                style: AppType.row.copyWith(
                                  color: AppColors.inkSoft,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: Space.xl),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Space.page + Space.s,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (off && _busy != 'leave')
                          Padding(
                            padding: const EdgeInsets.only(bottom: Space.m),
                            child: WordText(
                              '로그인하는 중…',
                              textAlign: TextAlign.center,
                              style: AppType.caption,
                            ),
                          ),
                        _bottom(off),
                        const SizedBox(height: Space.l),
                        // 다시 연결하지 않을 사람의 길: 다른 계정으로 바꾸기(로그아웃)와 회원탈퇴(막힌 동안에도 숨기지 않는다, ADR-0003 L4)
                        if (widget.relink != null)
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              _footLink('로그아웃', off ? null : () => startLogout(context, onBusy: _leaving)),
                              const MetaBar(),
                              _footLink('회원탈퇴', off ? null : () => startAccountRemoval(context, onBusy: _leaving)),
                            ],
                          ),
                        // 이용약관 · 개인정보 처리방침 두 글자 단추(2026-11-18 약관 추가)
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _footLink('이용약관', () => openTermsPage(context)),
                            const MetaBar(),
                            // 내 정보와 같은 앱 안 안내 시트(전문은 시트 안 단추로 웹, DESIGN 9장 같은 일 같은 동작)
                            _footLink('개인정보 처리방침', () => openPrivacyPage(context)),
                          ],
                        ),
                        const SizedBox(height: Space.s),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
