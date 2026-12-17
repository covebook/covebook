// 타이머 화면(읽는 중). 2026-12-16 사용자 시안으로 다시 만들었다: 흐린 배경 위 가운데에 책 표지 · 제목 · 저자 · 시간, 아래 [스피커 · 정지 · 갈피], 맨 아래 점 셋.
// - 배경은 셋이고 옆으로 넘긴다: 흐린 책 표지(무음, 기본) → 비 오는 창가(빗소리) → 벽난로(장작 타는 소리). 글자와 단추는 그대로 있고 배경만 움직인다.
// - 스피커: 책 표지에서 누르면 마지막으로 쓴 소리 배경으로 미끄러져 넘어가며 소리가 켜지고(처음이면 빗소리), 소리 배경에서는 배경을 두고 소리만 끄고 켠다(store/timer_scene.dart).
// - 표지나 제목을 누르면 읽는 책을 바꾼다(배경도 새 표지로). 소리 배경을 누르면 영상이 멈추고 다시 누르면 움직인다(2026-12-13).
// - 정지(❚❚)를 누르면 독서를 끝내 묻지 않고 그 책에 거기까지 기록하고 시작한 화면으로 돌아간다(2026-11-27 사용자 '그냥 정지 누르면 끝나는 거라니까').
//   밖(작은 타이머 · 알림 · 위젯)에서 멈춘 독서면 ▶가 보이고, 누르면 이어 읽는다.
// - 갈피 단추는 같은 책의 갈피 남기기를 아래에서 올라오는 시트로 연다. 타이머는 계속 가고, 저장하면 여기로 돌아온다.
// 위 왼쪽 ⌄는 나가기: 타이머는 계속(오른쪽 아래 작은 타이머)
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../domain/cover_url.dart';
import '../../domain/library.dart';
import '../../domain/reading.dart';
import '../../services/ambient.dart';
import '../../services/cover_cache.dart';
import '../../store/finish_reading.dart' show saveDraftAsIs;
import '../../store/library_model.dart';
import '../../store/no_book_photo.dart';
import '../../store/reading_store.dart';
import '../../store/settings_store.dart';
import '../../store/timer_scene.dart';
import '../../ui/alert.dart' show appAlert;
import '../../ui/feedback.dart' show errorText;
import '../../ui/keep_all.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../bookmark/book_picker.dart';
import '../bookmark/new_bookmark_screen.dart' show openNewBookmarkSheet;
import '../stats/stats_widgets.dart';
import 'finish_screen.dart';
import 'play_icons.dart';
import 'start_book.dart' show beginReading, confirmReread, resumeReadingOrTell;
import 'switch_book.dart';
import 'timer_backdrop.dart';

/// 시안(폭 390)에서 잰 자리. 표지 폭은 화면 폭의 56.8%, 스피커 · 갈피는 화면 폭의 4분의 1 · 4분의 3 자리
const _coverShare = 0.568;

/// 표지 높이가 이보다 작아지면 줄이지 않고 화면을 위아래로 민다(아주 큰 글씨)
const _coverMinH = 140.0;

/// 위아래 사이: 저자–시간 · 시간–단추 · 단추–점 · 점–아래. 낮은 화면에서는 뒤의 값까지 줄인다
const _gaps = (time: (43.0, 16.0), controls: (50.0, 20.0), dots: (26.0, 14.0), bottom: (16.0, 8.0));
const _shade = [Shadow(color: NightColors.shade, offset: Offset(0, 1), blurRadius: 6)];

/// 타이머 화면 열기(앱 맨 위에 꽉 차게)
Future<void> openReadingScene(BuildContext context) => Navigator.of(context, rootNavigator: true).push(readingSceneRoute());

/// 타이머 화면 경로(화면을 닫은 뒤 뿌리 내비게이터로 열 때도 쓴다)
Route<void> readingSceneRoute() => MaterialPageRoute<void>(settings: const RouteSettings(name: '/reading/session'), builder: (_) => const ReadingScreen());

