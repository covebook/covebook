// 앱 틀: 하단 탭(책장 · 내 책 · 읽기 · 기록 · 통계). 지금 앱 app/(tabs)/_layout.tsx와 ui/tabBar.ts를 옮긴 뒤 2026-11-16 메뉴 구조 개편:
// 갈피는 기록 탭 안(갈피 | 감상)으로, 예전 기록 화면은 통계로, 내 정보는 책장 머리 프로필로 옮겼다. 커뮤니티는 이번에 하단에 넣지 않는다(코드는 그대로 둔다).
// 하단바는 화면 양옆·아래에서 띄운 흰 알약(옅은 그림자), 글자 없이 아이콘만: 고르지 않은 탭은 속이 빈 회색, 고른 탭은 검정으로 속이 찬 모양
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/library.dart';
import '../features/book/place_books.dart' show enforceShelfLimit;
import '../features/iap/notice.dart' show checkIapNotice;
import '../features/iap/subscription_screen.dart' show iapPriceOf;
import '../services/usage_log.dart';
import '../services/cover_cache.dart' show forgetDecodedCovers;
import '../services/reading_widget.dart';
import '../services/widget_backdrop.dart' show calibrateBackdrop, watchQaBackdrop;
import '../services/renewal_reminder.dart' show syncRenewalReminder;
import '../store/draft_store.dart' show DraftStore;
import '../store/entitlement_store.dart' show EntitlementStore;
import '../domain/reading.dart' show FinishDraft, withJosa;
import '../features/book/my_books_tab.dart' show MyBooksTab;
import '../features/community/community_screens.dart' show watchCommunityOpen;
import '../features/home/home_popup.dart';
import '../features/home/home_screen.dart';
import '../features/home/update_notice.dart' show offerUpdate;
import '../features/home/year_notice_dialog.dart' show offerYearNotice;
import '../features/iap/store_screen.dart' show openStore;
import '../features/reading/finish_screen.dart' show showReadSaved;
import '../features/reading/read_list.dart';
import '../features/reading/reading_screen.dart' show closeReadingScene, readingSceneRoute;
import '../features/record/record_tab.dart' show RecordTab;
import '../features/stats/stats_screen.dart';
import '../features/stats/stats_widgets.dart' show bookTitle;
import '../services/ambient.dart';
import '../services/cover_colors.dart';
import '../services/error_text.dart';
import '../services/sync.dart';
import '../services/iap.dart';
import '../services/quiet_card.dart';
import '../services/warmup.dart';
import '../store/finish_reading.dart' show pauseReading, resumeReading, saveDraftAsIs, settleLeftoverReading;
import '../store/bookcase_store.dart';
import '../store/library_model.dart';
import '../store/no_book_photo.dart';
import '../store/photo_sweep.dart' show sweepPhotos;
import '../store/mini_timer_store.dart';
import '../store/reading_reminder.dart' show syncReadingReminder;
import '../store/reading_store.dart';
import '../store/settings_store.dart';
import '../store/year_notice.dart' show YearNotices;
import '../store/timer_scene.dart' show setTimerSound, soundWantedFor, timerSoundOn;
import '../ui/alert.dart';
import '../ui/feedback.dart' show showToast;
import '../ui/tab_icons.dart';
import '../ui/kit.dart' show Pressable, ToastAvoid;
import '../ui/theme.dart';
import '../services/app_update.dart' show AppUpdate, UpdateLevel;
import '../services/popup.dart' show fetchNews;
import '../services/push.dart' show Push, PushTap;
import 'app_link.dart';
import 'app_nav.dart';
import 'call_cut.dart';
import 'idle_bars.dart';
import 'startup.dart';

const _app = MethodChannel('app.covebook/app');

/// 첫 책장이 끝내 다 그려졌다는 알림이 없어도 시작 덮개를 걷는 시각
const _coverLimit = Duration(seconds: 15);

/// 꾸미기 중 탭 바 숨기기(홈이 켠다)
final tabBarHidden = ValueNotifier<bool>(false);

/// 숨은 탭 · 다른 화면에 덮인 탭에 넘기는 화면 값: 키보드가 없을 때와 꼭 같은 값(같으면 알림이 없어 다시 만들거나 배치하지 않는다).
/// 키보드 높이만 0으로 두면(removeViewInsets) 키보드에 덮여 0이 된 아래 안전 여백(padding)이 그대로 넘어가, 키보드를 열 때마다 숨은 책장이
/// 다시 배치되고 책장 그림 전체를 셰이더로 다시 구웠다(2026-12-06 사용자 '키보드 올라오는 것들 전부 렉, 드드득': 에뮬에서 키보드가 멈출 때
/// 한 프레임 그리기 0.8~1.2초). 아래 여백은 시스템 막대 몫(viewPadding) 그대로
MediaQueryData withoutKeyboard(MediaQueryData mq) =>
    mq.copyWith(viewInsets: mq.viewInsets.copyWith(bottom: 0), padding: mq.padding.copyWith(bottom: mq.viewPadding.bottom));

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

typedef _TabIcon = Widget Function(Color color, bool filled);

