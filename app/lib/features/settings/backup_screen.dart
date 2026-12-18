// 계정 및 동기화(설정 → 내 기록): 연결된 계정과 바로 아래 로그아웃 · 동기화 상태와 '지금 동기화' · 맨 아래 회원탈퇴.
// 2026-11-18 사용자: 안쪽 '계정 관리' 화면을 없애고 로그아웃은 연결된 계정 밑에, 회원탈퇴는 맨 밑에.
// 이어서 '다른 계정으로도 연결'은 지운다: 다른 계정은 로그아웃한 뒤 그 계정으로 로그인한다.
// 백업 파일 저장·공유·복원은 2026-11-17에 뺐다(사용자: 기록은 계정에, 가져오기만). 화면 모양은 2026-11-17 사용자 시안.
// 묶음 이름('연결된 계정' · '동기화')은 내 정보와 같은 작은 회색 이름(ListGroup), 계정 줄은 앱 목록 줄(ListItem)이다(2026-11-19 공통 규칙)
library;

import 'package:flutter/material.dart';

import '../../services/sync.dart';
import '../../services/usage_log.dart';
import '../../store/entitlement_store.dart';
import '../../store/reading_store.dart';
import '../../ui/alert.dart';
import '../../ui/brand_button.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../iap/withdraw_notice.dart' show showWithdrawNotice;
import '../book/labels.dart' show dateTimeLabel;
import '../../ui/feedback.dart' show errorText, showToast;
import 'withdraw_reason_sheet.dart';