/// 밖에서 독서를 끝냈을 때(통화로 끊김 · 재생 카드의 ■) 읽기 화면을 닫는다. 위에 시트(갈피 추가 · 책 고르기)가 떠 있으면 적던 것을 지우지 않게 두고,
/// 시트가 닫히면 이 화면도 닫힌다(2026-12-17 QA: 끝난 독서가 00:00:00에 ❚❚인 채 남아, 재는 줄 알고 계속 읽으면 기록되지 않았다)
void closeReadingScene(NavigatorState nav) {
  nav.popUntil((r) => r.isFirst || r.settings.name != '/reading/session');
  _ended.value++;
}

final _ended = ValueNotifier(0);

class ReadingScreen extends StatefulWidget {
  const ReadingScreen({super.key});

  @override
  State<ReadingScreen> createState() => _ReadingScreenState();
}

class _ReadingScreenState extends State<ReadingScreen> with WidgetsBindingObserver {
  final _lib = LibraryModel.instance;
  final _reading = ReadingStore.instance;
  final _settings = SettingsStore.instance;
  final _audio = Ambient.instance;

  /// 보이는 배경(넘기는 동안은 떠나온 쪽)
  late String _page = timerScene.page;
  late final PageController _pager = PageController(initialPage: timerPages.indexOf(_page));

  /// 소리 배경 영상을 멈췄나: 배경을 누르면 멈추고 다시 누르면 움직인다(2026-12-13 사용자 '타이머에서 배경 터치하면 배경 멈추게').
  /// 소리 · 시간은 그대로. 배경을 넘겨도 멈춘 채, 화면을 닫으면 풀린다
  bool _still = false;
  bool _appActive = true;

  /// 마지막으로 보인 책 · 시간: 끝내고 닫히는 동안 화면이 '책 없이 읽기 · 00:00:00'으로 바뀌지 않게
  String? _bookId;
  num _elapsed = 0;