class _Tab {
  const _Tab(this.label, this.icon, this.build);
  final String label;
  final _TabIcon icon;
  final WidgetBuilder build;
}

final _tabs = <_Tab>[
  _Tab('책장', (c, f) => shelfIcon(c, size: TabBarStyle.icon, filled: f), (_) => const HomeScreen()),
  _Tab('내 책', (c, f) => myBooksTabIcon(c, AppColors.bg, size: TabBarStyle.icon, filled: f), (_) => const MyBooksTab()),
  _Tab('읽기', (c, f) => readTabIcon(c, AppColors.bg, size: TabBarStyle.icon, filled: f), (_) => const ReadList()),
  _Tab('기록', (c, f) => bookmarkTabIcon(c, size: TabBarStyle.icon, filled: f), (_) => const RecordTab()),
  _Tab('통계', (c, f) => recordTabIcon(c, AppColors.bg, size: TabBarStyle.icon, filled: f), (_) => const StatsScreen()),
];

/// 탭마다 경로(작은 타이머 자리·숨김을 정한다, mini_timer.dart 탭 목록과 같게)
const tabPaths = ['/', '/books', '/read', '/records', '/stats'];

/// 화면별 이용 기록에 남기는 탭 이름(services/usage_log.dart)
const usageTabNames = ['tab/shelf', 'tab/books', 'tab/read', 'tab/records', 'tab/stats'];

/// 시험 빌드 전용: --dart-define=QA_SEED_YEAR=2025로 빌드하면 켤 때 지금 책장을 그해 책장으로 남긴다(지난 책장 화면 확인용)
const _qaSeedYear = int.fromEnvironment('QA_SEED_YEAR');

class _AppShellState extends State<AppShell> {
  int _index = 0;

  /// 탭마다 첫 화면 스크롤(탭을 다시 누르면 맨 위로, docs/design/DESIGN.md 10장)
  final _tabScroll = [for (var i = 0; i < 5; i++) ScrollController()];

  void _toTop(int i) {
    final c = _tabScroll[i];
    if (!c.hasClients) return;
    final s = SettingsStore.instance;
    final still = s.reduceMotion == 'on' || (s.reduceMotion == 'system' && MediaQuery.disableAnimationsOf(context));
    if (still) {
      c.jumpTo(0);
    } else {
      c.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
    }
  }

  /// 한 번 연 탭은 살려 둔다(책장 그림·굽기를 다시 하지 않게)
  final _opened = <int>{0};

  /// 소리 없이 읽던 독서를 이만큼 지나 다시 열면 이어 재지 않는다(6시간: 밤새 켜 둔 채 잠든 것)
  static const _forgotMs = 6 * 60 * 60 * 1000;

  /// 시작 덮개(지난 책장 사진이 없을 때 첫 책장이 다 그려질 때까지)
  bool _cover = !startedWithSnapshot;
  Timer? _coverTimer;