Future<void> openBackup(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/backup'), builder: (_) => const BackupScreen()));

/// 마지막 동기화 시각: 앱 공통 날과 시각 글자('어제 오후 3:10', dateTimeLabel)
String syncTimeLabel(DateTime t, DateTime now) => dateTimeLabel(t, now: now);

/// 회원탈퇴 줄을 보일지: 서버 빌드에서 늘 보인다(오프라인으로 켜면 서버 지원 여부를 몰라 줄이 사라졌다, ADR-0003 L4 탈퇴 경로).
/// 서버가 받지 않는다고 답했을 때만 숨긴다. 내 정보 첫 화면과 '계정 및 동기화'가 같은 조건을 쓴다
bool accountRemovalShown(SyncService s) => s.available && (s.deletionPending || ((!s.providersKnown || s.providers.accountDeletion) && !s.paused));

/// 회원탈퇴 흐름(내 정보 첫 화면과 '계정 및 동기화'가 함께 쓴다, ADR-0003 L4): 서버가 탈퇴를 받는지 아직 모르면(오프라인으로 켬) 먼저 묻고,
/// 닿지 않으면 그 이유를 알린다. 구독 중이면 먼저 T12 안내(탈퇴해도 스토어 구독은 해지되지 않는다, 탈퇴를 막지 않는다), 이어 이유 고르기(고르지 않아도 된다), 확인창.
/// onBusy: 삭제 요청을 보내는 동안 true(부르는 화면이 줄을 막는다)
Future<void> startAccountRemoval(BuildContext context, {ValueChanged<bool>? onBusy}) async {
  final sync = SyncService.instance;
  if (!sync.providersKnown) await sync.refreshProviders();
  if (!context.mounted) return;
  if (!sync.providersKnown) {
    appAlert(context, '지금은 회원탈퇴할 수 없어요', '인터넷 연결을 확인하고 다시 시도해 주세요.');
    return;
  }
  if (!sync.providers.accountDeletion && !sync.deletionPending) {
    appAlert(context, '지금은 회원탈퇴할 수 없어요', '서버가 회원탈퇴를 받지 않고 있어요. 잠시 뒤 다시 시도해 주세요.');
    return;
  }
  void confirm(String reason) => appAlert(
        context,
        '회원탈퇴할까요?',
        sync.loginRequired
            ? '연결된 로그인과 서버에 있는 책, 갈피, 감상, 독서 기록, 사진을 모두 지워요. 되돌릴 수 없어요.${iapOn ? ' 결제 기록은 법에 따라 계정과 분리해 보관해요.' : ''} 이 폰의 기록도 지워지고 로그인 화면으로 돌아가요. 다른 기기의 오래된 앱이 기록을 다시 올리지 않도록 먼저 최신 버전으로 업데이트해 주세요.'
            : '연결된 로그인과 서버에 있는 책, 갈피, 감상, 독서 기록, 사진을 모두 지워요. 되돌릴 수 없어요.${iapOn ? ' 결제 기록은 법에 따라 계정과 분리해 보관해요.' : ''} 이 기기의 책과 사진은 남고 동기화는 중지돼요. 다른 기기의 오래된 앱이 기록을 다시 올리지 않도록 먼저 최신 버전으로 업데이트해 주세요.',
        [
          const AlertButton('취소', style: AlertStyle.cancel),
          AlertButton('회원탈퇴', style: AlertStyle.destructive, onPress: () async {
            onBusy?.call(true);
            try {
              final nav = Navigator.of(context, rootNavigator: true);
              // 탈퇴 직전에 연 화면까지 서버에 남긴다(관리자 '이탈'). 못 보내도 탈퇴는 그대로 간다
              await UsageLog.instance.flush().timeout(const Duration(seconds: 3), onTimeout: () {});
              await sync.deleteCloudAccount(reason: reason);
              if (sync.loginRequired) {
                // 로그인 화면(앱 첫 화면)으로 돌아간다
                nav.popUntil((r) => r.isFirst);
                if (nav.mounted) showToast(nav.context, '탈퇴했어요.');
                return;
              }
              if (context.mounted) appAlert(context, '삭제 요청을 접수했어요', '서버 접근을 차단하고 기록과 사진 삭제를 처리해요. 이 기기의 기록은 남아요.');
            } catch (e) {
              // 다시 하는 길을 이름으로(2026-11-20: '확인하고 다시 …'가 두 번 겹쳤고, 확인할 상태가 화면에 없었다)
              if (context.mounted) appAlert(context, '삭제 완료를 확인하지 못했어요', '${errorText(e)} 아래 ‘회원탈퇴 다시 요청’으로 다시 보낼 수 있어요.');
            } finally {
              onBusy?.call(false);
            }
          }),
        ],
      );
  final sub = iapOn ? EntitlementStore.instance.subscription : null;
  Future<void> ask() async {
    // 이미 요청한 탈퇴를 다시 보낼 때는 또 묻지 않는다
    final reason = sync.deletionPending ? '' : await showWithdrawReasonSheet(context);
    if (reason != null && context.mounted) confirm(reason);
  }

  if (sub == null || !sub.active) return ask();
  showWithdrawNotice(context, sub, onContinue: ask);
}

/// 로그아웃 흐름('계정 및 동기화'와 다시 연결하는 로그인 화면이 함께 쓴다): 이 폰의 기록을 지우고 로그인 화면으로
/// (2026-11-16 사용자: 로그아웃하면 폰에서 지움). 올리지 못한 변경이 있으면 먼저 알린다
void startLogout(BuildContext context, {ValueChanged<bool>? onBusy}) => appAlert(
      context,
      '로그아웃할까요?',
      '이 폰에 있는 책, 독서 기록, 갈피, 감상, 사진을 지우고 로그인 화면으로 돌아가요. 서버에 올라간 기록은 그대로라 다시 로그인하면 받아 와요.'
          '${ReadingStore.instance.active != null ? ' 지금 읽는 중인 시간은 저장되지 않아요.' : ''}',
      [
        const AlertButton('취소', style: AlertStyle.cancel),
        AlertButton('로그아웃', style: AlertStyle.destructive, onPress: () => _doLogout(context, onBusy)),
      ],
    );

Future<void> _doLogout(BuildContext context, ValueChanged<bool>? onBusy, {bool force = false}) async {
  final sync = SyncService.instance;
  final nav = Navigator.of(context, rootNavigator: true);
  onBusy?.call(true);
  try {
    if (!force) {
      final left = await sync.flushBeforeLogout();
      if (left > 0) {
        if (!context.mounted) return;
        // 연결이 끊긴 계정은 인터넷이 돼도 올릴 수 없다: 다시 연결하는 길을 알린다
        // 서버가 이 로그인을 받지 않아 동기화를 멈췄으면(401) 인터넷이 돼도 올릴 수 없다: 인터넷을 보라고 하지 않는다(2026-12-18 시뮬레이터 QA)
        final how = sync.relink != null
            ? '다시 연결하면 올릴 수 있어요.'
            : sync.paused
                ? '로그인이 끝나 서버에 올릴 수 없어요.'
                : '인터넷 연결을 확인하고 다시 시도해 주세요.';
        appAlert(context, '아직 올리지 못한 변경이 있어요', '서버에 올리지 못한 변경 $left개가 있어요. 지금 로그아웃하면 이 변경은 사라져요. $how', [
          const AlertButton('취소', style: AlertStyle.cancel),
          AlertButton('그래도 로그아웃', style: AlertStyle.destructive, onPress: () => _doLogout(context, onBusy, force: true)),
        ]);
        return;
      }
    }
    await sync.logout();
    nav.popUntil((r) => r.isFirst);
  } catch (e) {
    if (context.mounted) appAlert(context, '로그아웃하지 못했어요', errorText(e));
  } finally {
    onBusy?.call(false);
  }
}

class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key});

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