  /// 지금 책의 표지 그림과 그것을 흐린 배경
  String? _coverUri;
  ui.Image? _cover;
  CoverGlow? _glow;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sync();
    for (final n in [_lib, _reading, _settings, _audio, NoBookPhoto.instance]) {
      n.addListener(_changed);
    }
    _ended.addListener(_endedOutside);
  }

  /// 밖에서 끝났다(closeReadingScene): 맨 위가 되는 대로 닫는다
  bool _over = false;

  void _endedOutside() {
    _over = true;
    _closeIfOver();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _closeIfOver(); // 위에 있던 시트가 닫히면 ModalRoute가 바뀌어 불린다
  }

  /// 책을 고르는 중: 다 고를 때까지 닫지 않는다
  bool _picking = false;

  void _closeIfOver() {
    if (!_over || _picking) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _over && (ModalRoute.of(context)?.isCurrent ?? false)) {
        _over = false;
        Navigator.of(context).pop();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void dispose() {
    _ended.removeListener(_endedOutside);
    WidgetsBinding.instance.removeObserver(this);
    for (final n in [_lib, _reading, _settings, _audio, NoBookPhoto.instance]) {
      n.removeListener(_changed);
    }
    _pager.dispose();
    _glow?.image.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => setState(() => _appActive = state == AppLifecycleState.resumed);

  void _changed() {
    if (mounted) setState(_sync);
  }

  Library get lib => _lib.lib;

  void _sync() {
    final a = _reading.active;
    if (a != null) {
      _bookId = a.myBookId != null && lib.books[a.myBookId] != null ? a.myBookId : null;
      _elapsed = _reading.elapsed;
      // 밖에서 바뀐 배경(날짜가 바뀌어 새 기록으로 이어 읽기 등)을 따라간다
      final page = timerScene.page;
      if (page != _page) _goTo(page);
    }
    final b = _bookId == null ? null : lib.books[_bookId];
    // 책 없이 읽기에 넣은 그림도 표지처럼(흐린 배경까지)
    final uri = b == null ? NoBookPhoto.instance.uri : lib.editions[b.editionId]?.coverUri;
    if (uri != _coverUri) unawaited(_loadCover(uri));
  }

  /// 표지: 이미 읽어 둔 것이 있으면 먼저 보이고, 큰 그림이 오면 바꾼다
  Future<void> _loadCover(String? uri) async {
    _coverUri = uri;
    _cover = null;
    if (uri == null) {
      _glow?.image.dispose();
      _glow = null;
      return;
    }
    final big = coverAtSize(uri, 'XL')!;
    for (final u in {big, uri, coverAtSize(uri, 'M')!}) {
      final hit = coverInMemory(u);
      if (hit == null) continue;
      _cover = hit;
      unawaited(_blur(uri, hit));
      break;
    }
    for (final u in {big, uri}) {
      final img = await timerCoverImage(u);
      if (!mounted || _coverUri != uri) return;
      if (img == null) continue;
      final first = _cover == null;
      setState(() => _cover = img);
      // 흐린 배경은 작은 그림으로도 같다: 먼저 만든 것이 있으면 다시 만들지 않는다
      if (first) await _blur(uri, img);
      return;
    }
  }

  Future<void> _blur(String uri, ui.Image img) async {
    await null; // 화면이 막 생기는 중(initState)에는 화면 크기를 물을 수 없다
    if (!mounted || _coverUri != uri) return;
    final g = await blurCover(img, MediaQuery.sizeOf(context), pixels: MediaQuery.devicePixelRatioOf(context));
    if (!mounted || _coverUri != uri) {
      g?.image.dispose();
      return;
    }
    setState(() {
      _glow?.image.dispose();
      _glow = g;
    });
  }

  bool get _reduce => _settings.reduceMotion == 'on' || (_settings.reduceMotion == 'system' && MediaQuery.disableAnimationsOf(context));

  bool get _soundOn => timerSoundOn;

  void _leave() => Navigator.of(context).maybePop();

  void _playPause() {
    if (_reading.active == null) return _leave(); // 막 끝났다(닫히는 중)
    _reading.running ? _stop() : unawaited(resumeReadingOrTell(context));
  }

  /// 정지 = 독서 끝(2026-11-27 사용자 '그냥 정지 누르면 끝나는 거라니까?'): 끝내고 소리를 멈추고 화면을 닫은 뒤, 묻지 않고 그 책에 거기까지 기록한다
  /// (독서 끝 화면에서 뒤로 · 통화로 끊길 때와 같은 저장, saveDraftAsIs). 시작한 화면에 토스트. 1분이 안 되면 기록하지 않고 알린다(showTooShort)
  void _stop() {
    _elapsed = _reading.elapsed;
    final d = _reading.finish();
    unawaited(_audio.stop());
    final nav = Navigator.of(context);
    _leave();
    if (d == null) return;
    saveDraftAsIs(d).then((saved) {
      if (nav.mounted) saved ? showReadSaved(nav, d) : showTooShort(nav, d);
    }, onError: (Object e) {
      if (nav.mounted) appAlert(nav.context, '독서 기록을 저장하지 못했어요', '기록은 읽기 탭에 남아 있어요. ${errorText(e)}');
    });
  }

  /// 배경을 그 쪽으로 넘긴다(움직임 줄이기면 바로)
  void _goTo(String page) {
    _page = page;
    final i = timerPages.indexOf(page);
    if (!_pager.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pager.hasClients && _page == page) _pager.jumpToPage(i);
      });
      return;
    }
    _reduce ? _pager.jumpToPage(i) : unawaited(_pager.animateToPage(i, duration: const Duration(milliseconds: 420), curve: Curves.easeOutCubic));
  }

  /// 손으로 넘기기가 멈췄다: 그 쪽의 배경과 소리로
  void _settled() {
    final p = _pager.hasClients ? _pager.page : null;
    if (p == null) return;
    final page = timerPages[p.round().clamp(0, timerPages.length - 1)];
    if (page == _page) return;
    setState(() => _page = page);
    showTimerPage(page);
  }

  void _step(int dir) {
    final i = timerPages.indexOf(_page) + dir;
    if (i < 0 || i >= timerPages.length) return;
    setState(() => _goTo(timerPages[i]));
    showTimerPage(timerPages[i]);
  }

  void _speaker() {
    final page = tapSpeaker(on: _soundOn);
    if (page != _page) setState(() => _goTo(page));
  }

  void _toggleStill() => setState(() => _still = !_still);

  Future<void> _pickBook() async {
    _picking = true;
    try {
      await _changeBook();
    } finally {
      _picking = false;
      _closeIfOver();
    }
  }

  Future<void> _changeBook() async {
    // 지금 책(없으면 책 없이 읽기)은 고르는 원으로 보인다(DESIGN 13장 current).
    // 책을 기록에 잇는 고르기는 모두 '+ 새 책 등록'(2026-11-21 사용자 '여기는 왜 책 추가 없어')
    final r = await pickBook(context, lib, allowNone: true, addNew: true, current: (id: _bookId));
    if (!r.picked || !mounted) return;
    final id = r.id;
    // 고르는 사이에 전화로 독서가 끝났으면 고른 책으로 새로 읽는다(2026-12-17 QA: 골라도 화면만 닫혔다)
    if (_over) return beginReading(context, id, show: ({required bool finish}) => _over = finish);
    // 완독한 책이면 다시 읽기부터 묻는다(다른 입구와 같다, start_book confirmReread. 2026-12-17 QA: 여기서만 끝난 회차에 기록이 붙었다)
    if (id != null && id != _bookId && !await confirmReread(context, id)) return;
    if (!mounted) return;
    final a = _reading.active;
    // 바꾸는 규칙(1분이 지났으면 나눠 저장)은 읽기 탭 · 책 정보와 하나(switch_book)
    if (a != null && a.myBookId != r.id) await switchReadingBook(context, r.id);
  }

  @override
  Widget build(BuildContext context) {
    final b = _bookId == null ? null : lib.books[_bookId];
    final spine = b?.bindingId == null ? null : lib.bindings[b!.bindingId]?.spineColor;
    final animate = _appActive && !_reduce && !_still && (ModalRoute.of(context)?.isCurrent ?? true);
    final onScene = _page != coverPage && !_reduce;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        systemNavigationBarColor: const Color(0x00000000),
        systemNavigationBarDividerColor: const Color(0x00000000),
        systemNavigationBarIconBrightness: Brightness.light,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Material(
        color: NightColors.base,
        child: Stack(fit: StackFit.expand, children: [
          // 배경만 손가락을 따라 넘어간다. 소리 배경을 누르면 영상 멈춤 · 다시 움직임(넘기기와 겹치지 않는다: 손가락이 움직이면 넘기기)
          Semantics(
            container: true,
            button: onScene,
            label: onScene ? (_still ? '배경 다시 움직이기' : '배경 멈추기') : null,
            onTap: onScene ? _toggleStill : null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: onScene ? _toggleStill : null,
              child: NotificationListener<ScrollEndNotification>(
                onNotification: (_) {
                  _settled();
                  return false;
                },
                child: PageView(
                  controller: _pager,
                  physics: const ClampingScrollPhysics(),
                  children: [
                    for (final id in timerPages)
                      id == coverPage
                          ? CoverBackdrop(glow: _glow, bookColor: spine == null ? null : hexColor(spine), still: _reduce)
                          : SceneBackdrop(key: ValueKey(id), id: id, play: animate && id == _page),
                  ],
                ),
              ),
            ),
          ),
          // 글자와 단추: 누르는 것은 여기서 받고, 옆으로 미는 것은 아래 배경으로 보낸다
          PassThrough(child: LayoutBuilder(builder: (context, box) => _front(context, box.biggest))),
        ]),
      ),
    );
  }

  /// 글자 몇 줄의 높이(글자 배율 포함)
  double _textHeight(BuildContext context, String text, TextStyle style, double width, int maxLines) {
    final p = TextPainter(text: TextSpan(text: keepAll(text), style: DefaultTextStyle.of(context).style.merge(style)), textAlign: TextAlign.center, textDirection: TextDirection.ltr, textScaler: MediaQuery.textScalerOf(context), maxLines: maxLines)
      ..layout(maxWidth: width);
    final h = p.height;
    p.dispose();
    return h;
  }

  Widget _front(BuildContext context, Size size) {
    final insets = MediaQuery.paddingOf(context);
    final b = _bookId == null ? null : lib.books[_bookId];
    final title = b == null ? NoBookCover.name : bookTitle(lib, _bookId) ?? '';
    final author = b == null ? '눌러서 책 고르기' : bookAuthor(lib, _bookId);
    final textW = math.min(size.width, contentMax) - Space.page * 2;
    final titleStyle = AppType.section.copyWith(color: NightColors.ink, shadows: _shade);
    final authorStyle = AppType.bookAuthor.copyWith(color: NightColors.inkSoft, shadows: _shade);
    final timeStyle = AppType.timer.copyWith(color: NightColors.ink, shadows: _shade);

    // 높이 나누기: 글자와 단추의 높이를 먼저 빼고, 남는 만큼을 표지(시안 폭까지)와 사이에 준다
    const topBar = Space.hit;
    final titleH = _textHeight(context, title, titleStyle, textW, 2);
    final authorH = author.isEmpty ? 0.0 : _textHeight(context, author, authorStyle, textW, 1);
    final timeH = math.max(Space.hit, _textHeight(context, '00:00:00', timeStyle, double.infinity, 1));
    final fixed = insets.top + topBar + Space.l + titleH + authorH + timeH + ControlSize.timerPlay + _Dots.height + insets.bottom;
    final g = [_gaps.time, _gaps.controls, _gaps.dots, _gaps.bottom];
    final wide = g.fold(0.0, (s, x) => s + x.$1), tight = g.fold(0.0, (s, x) => s + x.$2);
    final ratio = _coverRatio;
    final coverW = math.min(size.width * _coverShare, CoverSize.timerMax), coverFull = coverW / ratio;
    final room = size.height - fixed;
    // 낮은 화면: 사이를 먼저 줄이고, 그래도 모자라면 표지를 줄인다
    final squeeze = ((room - coverFull - tight) / (wide - tight)).clamp(0.0, 1.0);
    final gaps = [for (final x in g) x.$2 + (x.$1 - x.$2) * squeeze];
    final coverH = math.min(coverFull, math.max(_coverMinH, room - tight));
    // 높은 화면: 남는 높이는 위아래에 나눠 준다(표지와 제목은 붙어 있게)
    final rest = math.max(0.0, room - coverH - gaps.fold(0.0, (s, x) => s + x));
    final controlsSide = math.max(Space.s, math.min(size.width, contentMax) / 4 - ControlSize.timerPlay / 2 - Space.hit / 2);

    // 토스트(책을 바꿨어요 · 갈피를 남겼어요)는 단추 아래 맨 밑에 뜬다(2026-12-17 사용자 '나올 거면 맨 밑이 맞지 않나': 시계 위에 띄워 제목과 시간 사이에 끼었다).
    // 단추 아래에 한 줄이 들어갈 자리가 없거나 큰 글씨라 두 줄이 되면, 단추와 시계를 덮지 않게 시계 위로(2026-12-17 QA 영숙 F5)
    final under = gaps[2] + _Dots.height + gaps[3] + rest * 0.34;
    final toastLow = under >= Space.hit + Space.xs * 2 + Space.s && MediaQuery.textScalerOf(context).scale(10) <= 13;
    final controls = Column(mainAxisSize: MainAxisSize.min, children: [
      _time(timeStyle, timeH),
      SizedBox(height: gaps[1] + rest * 0.24),
      Row(mainAxisSize: MainAxisSize.min, children: [
        _icon(
          _soundOn ? 'Volume2' : 'VolumeX',
          _page == coverPage
              ? '소리 꺼짐, 눌러서 ${sceneName(_settings.scene)} 켜기'
              : _soundOn
                  ? '${sceneName(_page)} 켜짐, 눌러서 소리 끄기'
                  : '소리 꺼짐, 눌러서 ${sceneName(_page)} 켜기',
          _speaker,
        ),
        SizedBox(width: controlsSide),
        _Round(playing: _reading.running || _reading.active == null, color: _page == coverPage ? _glow?.deep ?? NightColors.base : sceneDeep(_page), label: _reading.running ? '독서 끝내기' : '이어서 읽기', onPress: _playPause),
        SizedBox(width: controlsSide),
        _icon('BookmarkAdd', '갈피 추가', () => openNewBookmarkSheet(context, book: _bookId)),
      ]),
    ]);
    final column = Column(crossAxisAlignment: CrossAxisAlignment.center, children: [
      SizedBox(height: insets.top),
      _topBar(),
      SizedBox(height: rest * 0.26),
      _book(b, title, author, coverH * ratio, coverH, titleStyle, authorStyle, textW),
      SizedBox(height: gaps[0] + rest * 0.16),
      toastLow ? controls : ToastAvoid(child: controls),
      SizedBox(height: gaps[2] + rest * 0.08),
      _Dots(
        pager: _pager,
        index: timerPages.indexOf(_page),
        label: '배경, ${timerPageName(_page)}',
        onStep: _step,
      ),
      SizedBox(height: gaps[3] + rest * 0.26 + insets.bottom),
    ]);
    // 아주 큰 글씨 · 아주 낮은 화면에서만 위아래로 밀린다
    return room - tight < _coverMinH ? SingleChildScrollView(child: column) : column;
  }

  /// 표지 가로:세로. 그림이 있으면 그 책의 실제 비율(시안도 표지 전체가 보인다), 너무 납작하거나 길면 잘라 맞춘다
  double get _coverRatio => _cover == null ? CoverSize.ratio : (_cover!.width / _cover!.height).clamp(0.58, 0.95);

  Widget _topBar() => SizedBox(
        height: Space.hit,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: Space.s),
            child: Semantics(
              container: true,
              button: true,
              label: '나가기(독서는 계속)',
              onTap: _leave,
              excludeSemantics: true,
              child: Pressable(onPress: _leave, child: const SizedBox(width: Space.hit, height: Space.hit, child: Center(child: LucideIcon('ChevronDown', size: IconSize.back, color: NightColors.ink, stroke: IconSize.nightStroke)))),
            ),
          ),
        ),
      );

  /// 표지 · 제목 · 저자: 어디를 눌러도 책 바꾸기(2026-12-16 사용자 '책 선택하면 책 바꿀 수 있게')
  Widget _book(MyBook? b, String title, String author, double w, double h, TextStyle titleStyle, TextStyle authorStyle, double textW) => Semantics(
        container: true,
        button: true,
        label: b == null ? '책 고르기, 지금은 책 없이 읽기' : '책 바꾸기, $title',
        onTap: _pickBook,
        excludeSemantics: true,
        child: Pressable(
          onPress: _pickBook,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: w,
              height: h,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(Shape.cover), boxShadow: const [
                BoxShadow(color: NightColors.lift, offset: Offset(0, 10), blurRadius: 28, spreadRadius: -2),
                BoxShadow(color: NightColors.shade, offset: Offset(0, 2), blurRadius: 6),
              ]),
              child: FittedBox(
                fit: BoxFit.cover,
                child: _cover != null
                    ? ClipRRect(borderRadius: BorderRadius.circular(Shape.cover), child: RawImage(image: _cover, width: w, height: h, fit: BoxFit.cover, filterQuality: FilterQuality.medium))
                    : b == null
                        ? NoBookCover(width: w)
                        : RealCover(title: title, color: (b.bindingId == null ? null : lib.bindings[b.bindingId]?.spineColor) ?? RealCover.placeholder, width: w),
              ),
            ),
            const SizedBox(height: Space.l),
            SizedBox(width: textW, child: WordText(title, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: titleStyle)),
            if (author.isNotEmpty) SizedBox(width: textW, child: Text(author, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: authorStyle)),
          ]),
        ),
      );

  /// 읽은 시간. 폭을 넘는 것은 아주 큰 글씨뿐: 그때만 줄인다
  Widget _time(TextStyle style, double h) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.page),
        child: ElapsedTicker(
          running: _appActive && _reading.running,
          builder: (live) => SizedBox(height: h, child: FittedBox(fit: BoxFit.scaleDown, child: Text(clockFull(_reading.active == null ? _elapsed : live), maxLines: 1, style: style))),
        ),
      );

  Widget _icon(String name, String label, VoidCallback onPress) => Semantics(
        container: true,
        button: true,
        label: label,
        onTap: onPress,
        excludeSemantics: true,
        child: Pressable(onPress: onPress, child: SizedBox(width: Space.hit, height: Space.hit, child: Center(child: LucideIcon(name, size: IconSize.night, color: NightColors.ink, stroke: IconSize.nightStroke)))),
      );
}