  @override
  void initState() {
    super.initState();
    // 장면 · 읽기 목록 설정은 앱을 켤 때 읽는다(읽기 탭을 열기 전에 복구 창에서 이어 읽으면 기본값으로 보였다, 2026-11-15 QA 수아 F2)
    SettingsStore.instance.load();
    NoBookPhoto.instance.load();
    UsageLog.instance.screen(usageTabNames[_index]); // 켜면 보이는 첫 탭
    ReadingStore.instance.onInterrupted = _interrupted;
    ReadingStore.instance.onUninterrupted = _calls.returned;
    ReadingStore.instance.watchInterruptions();
    // 앱이 꺼져 있던 동안도 실제 시계로 잴지: 홈 화면 '읽는 책' 위젯이 놓여 있거나, 소리 없이 읽던 독서일 때(무음은 앱이 꺼진 것을 알 길이 없다).
    // 소리 없이 [_forgotMs] 넘게 앱을 안 켰으면 끄는 것을 잊은 것으로 보고 예전처럼 마지막 확인 시각까지만 센다
    ReadingStore.wallClock = (a) async {
      if (await ReadingWidget.installed().catchError((Object _) => false)) return true;
      await SettingsStore.instance.load();
      return (!soundWantedFor(a.id) || await QuietCard.shown()) && DateTime.now().millisecondsSinceEpoch - a.lastBeat < _forgotMs;
    };
    QuietCard.instance.onAction = _quietAction;
    onNotificationsAllowed = () {
      unawaited(QuietCard.instance.again());
      Ambient.instance.republish();
    };
    Ambient.instance.onExternal = _soundToggledOutside;
    Ambient.instance.onPlayAsked = _playAsked;
    // 재생 카드(휴대폰 알림 · 잠금 화면): 읽는 책 · 읽은 시간을 채우고, ■는 독서 끝, 카드를 누르면 읽기 장면
    Ambient.instance.onEnd = _endFromCard;
    _cardTaps = Ambient.cardTapped.where((t) => t).listen((_) => _openSceneFromCard());
    ReadingStore.instance.addListener(_syncCard);
    Ambient.instance.addListener(_syncCard);
    LibraryModel.instance.addListener(_syncCard);
    if (_cover && shelfReady.value) _cover = false;
    if (_cover) {
      shelfReady.addListener(_shelfChanged);
      _coverTimer = Timer(_coverLimit, _dropCover);
    }
    // 지난 독서가 중간에 멈췄거나 멈춰 뒀거나 끝낸 기록을 저장하지 않았으면 다시 켰을 때 묻지 않고 거기까지 기록한다(2026-11-26)
    AppNav.instance.addListener(_nav);
    // 위젯에 책 · 갈피 · 타이머를 넘기고, 위젯의 '앱으로 이동'으로 켜졌으면 읽기 탭으로(탭 바꾸기를 듣기 시작한 뒤에)
    ReadingWidget.instance.start();
    // 배경을 맞추다 앱이 꺼졌으면 위젯이 색으로 남는다: 켤 때 되돌린다
    calibrateBackdrop(false);
    watchQaBackdrop();
    final reading = ReadingStore.instance;
    // 서재는 첫 화면이 뜬 뒤 미리 읽어 둔다(복구 창·다른 탭이 책을 바로 찾게)
    // 책장이 뜬 뒤 쉬는 동안 나중에 처음 쓰는 큰 글꼴을 미리 읽는다(기록 탭 첫 진입 멈춤, services/warmup.dart)
    warmFontsLater();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      LibraryModel.instance.load();
      // 해가 바뀌었으면 그해 책장을 남긴다(다른 저장보다 먼저: 새해에 먼저 고치면 마지막으로 손댄 해가 올해가 되어 지난해가 안 남는다).
      // 시험 빌드(QA_SEED_YEAR)는 지금 책장을 그 해 책장으로 남긴다
      final books = BookcaseStore.instance;
      // 동기화하는 계정은 서버의 가장 최근 모습을 받은 뒤 동기화가 남긴다(services/sync syncNow): 12월에 다른 기기에서 정리한 책장이 빠지지 않게
      final first = _qaSeedYear > 0
          ? books.seedYear(_qaSeedYear)
          : SyncService.instance.active
              ? Future<int?>.value()
              : books.checkYear();
      first.catchError((Object e) {
        // ignore: avoid_print
        print('연도 책장 확인 실패 $e');
        return null;
      }).whenComplete(() {
        books.watch();
        YearNotices.instance.start();
        syncReadingReminder();
        Push.instance.start(open: _openPush, arrived: () {
          IapService.instance.refresh().ignore();
          _refreshNews();
        }).whenComplete(_refreshNews);
        // 서버 동기화(서버 주소가 있는 빌드만): 연도 책장 확인 뒤에 시작한다(받는 도중의 서재로 한 해를 남기지 않게)
        SyncService.instance.start();
        // 결제를 켠 빌드: 스토어가 주는 거래를 듣기 시작한다(끝내지 않은 거래가 여기서 다시 온다)
        // 서버에서 상태를 받았으면, 지난번과 달라진 것(결제 실패, 만료, 환불)을 한 번 알린다
        IapService.instance.start().then((_) {
          if (!mounted || !IapService.instance.synced) return;
          // 환불로 구매한 선반 칸이 줄었으면 먼저 그 칸을 닫고, 달라진 것을 알린다
          enforceShelfLimit().catchError((Object _) => 0).whenComplete(() {
            if (mounted) checkIapNotice(context);
          });
          // 연 구독이면 갱신 전 기기 알림을 지금 상태에 맞게 다시 건다(L9). 켜 둔 동안 바뀌어도(해지하고 돌아옴) 바로 맞춘다
          _renewal();
          EntitlementStore.instance.addListener(_renewal);
        });
        watchCommunityOpen();
        // 표지 색·두께·갈피 색 맞추기는 켠 뒤 조금 있다 뒤에서(지금 앱 _layout: 3초 뒤)
        Future<void>.delayed(const Duration(seconds: 3), _matchCovers);
        SyncService.instance.booksPulled.addListener(_matchCovers);
        unawaited(_sweepFiles());
      });
    });
    reading.load().then((_) {
      if (mounted) WidgetsBinding.instance.addPostFrameCallback((_) => _settleLeftover().whenComplete(_settled.complete));
    }, onError: (_) => _settled.complete());
    // 새해에 지난해 책장을 막 남겼으면(동기화 뒤) 그때 알린다
    YearNotices.instance.addListener(_offerPopup);
    // 홈 팝업: 첫 책장이 다 뜨고 지난 독서를 정리한 뒤, 그리고 한참 떠나 있다 돌아왔을 때 묻는다
    if (shelfReady.value) {
      _settled.future.then((_) => _offerPopup());
    } else {
      shelfReady.addListener(_popupWhenReady);
    }
    _lifecycle = AppLifecycleListener(
      onHide: _popups.left,
      onResume: () {
        forgetDecodedCovers();
        _popups.back();
        YearNotices.instance.refresh().whenComplete(_offerPopup);
        _refreshIap();
        _refreshNews();
      },
    );
  }

  /// 소식 푸시를 켠 사람: 푸시를 누르지 않고 앱을 열어도 종에 바로 빨간 점이 보이게 안 읽은 수를 다시 받는다(2026-12-28 QA).
  /// 홈 팝업이 묻는 때(켰을 때 · 30분 넘게 떠나 있다 돌아왔을 때 · 책이 있을 때)만으로는 늦다
  void _refreshNews() {
    if (mounted && Push.instance.news) fetchNews().ignore();
  }

  /// 앞으로 돌아왔을 때 결제 상태를 다시 읽는다. 켜 둔 동안 끝난 구독 · 환불이 껐다 켤 때까지 남지 않게(2026-12-18 시뮬레이터 QA).
  /// 처음 받은 뒤에만, 5분에 한 번까지. 달라진 것은 켤 때처럼 칸을 닫고 한 번 알린다
  DateTime? _iapAt;
  void _refreshIap() {
    if (!IapService.instance.synced) return;
    final now = DateTime.now();
    if (_iapAt != null && now.difference(_iapAt!) < const Duration(minutes: 5)) return;
    _iapAt = now;
    IapService.instance.refresh().then((_) {
      if (!mounted) return;
      enforceShelfLimit().catchError((Object _) => 0).whenComplete(() {
        if (mounted) checkIapNotice(context);
      });
    });
  }

  /// 운영자가 띄우는 홈 팝업(features/home/home_popup.dart)
  late final _popups = HomePopups(free: _popupFree, open: _openPopupLink);
  late final AppLifecycleListener _lifecycle;

  void _popupWhenReady() {
    if (!shelfReady.value) return;
    shelfReady.removeListener(_popupWhenReady);
    _settled.future.then((_) => _offerPopup());
  }

  /// 새해 책장 안내가 먼저, 그다음 업데이트 안내, 운영자 안내(한 번에 창 하나). 업데이트를 알렸으면 운영자 안내는 다음에 책장 탭을 열 때
  Future<void> _offerPopup() async {
    if (!mounted) return;
    await offerYearNotice(context, free: _popupFree);
    if (!mounted || await offerUpdate(context, free: _popupFree, gate: _gateFree)) return;
    if (mounted) await _popups.offer(context);
  }

  /// 책장 탭이 맨 위에 다 떠 있고, 꾸미기 · 읽기 중이 아니고, 책이 있을 때
  bool _popupFree() => _gateFree() && LibraryModel.instance.lib.books.isNotEmpty;

  /// 업데이트해야 쓸 수 있다는 화면은 책이 없어도 띄운다
  bool _gateFree() =>
      mounted &&
      !_cover &&
      shelfReady.value &&
      _index == AppTab.shelf &&
      !tabBarHidden.value &&
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) == AppLifecycleState.resumed &&
      ReadingStore.instance.active == null;

  void _openPopupLink(String link) {
    if (mounted) openAppLink(context, link);
  }

  /// 푸시를 눌러 앱을 열었다. 업데이트해야 쓸 수 있는 화면이 떠 있으면 그대로 둔다
  void _openPush(PushTap tap) {
    if (!mounted || AppUpdate.instance.level == UpdateLevel.force || !appLinkKnown(tap.link)) return;
    openAppLink(context, tap.link);
  }

  void _renewal() {
    final sub = EntitlementStore.instance.subscription;
    syncRenewalReminder(price: sub == null ? null : iapPriceOf(IapService.instance, sub));
  }

  // 다른 화면에서 탭을 바꾸라고 했을 때
  void _nav() {
    if (!mounted) return;
    if (AppNav.instance.store) {
      AppNav.instance.store = false;
      openStore(context);
    }
    if (AppNav.instance.sceneSound) {
      AppNav.instance.sceneSound = false;
      unawaited(_openSceneFromCard(sound: true));
    }
    final t = AppNav.instance.tab;
    if (t == null) return;
    AppNav.instance.tab = null;
    _select(t);
  }

  void _select(int i) {
    setState(() {
      _index = i;
      _opened.add(i);
      MiniTimerPlace.instance.setTab(tabPaths[i]);
    });
    UsageLog.instance.screen(usageTabNames[i]);
    // 가만히 있으면 아래를 비우는 건 책장 탭만(다른 탭으로 가면 올리고 재지 않는다)
    i == AppTab.shelf ? IdleBars.instance.poke() : IdleBars.instance.stop();
    if (i == AppTab.shelf) _offerPopup();
  }

  void _shelfChanged() {
    if (shelfReady.value) _dropCover();
  }

  void _dropCover() {
    _coverTimer?.cancel();
    shelfReady.removeListener(_shelfChanged);
    startStep.value = 4;
    if (mounted && _cover) setState(() => _cover = false);
  }

  /// 소리가 끊겼다(전화 벨 · 다른 앱 소리). 곧 돌아오면 이어 읽고, 전화를 받았거나 오래 안 돌아오면 끊긴 때까지 기록하고 끝낸다(call_cut.dart).
  /// 밖에서 소리가 먼저 멈춰 막 같이 멈춘 독서도 본다(멈춘 때까지). 소리를 껐으면 다른 앱이 소리를 내도 끊지 않는다(자기 음악을 틀고 읽는 사람)
  void _interrupted(num at, {required bool running, required bool brief}) {
    if (Ambient.instance.scene == null) return;
    final a = ReadingStore.instance.active;
    if (a == null || !(running || _soundPaused == a.id)) return;
    _calls.interrupted(a.id, running ? at : a.lastBeat, brief: brief);
  }

  late final _calls = CallCut(
    end: _callCut,
    resume: _afterRing,
    state: () => (id: ReadingStore.instance.active?.id, running: ReadingStore.instance.running),
  );

  /// 벨이 그치거나 잠깐 끊겼던 소리가 돌아왔다: 소리는 스스로 다시 나고 타이머도 따라 간다([_soundToggledOutside]). 소리가 안 돌아왔으면 여기서 함께 잇는다
  void _afterRing(String id) => Future<void>.delayed(const Duration(milliseconds: 900), () {
        final rs = ReadingStore.instance;
        if (!mounted || rs.active?.id != id || rs.running || _soundPaused != id) return;
        _soundPaused = null;
        unawaited(resumeReading());
      });

  /// 묻지 않고 그 자리에서 독서를 끝내 그 책에 거기까지 기록한다(2026-11-26 사용자 '중간에 멈췄어요 이딴 거 넣지말고 그냥 바로 끊으라고
  /// 전화오면 없애고 그냥 해당 책에 끊긴거까지 기록해 자꾸 쳐묻지말고'). 읽기 장면은 닫아 시작한 화면으로, 토스트는 앱으로 돌아왔을 때 보인다
  /// (앱이 뒤에 있는 동안은 토스트 시간이 흐르지 않는다)
  void _callCut(num at) {
    final rs = ReadingStore.instance;
    final a = rs.active;
    if (a == null) return;
    _soundPaused = null;
    final d = rs.finish(rs.running ? at : a.lastBeat);
    Ambient.instance.stop();
    if (d == null || !mounted) return;
    closeReadingScene(Navigator.of(context));
    saveDraftAsIs(d).then((saved) {
      if (!mounted || !saved) return;
      // 다른 독서 알림처럼 한 줄(2026-12-16 사용자 '2줄 말고 한 줄로'). 책 제목은 뺐다: 돌아온 읽기 탭 맨 위가 그 책이다
      showToast(context, '전화 등으로 끊겨서 ${withJosa(formatDurationPrecise(d.durationMs), '을', '를')} 기록했어요', oneLine: true);
    }, onError: (Object e) {
      if (mounted) appAlert(context, '독서 기록을 저장하지 못했어요', '기록은 읽기 탭에 남아 있어요. ${errorText(e)}');
    });
  }

  // 맨 아래 화면에서 뒤로 키: 다른 탭이면 책장 탭으로, 책장 탭이면 앱을 끝내지 않고 뒤로 보낸다
  // (끝내면 다시 열 때 엔진이 새로 떠 읽던 독서가 '중간에 멈췄어요'로 바뀌고 시간이 빠졌다, 2026-11-15 QA 민혁 F1·F2). 꾸미기 중이면 홈이 꾸미기를 끝낸다
  void _back() {
    if (tabBarHidden.value) return;
    if (_index != AppTab.shelf) {
      _select(AppTab.shelf);
      return;
    }
    // 지난해 책장을 보고 있으면 올해로 돌아온다(2026-12-17 QA: 앱이 뒤로 나갔다)
    if (AppNav.instance.shelfBack?.call() ?? false) return;
    if (Platform.isAndroid) {
      _app.invokeMethod<bool>('moveToBack').catchError((_) => SystemNavigator.pop().then((_) => false));
    }
  }

  /// 표지 색 · 두께 · 갈피 색 맞추기: 켠 뒤 한 번, 그리고 서버에서 책을 받을 때마다
  /// 지운 기록의 사진과 쓰던 글을 정리한다(2026-12-17 사용자 '지워'). 켜고 한참 뒤 조용히, 서재를 제대로 읽었을 때만
  Future<void> _sweepFiles() async {
    final m = LibraryModel.instance;
    try {
      await m.load();
      final atStart = m.lib;
      await Future<void>.delayed(const Duration(seconds: 15));
      if (!mounted || !m.loaded || m.error != null) return;
      await DraftStore.instance.sweep(m.lib);
      await sweepPhotos(atStart, now: () => m.lib, keep: {?SettingsStore.instance.noBookPhoto});
    } catch (e) {
      debugPrint('[photos] 쓰지 않는 사진 정리 실패(다음 시작 때 다시) $e');
    }
  }

  void _matchCovers() => unawaited(backfillCoverColors().catchError((Object e) {
        // ignore: avoid_print
        print('표지 색 맞추기 실패(다음 시작 때 다시) $e');
      }));

  @override
  void dispose() {
    _lifecycle.dispose();
    YearNotices.instance.removeListener(_offerPopup);
    SyncService.instance.booksPulled.removeListener(_matchCovers);
    shelfReady.removeListener(_popupWhenReady);
    _cardTaps?.cancel();
    _cardTick?.cancel();
    ReadingStore.instance.removeListener(_syncCard);
    Ambient.instance.removeListener(_syncCard);
    LibraryModel.instance.removeListener(_syncCard);
    Ambient.instance.onEnd = null;
    Ambient.instance.onPlayAsked = null;
    onNotificationsAllowed = null;
    QuietCard.instance.onAction = null;
    IdleBars.instance.stop();
    AppNav.instance.removeListener(_nav);
    EntitlementStore.instance.removeListener(_renewal);
    ReadingStore.instance.onInterrupted = null;
    ReadingStore.instance.onUninterrupted = null;
    _calls.dispose();
    shelfReady.removeListener(_shelfChanged);
    _coverTimer?.cancel();
    for (final c in _tabScroll) {
      c.dispose();
    }
    super.dispose();
  }

  /// 다시 켰을 때 남아 있던 독서는 묻지 않고 거기까지 기록하고 토스트로 알린다(2026-11-26 사용자 '멈춰 둔 독서가 있어요 이런 거 그냥 기록해'):
  /// 멈춰 둔 독서는 멈춘 때까지, 앱이 꺼져 멈춘 독서는 마지막으로 확인된 때까지, 끝내고 저장하지 않은 기록은 적어 둔 그대로(finish_reading settleLeftoverReading).
  /// 전에는 창 셋(저장하지 않은 독서 기록이 있어요 · 멈춰 둔 독서가 있어요 · 지난 독서가 중간에 멈췄어요)이 물었다.
  /// 저장하지 못하면 확인창(실패는 늘 알린다, DESIGN 11장). 그 기록은 읽기 탭 '저장하지 않은 독서 기록'에 남는다
  /// 켤 때의 정리(_settleLeftover)가 끝나면 끝난다
  final _settled = Completer<void>();

  Future<void> _settleLeftover() async {
    final List<FinishDraft> saved;
    try {
      saved = await settleLeftoverReading();
    } catch (e) {
      if (mounted) appAlert(context, '지난 독서 기록을 저장하지 못했어요', '기록은 읽기 탭에 남아 있어요. ${errorText(e)}');
      return;
    }
    if (!mounted || saved.isEmpty) return;
    final d = saved.last;
    final title = bookTitle(LibraryModel.instance.lib, d.myBookId);
    showToast(
      context,
      saved.length > 1
          ? '지난 독서 기록 ${saved.length}개를 저장했어요.'
          : '지난 독서${title == null ? '' : ' ‘$title’'} ${withJosa(formatDurationPrecise(d.durationMs), '을', '를')} 기록했어요.',
    );
  }

  /// 알림 · 잠금 화면 · 이어폰 단추로 소리를 멈추거나 켜면 독서 타이머도 같이(앱 안에서는 타이머 일시정지가 소리도 멈춘다: pauseReading).
  /// 통화로 끊긴 소리는 _callCut이 독서를 끝낸다. 끊김 알림이 소리 멈춤보다 늦게 올 수 있어 잠깐 기다려 본다(그 사이 끊기면 여기서는 할 일이 없다)
  /// 소리가 스스로 돌아온 때(통화 · 끊김이 끝남)는 밖에서 멈춘 그 독서일 때만 타이머도 이어 간다. ▶를 누른 것은 [_playAsked]
  void _soundToggledOutside(bool playing) {
    final rs = ReadingStore.instance;
    if (playing) {
      final id = _soundPaused;
      _soundPaused = null;
      if (rs.active != null && rs.active!.id == id && !rs.running && !rs.stale) unawaited(resumeReading());
      return;
    }
    Future<void>.delayed(const Duration(milliseconds: 600), () {
      if (rs.running && !Ambient.instance.playing) {
        _soundPaused = rs.active?.id;
        rs.pause();
      }
    });
  }

  /// 휴대폰 쪽에서 '재생'이 왔다. 알림 · 잠금 화면의 ▶는 멈춘 독서의 시간과 소리를 함께 잇는다(2026-12-17 사용자 '화살표가 멈추면 소리도 멈추는 게 맞겠지').
  /// 이어폰 · 블루투스 연결로 저절로 온 것은 밖에서 멈춘 그 독서만 잇고, 앱 안에서 멈춘 독서는 그대로 둔다(2026-11-26 사용자 '읽은 적도 없는데 1:37이 떠 있어')
  OutsidePlay _playAsked(bool pressed) {
    final rs = ReadingStore.instance, a = rs.active;
    final todo = outsidePlay(pressed: pressed, paused: a != null && !rs.running && !rs.stale, pausedOutside: _soundPaused != null && _soundPaused == a?.id);
    if (todo == OutsidePlay.resume) {
      _soundPaused = null;
      resumeReading().then((e) {
        if (e != null && mounted) appAlert(context, '이어 읽지 못했어요', errorText(e));
      });
    }
    return todo;
  }

  /// 밖에서 소리를 멈춰 같이 멈춘 독서(그 독서만 소리가 스스로 돌아오면 이어 간다)
  String? _soundPaused;

  StreamSubscription<bool>? _cardTaps;
  Timer? _cardTick;

  /// 재생 카드를 지금 독서에 맞춘다(services/ambient.dart setCard). 소리가 없으면 안드로이드는 같은 모양의 조용한 알림(services/quiet_card.dart),
  /// 아이폰은 카드가 없다(휴대폰이 소리가 날 때만 재생 카드를 그린다).
  /// 재는 동안은 읽은 시간이 다음 분으로 넘어갈 때 다시 부른다(화면이 꺼져 있어도 소리 서비스가 앱을 살려 둔다)
  void _syncCard() {
    _cardTick?.cancel();
    final a = Ambient.instance;
    final rs = ReadingStore.instance, act = rs.active;
    _calls.watchSilent(rs.running && a.scene == null && !a.on);
    if (a.scene == null) {
      if (!a.on && rs.loaded) unawaited(QuietCard.instance.sync(act, elapsedMs: rs.elapsed));
      return;
    }
    unawaited(QuietCard.instance.hide());
    a.setCard(
      book: act == null ? null : bookTitle(LibraryModel.instance.lib, act.myBookId),
      reading: act != null,
      running: rs.running,
      elapsedMs: rs.elapsed,
    );
    if (rs.running) _cardTick = Timer(Duration(milliseconds: 60000 - rs.elapsed.round() % 60000 + 200), _syncCard);
  }

  /// 재생 카드 ■ '독서 끝내기': 읽기 장면의 정지와 같다(2026-11-27 '정지 누르면 끝'). 끝내 소리를 멈추고, 묻지 않고 그 책에 거기까지 기록한다.
  /// 읽기 장면이 열려 있으면 닫는다. '오늘 N분 읽었어요'(345)는 앱으로 돌아왔을 때 보인다(앱이 뒤에 있는 동안은 토스트 시간이 흐르지 않는다)
  void _endFromCard() {
    // 소리를 먼저 놓는다: 독서를 먼저 끝내면 카드가 사라지기 전에 잠깐 '창가의 빗소리 · 책장한켠'으로 바뀌었다
    Ambient.instance.stop();
    final rs = ReadingStore.instance;
    final d = rs.active == null ? null : rs.finish();
    if (d == null || !mounted) return;
    final nav = Navigator.of(context, rootNavigator: true);
    closeReadingScene(nav);
    saveDraftAsIs(d).then((saved) {
      if (nav.mounted && saved) showReadSaved(nav, d);
    }, onError: (Object e) {
      if (mounted) appAlert(context, '독서 기록을 저장하지 못했어요', '기록은 읽기 탭에 남아 있어요. ${errorText(e)}');
    });
  }

  /// 소리 없는 알림의 단추: 멈추기 · 이어 읽기 · 독서 끝내기
  Future<void> _quietAction(String action) async {
    await ReadingStore.instance.load();
    switch (action) {
      case 'pause':
        pauseReading();
      case 'play':
        final e = await resumeReading();
        if (e != null && mounted) appAlert(context, '이어 읽지 못했어요', errorText(e));
    }
  }

  /// 읽는 중 카드 · 알림을 눌러 앱이 열렸다: 재는 독서가 있으면 읽기 장면으로(이미 맨 위에 있으면 그대로).
  /// 앱이 꺼져 있다 열렸으면 저장된 독서를 읽은 뒤에 본다. sound: 소리도 켠다(위젯의 스피커로 열렸을 때)
  Future<void> _openSceneFromCard({bool sound = false}) async {
    await ReadingStore.instance.load().catchError((Object _) {});
    // 켤 때 남아 있던 독서는 기록하고 끝낸다: 그 정리를 기다린 뒤에 본다(2026-12-17 QA: 이미 끝난 독서의 멈춘 장면이 열렸다)
    await _settled.future;
    if (sound) await SettingsStore.instance.load();
    if (!mounted || ReadingStore.instance.active == null) return;
    // 위젯의 스피커는 꺼짐 다음이 늘 첫 소리(빗소리)다
    if (sound && !timerSoundOn) setTimerSound(scenes.first.id);
    final nav = Navigator.of(context, rootNavigator: true);
    var onTop = false;
    // 맨 위 화면만 본다(바로 true를 돌려 아무것도 닫지 않는다)
    nav.popUntil((r) {
      onTop = r.settings.name == '/reading/session';
      return true;
    });
    if (!onTop) nav.push(readingSceneRoute());
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    // 키보드가 열려 있으면 탭 바를 숨긴다: 탭 화면은 Scaffold가 키보드 위로 줄이므로 탭 바가 키보드 바로 위에 떠서 입력하는 내용을 가렸다(2026-11-16 QA 키보드 F1 묶음)
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    void tap(int i) {
      if (AppNav.instance.tabsBlocked) return;
      // 보고 있는 탭을 다시 누르면 그 탭 첫 화면 맨 위로(2026-11-19 규칙: 아무 일도 없었다)
      if (i == _index) return _toTop(i);
      _select(i);
    }

    // 키보드가 오르내리는 동안 숨은 탭(특히 책장)이 매 프레임 다시 배치되지 않게(2026-11-18 측정: 키보드 프레임마다 책장 배치 43ms).
    // 예전에는 Scaffold가 몸통을 키보드만큼 줄여 IndexedStack의 모든 탭이 매 프레임 다시 배치됐다. 이제 몸통 크기는 그대로 두고
    // 보이는 탭(이 화면이 맨 위일 때만)에만 키보드 높이를 넘겨 그 탭의 화면 틀(Screen)이 스스로 비킨다. 숨은 탭과 다른 화면에 덮인 탭은
    // 키보드 높이 0을 받아(같은 값이라 알림도 없다) 다시 만들거나 배치하지 않는다
    final mq = MediaQuery.of(context);
    final noKeyboard = withoutKeyboard(mq);
    final front = ModalRoute.isCurrentOf(context) ?? true;
    final shell = Scaffold(
      backgroundColor: AppColors.bg,
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          IndexedStack(
            index: _index,
            children: [
              for (var i = 0; i < _tabs.length; i++)
                MediaQuery(
                  data: i == _index && front ? mq : noKeyboard,
                  child: _opened.contains(i) ? PrimaryScrollController(controller: _tabScroll[i], child: _tabs[i].build(context)) : const SizedBox.shrink(),
                ),
            ],
          ),
          // 책장 탭에서 가만히 있으면(IdleBars) 아래로 미끄러져 내려간다. 내려간 동안은 누르기 · 화면 읽기에서 빠진다
          ListenableBuilder(
            listenable: Listenable.merge([tabBarHidden, IdleBars.instance]),
            builder: (context, _) => tabBarHidden.value || keyboard
                ? const SizedBox.shrink()
                : AnimatedPositioned(
                    duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    left: TabBarStyle.side,
                    right: TabBarStyle.side,
                    bottom: IdleBars.instance.down ? -(TabBarStyle.height + TabBarStyle.gap * 4) : bottom + TabBarStyle.gap,
                    height: TabBarStyle.height,
                    child: IgnorePointer(
                    ignoring: IdleBars.instance.down,
                    child: ExcludeSemantics(
                    excluding: IdleBars.instance.down,
                    child: ToastAvoid(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppColors.white,
                        borderRadius: BorderRadius.circular(TabBarStyle.height / 2),
                        boxShadow: const [TabBarStyle.shadow],
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: TabBarStyle.paddingX),
                        child: Row(
                          children: [
                            // 화면 읽기: 탭마다 이름 하나·버튼·고른 상태만(아이콘 그림이 섞여 '이미지'로 읽혔다, 2026-11-16 QA 영숙 F9·F11). 아래 글자는 같은 이름이라 읽지 않는다.
                            // 아이콘 아래 이름(2026-11-24 사용자 6단계): 글자 11, 색은 아이콘과 같게(고른 탭은 진하게). 큰 글씨는 1.3배까지.
                            // 크기는 토스증권 하단바 사진에 맞춤(같은 날): 알약 56 · 좌우 12 · 아이콘 22 · 아이콘과 이름 사이 4
                            for (var i = 0; i < _tabs.length; i++)
                              Expanded(child: TabBarItem(label: _tabs[i].label, icon: _tabs[i].icon, selected: i == _index, onTap: () => tap(i))),
                          ],
                        ),
                      ),
                    ),
                    ),
                    ),
                    ),
                  ),
          ),
          // 시작 덮개: 지난 책장 사진이 없으면 첫 책장이 다 그려질 때까지 시작 그림(앱 준비 때와 같은 그림)을 덮어 둔다
          if (_cover) const Positioned.fill(child: StartCover()),
        ],
      ),
    );
    return PopScope(canPop: false, onPopInvokedWithResult: (didPop, _) => didPop ? null : _back(), child: shell);
  }
}