/// 연결된 계정 줄 아래 글: 이메일 → (Apple 전달용 주소면) '이메일 가림' → 닉네임
String? _accountHint(String provider, SyncService s) {
  final mail = s.emails[provider];
  if (mail != null) return mail.endsWith('@privaterelay.appleid.com') ? '이메일 가림' : mail;
  final nick = s.account.nickname;
  return provider == 'kakao' && nick.isNotEmpty ? nick : null;
}

class _BackupScreenState extends State<BackupScreen> {
  final _sync = SyncService.instance;
  bool _loggingIn = false;

  @override
  void initState() {
    super.initState();
    _sync.addListener(_changed);
  }

  @override
  void dispose() {
    _sync.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// 회원탈퇴 줄을 누를 때: 공용 흐름(startAccountRemoval)을 탄다. 진행 중에는 줄을 흐리게 하고 누르지 못하게 한다
  Future<void> _removeAccountTap() => startAccountRemoval(context, onBusy: (b) {
        if (mounted) setState(() => _loggingIn = b);
      });

  void _logout() => startLogout(context, onBusy: (b) {
        if (mounted) setState(() => _loggingIn = b);
      });

  void _resume() => appAlert(context, '새 계정으로 동기화할까요?', '새 서버 계정을 만들고 이 기기에 남은 기록과 사진을 다시 올려요.', [
        const AlertButton('취소', style: AlertStyle.cancel),
        AlertButton('동기화 시작', onPress: () async {
          setState(() => _loggingIn = true);
          try {
            await _sync.resumeCloudSync();
          } catch (e) {
            if (mounted) appAlert(context, '다시 시작하지 못했어요', errorText(e));
          } finally {
            if (mounted) setState(() => _loggingIn = false);
          }
        }),
      ]);

  // ── 계정 및 동기화 ──
  List<Widget> _main() {
    final s = _sync, on = s.available;
    final linked = [if (s.account.google) 'google', if (s.account.kakao) 'kakao', if (s.account.apple) 'apple'];
    const names = {'google': 'Google 계정', 'kakao': '카카오 계정', 'apple': 'Apple 계정'};
    final last = s.lastAt == null ? null : DateTime.tryParse(s.lastAt!)?.toLocal();
    final headline = !on
        ? '기록은 이 기기에만 있어요'
        : s.paused
            ? '서버 동기화를 중지했어요'
            : s.state == SyncState.syncing
                ? '동기화하는 중이에요'
                : s.state == SyncState.error
                    ? '동기화하지 못했어요'
                    : s.pending > 0
                        ? '올리지 못한 변경이 ${s.pending}개 있어요'
                        : last != null
                            ? '기록이 최신 상태예요'
                            : '아직 동기화 전이에요';
    final sub = [
      if (last != null) '마지막 동기화 ${syncTimeLabel(last, DateTime.now())}',
      // 일부만 못 올렸을 때도 까닭을 보인다(저장 공간이 가득 참, 저장할 수 없는 기록)
      if (s.lastError != null && (s.state == SyncState.error || s.pending > 0)) s.lastError!,
      // 멈춘 이유(2026-11-19 규칙: 이유 없이 '중지했어요'만 보였다). 다시 잇는 길은 정책 결정 대기(DESIGN 16-1)
      if (on && s.paused && !s.deletionPending) '로그인이 끝났거나 계정이 삭제되어 동기화를 멈췄어요. 이 기기의 기록은 그대로 있어요.',
      // 탈퇴 요청이 서버에 닿았는지 모를 때(2026-11-20: '중지했어요'와 시각만 보여 왜 멈췄는지 몰랐다)
      if (on && s.deletionPending) '회원탈퇴 요청이 서버에 닿았는지 확인하지 못했어요. 아래에서 다시 요청해 주세요.',
    ];
    final out = on && s.loginRequired && s.loggedIn && !s.deletionPending;
    // 탈퇴 줄 조건은 accountRemovalShown(내 정보 첫 화면과 같다)
    final del = accountRemovalShown(s);
    return [
      if (on) ...[
        // 위 줄과 첫 구역 사이를 시안만큼 띄운다
        const SizedBox(height: Space.l),
        ListGroup(title: '연결된 계정', children: [
          if (linked.isEmpty)
            const ListItem(label: '연결된 계정이 없어요')
          else
            for (final p in linked)
              // 어느 계정인지: 공급자가 확인해 준 이메일(2026-11-18 사용자 '무슨 이메일로 로그인된지도 없고').
              // Apple '이메일 가리기'면 전달용 주소라 그 사실만, 이메일이 없으면(카카오 비즈 앱 전 등) 닉네임
              ListItem(icon: brandLogo(p, size: 36), label: names[p]!, sub: _accountHint(p, s)),
          // 로그아웃은 연결된 계정 바로 밑(2026-11-18 사용자)
          // 무엇이 지워지는지는 누르면 뜨는 확인창이 알린다(줄은 이름만, 시안)
          if (out) Opacity(opacity: _loggingIn ? disabledOpacity : 1, child: ListItem(label: '로그아웃', onPress: _loggingIn ? null : _logout)),
        ]),
        const SectionBand(inset: true),
      ],
      ListGroup(title: '동기화', children: [
        // 묶음 이름에서 상태 글까지는 목록 줄 글자와 같은 거리(4 + 12)
        const SizedBox(height: Space.m),
        // 상태 글은 구역 큰 글(21): 제목(26)이면 너무 컸다(2026-11-18 사용자)
        Semantics(liveRegion: true, child: Text(headline, style: AppType.heading)),
        for (final t in sub) Padding(padding: const EdgeInsets.only(top: Space.xs), child: WordText(t, style: AppType.sub)),
      ]),
      if (on && !s.paused) ...[
        const SizedBox(height: Space.l),
        Btn(label: '지금 동기화', busy: s.state == SyncState.syncing, disabled: _loggingIn, onPress: s.syncNow),
        const SizedBox(height: Space.m),
        Text('이 기기와 계정의 기록을 함께 저장해요.', style: AppType.caption),
      ],
      if (on && s.paused && !s.deletionPending && !s.loginRequired) ...[
        const SizedBox(height: Space.l),
        Btn(label: '새 계정으로 동기화', disabled: _loggingIn, onPress: _resume),
      ],
      // 회원탈퇴는 맨 밑에 따로(2026-11-18 사용자). 누르면 무엇이 지워지는지 확인창에서 한 번 더 알린다
      if (del) ...[
        const SectionBand(inset: true),
        Opacity(
          opacity: _loggingIn ? disabledOpacity : 1,
          child: ListItem(label: s.deletionPending ? '회원탈퇴 다시 요청' : '회원탈퇴', danger: true, onPress: _loggingIn ? null : _removeAccountTap),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => Screen(
        // 2026-11-17 사용자: 백업·복원·파일 내보내기를 없애고 '계정 및 동기화'로(기록은 계정에 보관된다. 다른 앱에서 갈아타는 가져오기만 둔다)
        title: '계정 및 동기화',
        children: _main(),
      );
}