/// 가운데 흰 단추: 독서 끝내기(■, 2026-12-17: ❚❚는 작은 타이머 · 알림에서 일시정지라 헷갈렸다) · 이어 읽기(▶). 그림 색은 배경의 어두운 색. 누르는 동안 조금 작아진다
class _Round extends StatefulWidget {
  const _Round({required this.playing, required this.color, required this.label, required this.onPress});
  final bool playing;
  final Color color;
  final String label;
  final VoidCallback onPress;

  @override
  State<_Round> createState() => _RoundState();
}

class _RoundState extends State<_Round> {
  bool _down = false;

  @override
  Widget build(BuildContext context) => Semantics(
        container: true,
        button: true,
        label: widget.label,
        onTap: widget.onPress,
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _down = true),
          onTapCancel: () => setState(() => _down = false),
          onTapUp: (_) => setState(() => _down = false),
          onTap: widget.onPress,
          child: Transform.scale(
            scale: _down ? 0.96 : 1,
            child: Container(
              width: ControlSize.timerPlay,
              height: ControlSize.timerPlay,
              decoration: const BoxDecoration(shape: BoxShape.circle, color: NightColors.ink),
              child: Center(child: widget.playing ? StopIcon(size: 19, color: widget.color) : PlayIcon(size: 24, color: widget.color)),
            ),
          ),
        ),
      );
}