/// 하단 탭 하나: 아이콘과 그 아래 이름(2026-11-24 사용자 6단계: 글자 11, 색은 아이콘과 같게, 고른 탭은 진하게).
/// 알약 56 · 아이콘 22 · 사이 4(토스증권 하단바 사진 참고, 같은 날), 이름 글자 배율은 1.3배까지(큰 글씨에서도 알약을 넘지 않게).
/// 화면 읽기: 탭마다 이름 하나 · 버튼 · 고른 상태만(아이콘 그림이 섞여 '이미지'로 읽혔다, 2026-11-16 QA 영숙 F9·F11). 아래 글자는 같은 이름이라 따로 읽지 않는다
class TabBarItem extends StatelessWidget {
  const TabBarItem({super.key, required this.label, required this.icon, required this.selected, required this.onTap});
  final String label;
  final Widget Function(Color color, bool filled) icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.tabInk : AppColors.tabInkSoft;
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      // 누르는 동안 옅어짐(다른 아이콘 단추와 같은 Pressable, 2026-11-19 규칙: 탭만 표시가 없었다)
      child: Pressable(
        onPress: onTap,
        child: SizedBox.expand(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            icon(color, selected),
            const SizedBox(height: TabBarStyle.labelGap),
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: TabBarStyle.labelScaleMax,
              child: Text(label, maxLines: 1, softWrap: false, overflow: TextOverflow.visible, style: AppType.tabLabel.copyWith(color: color)),
            ),
          ]),
        ),
      ),
    );
  }
}