/// 배경 점 셋(표시만). 넘기는 손가락을 따라 커지고 작아진다. 화면 읽기는 위아래 조절로 넘긴다
class _Dots extends StatelessWidget {
  const _Dots({required this.pager, required this.index, required this.label, required this.onStep});
  final PageController pager;
  final int index;
  final String label;
  final ValueChanged<int> onStep;

  static const _big = 8.0, _small = 6.0, _step = 12.5;
  static const height = _big;

  @override
  Widget build(BuildContext context) => Semantics(
        container: true,
        label: label,
        hint: '옆으로 밀어 배경과 소리를 바꿔요',
        onIncrease: () => onStep(1),
        onDecrease: () => onStep(-1),
        child: AnimatedBuilder(
          animation: pager,
          builder: (_, _) {
            final at = pager.hasClients && pager.position.haveDimensions ? pager.page ?? index.toDouble() : index.toDouble();
            return Row(mainAxisSize: MainAxisSize.min, children: [
              for (var i = 0; i < timerPages.length; i++)
                SizedBox(
                  width: _step,
                  height: height,
                  child: Center(child: _dot((1 - (at - i).abs()).clamp(0.0, 1.0))),
                ),
            ]);
          },
        ),
      );

  Widget _dot(double t) => Container(
        width: _small + (_big - _small) * t,
        height: _small + (_big - _small) * t,
        decoration: BoxDecoration(shape: BoxShape.circle, color: Color.lerp(NightColors.dot, NightColors.ink, t)),
      );
}

/// 위에 얹은 것이 눌러도 그 아래까지 손가락이 닿게 한다: 단추는 그대로 눌리고, 옆으로 미는 것은 아래 배경 넘기기가 받는다
class PassThrough extends SingleChildRenderObjectWidget {
  const PassThrough({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPassThrough();
}

class _RenderPassThrough extends RenderProxyBox {
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    super.hitTest(result, position: position);
    return false;
  }
}

/// 재는 동안 1초마다 builder만 다시 그린다(지금까지 잰 시간을 넘긴다). 읽기 장면 시간 · 읽기 탭 · 작은 타이머가 같이 쓴다
/// (같은 1초 타이머가 세 벌 있었다, 2026-11-19). 다시 그릴 범위만 감싼다
class ElapsedTicker extends StatefulWidget {
  const ElapsedTicker({super.key, required this.running, required this.builder});
  final bool running;
  final Widget Function(num ms) builder;

  @override
  State<ElapsedTicker> createState() => _ElapsedTickerState();
}

class _ElapsedTickerState extends State<ElapsedTicker> {
  Timer? _t;

  void _sync() {
    if (widget.running) {
      _t ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _t?.cancel();
      _t = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(ElapsedTicker old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(ReadingStore.instance.elapsed);
}
