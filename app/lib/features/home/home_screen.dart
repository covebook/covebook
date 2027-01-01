// 홈 화면(책장 탭): 서재를 읽어 줄마다 굽고(담아 둔 그림이 있으면 그대로) 실제 책장을 그린다. 지금 앱 features/home/HomeScreen을 옮기는 중.
// 머리줄·하단바 덮개·책장 그림까지. 측정: 켤 때마다 logcat에 [flbake] 줄마다·[fltotal] 합, 제목을 길게 누르면 다시 굽는다
// 2026-11-24 사용자 시안: 머리 '+'는 책장에 꽂기 시트(place_sheet.dart, 표지를 끌어 원하는 자리에 꽂는다. 책 추가 화면은 시트의 '새 책 찾기'),
// 책을 끄는 동안 아래 흰 X(빼기 자리, RemoveZone)에 놓으면 책장에서 뺀다.
// 2026-11-27 사용자 첫 책 꽂기 안내: 빈 책장이면 하단 탭 위에 '첫 책 꽂기'(책 고르기 · 검색 → 책을 들고 돌아와 꽂기 시트, 그 표지만 밝게 first_book_coach.dart).
// 첫 책이 놓이면 꾸미기 → 첫 갈피 → 책 빼기 차례로 잇고, 다 하면 적어 둔다(store/onboarding_store.dart)
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, Ticker;
import 'package:flutter/foundation.dart' show listEquals, setEquals, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction, OrdinalSortKey, SemanticsService;

import '../../app/idle_bars.dart';
import '../../services/qa_probe.dart';
import '../../services/cover_colors.dart';
import '../../ui/alert.dart' show appAlert;
import '../../ui/feedback.dart' show errorText, showToast, toastShowing;
import '../../ui/kit.dart' show Btn, Pressable, Shape, Space, contentMax, ToastAvoid;
import 'locked_rows.dart';
import '../../store/entitlement_store.dart';
import '../iap/plan_screen.dart' show PlusUnlock;
import '../iap/notices_screen.dart' show openNotices, unreadAlerts, unreadAlertsChanged;
import '../iap/store_screen.dart' show openStore;
import '../book/place_books.dart' show enforceShelfLimit;
import 'shelf_access.dart' show showShelfAccess;
import 'lock_icon.dart';
import 'book_sheet.dart';
import '../settings/settings_screen.dart' show openProfile;
import 'decorate_panel.dart';
import 'place_sheet.dart';
import 'year_pager.dart';
import 'year_shelf.dart' show YearHeader;
import '../../domain/clear_view.dart';
import '../../domain/bookcase.dart';
import '../../store/adopt_prefs.dart' show lookArrived;
import '../../store/bookcase_store.dart';
import '../../app/app_shell.dart' show tabBarHidden;
import '../../app/app_nav.dart' show AppNav, AppTab;
import '../../app/startup.dart' show shelfReady, startStep;
import '../../domain/geometry.dart' show maxFrontSpin, maxSpin;
import '../../domain/layout.dart' show ShelfLayout, placementOf, shelfItems, sortedShelves;
import '../../domain/book3_physics.dart' show fromPlaced;
import '../../domain/cover_url.dart' show needsSpineRatio;
import '../../domain/geometry.dart' show bookThickness, duPerMm, shelfDims, shelfUsableWidth;
import '../../domain/layout_engine.dart';
import '../../domain/types.dart' show Book, Pose, tiltToward;
import '../../domain/shelf_scene.dart' show computeShelf, resolveLeans;
import '../../domain/vec3.dart' show C3, Vec3;
import '../../domain/book3.dart' show Book3, corners, toWorld;
import '../../domain/front_pose.dart' show FrontState;
import '../../domain/placed.dart' show jsRound;
import '../../store/mini_timer_store.dart' show MiniTimerPlace;
import '../../store/placement_store.dart';

import '../../domain/camera.dart';
import '../../domain/place_books.dart';
import '../../domain/shelf_row.dart';
import '../../services/cover_cache.dart';
import '../../store/files.dart' show imageDir;
import '../../store/library_store.dart';
import '../../store/library_model.dart';
import '../../domain/library.dart' as dl show Library;
import '../../store/first_shelf.dart';
import '../../ui/artwork_images.dart' show loadArtworkImages;
import '../../ui/bake.dart';
import '../../ui/bake_cache.dart';
import '../../ui/book_key.dart';
import '../../ui/cover_photo.dart';
import '../../scene_config/spine_look.dart';
import '../../scene_config/skin.dart' show SkinChoice, setSkin, skinChoice;
import '../../store/year_edit.dart';
import '../../store/skin_store.dart' show keepFree, saveSkin, shownSkin, skinLocked, syncSkinEntitlement, wantedSkin;
import '../../services/shelf_widget.dart';
import '../../ui/widget_row_art.dart' show RowSource, iosWidgetShape, shootWidgetRow;
import 'row_tween.dart';
import '../../store/settings_store.dart' show SettingsStore;
import '../../services/error_log.dart' show ErrorLog;
import '../../services/sync.dart' show SyncService;
import '../../ui/glyph_metrics.dart';
import '../../ui/metrics.dart';
import '../../ui/outline.dart';
import '../../ui/plane_key.dart';
import '../../ui/ribbons.dart';
import '../../ui/row_bake.dart';
import '../../ui/scene.dart';
import '../../ui/tap_settle.dart';
import '../../ui/theme.dart';
import '../../ui/a11y_text.dart';
import '../book/add_book_screen.dart' show openAddBook;
import '../book/binding_screen.dart' show openBindingEditor;
import '../book/place_books.dart' show keptNote, keptTitle, placeInYear, placeWithChoice;
import '../bookmark/book_picker.dart' show pickBook;
import '../../store/onboarding_store.dart';
import '../../store/reading_store.dart' show ReadingStore;
import '../../store/mini_timer_store.dart' show miniTimerSpace;
import 'first_book_coach.dart';
import 'first_mark_sheet.dart';
import '../../ui/book_cover.dart' show bookTitle;
import '../bookmark/new_bookmark_screen.dart' show openNewBookmark;

/// 앱이 깨어난 때(main이 채운다). 켜고 책장이 다 될 때까지를 잰다
DateTime bootAt = DateTime.now();

class RowRun {
  RowRun(this.items, this.w, this.h, this.gridMs, this.bakeMs);
  final int items;
  final int w;
  final int h;
  final int gridMs;
  final int bakeMs;
  int get total => gridMs + bakeMs;
}

class Run {
  Run(this.rows, this.loadMs, this.sinceBoot);
  final List<RowRun> rows;
  final int loadMs;
  final int sinceBoot;
  int get bakeTotal => rows.fold(0, (t, r) => t + r.total);
  int get gridTotal => rows.fold(0, (t, r) => t + r.gridMs);
}

/// 창빛 그림자 그림의 배율(설계 단위 → 그림 칸). 지금 앱은 화면 배율을 쓴다

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin, WidgetsBindingObserver {
  final _scroll = ScrollController();

  // ---------- 지난 연도 책장(지금 앱 YearPager) ----------
  final _pagerKey = GlobalKey<YearPagerState>();
  List<Bookcase> _bookcases = BookcaseStore.instance.bookcases;
  bool _pinching = false;
  void _bookcasesChanged() {
    if (!mounted) return;
    setState(() => _bookcases = BookcaseStore.instance.bookcases);
    if (showYearOnShelf.value != null) WidgetsBinding.instance.addPostFrameCallback((_) => _showYear());
    // 지난해 책장을 남긴 뒤에야 올해 쓸 수 있는 칸으로 맞춘다(place_books enforceShelfLimit)
    if (iapOn) enforceShelfLimit().catchError((Object _) => 0);
  }

  // 지난해 책장을 열거나 닫는 잠깐은 뒤로를 삼킨다(쪽이 넘어가면 다른 책장을 고치게 된다)
  bool _shelfBack() => _yearEdit != null || _liveYear != null || (_pagerKey.currentState?.back() ?? false);

  // ---------- 지난해 책장 고치기(1월 1일 ~ 7일, 2026-12-17 사용자) ----------
  /// 고치는 중인 지난해 책장: 같은 꾸미기 · 꽂기를 그해 책장에 건다(store/year_edit). 없으면 지금 책장
  ({int year, PlacementStore store, ScrollController scroll, double back, bool place})? _yearEdit;

  /// 지금 편집 · 그리기가 보는 배치
  PlacementStore get _placement => _yearEdit?.store ?? PlacementStore.instance;

  /// 지금 구워 둔 줄이 어느 해 책장인지(null이면 지금 책장). 그해 쪽에 이 책장을 얹어 고친다
  int? _liveYear;
  Timer? _yearTimer;

  /// 지난해 책장 쪽의 '꾸미기' · '책장에 꽂기': 그해 책장을 읽어 구운 뒤(_runOnce) 그 자리에서 연다. scroll은 그 쪽의 세로 밀기
  Future<void> _editYear(Bookcase c, ScrollController scroll, {bool place = false}) async {
    if (_yearEdit != null || _decorating || _placeOpen || !bookcaseEditable(c.year, DateTime.now())) return;
    final store = yearPlacement(c.year);
    try {
      await store.ensure();
    } catch (e) {
      if (mounted) appAlert(context, '책장을 열지 못했어요', errorText(e));
      return;
    }
    if (!mounted || _yearEdit != null) return;
    setState(() => _yearEdit = (year: c.year, store: store, scroll: scroll, back: _scroll.hasClients ? _scroll.offset : 0, place: place));
    _refresh();
  }

  /// 그해 책장을 다 구웠다: 보던 자리 그대로 꾸미기나 꽂기 시트를 연다
  void _yearReady() {
    final e = _yearEdit;
    if (!mounted || e == null) return;
    if (_scroll.hasClients && e.scroll.hasClients) _scroll.jumpTo(e.scroll.offset.clamp(0.0, _scroll.position.maxScrollExtent));
    e.place ? _openPlace() : _enterDecorate();
  }

  /// 고치기를 마쳤다: 고친 것이 있으면 그해 쪽이 새 모습을 구울 때까지(_yearBaked) 지금 그림을 두었다가, 지금 책장으로 돌아간다
  void _leaveYear() {
    final e = _yearEdit;
    if (e == null) return;
    if (_scroll.hasClients && e.scroll.hasClients) e.scroll.jumpTo(_scroll.offset.clamp(0.0, e.scroll.position.maxScrollExtent));
    if (e.store.editMark == 0) return _backToNow();
    _yearTimer?.cancel();
    _yearTimer = Timer(const Duration(seconds: 5), _backToNow);
  }

  /// 지금 책장으로 돌아왔다: 고치기 전에 보던 세로 자리로
  void _yearClosed() {
    if (mounted && _scroll.hasClients) _scroll.jumpTo(_yearBack.clamp(0.0, _scroll.position.maxScrollExtent));
  }

  void _yearBaked(Bookcase c) {
    final e = _yearEdit;
    if (e == null || _decorating || _placeOpen || c.year != e.year || BookcaseStore.instance.of(c.year)?.updatedAt != c.updatedAt) return;
    _backToNow();
  }

  void _backToNow() {
    _yearTimer?.cancel();
    _yearTimer = null;
    if (!mounted || _yearEdit == null || _decorating || _placeOpen) return;
    _yearBack = _yearEdit!.back;
    setState(() => _yearEdit = null);
    _refresh();
  }

  /// 지난해 책장을 고치기 전에 지금 책장에서 보던 세로 자리
  double _yearBack = 0;

  /// 새해 안내의 '2026년 책장으로 가기': 모아 보기로 줄여 어느 쪽에 있는지 보이며 그해 책장으로 옮겨 간다
  void _showYear() {
    final year = showYearOnShelf.value;
    if (year == null || !mounted) return;
    final pager = _pagerKey.currentState;
    final at = _bookcases.indexWhere((c) => c.year == year);
    if (pager == null || at < 0 || _decorating || _placeOpen || _drag != null || _yearEdit != null) return; // 책장이 다 그려지면 다시(_bookcasesChanged · _runOnce)
    showYearOnShelf.value = null;
    pager.travelTo(_bookcases.length - at).then((arrived) {
      if (!arrived || !mounted) return;
      showToast(context, bookcaseEditable(year, DateTime.now()) ? '1월 $bookcaseEditDays일까지 고칠 수 있어요. 왼쪽으로 밀면 올해 책장이에요.' : '왼쪽으로 밀면 올해 책장이에요.');
    });
  }

  /// 새 폰 · 다시 로그인: 서버의 서재를 처음 받는 중인지
  bool _firstPull = SyncService.instance.firstPull;
  void _syncChanged() {
    if (!mounted || _firstPull == SyncService.instance.firstPull) return;
    setState(() => _firstPull = SyncService.instance.firstPull);
    if (!_firstPull) _refresh(); // 다 받았다: 첫 안내를 할지 이제 정한다
  }

  // ---------- 누르기·꾸미기(책장 편집) ----------
  /// 마지막으로 그린 책장 기하(누른 책 찾기용): 줄 자리·화면 배율·머리글 아래 끝·잠긴 칸 시작
  ({ShelfMetrics m, List<RowGeom> geo, double contentTop, int lockedFrom})? _geom;
  bool _decorating = false;

  /// 꾸미기 탭(2026-11-19 사용자 시안: 맨 위 '책 배치 | 선반 | 벽지', 머리줄 자리를 같은 높이로 덮어 책장이 밀리지 않는다)
  DecorateTab _decoTab = DecorateTab.books;

  /// 이번 꾸미기의 되돌리기 차례: 배치 편집(_placeUndo 표시, 되돌리기는 PlacementStore가) · 바꾸기 전 스킨 · 바꾸기 전 책 옆면(책과 모양)
  final List<Object> _decoUndo = [];
  static const _placeUndo = 'place';

  /// 이번 꾸미기에서 스킨·책 옆면을 바꿨다: 마칠 때 빛을 새로 굽는다(고르는 동안은 그리는 값만 바꿔 바로 보인다)
  bool _skinChanged = false;

  /// 구독 모양 미리 보기 중인지와 미리 보기 전의 모양. 미리 보기는 저장하지 않고, 꾸미기를 마치면 전 모양으로 돌아간다
  SkinChoice? _skinBeforePreview;
  bool get _skinPreview => _skinBeforePreview != null;
  String? _editId;
  String? _editMsg;
  ({
    String title,
    Pose pose,
    int lean,
    ({bool left, bool right}) canLean,
    double? leanDeg,
    double? frontPitch,
    double spin,
    double spinMax,
    ({double lo, double hi})? spinRange,
    double turn,
    ({double lo, double hi})? turnRange,
    ({double lo, double hi, double z, double back}) depth,
  })? _panel;

  /// 정보 시트를 연 책(시트가 열린 동안 윤곽 빛)
  String? _popId;

  /// 보여 달라는 책(막 넣은 책은 책장을 새로 굽는 동안 아직 줄에 없다: 굽기가 끝난 뒤 다시 찾는다)
  String? _pendingFocus;

  void _focusBook() {
    final id = focusBookOnShelf.value;
    if (id == null) return;
    focusBookOnShelf.value = null;
    _pendingFocus = id;
    // '책장에 꽂기'에서 새 책을 찾아 넣고 '책장에서 보기'로 왔으면 시트를 닫는다(책장 아래를 가린 채 남았다, 2026-12-17 QA)
    if (_placeOpen && !Onboarding.instance.active) _closePlace();
    _tryFocus();
  }

  /// 그 책이 있는 줄이 화면 가운데쯤 오게 넘기고 2.5초 윤곽을 빛낸다(2026-11-15 QA: 책을 넣고 '책장에서 보기'를 눌러도 맨 위에 머물렀다)
  void _tryFocus() {
    final id = _pendingFocus, g = _geom, c = _case;
    if (id == null || g == null || c == null) return;
    // 지난해 책장을 고치던 중이면 지금 책장을 다시 구운 뒤에(_runOnce 끝에서 다시 부른다)
    if (_yearEdit != null || _liveYear != null) return;
    // 지난 책장을 보고 있었으면 지금 책장으로
    _pagerKey.currentState?.goTo(0);
    final i = [for (var k = 0; k < c.rows.length; k++) if (c.rows[k].books.any((b) => b.id == id)) k].firstOrNull;
    if (i == null || i >= g.geo.length) {
      // 굽는 중이거나 다시 구울 차례면 끝난 뒤 다시 찾는다(_run 끝). 아니면 책장에 없는 책이다
      if (!_busy && !_again && !_rebuild) _pendingFocus = null;
      return;
    }
    _pendingFocus = null;
    if (_scroll.hasClients) {
      final r = g.geo[i];
      final p = _scroll.position;
      final target = (g.contentTop + r.top + r.height / 2 - p.viewportDimension / 2).clamp(0.0, p.maxScrollExtent);
      _scroll.animateTo(target, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
    }
    setState(() => _popId = id);
    Future<void>.delayed(const Duration(milliseconds: 2500), () {
      if (mounted && _popId == id) setState(() => _popId = null);
    });
  }

  final _decoPanelKey = GlobalKey();

  /// 꾸미기에서 고른 책이 아래 조작부나 위 줄에 가리면 보이게 책장을 민다(셋째 선반 책을 고르면 조작부 뒤에 숨은 채 고치게 됐다, 2026-12-17 QA)
  void _revealEdit() => WidgetsBinding.instance.addPostFrameCallback((_) {
        final panel = _decoPanelKey.currentContext?.findRenderObject() as RenderBox?;
        if (!mounted || !_decorating || _drag != null || panel == null || !panel.hasSize || !_scroll.hasClients) return;
        final r = _outlineOf(_editId)?.getBounds();
        if (r == null) return;
        final p = _scroll.position, off = p.pixels;
        final top = MediaQuery.paddingOf(context).top + homeHeaderHeight + Space.s;
        final bottom = p.viewportDimension - panel.size.height - Space.l;
        var to = off;
        if (r.bottom - to > bottom) to = r.bottom - bottom;
        if (r.top - to < top) to = r.top - top;
        to = to.clamp(0.0, p.maxScrollExtent);
        if ((to - off).abs() < 1) return;
        if (_reduceMotion) {
          _scroll.jumpTo(to);
        } else {
          _scroll.animateTo(to, duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
        }
      });

  /// 그린 책(잠긴 칸 빼고)마다 화면 윤곽(콘텐츠 좌표)과 가장 앞 깊이. 줄마다 그릴 때와 같은 카메라·변환.
  /// [rows]: 지금 화면에 그리는 줄(미리 보기·미끄러지는 중). 없으면 확정된 배치
  Iterable<({String id, ui.Path path, double z})> _outlines([String? only, List<RowCase>? rows]) sync* {
    final g = _geom, shown = rows ?? _case?.rows;
    if (g == null || shown == null) return;
    final cam = Cam(viewPitchMin);
    for (var i = 0; i < g.lockedFrom && i < g.geo.length && i < shown.length; i++) {
      final px = Affine(g.m.scale, g.m.originX + sideMargin * g.m.scale, g.contentTop + g.geo[i].baseline);
      for (final b in shown[i].books) {
        if (only != null && b.id != only) continue;
        yield (id: b.id, path: bookOutline(cam, px, b), z: corners(b).map((v) => v.z).reduce(math.min));
      }
    }
  }

  /// 누른 점 아래의 책: 윤곽 안에 든 것 중 가장 앞(깊이 작은) 책
  String? _hitBook(Offset p) {
    String? best;
    var bestZ = double.infinity;
    for (final o in _outlines()) {
      if (o.z < bestZ && o.path.contains(p)) {
        bestZ = o.z;
        best = o.id;
      }
    }
    return best;
  }

  ui.Path? _outlineOf(String? id, [List<RowCase>? rows]) => id == null ? null : _outlines(id, rows).firstOrNull?.path;

  Future<void> _onTap(Offset p) async {
    // 끄는 중에 다른 손가락으로 책장을 누른 것은 듣지 않는다
    if (_drag != null) return;
    // 꾸미는 중 책을 잡았던 손가락: 고르기·놓기는 잡기가 이미 했다
    if (_eatTap) {
      _eatTap = false;
      return;
    }
    await _tapBook(_hitBook(p));
  }

  // ---------- 꾸미는 중 닿자마자 잡기(2026-11-18 사용자: 꾹 누르지 않아도 책에 닿아 끌면 바로 옮기기) ----------
  /// 책에 닿은 손가락(잡은 자리·책). 잡는 동안 스크롤을 끈다(physics)
  ({int pointer, Offset down, String id})? _grab;

  /// 이 손가락의 누르기(TapGestureRecognizer)는 버린다
  bool _eatTap = false;

  /// 꾹 눌러 시작한 끌기(꾸미기 밖에서 책을 꾹 눌러 꾸미기를 시작할 때)
  bool _lpDrag = false;

  /// 이만큼 움직이면 옮기기 시작(스크롤을 꺼 두어 누르기 판정 거리 18보다 작게 잡는다)
  static const _grabSlop = 6.0;

  void _grabDown(PointerDownEvent e) {
    _eatTap = false;
    // 선반·벽지 탭에서는 책을 잡지 않는다(어디를 밀어도 스크롤, 책을 누르면 책 배치 탭으로)
    if (!_decorating || _decoTab != DecorateTab.books || _grab != null || _drag != null || _head != null || _pinching) return;
    final id = _hitBook(e.localPosition);
    if (id == null) return;
    setState(() => _grab = (pointer: e.pointer, down: e.localPosition, id: id));
  }

  void _grabMove(PointerMoveEvent e) {
    final g = _grab;
    if (g == null || e.pointer != g.pointer || _lpDrag) return;
    if (_drag == null) {
      if ((e.localPosition - g.down).distance < _grabSlop) return;
      _beginDrag(g.down);
      if (_drag == null) return;
      _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _autoScrollTick());
    }
    _dragGlobal = e.position;
    // 손가락 자리는 늘 화면 좌표에서 다시 센다: 이 이벤트의 localPosition은 닿은 순간의 스크롤로 잰 값이라, 가장자리에서 책장이 저절로 밀린 뒤에는
    // 밀린 만큼 엉뚱한 자리로 튀었다(2026-12-17 QA)
    _moveDrag(_contentAt(e.position) ?? e.localPosition);
  }

  void _grabUp(PointerUpEvent e) {
    final g = _grab;
    if (g == null || e.pointer != g.pointer) return;
    setState(() => _grab = null);
    _eatTap = true;
    if (_lpDrag) return;
    if (_drag != null) {
      _endDrag();
    } else {
      _tapBook(g.id);
    }
  }

  void _grabCancel(PointerCancelEvent e) {
    final g = _grab;
    if (g == null || e.pointer != g.pointer) return;
    setState(() => _grab = null);
    if (!_lpDrag && _drag != null) _cancelDrag();
  }

  /// 끌던 것을 그만두고(책은 제자리로) 닿아 있는 손가락도 놓는다: 손가락이 아직 닿아 있어도 다시 움직인다고 새로 끌지 않는다.
  /// 꾸미기 마치기 · 되돌리기 · 탭 바꾸기 · 뒤로처럼 끄는 중에 다른 손가락으로 누른 것이 이것부터 부른다. 끌던 것이 있었으면 true
  /// (2026-12-17 QA 민혁: 끄는 중 완료를 누르면 남은 손가락이 다시 꾸미기로 들어갔다)
  bool _dropHold() {
    if (_grab != null) setState(() => _grab = null);
    _lpDrag = false;
    if (_drag == null) return false;
    _cancelDrag();
    return true;
  }

  /// 든 책을 뺀 배치(시트에서 든 책은 책장에 없으니 서랍에서만 뺀다)
  ShelfLayout _without(ShelfLayout l, String id, String fromShelf) =>
      fromShelf.isEmpty ? ShelfLayout(l.shelves, l.placements, [for (final x in l.drawer) if (x != id) x]) : detach(l, id, _placement.books);

  /// 끄는 동안 책장이 바뀌었으면(표지를 새로 받음 · 다른 기기에서 받은 책장 · 토스트 되돌리기) 바뀐 책장에서 다시 잰다.
  /// 든 책의 자리가 달라졌으면 끌기를 그만둔다. 계속 끌 수 있으면 true
  bool _rebaseDrag() {
    final d = _drag, s = _placement, l = s.layout;
    if (d == null) return false;
    if (identical(l, d.base)) return true;
    if (l == null || !s.books.containsKey(d.id) || !stillHeld(d.base, l, d.id, d.shelfId)) {
      _dropHold();
      return false;
    }
    _drag = (id: d.id, shelfId: d.shelfId, start: d.start, centerDU: d.centerDU, widthDU: d.widthDU, path: d.path, detached: _without(l, d.id, d.shelfId), base: l);
    _dragTarget = null;
    _dropCache.clear();
    _rowCache.clear();
    return true;
  }

  /// 끌기 그만(제자리로)
  void _cancelDrag() {
    _stopAutoScroll();
    _stats?.cancel();
    _stats = null;
    setState(() => _drag = null);
    _dropDragSprite();
    _dragTarget = null;
    _clearPreview();
  }

  /// 책 누르기(화면 읽기의 책 칸도 같다): 꾸미는 중이면 고르기, 아니면 책 정보 시트
  Future<void> _tapBook(String? id) async {
    if (_decorating) {
      // 선반·벽지 탭에서 책을 누르면 책 배치 탭으로(빈 곳을 누르면 그 탭 그대로)
      if (id == null && _decoTab != DecorateTab.books) return;
      setState(() {
        _drag = null;
        _decoTab = DecorateTab.books;
        _editId = id;
        _editMsg = null;
      });
      _computePanel();
      _revealEdit();
      return;
    }
    if (id == null) return;
    setState(() => _popId = id);
    await showBookSheet(context, id);
    if (mounted) setState(() => _popId = null);
  }

  /// 책장 책마다 화면 읽기 칸(책장은 그림이라 책이 화면 구조에 잡히지 않았다, 2026-11-15 QA): 윤곽 상자 자리에 제목·저자.
  /// 책장 그림·자리가 그대로면 지난번 것을 쓴다
  /// 화면 읽기 차례는 위 선반부터, 한 선반 안에서는 왼쪽 책부터(2026-11-16 QA 영숙 F11: 오른쪽 책을 먼저 읽었다)
  ({Object key, List<({String id, Rect rect, String label})> list})? _semCache;

  /// 꾸미는 중 책 칸의 읽기 동작: 같은 선반에서 왼쪽·오른쪽으로 한 칸(끌기를 못 하는 화면 읽기 사용자도 순서를 바꾼다, 2026-11-16 QA 영숙 F8).
  /// 조작부의 '순서' 줄은 뺐다(2026-11-18 사용자): 옮긴 뒤 새 자리를 소리로 알린다
  static const _moveLeft = CustomSemanticsAction(label: '왼쪽으로 한 칸 옮기기');
  static const _moveRight = CustomSemanticsAction(label: '오른쪽으로 한 칸 옮기기');

  Future<void> _moveByA11y(String id, int d) async {
    final s = _placement, l = s.layout;
    if (l == null) return;
    if (_editId != id) setState(() => _editId = id);
    final r = moveBy(l, s.books, id, d);
    final view = View.of(context);
    final ok = r.ok && await _apply(r, hold: id);
    if (!mounted) return;
    final now = _placement.layout;
    final p = now == null ? null : placementOf(now, id);
    var text = d < 0 ? '더 왼쪽으로 옮길 수 없어요' : '더 오른쪽으로 옮길 수 없어요';
    if (ok && now != null && p != null) {
      final at = shelfItems(now, p.shelfId).indexWhere((it) => it.bookIds.contains(id));
      final shelfNo = sortedShelves(now).indexWhere((x) => x.id == p.shelfId) + 1;
      text = '$shelfNo번째 선반, 왼쪽에서 ${at + 1}번째';
    }
    SemanticsService.sendAnnouncement(view, text, TextDirection.ltr);
  }

  List<({String id, Rect rect, String label})> _bookSemantics() {
    final g = _geom, c = _case;
    if (g == null || c == null) return const [];
    final key = (c, _libBooks, g.contentTop, g.m.scale, g.m.originX, g.geo.length, g.lockedFrom);
    final hit = _semCache;
    if (hit != null && hit.key == key) return hit.list;
    final byId = {for (final b in _libBooks) b.id: b};
    final rowOf = {for (var i = 0; i < c.rows.length; i++) for (final b in c.rows[i].books) b.id: i};
    final list = [
      for (final o in _outlines())
        if (byId[o.id] case final b?) (id: o.id, rect: o.path.getBounds(), label: a11yLabel([b.title, ?b.author].join(', '))),
    ]..sort((a, b) {
        final r = (rowOf[a.id] ?? 0).compareTo(rowOf[b.id] ?? 0);
        return r != 0 ? r : a.rect.center.dx.compareTo(b.rect.center.dx);
      });
    _semCache = (key: key, list: list);
    return list;
  }

  /// 아래를 비워도 되나(IdleBars): 책장 탭 첫 화면에서 책장이 다 그려졌고 꾸미기 · 시트 · 끌기 · 모아 보기가 아닐 때.
  /// 화면 읽기를 켠 사람에게는 비우지 않는다(탭으로 갈 길이 사라진다)
  bool _canIdle() {
    if (!mounted) return false;
    final place = MiniTimerPlace.instance;
    return _atlases.isNotEmpty &&
        !_decorating &&
        !_placeOpen &&
        // 첫 책 꽂기 단추가 하단 탭 바로 위에 있는 동안은 내리지 않는다
        !(Onboarding.instance.active && _shelfEmpty) &&
        _drag == null &&
        _grab == null &&
        !_pinching &&
        !tabBarHidden.value &&
        place.route == '/' &&
        place.tab == '/' &&
        !place.modal &&
        !MediaQuery.accessibleNavigationOf(context);
  }

  Future<void> _enterDecorate([String? id]) async {
    await _placement.ensure();
    if (!mounted) return;
    setState(() {
      _startDecorate();
      _editId = id;
      _editMsg = null;
    });
    TapSettle.changed();
    tabBarHidden.value = true;
    MiniTimerPlace.instance.setHidden(true);
    _computePanel();
    _revealEdit();
  }

  // ---------- 책장에 꽂기 시트(머리 '+', 2026-11-24 사용자 시안) ----------
  /// 열려 있는지. 열린 동안 하단 탭 · 작은 타이머는 숨긴다(꾸미기와 같다)
  bool _placeOpen = false;

  /// 시트에서 든 책을 끄는 중(그동안 시트는 숨는다)
  bool get _sheetDrag => _drag != null && _drag!.shelfId.isEmpty;

  /// 시트에서 든 책: 손가락이 가장자리 밖으로 한 번 나가야 가장자리 자동 스크롤을 한다
  bool _scrollArmed = false;

  /// 이번에 시트를 연 동안 꽂은 책(꽂은 차례): 시트 맨 오른쪽 끝으로 간다
  final List<String> _placedNow = [];

  Future<void> _openPlace() async {
    await _placement.ensure();
    if (!mounted || _decorating) return;
    _placedNow.clear();
    setState(() {
      _takeOn = false;
      _placeOpen = true;
    });
    TapSettle.changed();
    tabBarHidden.value = true;
    MiniTimerPlace.instance.setHidden(true);
  }

  void _closePlace() {
    if (!_placeOpen) return;
    if (_sheetDrag) _cancelDrag();
    // 시트를 닫으면(손잡이 · 아래로 밀기 · 뒤로) 첫 책 안내도 걷는다. 책장이 아직 비었으면 '첫 책 꽂기'로 다시 한다
    _stopCoach();
    setState(() => _placeOpen = false);
    TapSettle.changed();
    if (!_decorating) {
      // 꽂지 않고 닫으면 시작 겹으로 돌아간다: 하단 탭이 한 번 번쩍이지 않게 숨긴 채 둔다
      _startBars = _startOn;
      tabBarHidden.value = _startBars;
      MiniTimerPlace.instance.setHidden(_startBars);
      IdleBars.instance.poke();
      _leaveYear();
      if (Onboarding.instance.nextBook != null) _offerNextSoon();
    }
  }

  /// 시트에 보일 책: 책장에 놓을 수 있는 내 책(숨긴 책 · 예시 책 빼고). 첫 책 안내로 들고 온 책이 맨 앞
  List<PlaceItem> _placeItems() {
    final s = _placement, l = s.layout, lib = LibraryModel.instance.lib;
    final ids = [for (final id in s.books.keys) if (lib.books[id] case final b? when b.hiddenAt == null) id];
    return placeItems(lib, ids, (id) => l != null && placementOf(l, id) != null, placedNow: _placedNow, lead: _coachId);
  }

  /// 시트 표지를 한 번 눌렀다: 자동 자리에 꽂는다(책 추가의 '책장에 진열'과 같은 규칙, 자리가 모자라면 선반 열기 · 보관을 묻는다)
  bool _placing = false;
  Future<void> _tapPlace(String id) async {
    if (_placing || _drag != null) return;
    _placing = true;
    final onb = Onboarding.instance.active;
    try {
      if (_yearEdit case final e?) {
        // 지난해 책장: 자리가 없으면 그해에 산 칸까지 선반을 열 수 있다
        final ok = await placeInYear(context, e.store, e.year, id);
        if (!mounted || ok == null) return;
        if (!ok) {
          appAlert(context, '빈 자리가 없어요', '${e.year}년 책장이 꽉 찼어요. 다른 책을 빼거나 옮긴 뒤 다시 꽂아 주세요.');
          return;
        }
      } else {
        final r = await placeWithChoice(context, [id]);
        if (!mounted) return;
        if (r.placed == 0) {
          // 쓸 수 있는 칸이 다 차 보관했다(고른 것이 아니라 알린다): 책 정보의 진열처럼 까닭과 할 일을 확인창으로(2026-12-16 QA: 꽉 찬 순간 이유와 다음 행동이 없었다).
          // '보관만 하기'를 골랐거나 빈 자리가 있는데 놓지 못했으면(blocked, 꽉 찬 것이 아니다) 그대로 시트에 남는다
          if (r.full) appAlert(context, keptTitle(full: true), keptNote(full: true));
          return;
        }
      }
      // 놓은 책은 바로 보이게(끌어 놓을 때와 같다): 새로 굽기가 끝날 때까지 확정 배치로 미리 그린다
      final l = _placement.layout;
      final to = l == null ? null : placementOf(l, id)?.shelfId;
      if (l != null && to != null) _showPreview(l, {to}, key: 'placed:${DateTime.now().microsecondsSinceEpoch}', bake: false);
      if (onb) {
        _firstPlaced(id);
      } else {
        setState(() => _placedNow
          ..remove(id)
          ..add(id));
      }
    } catch (e) {
      if (mounted) appAlert(context, '책장에 꽂지 못했어요', '책은 내 책에 그대로 있어요. ${errorText(e)}');
    } finally {
      _placing = false;
    }
  }

  // ---------- 첫 책 꽂기 안내(2026-11-27 사용자) ----------
  /// 고르고 돌아온 책: 책장에 꽂기 시트에서 이 표지만 밝게 비우고 글 · 화살표로 가리킨다
  String? _coachId;

  /// 그 표지와 시트의 화면 자리: 화면을 그린 뒤 열쇠로 재고, 안내 중에는 잠깐마다 다시 잰다(시트가 자리 잡거나 옆으로 넘겨도 따라간다).
  /// 그릴 때 알리는 방식은 시트가 처음 자리 잡기 전 자리에 머물러 구멍이 표지 왼쪽으로 비켜 있었다(2026-11-27 에뮬)
  final _coachCover = ValueNotifier<Rect?>(null);
  final _coachSheet = ValueNotifier<Rect?>(null);
  final _coachCoverKey = GlobalKey(debugLabel: 'coach-cover');
  final _coachSheetKey = GlobalKey(debugLabel: 'coach-sheet');
  Timer? _coachTimer;

  Rect? _rectOf(GlobalKey k) {
    final o = k.currentContext?.findRenderObject();
    return o is RenderBox && o.attached && o.hasSize ? o.localToGlobal(Offset.zero) & o.size : null;
  }

  void _measureCoach() {
    if (!mounted || _coachId == null) {
      _coachTimer?.cancel();
      _coachTimer = null;
      return;
    }
    _coachCover.value = _rectOf(_coachCoverKey);
    _coachSheet.value = _rectOf(_coachSheetKey);
  }

  /// 첫 책 안내 겹을 걷는다(시트를 닫거나 · 꽂거나 · 꾸미기로 갈 때)
  void _stopCoach() {
    _coachId = null;
    _coachTimer?.cancel();
    _coachTimer = null;
  }

  /// 지금 책장에 꽂힌 책이 하나도 없다
  bool get _shelfEmpty {
    final l = _placement.layout;
    return l != null && l.placements.isEmpty;
  }

  /// 안내 겹을 보이나: 들고 온 책이 아직 책장에 없고 시트가 열려 있고 끄는 중이 아닐 때(끌기를 시작하면 바로 걷는다)
  bool get _coachOn {
    final id = _coachId, l = _placement.layout;
    return id != null && Onboarding.instance.active && _placeOpen && !_decorating && _drag == null && l != null && placementOf(l, id) == null;
  }

  /// 첫 안내의 시작 겹(어두운 화면 위 '첫 책 꽂기')을 보이나: 책장이 비었고 위에 시트 · 꾸미기 · 끌기가 없을 때
  bool get _startOn => Onboarding.instance.start && !_firstPull && _shelfEmpty && !_decorating && !_placeOpen && _drag == null;

  /// 시작 겹이 떠 있는 동안 하단 탭 · 작은 타이머를 숨긴다(덮개가 하단 탭은 덮지 못한다). 걷히면 되돌린다.
  /// 위젯 · 알림으로 다른 탭이 열리면 그동안은 보인다(숨은 채면 돌아올 길이 없다)
  bool _startOver = false, _startBars = false;
  void _syncStartBars(bool over) {
    _startOver = over;
    if (_startOver != _startBars) WidgetsBinding.instance.addPostFrameCallback((_) => _applyStartBars());
  }

  void _applyStartBars() {
    if (!mounted) return;
    final hide = _startOver && MiniTimerPlace.instance.tab == '/';
    if (hide == _startBars) return;
    _startBars = hide;
    if (!hide && (_decorating || _placeOpen || _takeOn)) return; // 꾸미기 · 시트가 숨긴 채 이어 쓴다
    tabBarHidden.value = hide;
    MiniTimerPlace.instance.setHidden(hide);
    if (!hide) IdleBars.instance.poke();
  }

  void _onbChanged() {
    if (!mounted) return;
    setState(() {});
    // 안내를 막 시작했으면 내려가 있던 하단 탭을 올린다('첫 책 꽂기'는 탭 바로 위, 안내 중에는 내리지 않는다)
    if (Onboarding.instance.active) IdleBars.instance.poke();
  }

  /// 책장을 새로 읽을 때마다: 처음이면 안내를 할지 정하고(책이 이미 있으면 안 한다), 안내 중 책장에 책이 생기면(다른 화면 · 동기화) 끝낸다
  void _syncOnboarding(Library lib) {
    final ob = Onboarding.instance, l = _placement.layout;
    // 서버의 서재를 받는 중이면 아직 정하지 않는다: 책이 있는 계정인데 받기 전이라 빈 책장으로 보였다(2026-12-17 QA)
    if (l == null || _firstPull) return;
    if (!ob.loaded) {
      // 첫 책 다음 차례에서 앱을 껐으면 책장이 보이고 잠깐 뒤 그 차례부터 다시 띄운다
      ob.load(anyBooks: lib.books.isNotEmpty || l.placements.isNotEmpty).then((_) {
        if (mounted && ob.nextBook != null) _offerNextSoon();
      }).ignore();
      return;
    }
    if (ob.active && l.placements.isNotEmpty) {
      // 다른 길(책 추가의 '책장에 진열' · 동기화)로 책이 생겼다: 한 권이면 그 책으로 다음 차례, 여러 권이면 끝
      ob.finish(l.placements.length == 1 ? l.placements.first.bookId : null);
      _stopCoach();
      if (ob.nextBook != null) _offerNextSoon();
    } else if (_takeOn && ob.takeBook != null && placementOf(l, ob.takeBook!) == null) {
      // 빼 볼 책을 다른 길(책 시트 · 다른 기기)로 뺐다: 안내는 끝
      _endTake();
      ob.stop();
    }
  }

  /// '첫 책 꽂기': 내 책이 비었으면 책 검색으로, 있으면 책 고르기(+ 새 책 등록)로. 고른 책을 들고 돌아와 책장에 꽂기 시트를 연다.
  /// 고르기를 닫으면 그대로(단추가 남아 다시 한다)
  Future<void> _firstBook() async {
    await LibraryModel.instance.load();
    if (!mounted) return;
    final lib = LibraryModel.instance.lib;
    String? id;
    if (!lib.books.values.any((b) => b.hiddenAt == null)) {
      id = await openAddBook(context, hold: true);
    } else {
      final r = await pickBook(context, lib, addNew: true, holdNew: true);
      id = r.picked ? r.id : null;
    }
    if (id == null || !mounted || !Onboarding.instance.active) return;
    // 책장 쪽 책 목록에 없으면(다른 화면에서 막 넣은 책) 다시 읽는다
    if (!_placement.books.containsKey(id)) await _placement.reload();
    if (!mounted) return;
    final l = _placement.layout;
    if (l != null && placementOf(l, id) != null) return;
    _coachCover.value = null;
    _coachSheet.value = null;
    _coachId = id;
    await _openPlace();
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureCoach());
    _coachTimer?.cancel();
    _coachTimer = Timer.periodic(const Duration(milliseconds: 200), (_) => _measureCoach());
  }

  /// 첫 책이 책장에 놓였다: 첫 책 차례를 끝내 적어 두고(다시 띄우지 않는다) 시트를 내리고 그 책을 보여 준다(그 줄로 넘기고 잠깐 윤곽 빛).
  /// 놓은 선반을 잠깐 그대로 보여 준 뒤 다음 차례(2026-11-27 사용자 '꽂은 뒤에는 선반이 잠깐 그대로 보여야 내가 놓은 느낌이 살아')
  void _firstPlaced(String id) {
    Onboarding.instance.finish(id);
    _stopCoach();
    _closePlace();
    if (!mounted) return;
    _pendingFocus = id;
    _tryFocus();
    _nextShown = DateTime.now();
    _offerNextSoon(_nextPause);
  }

  // ---------- 첫 책 다음 차례들: 꾸미기 → 첫 갈피 → 책 빼기(2026-12-18 사용자) ----------
  /// 차례 사이에 선반을 그대로 보여 주는 시간(윤곽 빛 2.5초 안)
  static const _nextPause = Duration(milliseconds: 1800);
  Timer? _nextTimer;
  bool _nextOpen = false;

  /// 책장이 (다른 탭 · 화면 · 시트 없이) 보이기 시작한 때: 그로부터 [_nextPause] 뒤에 띄운다
  DateTime? _nextShown;

  void _offerNextSoon([Duration d = const Duration(milliseconds: 800)]) {
    _nextTimer?.cancel();
    _nextTimer = Timer(d, _offerNext);
  }

  /// 다음 차례를 띄운다: 책장 탭이 앞에 있고 위에 다른 화면 · 시트 · 알림이 없고 책장을 다 그렸을 때만(아니면 조금 있다 다시 본다).
  /// 그 책이 없어졌거나 책장에서 뺐으면 안내를 끝내고, 이미 갈피가 있으면 갈피 차례만 건너뛴다
  Future<void> _offerNext() async {
    final ob = Onboarding.instance, id = ob.nextBook, model = LibraryModel.instance;
    if (id == null || !mounted || _nextOpen || _takeOn) return;
    if (!model.loaded) return _offerNextSoon();
    final lib = model.lib, l = _placement.layout;
    final b = lib.books[id];
    if (b == null || b.hiddenAt != null || (l != null && placementOf(l, id) == null)) {
      ob.stop();
      return;
    }
    if (ob.markBook != null && lib.bookmarks.values.any((m) => m.myBookId == id)) ob.finishMark();
    final visible = l != null && MiniTimerPlace.instance.tab == '/' && ModalRoute.of(context)?.isCurrent != false && !_placeOpen && !_decorating && _drag == null && !toastShowing;
    if (!visible) {
      _nextShown = null;
      return _offerNextSoon();
    }
    final wait = _nextPause - DateTime.now().difference(_nextShown ??= DateTime.now());
    if (wait > Duration.zero) return _offerNextSoon(wait);
    // 굽는 중이면 다 그린 뒤에(올라오는 갈피가 새 그림 위에 보이게)
    if (_busy || _case == null) return _offerNextSoon(const Duration(milliseconds: 300));
    if (ob.decoBook != null) {
      _nextOpen = true;
      final go = await showFirstDecoSheet(context);
      _nextOpen = false;
      _nextShown = null;
      ob.finishDeco();
      if (!mounted) return;
      if (go == true) await _enterDecorate(id);
      if (mounted) _offerNextSoon();
      return;
    }
    if (ob.takeBook != null) return _startTake(id);
    _nextOpen = true;
    final pick = await showFirstMarkSheet(context, title: bookTitle(lib, id) ?? '이 책');
    _nextOpen = false;
    _nextShown = null;
    ob.finishMark();
    if (!mounted) return;
    _offerNextSoon();
    if (pick == null) return;
    if (pick.write) {
      await openNewBookmark(context, book: id);
      return;
    }
    final line = pick.line;
    if (line == null) return;
    _riseWant = (id: id, at: DateTime.now());
    _pendingFocus = id;
    _tryFocus();
    try {
      await model.addBookmark(myBookId: id, text: line);
      if (mounted) showToast(context, '첫 갈피를 꽂았어요.', action: '보기', onAction: () => AppNav.instance.goBookmarks(id));
    } catch (e) {
      _riseWant = null;
      if (mounted) appAlert(context, '갈피를 꽂지 못했어요', errorText(e));
    }
  }

  /// 책 빼기 안내 겹(FirstTakeCoach)을 보이는 중: 하단 탭 · 작은 타이머를 숨기고 그 자리에 X를 보인다
  bool _takeOn = false;

  /// 빼 볼 책을 보이게 넘기고 안내 겹을 올린다. 화면 읽기를 쓰면 끌기를 해 볼 수 없어 건너뛴다(책 시트 '책장에서 빼기'가 있다)
  void _startTake(String id) {
    if (MediaQuery.accessibleNavigationOf(context)) return Onboarding.instance.finishTake();
    _pendingFocus = id;
    _tryFocus();
    setState(() => _takeOn = true);
    TapSettle.changed();
    tabBarHidden.value = true;
    MiniTimerPlace.instance.setHidden(true);
  }

  void _endTake() {
    if (!_takeOn || !mounted) return;
    setState(() => _takeOn = false);
    TapSettle.changed();
    tabBarHidden.value = false;
    MiniTimerPlace.instance.setHidden(false);
    IdleBars.instance.poke();
  }

  void _skipTake() {
    _endTake();
    Onboarding.instance.finishTake();
  }

  /// 빼 본 책은 잠깐 빈자리를 보여 준 뒤 있던 자리로 돌려 둔다(방금 고른 첫 책이 사라진 빈 책장으로 안내가 끝나지 않게)
  Future<void> _putBack(String id, int mark, PlacementStore place) async {
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (!mounted) return;
    try {
      await _undoRemove(id, mark, place);
    } catch (_) {/* 못 돌려놓았으면 아래에서 알린다 */}
    if (!mounted) return;
    final l = place.layout;
    if (l != null && placementOf(l, id) != null) {
      _pendingFocus = id;
      _tryFocus();
    } else {
      showToast(context, '책은 내 책에 있어요. 책장에 꽂기로 다시 꽂을 수 있어요.');
    }
  }

  /// 안내 겹이 비울 그 책의 화면 자리
  Rect? _takeRect() {
    final r = _outlineOf(Onboarding.instance.takeBook)?.getBounds();
    return r?.translate(0, _scroll.hasClients ? -_scroll.offset : 0);
  }

  /// 갈피 올리기: 갈피를 꽂은 책. 새로 구운 줄에 그 책 갈피가 들어오면(_run) 바탕 그림에서 그 탭만 빼고(_riseId) 위 겹이 책 속에서 올린다
  ({String id, DateTime at})? _riseWant;
  String? _riseId;
  late final AnimationController _rise = AnimationController(vsync: this, duration: const Duration(milliseconds: 650))
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed && mounted) setState(() => _riseId = null);
    });
  late final Animation<double> _riseCurve = CurvedAnimation(parent: _rise, curve: Curves.easeOutCubic);

  /// 새 줄 목록에 그 책의 갈피(빛 값까지)가 있다
  bool _hasRibbon(List<RowCase> rows, String id) => rows.any((r) {
        final k = r.books.indexWhere((b) => b.id == id);
        return k >= 0 && k < r.looks.length && r.looks[k].ribbons > 0 && r.tabLoss[id] != null;
      });

  /// 선반 판 띠(화면 y): 안내 글이 가리지 않게 피한다. 판 앞면과 바로 아래 그늘까지
  List<({double top, double bottom})> _plankBands() {
    final g = _geom;
    if (g == null) return const [];
    final off = _scroll.hasClients ? _scroll.offset : 0.0;
    return [for (final r in g.geo) (top: g.contentTop + r.baseline - off - Space.xs, bottom: g.contentTop + r.top + r.height - off + Space.s)];
  }

  /// 화면 좌표 → 책장 그림 좌표(스크롤 몫 포함, 끌기 좌표)
  Offset? _contentAt(Offset global) {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !_scroll.hasClients) return null;
    final l = box.globalToLocal(global);
    return Offset(l.dx, l.dy + _scroll.position.pixels);
  }

  /// 시트에서 표지를 들었다: 책장에 없는 책을 끈다(놓을 자리 · 미리 보기는 책장 끌기와 같다. 꾸미기로 들어가지 않는다)
  void _sheetDragStart(String id, Offset global, ui.Image image, Size size) {
    final g = _geom, s = _placement, l = s.layout, at = _contentAt(global), book = s.books[id];
    if (g == null || l == null || at == null || book == null || _drag != null || _head != null) {
      image.dispose();
      return;
    }
    final rect = Rect.fromCenter(center: at, width: size.width, height: size.height);
    _dropDragSprite();
    setState(() {
      _frozen = true;
      _dragNow = at;
      _dragOk = true;
      _overRemove = false;
      _drag = (
        id: id,
        shelfId: '',
        start: at,
        centerDU: (at.dx - g.m.originX) / g.m.scale - sideMargin,
        widthDU: bookThickness(book),
        path: Path()..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(Shape.cover))),
        detached: _without(l, id, ''),
        base: l,
      );
    });
    _dragSprite = (image: image, rect: rect);
    _scrollArmed = false;
    _dragTarget = null;
    _dropCache.clear();
    _rowCache.clear();
    _dragGlobal = global;
    _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _autoScrollTick());
  }

  void _sheetDragMove(Offset global) {
    if (!_sheetDrag) return;
    _dragGlobal = global;
    final at = _contentAt(global);
    if (at != null) _moveDrag(at);
  }

  /// 꾸미기 시작(꾸미기 단추, 또는 꾹 눌러 끌기)
  void _startDecorate() {
    if (_decorating) return;
    _placeOpen = false;
    _stopCoach();
    _takeOn = false;
    _decorating = true;
    _decoTab = DecorateTab.books;
    // 되돌리기는 이번 꾸미기에서 한 것만(앞서 추가하거나 옮긴 것은 건드리지 않는다)
    _decoUndo.clear();
    _placement.clearUndo();
    _skinChanged = false;
  }

  void _exitDecorate() {
    _dropHold();
    _clearPreview();
    _endSkinPreview();
    // 고른 스킨·책 옆면으로 빛을 다시 굽고 시작 사진을 버린다(지난 '선반, 벽지' 화면의 적용하기와 같다)
    if (_skinChanged) {
      _skinChanged = false;
      dropHomeSnapshot();
      shelfRefresh.value++;
    }
    setState(() {
      _decorating = false;
      _editId = null;
      _panel = null;
      _editMsg = null;
    });
    TapSettle.changed();
    tabBarHidden.value = false;
    MiniTimerPlace.instance.setHidden(false);
    IdleBars.instance.poke();
    _leaveYear();
    if (Onboarding.instance.nextBook != null) _offerNextSoon();
  }

  /// 고른 책의 조작부 값(자세·기대기 가능 방향·회전 범위·앞뒤 범위)
  void _computePanel() {
    final s = _placement, l = s.layout, id = _editId;
    final p = l == null || id == null ? null : placementOf(l, id);
    if (l == null || id == null || p == null) {
      setState(() => _panel = null);
      return;
    }
    final fs = p.pose == Pose.front ? frontStateOf(l, s.books, id) : null;
    final lying = p.pose == Pose.horizontal || (fs != null && fs.state.pitch >= 89.95);
    // 기울이면 실제로 기대는지(닿을 곳이 없으면 바로 선다). 그 선반만 풀어 본다. 표지가 앞인 책은 책등이 앞으로 세운 뒤 기댈 수 있는지
    // (기대기 왼쪽 · 오른쪽을 고르면 책등이 앞으로 선다, 2026-11-26)
    final up = p.pose == Pose.upright ? l : (lying ? null : setPose(l, s.books, id, Pose.upright).layout);
    bool can(int d) {
      final q = up == null ? null : placementOf(up, id);
      if (up == null || q == null) return false;
      if (q.tilt.sign == d) return true;
      final r = setTilt(up, s.books, id, tiltToward(d));
      return r.ok && (placementOf(resolveLeans(r.layout!, s.books, q.shelfId), id)?.tilt ?? 0) != 0;
    }

    // 세운 책 돌리기(0° 책등이 앞 ~ 90° 표지가 앞)와 갈 수 있는 범위: 책등 자세는 표지 쪽으로 닿는 데까지, 표지 자세는 돌림 범위를 각으로(0°는 책등 자세로 바꿀 수 있을 때)
    final turn = fs != null ? standTurnOf(fs.state.spin) : 0.0;
    ({double lo, double hi})? turnRange;
    if (!lying && p.stackId == null) {
      if (p.pose == Pose.upright) {
        final t = setStandTurn(l, s.books, id, standTurnMax);
        final f = t.ok ? frontStateOf(t.layout!, s.books, id) : null;
        turnRange = (lo: 0, hi: f == null ? 0 : math.min(standTurnMax, standTurnOf(f.state.spin)));
      } else if (fs != null) {
        final sr = spinRangeOf(l, s.books, id);
        final back = setStandTurn(l, s.books, id, 0).ok;
        if (sr != null) {
          turnRange = (
            lo: back ? 0 : math.max(0.0, math.min(turn, standTurnOf(sr.hi))),
            hi: math.min(standTurnMax, math.max(math.min(turn, standTurnMax), standTurnOf(sr.lo))),
          );
        }
      }
    }
    setState(() => _panel = (
          title: s.books[id]?.title ?? '',
          pose: lying ? Pose.horizontal : p.pose,
          lean: p.tilt.sign,
          canLean: (left: can(-1), right: can(1)),
          leanDeg: p.leanAngle?.abs(),
          frontPitch: fs?.state.pitch,
          spin: fs?.state.spin ?? p.spin ?? 0,
          spinMax: p.pose == Pose.front ? maxFrontSpin : maxSpin,
          spinRange: lying ? spinRangeOf(l, s.books, id) : null,
          turn: turn,
          turnRange: turnRange,
          depth: reachableDepth(l, s.books, id),
        ));
  }

  /// 편집 결과 확정(실패면 까닭을 조작부에, 성공 알림은 note)
  /// 바뀐 책이 화면에서 옆 책을 가리면 빈자리만큼 벌려 저장하고, 자리가 모자라면 하지 않는다(domain/clear_view). hold: 만지던 책(되도록 제자리).
  /// cleared: 이미 벌려 본 결과(끌어 놓기. 미리 본 자리 그대로 저장)
  Future<bool> _apply(EditResult edit, {String? note, String? hold, bool cleared = false}) async {
    final r = cleared ? edit : _cleared(edit, hold);
    if (!r.ok) {
      setState(() => _editMsg = r.reason == 'no-change' ? null : editFailText[r.reason] ?? editFailText['outside']);
      return false;
    }
    final bool ok;
    try {
      ok = await _placement.commit(r.layout!);
    } catch (e) {
      // 기기에 쓰지 못하면 배치는 앞으로 돌아가고(PlacementStore) 까닭을 알린다(2026-11-20: 알림 없이 처리 안 된 오류로 끝났다)
      if (mounted) {
        _computePanel();
        appAlert(context, '배치를 저장하지 못했어요', errorText(e));
      }
      return false;
    }
    if (ok && _decorating) _decoUndo.add(_placeUndo);
    if (!mounted) return ok;
    setState(() => _editMsg = ok ? note : editFailText['no-space']);
    _computePanel();
    return ok;
  }

  /// 옆 책을 가리지 않게 벌린 편집 결과(자리가 모자라면 실패). 미리 보기와 저장이 같은 값을 쓴다
  EditResult _cleared(EditResult r, String? hold) {
    final now = _placement.layout;
    return now == null ? r : clearEdit(now, r, _placement.books, hold: hold);
  }

  /// 고른 책에 편집 한 번(배치·책이 있을 때만)
  void _edit(EditResult Function(ShelfLayout l, BookMap books, String id) op) {
    final s = _placement, l = s.layout, id = _editId;
    if (l == null || id == null) return;
    _apply(op(l, s.books, id), hold: id);
  }

  /// 세우기(Pose.upright, 책등이 앞부터) | 눕히기(Pose.horizontal). 이미 세운 책(표지가 앞이어도)은 세우기를 다시 눌러도 그대로
  void _editPose(Pose pose) {
    final now = _panel?.pose;
    if (now == pose || (pose == Pose.upright && now == Pose.front)) return;
    _edit((l, b, id) => setPose(l, b, id, pose));
  }

  /// 세운 책 기대기(2026-11-26 사용자 시안 '똑바로 | 왼쪽 | 오른쪽 | 뒤로'): 왼쪽 · 오른쪽은 책등이 앞으로 서서 옆 책에(표지가 앞이면 먼저 책등이 앞으로),
  /// 뒤로는 표지가 앞으로 서서 뒤 벽에(책등이 앞이면 먼저 표지가 앞으로), 똑바로는 기대지 않기. 한 번의 편집(되돌리기 한 번)
  void _editLean(StandLean v) {
    final p = _panel;
    if (p == null) return;
    _edit((l, b, id) {
      switch (v) {
        case StandLean.straight:
          if (p.pose == Pose.front) return p.frontPitch != null && p.frontPitch! > 0.5 ? setFrontLean(l, b, id, false) : const EditResult.fail('no-change');
          return p.lean != 0 ? setTilt(l, b, id, 0) : const EditResult.fail('no-change');
        case StandLean.left || StandLean.right:
          final d = v == StandLean.left ? -1 : 1;
          if (p.pose == Pose.upright) return p.lean != d ? setTilt(l, b, id, tiltToward(d)) : const EditResult.fail('no-change');
          final up = setPose(l, b, id, Pose.upright);
          if (!up.ok) return up;
          final t = setTilt(up.layout!, b, id, tiltToward(d));
          return t.ok ? t : up;
        case StandLean.back:
          if (p.pose == Pose.front) return p.frontPitch != null && p.frontPitch! > 0.5 ? const EditResult.fail('no-change') : setFrontLean(l, b, id, true);
          final front = setPose(l, b, id, Pose.front);
          if (!front.ok) return front;
          final leaned = setFrontLean(front.layout!, b, id, true);
          return leaned.ok ? leaned : front;
      }
    });
  }

  /// 세운 책 돌리기(0° 책등이 앞 ~ 90° 표지가 앞, layout_engine setStandTurn)
  /// 돌릴 자리가 없으면 '공간이 부족해요' 대신 할 일을 알린다(2026-12-16 QA: 책 사이에서 돌리면 무엇을 하면 되는지 몰랐다. 'no-space' 문구는 끌어 놓기도 써서 그대로)
  static EditResult _turned(ShelfLayout l, BookMap b, String id, double deg) {
    final r = setStandTurn(l, b, id, deg);
    return !r.ok && r.reason == 'no-space' ? const EditResult.fail('no-turn-room') : r;
  }

  static EditResult _spun(ShelfLayout l, BookMap b, String id, double deg) {
    if (placementOf(l, id)?.pose != Pose.front) return setSpin(l, b, id, deg);
    final fs = frontStateOf(l, b, id);
    final r = fs == null ? null : frontSpin(l, b, id, fs.state, fs.qx, deg);
    return r == null ? const EditResult.fail('no-space') : EditResult.ok(r.layout);
  }

  void _editTurn(double deg) => _endLive(deg, _turned);
  void _editSpin(double deg) => _endLive(deg, _spun);

  /// 돌리기 막대를 끄는 각도(놓으면 null)
  double? _liveDeg;
  bool _liveQueued = false;

  /// 막대를 끄는 동안 책이 그 각도로 바로 돈다(머리 손잡이처럼 그 줄만 미리 보기, 한 화면에 한 번). 전에는 손을 떼야 돌았다(2026-12-17).
  /// 저장은 놓을 때 한 번([_endLive]). null이면 미리 보기를 걷는다(막대를 놓기 전에 조작부가 사라졌다)
  void _live(double? deg, EditResult Function(ShelfLayout l, BookMap b, String id, double deg) op) {
    _liveDeg = deg;
    if (deg == null) {
      if (mounted) _clearPreview();
      return;
    }
    if (_liveQueued) return;
    _liveQueued = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _liveQueued = false;
      final d = _liveDeg, s = _placement, l = s.layout, id = _editId;
      final shelfId = l == null || id == null ? null : placementOf(l, id)?.shelfId;
      if (!mounted || !_decorating || _drag != null || _head != null || d == null || shelfId == null) return;
      final r = _cleared(op(l!, s.books, id!, d), id);
      // 자리가 없으면 마지막으로 된 모습에 멈춰 있고, 처음 각도로 돌아오면 확정된 모습으로
      if (r.ok) {
        _showPreview(r.layout!, {shelfId}, key: 'turn:$id:$d');
      } else if (r.reason == 'no-change') {
        _showPreview(l, {shelfId}, key: 'turn:$id:$d');
      }
    });
  }

  Future<void> _endLive(double deg, EditResult Function(ShelfLayout l, BookMap b, String id, double deg) op) async {
    _liveDeg = null;
    final s = _placement, l = s.layout, id = _editId;
    if (l == null || id == null) return;
    if (!await _apply(op(l, s.books, id, deg), hold: id) && mounted) _clearPreview();
  }

  void _editDepth(double z) => _edit((l, b, id) => setDepth(l, b, id, z));

  // ---------- 끌어 옮기기(지금 앱 HomeScreen beginDrag·endDrag, useShelfDragPreview) ----------
  /// 잡은 책: 잡은 곳(콘텐츠 좌표)·잡은 항목 가운데와 폭(설계 단위)·윤곽·끄는 책을 뺀 배치(끌기 한 번에 한 번만 계산)
  /// base: 들 때의 책장(그사이 바뀌었는지 본다, [_rebaseDrag])
  ({String id, String shelfId, Offset start, double centerDU, double widthDU, ui.Path path, ShelfLayout detached, ShelfLayout base})? _drag;
  Offset _dragNow = Offset.zero;
  bool _dragOk = true;

  /// 끄는 책이 아래 빼기 자리(흰 X) 위에 있다: 놓으면 책장에서 뺀다(2026-11-24 사용자 '책 옮길 때 하단 쪽으로 넣으면 삭제되게')
  bool _overRemove = false;

  /// 빼기 자리: 화면 아래(안전 영역 위)에서 X 가운데까지, 손가락이 X 가운데에서 이 거리 안이면 빼기 자리 위
  static const _removeLift = RemoveZone.lift;

  /// 손가락(화면 좌표)이 빼기 자리 위인지
  bool _isOverRemove(Offset? global) => global != null && mounted && RemoveZone.isOver(MediaQuery.of(context), global);

  /// 끄는 책 그림(아래 그늘·책 모양을 들 때 한 번 굳힌다): 프레임마다는 옮겨 놓기만 한다
  /// (전에는 프레임마다 그늘을 흐리고 책장 그림 전체를 책 윤곽으로 잘라 그렸다)
  ({ui.Image image, Rect rect})? _dragSprite;

  void _makeDragSprite(ui.Path path) {
    _dropDragSprite();
    final img = _shelfImage, g = _geom;
    if (img == null || g == null) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final scale = g.m.scale;
    final b = path.getBounds();
    // 그늘 흐림(시그마 약 6·scale의 3배)과 아래로 4·scale 내린 몫
    final pad = 6 * scale * 3 + 4 * scale;
    final r = Rect.fromLTRB(b.left - pad, b.top - pad, b.right + pad, b.bottom + pad);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec)
      ..scale(dpr)
      ..translate(-r.left, -r.top);
    _DragPainter.paintBook(canvas, path, scale, img, dpr);
    final pic = rec.endRecording();
    _dragSprite = (image: pic.toImageSync((r.width * dpr).ceil(), (r.height * dpr).ceil()), rect: r);
    pic.dispose();
  }

  void _dropDragSprite() {
    final old = _dragSprite?.image;
    _dragSprite = null;
    if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  void _beginDrag(Offset at) {
    final id = _hitBook(at);
    final path = _outlineOf(id);
    final s = _placement, l = s.layout;
    final p = l == null || id == null ? null : placementOf(l, id);
    if (l == null || p == null || path == null) return;
    // 잡은 항목(더미의 받침이면 더미 전체)의 곧은 3D 상자: 가운데와 폭
    final item = shelfItems(l, p.shelfId).where((it) => it.bookIds.contains(id)).firstOrNull;
    final bx = boxOf(l, s.books, id!);
    var lo = double.infinity, hi = double.negativeInfinity;
    for (final c in bx == null ? const <Vec3>[] : corners(fromPlaced(bx))) {
      lo = math.min(lo, c.x);
      hi = math.max(hi, c.x);
    }
    setState(() {
      _startDecorate();
      _decoTab = DecorateTab.books;
      _editId = id;
      _editMsg = null;
      _frozen = true; // 끄는 책은 굳힌 책장 그림에서 떠 온다
      _dragNow = at;
      _dragOk = true;
      _overRemove = false;
      _drag = (
        id: id,
        shelfId: p.shelfId,
        start: at,
        centerDU: (lo + hi) / 2,
        widthDU: item != null ? itemWidth(item, l, s.books) : hi - lo,
        path: path,
        detached: _without(l, id, p.shelfId),
        base: l,
      );
    });
    _makeDragSprite(path);
    tabBarHidden.value = true;
    // 꾸미는 동안 작은 타이머는 숨긴다: 조작부의 위치 mm·회전 값을 가렸다(2026-11-16 QA 현우 F9)
    MiniTimerPlace.instance.setHidden(true);
    _computePanel();
    _dragTarget = null;
    _dropCache.clear();
    _rowCache.clear();
    if (qaFrames) _stats = _DragStats();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_drag?.id == id) _showPreview(l, {p.shelfId}, hide: id, key: 'lifted');
    });
  }

  /// 손가락 자리의 놓을 자리(늘 확정 배치에서 계산: 같은 줄이면 바꿔 놓기, 다른 줄이면 끄는 책을 뺀 배치에서 놓을 자리).
  /// key가 같으면 놓은 배치도 같다(손가락이 움직여도 자리가 그대로면 다시 계산하지 않는다)
  ({String key, String? shelfId, EditResult Function() run}) _targetAt(Offset at) {
    final d = _drag, g = _geom, s = _placement, l = s.layout;
    if (d == null || g == null || l == null) return (key: 'none', shelfId: null, run: () => const EditResult.fail('no-change'));
    final shelves = sortedShelves(l);
    final cy = at.dy - g.contentTop;
    final index = g.geo.isEmpty || cy < g.geo.first.top ? -1 : g.geo.indexWhere((r) => cy >= r.top && cy < r.top + r.height);
    final centerDU = d.centerDU + (at.dx - d.start.dx) / g.m.scale;
    final withinX = centerDU > -sideMargin && centerDU < shelfUsableWidth + sideMargin;
    if (!withinX || index < 0 || index >= shelves.length) return (key: 'outside', shelfId: null, run: () => const EditResult.fail('outside'));
    final shelfId = shelves[index].id;
    if (shelfId == d.shelfId) {
      final t = findSwapTarget(l, s.books, d.id, centerDU);
      return (key: 'same:${t.kind}:${t.itemKey}:${t.index}:${t.x}:${t.dx}', shelfId: shelfId, run: () => applySwapTarget(l, s.books, d.id, t));
    }
    // 시트에서 든 책(책장에 없는 책)은 세워 꽂는다
    final placed = placementOf(l, d.id);
    final t = findDropTarget(d.detached, s.books, shelfId, centerDU, placed?.pose ?? Pose.upright, d.widthDU);
    return (
      key: 'other:$shelfId:${t.kind}:${t.itemKey}:${t.index}:${t.x}',
      shelfId: shelfId,
      run: () => placed == null ? placeFromDrawer(l, s.books, d.id, t) : moveBook(l, s.books, d.id, t),
    );
  }

  /// 마지막으로 본 놓을 자리와 그 결과
  ({String key, EditResult result})? _dragTarget;

  /// 이번 끌기에서 계산한 놓을 자리(열쇠 → 결과·기대기까지 푼 미리 보기 배치)와 만든 미리 보기 줄(줄 차례·모습 열쇠 → 줄)
  final Map<String, ({EditResult result, ShelfLayout shown})> _dropCache = {};
  final Map<String, _PreviewRow> _rowCache = {};

  EditResult _dropAt(Offset at) {
    _stats?.steps++;
    final t = qaTime('drag.target', () => _targetAt(at));
    final last = _dragTarget;
    if (last != null && last.key == t.key) return last.result;
    _stats?.targets++;
    final d = _drag!, l = _placement.layout!, books = _placement.books;
    // 같은 끌기에서 본 자리면 계산해 둔 것을 쓴다(손가락이 오가면 같은 자리를 다시 지난다)
    final hit = _dropCache[t.key];
    if (hit != null) _stats?.cacheHits++;
    final r = hit?.result ?? qaTime<EditResult>('drag.run', () => _cleared(t.run(), d.id));
    _dragTarget = (key: t.key, result: r);
    // 미리 보기: 놓을 수 있으면 그 배치(기대기까지 그 줄에서 풀어 둔다: 놓는 순간 각도가 튀지 않게), 아니면 확정 배치에서 든 책만 빠진다
    if (r.ok && t.shelfId != null) {
      final shown = hit?.shown ??
          qaTime<ShelfLayout>('drag.lean', () {
            final src = t.shelfId == d.shelfId || d.shelfId.isEmpty ? r.layout! : resolveLeans(r.layout!, books, d.shelfId);
            return resolveLeans(src, books, t.shelfId);
          });
      if (hit == null) {
        if (_dropCache.length >= 256) _dropCache.clear();
        _dropCache[t.key] = (result: r, shown: shown);
      }
      qaTime('drag.preview', () => _showPreview(shown, {d.shelfId, t.shelfId!}, hide: d.id, key: t.key));
    } else {
      qaTime('drag.preview', () => _showPreview(l, {d.shelfId}, hide: d.id, key: 'lifted'));
    }
    return r;
  }

  // 가장자리 자동 스크롤(지금 앱 autoScroll: 끄는 동안만, 화면 위아래 72 안이면 한 틀에 최대 14씩). 스크롤하면서도 손가락 자리로 놓을 자리를 다시 본다
  final _viewportKey = GlobalKey();
  Offset? _dragGlobal;
  Timer? _autoScroll;

  void _autoScrollTick() {
    final g = _dragGlobal, box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (_drag == null || g == null || box == null || !_scroll.hasClients || _overRemove) return;
    const edge = 72.0, speed = 14.0;
    final y = box.globalToLocal(g).dy, h = box.size.height;
    // 시트에서 든 책은 손가락이 아래 끝(시트 자리)에서 시작한다: 한 번 가장자리 밖으로 나간 뒤부터 민다(들자마자 책장이 내려가지 않게)
    if (_drag!.shelfId.isEmpty && !_scrollArmed) {
      if (y <= edge || y >= h - edge) return;
      _scrollArmed = true;
    }
    final delta = y < edge ? -speed * math.min(1, (edge - y) / edge) : y > h - edge ? speed * math.min(1, (y - (h - edge)) / edge) : 0.0;
    if (delta == 0) return;
    final p = _scroll.position;
    final next = (p.pixels + delta).clamp(0.0, p.maxScrollExtent);
    if (next == p.pixels) return;
    _scroll.jumpTo(next);
    final local = box.globalToLocal(g);
    _moveDrag(Offset(local.dx, local.dy + next));
  }

  void _stopAutoScroll() {
    _autoScroll?.cancel();
    _autoScroll = null;
    _dragGlobal = null;
  }

  /// 손가락 움직임은 프레임마다 한 번만 놓을 자리를 본다(터치는 프레임보다 자주 온다: 그때마다 배치를 풀면 한 프레임에 여러 번 계산했다)
  bool _dragStepQueued = false;

  /// 시험 빌드 전용 끌기 기록
  _DragStats? _stats;

  void _moveDrag(Offset at) {
    if (_drag == null) return;
    _stats?.moves++;
    // 굽기는 손가락이 쉴 때만(움직이는 동안 미뤄 둔다)
    if (at != _dragNow && (_previewBake?.isActive ?? false)) _schedulePreviewBake(_previewKey);
    _dragNow = at;
    if (_dragStepQueued) return;
    _dragStepQueued = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) => _dragStep());
  }

  void _dragStep() {
    _dragStepQueued = false;
    if (!mounted || !_rebaseDrag()) return;
    final d = _drag!;
    // 빼기 자리 위: 놓을 자리를 보지 않고 든 책만 빠진 책장을 보인다
    if (d.shelfId.isNotEmpty && _isOverRemove(_dragGlobal)) {
      _dragTarget = null;
      final l = _placement.layout;
      if (l != null) _showPreview(l, {d.shelfId}, hide: d.id, key: 'lifted');
      setState(() {
        _overRemove = true;
        _dragOk = true;
      });
      return;
    }
    final r = _dropAt(_dragNow);
    setState(() {
      _overRemove = false;
      _dragOk = r.ok || r.reason == 'no-change';
    });
  }

  Future<void> _endDrag() async {
    if (!_rebaseDrag()) return _stopAutoScroll();
    final d = _drag;
    // 첫 책 안내 중이었는지는 놓기 전에 본다(저장하면 책장을 다시 읽으며 안내가 먼저 끝날 수 있다)
    final onb = Onboarding.instance.active;
    final remove = d != null && d.shelfId.isNotEmpty && (_overRemove || _isOverRemove(_dragGlobal));
    _stopAutoScroll();
    if (d == null) return;
    if (remove) return _dropToRemove(d.id, d.shelfId);
    final r = _dropAt(_dragNow);
    // 놓을 자리의 배치(기대기까지 푼 것). 저장을 기다리지 않고 바로 놓인 모습을 그린다: 끄는 동안의 미리 보기는 든 책을 뺀 줄이라
    // 저장이 끝날 때까지 한두 프레임 책이 사라졌다 나타났다(2026-12-17). 저장하지 못하면 아래에서 미리 보기를 걷는다
    final land = r.ok ? _dropCache[_dragTarget?.key]?.shown ?? r.layout : null;
    final landOn = land == null ? null : placementOf(land, d.id)?.shelfId;
    setState(() => _drag = null);
    if (land != null && landOn != null) _showPreview(land, {d.shelfId, landOn}, key: 'landing:${DateTime.now().microsecondsSinceEpoch}', bake: false);
    _dropDragSprite();
    _dragTarget = null;
    _stats?.finish();
    _stats = null;
    // 성공은 알리지 않는다(바뀐 책장이 보이고, 바로 위에 되돌리기)
    if (!await _apply(r, cleared: true)) {
      _clearPreview();
      // 시트에서 든 책은 꾸미기 조작부가 없어 까닭을 토스트로(선반 밖에 놓으면 말없이 시트로 돌아간다)
      if (mounted && d.shelfId.isEmpty && !_decorating && r.reason != null && r.reason != 'outside' && r.reason != 'no-change') {
        showToast(context, editFailText[r.reason] ?? editFailText['no-space']!);
      }
      return;
    }
    // 놓은 책은 바로 보이게: 확정 배치로 미리 보기를 바꿔 그린다(끄는 동안의 미리 보기는 든 책을 뺀 줄이라, 새로 굽기가 끝날 때까지 빈칸이었다.
    // 2026-11-15 QA 6.6초). 빛은 지난 그림에서 면 이름으로 옮겨 쓰고, 새로 구운 그림이 오면 바뀐다(_run 끝에서 미리 보기를 걷는다)
    final l = _placement.layout;
    final to = l == null ? null : placementOf(l, d.id)?.shelfId;
    if (d.shelfId.isEmpty) {
      _placedNow
        ..remove(d.id)
        ..add(d.id);
    }
    if (mounted && l != null && to != null) _showPreview(l, {d.shelfId, to}, key: 'dropped:${DateTime.now().microsecondsSinceEpoch}', bake: false);
    // 첫 책 안내 중 시트에서 끌어 꽂았다: 안내 끝(시트를 내리고 그 책을 보인다)
    if (mounted && d.shelfId.isEmpty && to != null && onb) _firstPlaced(d.id);
    if (mounted && _decorating) _revealEdit();
  }

  /// 빼기 자리에 놓았다: 책장에서 뺀다(책은 내 책에 남는다. 책 시트 '책장에서 빼기'와 같다). 토스트로 되돌린다
  Future<void> _dropToRemove(String id, String shelfId) async {
    // 첫 안내의 책 빼기 차례였는지는 빼기 전에 본다(저장하면 책장을 다시 읽으며 안내가 먼저 끝날 수 있다)
    final practice = Onboarding.instance.takeBook == id;
    setState(() {
      _drag = null;
      _overRemove = false;
      if (_editId == id) {
        _editId = null;
        // 뺄 책의 조작부가 저장을 기다리는 동안 올라왔다 사라지지 않게
        _panel = null;
      }
    });
    _dropDragSprite();
    _dragTarget = null;
    _stats?.finish();
    _stats = null;
    final place = _placement;
    Object? err;
    var ok = false;
    try {
      ok = await place.toDrawer(id);
    } catch (e) {
      err = e;
    }
    if (!mounted) return;
    if (!ok) {
      _clearPreview();
      _computePanel();
      appAlert(context, '책장에서 빼지 못했어요', '책은 책장에 그대로 있어요. ${err == null ? '잠시 뒤 다시 시도해 주세요.' : errorText(err)}');
      return;
    }
    if (practice) {
      Onboarding.instance.finishTake();
      if (_decorating) _exitDecorate();
    } else if (_decorating) {
      _decoUndo.add(_placeUndo);
    }
    _computePanel();
    // 뺀 줄은 바로 그 배치로(새로 굽기가 끝날 때까지 빈칸으로 보이게)
    final l = place.layout;
    if (l != null) _showPreview(l, {shelfId}, key: 'removed:${DateTime.now().microsecondsSinceEpoch}', bake: false);
    final mark = place.editMark;
    if (practice) {
      showToast(context, '이렇게 빼면 돼요. 이번 책은 다시 꽂아 둘게요.');
      return _putBack(id, mark, place);
    }
    showToast(context, '책장에서 뺐어요. 내 책에 그대로 있어요.', action: '되돌리기', onAction: () => _undoRemove(id, mark, place));
  }

  // ---------- 미리 보기(끄는 동안 바뀐 선반만 그 배치로 그린다, 지금 앱 previewShelf) ----------
  /// 선반 차례 → 미리 보는 줄. 바로는 지난 그림의 빛(면 이름으로 자리를 옮겨 쓴다)으로, 잠시 뒤 그 배치로 구운 그림으로
  Map<int, _PreviewRow> _previewRows = const {};
  String? _previewKey;
  Timer? _previewBake;

  /// 그릴 줄 목록(미리 보는 줄을 끼운 것). 미리 보기가 바뀔 때만 새로 만든다(손가락이 움직일 때마다 책장을 다시 그리지 않게)
  ({List<RowCase> rows, List<ui.Image> atlases, List<List<Spot>> spots, List<({PlaneKey wall, PlaneKey floor})> keys, List<Map<String, BookKey>> bookKeys})? _shown;

  /// bake: 잠시 뒤 그 배치로 구워 빛(빠진 책 그늘 등)을 바로잡는다. 책을 끄는 동안은 손가락이 0.7초 머물 때만 굽는다: 굽기는 GPU를 몇 초씩 써서
  /// 자리를 지날 때마다 구우면 끄는 손이 끊겼다(2026-11-15 QA: 미리 보기 굽기 0.1~5초, 8초 동안 화면 22장). 그사이 빛은 지난 그림에서 면 이름으로 옮겨 쓴다
  void _showPreview(ShelfLayout l, Set<String> shelfIds, {String? hide, required String key, bool bake = true}) {
    final c = _case, s = _placement, committed = s.layout;
    if (c == null || committed == null || key == _previewKey) return;
    final shelves = sortedShelves(committed);
    final next = <int, _PreviewRow>{};
    for (final id in shelfIds) {
      final i = shelves.indexWhere((x) => x.id == id);
      if (i < 0 || i >= _rowSpots.length) continue;
      final bodies = [for (final f in computeShelf(l, s.books, id)) if (f.bookId != hide) fromPlaced(f.box)];
      final sig = _bodiesSig(bodies);
      // 보이는 모습이 그대로면(같은 선반에서 빈 곳으로 끌면 놓을 자리 열쇠는 0.5DU마다 바뀌지만 다른 책은 그대로다) 줄을 다시 만들지 않는다.
      // 확정 배치와 같은 줄은 미리 보기에서 뺀다(굳힌 그림 그대로)
      final had = _previewRows[i];
      if (had != null && had.sig == sig) {
        next[i] = had;
        continue;
      }
      if (i < c.rows.length && sig == _bodiesSig(c.rows[i].books)) continue;
      // 이번 끌기에서 같은 모습으로 만든 줄이 있으면 그대로(같은 줄 그림이라 다시 그릴 곳도 없다)
      final cached = _rowCache['$i|$sig'];
      if (cached != null) {
        next[i] = cached;
        continue;
      }
      final old = c.rows[i], oldSpots = _rowSpots[i];
      final row = rowFromBooks(bodies, _libBooks, rowSpace, top: old.top, last: old.last)..tabLoss = old.tabLoss;
      final spots = [
        for (final it in row.items)
          switch (old.indexOf(it.key)) { final k when k >= 0 && k < oldSpots.length => oldSpots[k], _ => oldSpots.first },
      ];
      next[i] = _PreviewRow(row, spots, sig);
      if (_rowCache.length >= 64) _rowCache.clear();
      _rowCache['$i|$sig'] = next[i]!;
    }
    if (next.length == _previewRows.length && next.entries.every((e) => identical(_previewRows[e.key], e.value))) {
      // 바뀐 것이 없다: 그림도 굽기 차례도 그대로
      if (next.isEmpty) _previewKey = key;
      return;
    }
    _stats?.previews++;
    _previewKey = key;
    _setPreviewRows(next);
    _previewBake?.cancel();
    if (bake && next.isNotEmpty) _schedulePreviewBake(key);
  }

  /// 미리 보는 줄 굽기 예약: 끄는 동안은 손가락이 0.7초 쉴 때(움직이면 다시 미룬다), 놓은 뒤·손잡이는 0.15초 뒤
  void _schedulePreviewBake(String? key) {
    _previewBake?.cancel();
    if (key == null) return;
    _previewBake = Timer(Duration(milliseconds: _drag != null ? 700 : 150), () {
      _stats?.bakes++;
      _bakePreview(key);
    });
  }

  /// 줄 책들의 보이는 모습 열쇠(자리·자세, 0.01 단위)
  static String _bodiesSig(List<Book3> bodies) {
    final b = StringBuffer();
    String f(double v) => (v * 100).round().toString();
    for (final x in bodies) {
      b.write('${x.id},${f(x.t.x)},${f(x.t.y)},${f(x.t.z)},${f(x.roll)},${f(x.yaw)},${f(x.spin)},${f(x.pitch)};');
    }
    return b.toString();
  }

  Future<void> _bakePreview(String key) async {
    final grid = _gridSlots, bake = _bakeSlots;
    if (grid == null || bake == null) return;
    for (final e in Map.of(_previewRows).entries) {
      if (e.value.atlas != null) continue;
      // 차례를 기다리는 동안 손가락이 다른 자리로 가면 굽지 않는다
      final b = await bakeRow(grid, bake, BakeCase([e.value.row]), e.value.row, persist: false, tag: ' preview', wanted: () => mounted && _previewKey == key);
      if (b == null) return;
      if (!mounted || _previewKey != key) {
        b.image.dispose();
        return;
      }
      _setPreviewRows({..._previewRows, e.key: _PreviewRow(e.value.row, b.at, e.value.sig, b.image, b.keys, b.bookKeys)});
    }
  }

  void _setPreviewRows(Map<int, _PreviewRow> next) {
    for (final e in _previewRows.entries) {
      if (!identical(next[e.key]?.atlas, e.value.atlas)) e.value.atlas?.dispose();
    }
    final c = _case;
    setState(() {
      _previewRows = next;
      _shown = next.isEmpty || c == null
          ? null
          : (
              rows: [for (var i = 0; i < c.rows.length; i++) next[i]?.row ?? c.rows[i]],
              atlases: [for (var i = 0; i < _atlases.length; i++) next[i]?.atlas ?? _atlases[i]],
              spots: [for (var i = 0; i < _rowSpots.length; i++) next[i]?.spots ?? _rowSpots[i]],
              keys: [for (var i = 0; i < _keys.length; i++) next[i]?.keys ?? _keys[i]],
              bookKeys: [for (var i = 0; i < _bookKeys.length; i++) next[i]?.bookKeys ?? _bookKeys[i]],
            );
    });
  }

  void _clearPreview() {
    _previewBake?.cancel();
    _previewKey = null;
    if (_previewRows.isNotEmpty) _setPreviewRows(const {});
  }

  // ---------- 표지 책 머리 손잡이(지금 앱 HeadHandle·onHandle): 위아래로 끌면 뒤로 젖히기, 좌우로 끌면 돌리기 ----------
  static const _tiltPerDu = 0.35; // 머리를 1DU 밀면 0.35° 젖힘(20°에 약 57DU)
  static const _spinPerDu = 0.9; // 좌우 1DU에 0.9°
  static const _handleHit = 48.0;
  static const _handleLiftDu = 7.0; // 머리보다 이만큼 위(3D 세로)에 손잡이

  ({String id, String shelfId, double qx, FrontState start})? _head;
  FrontState? _headCur;
  ShelfLayout? _headLast;
  bool? _headTilt; // 끄는 방향(조금 움직인 뒤 한 번 정한다): true 젖히기, false 돌리기
  ({double d, double a}) _headBase = (d: 0, a: 0);
  Offset _headDrag = Offset.zero, _headOff = Offset.zero;
  bool _headStepQueued = false;

  /// 손잡이 자리(콘텐츠 좌표): 고른 표지 책 머리 앞 가운데 바로 위. 끄는 동안은 잡은 자리(여기에 끈 만큼 더한다), 아니면 지금 그리는 줄([shown])의 자리
  Offset? _handlePoint(List<RowCase> shown) {
    final id = _editId, g = _geom, c = _case, l = _placement.layout;
    if (!_decorating || _drag != null || id == null || g == null || c == null || l == null || placementOf(l, id)?.pose != Pose.front) return null;
    final cam = Cam(viewPitchMin);
    final rows = _head != null ? c.rows : shown;
    for (var i = 0; i < g.lockedFrom && i < g.geo.length && i < rows.length; i++) {
      for (final b in rows[i].books) {
        if (b.id != id) continue;
        final head = toWorld(b, Vec3(b.dims.t, b.dims.h, b.dims.w / 2));
        return toPx(cam, Affine(g.m.scale, g.m.originX + sideMargin * g.m.scale, g.contentTop + g.geo[i].baseline), Vec3(head.x, head.y + _handleLiftDu, head.z));
      }
    }
    return null;
  }

  int? _headPointer;

  bool _headBegin() {
    final s = _placement, l = s.layout, id = _editId;
    final f = l == null || id == null ? null : frontStateOf(l, s.books, id);
    final shelfId = l == null || id == null ? null : placementOf(l, id)?.shelfId;
    if (f == null || shelfId == null) return false;
    setState(() {
      _head = (id: id!, shelfId: shelfId, qx: f.qx, start: f.state);
      _headCur = f.state;
      _headLast = null;
      _headTilt = null;
      _headDrag = Offset.zero;
      _headOff = Offset.zero;
      _editMsg = null;
    });
    return true;
  }

  void _headMove(Offset d) {
    _headDrag += d;
    if (_headStepQueued) return;
    _headStepQueued = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) => _headStep());
  }

  /// 끈 거리 → 원하는 각도 → 실제로 되는 각도(옆 책·벽에 막히면 거기까지). 그 줄은 미리 보기로 바로 그린다
  void _headStep() {
    _headStepQueued = false;
    final h = _head, g = _geom, s = _placement, l = s.layout, cur = _headCur;
    if (h == null || g == null || l == null || cur == null) return;
    if (_headTilt == null) {
      if (_headDrag.distance < 4) return;
      _headTilt = _headDrag.dy.abs() >= _headDrag.dx.abs();
      _headBase = (d: 0, a: _headTilt! ? h.start.pitch : h.start.spin);
    }
    final tilt = _headTilt!;
    final gain = tilt ? _tiltPerDu : _spinPerDu;
    final d = (tilt ? -_headDrag.dy : _headDrag.dx) / g.m.scale; // 잡은 지점에서 축 방향으로 끈 거리(DU, 위·오른쪽이 +)
    final want = _headBase.a + (d - _headBase.d) * gain;
    final r = tilt ? frontTilt(l, s.books, h.id, cur, h.qx, want) : frontSpin(l, s.books, h.id, cur, h.qx, want);
    if (r == null) return;
    // 비켜 줄 자리가 없어 옆 책을 가리게 되면 마지막으로 된 자세에 멈춘다
    final clear = _cleared(EditResult.ok(r.layout), h.id);
    if (!clear.ok) {
      _headBase = (d: d, a: tilt ? cur.pitch : cur.spin);
      return;
    }
    final got = tilt ? r.state.pitch : r.state.spin;
    // 돌리기는 0 근처에서 살짝 붙는다(frontSpin): 그만큼은 막힌 것이 아니다
    final aim = !tilt && want.abs() < 0.8 ? 0.0 : want;
    if ((got - aim).abs() > 0.05) _headBase = (d: d, a: got);
    _headCur = r.state;
    _headLast = r.layout;
    _showPreview(clear.layout!, {h.shelfId}, key: 'head:${r.state.pitch}:${r.state.spin}:${r.state.depth}');
    final off = (got - (tilt ? h.start.pitch : h.start.spin)) / gain * g.m.scale;
    setState(() => _headOff = tilt ? Offset(0, -off) : Offset(off, 0));
  }

  /// 놓으면: 받침을 잃은 표지 책은 무게중심에 따라 넘어져 벽·책·바닥에서 멈춘 자세로 저장한다(끄는 동안 마지막 배치에서)
  Future<void> _headEnd() async {
    if (_headStepQueued) _headStep();
    final h = _head, last = _headLast, cur = _headCur, s = _placement;
    setState(() {
      _head = null;
      _headOff = Offset.zero;
    });
    if (h == null || last == null || cur == null) {
      _clearPreview();
      return;
    }
    // 돌리며 빈 쪽으로 비켜 섰을 수 있어 축은 마지막 배치에서 다시 잰다
    final fin = frontRelease(last, s.books, h.id, cur, frontStateOf(last, s.books, h.id)?.qx ?? h.qx);
    if (!await _apply(fin != null ? EditResult.ok(fin) : const EditResult.fail('no-space'), hold: h.id)) _clearPreview();
  }

  void _headCancel() {
    setState(() {
      _head = null;
      _headOff = Offset.zero;
    });
    _clearPreview();
  }

  /// 표지 책 뒤로 젖힌 각도 글자(조작부). 끄는 동안만 '젖혔어요', 가만히 있을 때는 지금 각도만
  /// (2026-11-15 QA: 표지로 세우자마자 끌지도 않았는데 '머리를 끌어 뒤로 12° 젖혔어요'가 나왔다. 표지 책은 처음에 벽에 기대 젖혀 선다).
  /// 바꾸는 법 안내('책 머리를 위아래로 끌면…')는 뺐다(2026-11-18 사용자: 젖힌 각도만 남기기). 머리 손잡이 점이 보이고 화면 읽기 이름에 있다
  String? get _anglesText {
    final s = _placement, l = s.layout, id = _editId;
    final pitch = _head != null ? _headCur?.pitch : (l == null || id == null ? null : frontStateOf(l, s.books, id)?.state.pitch);
    if (pitch == null) return null;
    final deg = jsRound(pitch).toInt();
    // 좌우로 돌리는 중에는 젖힘 글자를 바꾸지 않는다(돌리는데 '뒤로 0° 젖혔어요'가 나왔다, 2026-12-17)
    if (_head != null && _headTilt == true) return '뒤로 $deg° 젖혔어요';
    // 바로 세웠으면 '뒤로 0°' 대신(기대기 '바로'와 같은 말)
    return deg == 0 ? '똑바로 서 있어요' : '뒤로 $deg° 젖혀 있어요';
  }

  bool get _canUndo => _skinPreview || _decoUndo.any((e) => e != _placeUndo) || _placement.canUndo;

  /// '책장에서 뺐어요' 토스트의 되돌리기: 마지막 편집이 이 빼기면 꾸미기 되돌리기와 같고, 그사이 다른 것을 바꿨으면 그 책만 다시 꽂는다
  Future<void> _undoRemove(String id, int mark, PlacementStore s) async {
    // 지난해 책장을 고치고 나온 뒤(또는 그 반대)면 그 책장에서 그 책만 다시 꽂는다
    if (!identical(s, _placement)) {
      await s.undoShelving(id, out: true, mark: mark);
      return;
    }
    // 그사이 꾸미기를 시작해 되돌리기 차례가 비었으면 그 책만 있던 자리로 꽂는다
    if (mark == s.editMark && s.canUndo && (_decoUndo.isEmpty || _decoUndo.last == _placeUndo)) return _undo();
    final popped = mark == s.editMark && s.canUndo; // 배치 되돌리기 하나를 쓴다(그 뒤에 바꾼 것은 스킨뿐)
    if (!await s.undoShelving(id, out: true, mark: mark)) return;
    if (popped) {
      final i = _decoUndo.lastIndexOf(_placeUndo);
      if (i >= 0) _decoUndo.removeAt(i);
    } else if (_decorating) {
      _decoUndo.add(_placeUndo);
    }
    if (mounted) _computePanel();
  }

  /// 꾸미기 줄 되돌리기: 책을 끄는 중에 다른 손가락으로 눌렀으면 지금 끌던 것만 그만둔다
  Future<void> _undoTapped() async {
    if (!_dropHold()) await _undo();
  }

  /// 되돌리기: 이번 꾸미기에서 마지막에 바꾼 것(배치·스킨·책 옆면)부터 한 번에 하나씩, 여러 번(배치는 PlacementStore가 30번까지 쌓는다,
  /// 2026-11-21 사용자 '되돌리기 1번밖에 안 되는 게 좀 별론데'). 이번 꾸미기 전에 한 것은 되돌리지 않는다(_startDecorate)
  Future<void> _undo() async {
    if (_skinPreview) {
      // 미리 보기는 되돌리기 한 번으로 걷는다
      if (_endSkinPreview()) setState(() {});
      return;
    }
    // 배치 되돌리기가 밖에서 비워졌으면(다른 기기에서 정리한 책장을 받음 등) 그 차례는 건너뛴다(눌러도 아무 일이 없었다, 2026-12-17 QA)
    Object last = _placeUndo;
    while (_decoUndo.isNotEmpty) {
      last = _decoUndo.removeLast();
      if (last != _placeUndo || _placement.canUndo) break;
    }
    var keepMsg = false;
    switch (last) {
      case SkinChoice prev:
        _applySkin(prev);
      case (String id, SpineLook prev, num? t):
        _applySpine(id, prev);
        await _spineJob;
        if (LibraryModel.instance.lib.books[id] case final b? when b.shelfThickMm != t) await _setShelfSize(id, b.shelfHeightMm, t);
      case (String id, num? h, num? t):
        // 안 들어가서 못 되돌렸으면 까닭 글을 남기고 차례도 그대로 둔다
        if (!await _setShelfSize(id, h, t)) {
          _decoUndo.add(last);
          keepMsg = true;
        }
      default:
        await _placement.undo();
    }
    if (!mounted) return;
    if (!keepMsg) setState(() => _editMsg = null);
    _computePanel();
  }

  /// 선반·벽지 고르기: 책장에 바로 보이고(그리는 값) 바로 저장한다. 빛은 꾸미기를 마칠 때 다시 굽는다
  void _pickSkin(SkinChoice next) {
    if (skinLocked(next)) {
      // 구독 모양: 책장에 보여 주기만 한다(저장하지 않는다). 잠긴 모양을 보던 중에 고른 무료 부분은 저장한다: 미리 보기를 끝내도 남는다
      // (2026-12-17 QA: 잠긴 선반을 눌러 본 뒤 고른 무료 벽지가 마칠 때 되돌아갔다)
      var before = _skinBeforePreview ?? skinChoice;
      final kept = keepFree(before, skinChoice, next);
      if (_skinBeforePreview != null && kept != before) {
        saveSkin(kept, from: before);
        _decoUndo.add(before);
        before = kept;
      }
      if (!setSkin(next)) return;
      _skinBeforePreview = before;
      _skinChanged = true;
      setState(() {});
      return;
    }
    final prev = _skinBeforePreview ?? skinChoice;
    _skinBeforePreview = null;
    if (next == prev) {
      // 미리 보다가 원래 모양을 다시 골랐다
      if (setSkin(next)) setState(() {});
      return;
    }
    if (!_applySkin(next)) return;
    _decoUndo.add(prev);
  }

  /// 미리 보기를 끝낸다: 그사이 구독했으면 보던 모양을 저장하고, 아니면 전 모양으로 돌아간다. 모양이 바뀌었으면 true
  bool _endSkinPreview() {
    final before = _skinBeforePreview;
    if (before == null) return false;
    _skinBeforePreview = null;
    if (!skinLocked(skinChoice)) {
      saveSkin(skinChoice, from: before);
      _decoUndo.add(before);
      return false;
    }
    setSkin(before);
    _skinChanged = true;
    return true;
  }

  bool _applySkin(SkinChoice c) {
    final from = skinChoice;
    if (!setSkin(c)) return false;
    saveSkin(c, from: from);
    _skinChanged = true;
    setState(() {});
    return true;
  }

  /// 책 옆면 고르기(책 배치 › 디자인): 고른 책에만. 표지 사진을 그 모양으로 다시 준비해 바로 바꿔 그린다(_spineLookChanged)
  void _pickSpine(String id, SpineLook next) {
    final prev = spineLooks.of(id);
    if (next == prev) return;
    _decoUndo.add((id, prev, LibraryModel.instance.lib.books[id]?.shelfThickMm));
    _applySpine(id, next);
    _spineJob = _spineJob.then((_) => _followSpine(id, prev, next));
  }

  /// 옆면 모양을 따라 두께를 바꾸는 일. 빨리 번갈아 골라도 차례대로
  Future<void> _spineJob = Future.value();

  /// 옆면 모양을 바꾸면 두께도 그 모양의 기본값으로(autoThickMm: 실물은 실제 두께, 단색 · 겹무늬는 제목이 들어가는 두께). 직접 맞춘 두께는 그대로
  /// 두고, 다시 두꺼워질 자리가 없으면 얇은 채로 두고 알린다(2026-12-28 사용자 '실물책등으로 바꾸면 20mm이하는 20mm로 하고 단색으로 하면 그냥 맞게')
  Future<void> _followSpine(String id, SpineLook prev, SpineLook next) async {
    final b = _placement.books[id];
    if (b == null) return;
    // 막 들인 책은 책등 사진을 아직 재지 않았다
    if (b.coverArtUri case final u? when next == SpineLook.photo && needsSpineRatio(u)) await measureCover(u);
    final mine = LibraryModel.instance.lib.books[id];
    if (!mounted || mine == null || spineLooks.of(id) != next) return;
    final was = mine.shelfThickMm, to = autoThickMm(b, next);
    if (was == to || (was != null && was != autoThickMm(b, prev))) return;
    await _setShelfSize(id, mine.shelfHeightMm, to, tight: '자리가 좁아 두께는 그대로 두었어요. 옆 책을 옮기고 크기에서 늘려 주세요.');
  }

  void _applySpine(String id, SpineLook v) {
    spineLooks.set(id, v);
    _skinChanged = true;
    setState(() {});
  }

  /// 꾸미기에서 스토어로: 보던 모양을 이어 보여 주고, 거기서 다른 모양을 골라 저장했으면 그것이 지금 모양이다
  Future<void> _openStoreFromDecorate() async {
    final shown = skinChoice;
    await openStore(context, decorating: true);
    if (!mounted || skinChoice == shown) return;
    setState(() {
      _skinBeforePreview = null;
      _skinChanged = true;
    });
  }

  /// 꾸미기 아래 칸: 책 배치는 고른 책 조작부(고르기 전에는 안내 하나), 선반·벽지는 고르기 칸
  Widget _decoBottom() {
    if (_decoTab != DecorateTab.books) {
      return SkinSheet(
        tab: _decoTab,
        choice: skinChoice,
        onPick: _pickSkin,
        paidLocked: iapOn && !EntitlementStore.instance.plus,
        preview: _skinPreview,
        locked: PlusUnlock(skin: skinChoice, onStore: _openStoreFromDecorate),
      );
    }
    final p = _panel;
    if (p == null) return DecorateHint(msg: _editMsg);
    final id = _editId;
    return DecoratePanel(
      bookKey: _editId,
      title: p.title,
      pose: p.pose,
      lean: p.lean,
      canLean: p.canLean,
      msg: _editMsg,
      angles: _anglesText,
      spin: p.spin,
      spinMax: p.spinMax,
      spinRange: p.spinRange,
      // 머리 손잡이로 돌리는 동안은 막대와 각도도 책을 따라간다
      turn: _head != null && _headTilt == false && p.pose == Pose.front ? standTurnOf(_headCur?.spin ?? 0) : p.turn,
      turnRange: p.turnRange,
      onTurn: _editTurn,
      onTurnLive: (v) => _live(v, _turned),
      onSpinLive: (v) => _live(v, _spun),
      depth: p.depth,
      onPose: _editPose,
      onLean: _editLean,
      leanDeg: p.leanDeg,
      frontBack: p.frontPitch == null ? null : p.frontPitch! > 0.5,
      onSpin: _editSpin,
      onDepth: _editDepth,
      spine: id == null ? SpineLook.color : spineLooks.of(id),
      // 표지 사진이 없는 책(그림 표지 · 사진 없는 책)은 옆면 모양을 바꿔도 그대로다
      look: _liveYear == null,
      spineFixed: id != null && _placement.books[id]?.coverArtUri == null,
      onSpine: (v) {
        if (id != null) _pickSpine(id, v);
      },
      onBinding: () {
        if (id != null) openBindingEditor(context, id);
      },
      // 크기 · 두께도 책마다 하나라 지난해 책장에서는 두지 않는다
      size: _liveYear != null ? null : _shelfCoverNow(id),
      thick: _liveYear != null ? null : _shelfThickNow(id),
      onSize: (v) => _editShelfSize(heightMm: v),
      onThick: (v) => _editShelfSize(thickMm: v),
      onSizeReset: () => _editShelfSize(reset: true),
    );
  }

  /// 고른 책의 표지 크기(꾸미기 › 책 배치 › 크기): 세로 mm · 가로/세로 비(앞뒤 표지가 같은 비율로 커진다)와 고쳐 둔 값인지
  ({double value, bool custom, double aspect})? _shelfCoverNow(String? id) {
    final d = id == null ? null : _placement.books[id]?.dims;
    final mine = id == null ? null : LibraryModel.instance.lib.books[id];
    if (d == null || mine == null || d.height <= 0) return null;
    return (value: d.height / duPerMm, custom: mine.shelfHeightMm != null, aspect: d.coverWidth / d.height);
  }

  /// 고른 책의 두께 mm · 고쳐 둔 값인지 · 지금 옆면 모양의 기본값 mm(막대의 눈금)
  ({double value, bool custom, double auto})? _shelfThickNow(String? id) {
    final b = id == null ? null : _placement.books[id], d = b?.dims;
    final mine = id == null ? null : LibraryModel.instance.lib.books[id];
    if (b == null || d == null || mine == null) return null;
    final auto = autoThickMm(b, spineLooks.of(b.id));
    return (value: d.thickness / duPerMm, custom: mine.shelfThickMm != auto, auto: auto?.toDouble() ?? baseDimsOf(b).thickness / duPerMm);
  }

  /// 책장에서 크기 · 두께 고치기(2026-12-02 사용자 '책장에서 책 조정할 때 측면이랑 크기 조정'): 새 크기로도 지금 자리에 들어가는지 먼저 보고
  /// (안 들어가면 그대로 두고 까닭을 조작부에), 들어가면 내 책에 남기고(동기화) 책장을 다시 읽는다. reset이면 판형 · 쪽수대로(두께는 지금 옆면 모양의 기본값, 눈금에 맞춰도 같다)
  Future<void> _editShelfSize({double? heightMm, double? thickMm, bool reset = false}) async {
    final s = _placement, l = s.layout, id = _editId;
    final mine = id == null ? null : LibraryModel.instance.lib.books[id];
    final b = id == null ? null : s.books[id];
    if (l == null || id == null || mine == null || b == null) return;
    final prev = (mine.shelfHeightMm, mine.shelfThickMm);
    final auto = autoThickMm(b, spineLooks.of(id));
    final onMark = thickMm != null && thickMm == (_shelfThickNow(id)?.auto.roundToDouble());
    final next = reset ? (null, auto) : (heightMm ?? prev.$1, onMark ? auto : thickMm ?? prev.$2);
    if (next == prev) return;
    if (!await _setShelfSize(id, next.$1, next.$2)) return;
    if (_decorating) _decoUndo.add((id, prev.$1, prev.$2));
  }

  /// 크기를 바꾼다(들어가는지 먼저 본다). 바꿨으면 true. tight: 안 들어갈 때 보일 글
  Future<bool> _setShelfSize(String id, num? h, num? t, {String tight = '이 크기로는 칸에 들어가지 않아요. 옆 책을 옮기거나 더 작게 해 주세요.'}) async {
    final s = _placement, l = s.layout, b = s.books[id];
    if (l == null || b == null) return false;
    final books = {...s.books, id: b.withDims(shelfDims(baseDimsOf(b), heightMm: h, thickMm: t))};
    if (fitToShelf(keepGaps(l, s.books, books), books).moved.isNotEmpty) {
      setState(() => _editMsg = tight);
      _computePanel();
      return false;
    }
    try {
      await LibraryModel.instance.setShelfSize(id, heightMm: h, thickMm: t);
      await s.reload();
    } catch (e) {
      if (mounted) appAlert(context, '크기를 저장하지 못했어요', errorText(e));
      return false;
    }
    if (!mounted) return true;
    setState(() => _editMsg = null);
    _computePanel();
    return true;
  }

  /// 탭 바꾸기: 선반·벽지 탭에서는 고른 책을 놓는다(아래 칸이 그 탭 것으로 바뀐다)
  void _setDecoTab(DecorateTab t) {
    if (t == _decoTab) return;
    _dropHold();
    setState(() {
      _decoTab = t;
      if (t != DecorateTab.books) {
        _editId = null;
        _panel = null;
        _editMsg = null;
      }
    });
  }

  /// 지난 책장이 없는데 옆으로 밀었다: 언제 생기는지 알린다(10초에 한 번만)
  DateTime? _pastHintAt;
  void _noPastShelf(DragEndDetails d) {
    if (d.primaryVelocity == null || d.primaryVelocity!.abs() < 400) return;
    final now = DateTime.now();
    if (_pastHintAt != null && now.difference(_pastHintAt!).inSeconds < 10) return;
    _pastHintAt = now;
    showToast(context, '해가 바뀌면 올해 책장이 지난 책장으로 남아요. 그때부터 옆으로 넘겨 볼 수 있어요.');
  }

  /// 책장 그림(입력이 같으면 다시 쓰고, 바뀌면 다시 그린다)
  ui.Image? _shelfImage;

  /// 책장 그림이 마지막으로 바뀐 때: 연달아 바뀌는 동안(손잡이로 젖히기·앞뒤 막대처럼 매 프레임 바뀔 때)은 굳히지 않고 그대로 그리다가
  /// 멈추면 굳힌다(매 프레임 굳히면 그대로 그리는 것보다 무겁다)
  DateTime _shelfChangedAt = DateTime(0);
  Timer? _settleFreeze;

  /// 끄는 동안 굳힌 그림 위에 덧놓는 바뀐 줄 띠 그림(위 끝 · 어떤 줄 · 무엇으로 그렸는지)
  ui.Image? _overlay;
  Object? _overlayKey;

  /// 띠 그림의 화소 위·아래 끝과 그때 그린 값(다음 띠는 이 그림을 바탕으로 바뀐 곳만 다시 그린다)
  int _overlayTopPx = 0, _overlayBottomPx = 0;
  ShelfPainter? _overlayPainter;
  Set<int> _overlayPreviews = const {};

  /// 굳힌 책장 그림을 그린 값(끄는 동안 바탕: 이것과 다른 곳만 다시 그린다)
  ShelfPainter? _frozenPainter;

  /// 줄마다 보이는 모습 열쇠(굽기 열쇠 + 책 그림 재료). 굳힌 그림 때의 것과 견주어 바뀐 줄만 다시 굳힌다
  List<String> _rowSigs = const [];
  List<String> _frozenSigs = const [];
  Object? _shelfKey;
  bool _frozen = false;
  Timer? _freezeTimer;

  // ---------- 책 옮겨 가기(지금 앱 planner의 밀림·미리 보기 움직임, MOTION_MS 230, row_tween.dart) ----------
  static const _tweenMs = 230;
  final _tween = RowTween();
  double _tweenT = 1;
  Ticker? _tweenTicker;
  bool get _tweening => _tweenT < 1 && _tween.active;

  bool get _reduceMotion {
    final m = SettingsStore.instance.reduceMotion;
    return m == 'on' || (m == 'system' && MediaQuery.disableAnimationsOf(context));
  }

  /// 그릴 줄: 그릴 줄 목록이 바뀌면(미리 보기·새로 굽기) 지금 보이던 자세에서 움직임을 시작하고, 움직이는 동안은 섞은 자세의 줄
  List<RowCase> _moving(List<RowCase> target) {
    if (_tween.retarget(target, animate: !_reduceMotion)) {
      _tweenTicker ??= createTicker((elapsed) {
        if (!mounted) return;
        setState(() => _tweenT = math.min(1.0, elapsed.inMilliseconds / _tweenMs));
        if (_tweenT >= 1) _tweenTicker!.stop();
      });
      _tweenTicker!.stop();
      _tweenT = _tween.active ? 0 : 1;
      if (_tween.active) _tweenTicker!.start();
    }
    return _tween.at(Curves.easeOutCubic.transform(_tweenT));
  }

  /// 홈 화면 위젯 칸 넘기기: 책장 그림을 새로 굳히고 2초 동안 그대로면(표지 사진이 하나씩 올 때마다 다시 굳힌다) 넘긴다
  Timer? _widgetTimer;
  void _scheduleWidget() {
    _widgetTimer?.cancel();
    _widgetTimer = Timer(const Duration(seconds: 2), _sendWidget);
  }

  Future<void> _sendWidget() async {
    final c = _case, grid = _gridSlots, bake = _bakeSlots;
    if (!mounted || _busy || _decorating || _liveYear != null || _drag != null || _shown != null || _head != null || c == null || grid == null || bake == null) return;
    // 잠긴 칸 빼고 위에서 네 칸(아이폰은 두 칸)
    final n = [widgetRowsMax, _rowSpots.length - _lockedCount, c.rows.length].reduce(math.min);
    final sent = await sendShelfWidget(
      [for (var i = 0; i < n; i++) _widgetKey(i, c.rows[i])],
      [for (var i = 0; i < n; i++) for (final b in c.rows[i].books) b.id],
      (changed) async {
        // 같은 자리의 빈 칸(벽과 판을 넓힐 때 쓴다). 한 번 구운 것은 파일에 담겨 있다
        final empties = <bool, RowSource>{};
        try {
          for (final top in {for (final i in changed) i == 0}) {
            final r = rowFromBooks(const [], const [], rowSpace, top: top);
            final b = await bakeRow(grid, bake, BakeCase([r]), r, tag: ' widget', wanted: () => mounted);
            if (b == null) return null;
            empties[top] = RowSource(r, b.image, b.at, b.keys);
          }
          // 빈 칸을 굽는 사이 책장이 바뀌었다: 새 그림이 굳으면 다시 부른다
          if (!mounted || !identical(c, _case) || _decorating || _liveYear != null || _rowSpots.length < n) return null;
          return {
            for (final i in changed) i: shootWidgetRow(RowSource(c.rows[i], _atlases[i], _rowSpots[i], _keys[i], _bookKeys[i]), empties[i == 0]!, photos: _photos, shape: Platform.isIOS ? iosWidgetShape : null),
          };
        } finally {
          for (final e in empties.values) {
            e.atlas.dispose();
          }
        }
      },
    );
    // 그리는 동안 책장이 또 바뀌었으면(그때 부른 것은 앞 그리기 때문에 건너뛰었다) 한 번 더
    if (sent != null && mounted && !identical(c, _case)) _scheduleWidget();
  }

  /// 위젯 칸 그림이 같은지 가리는 열쇠: 맨 윗줄인지 · 스킨 · 책 자리 · 그림에 영향 주는 책 값 · 표지 사진이 왔는지. 그리는 법이 바뀌면 앞 숫자를 올린다
  String _widgetKey(int i, RowCase row) {
    String f(double v) => v.toStringAsFixed(2);
    final sig = StringBuffer('3|${i == 0}|${skinChoice.key}');
    for (var j = 0; j < row.books.length; j++) {
      final b = row.books[j];
      final look = j < row.looks.length ? row.looks[j] : null;
      sig.write('|${b.id},${spineLooks.of(b.id).name},${f(b.t.x)},${f(b.t.y)},${f(b.t.z)},${f(b.roll)},${f(b.yaw)},${f(b.spin)},${f(b.pitch)},${f(b.dims.t)},${f(b.dims.h)},${f(b.dims.w)}');
      if (look != null) {
        sig.write(',${look.title},${look.tone},${look.ink},${look.ribbons},${look.ribbon},${look.material},${look.artwork},${look.coverUri},${_photos.containsKey(look.coverUri)}');
      }
    }
    return widgetHash(sig.toString());
  }

  /// 시작 사진(files/home_snapshot.png): 굳힌 책장 그림을 저장해 두고 다음에 켤 때 먼저 보인다
  ui.Image? _snap;
  static Future<File> _snapFile() => homeSnapshotFile();

  Future<void> _loadSnap() async {
    try {
      final f = await _snapFile();
      if (!f.existsSync()) return;
      final img = await decodeImageInLine(await f.readAsBytes());
      if (img == null) return;
      if (!mounted || _atlases.length > 1) {
        img.dispose();
        return;
      }
      setState(() => _snap = img);
      // ignore: avoid_print
      print('[flsnap] 시작 사진 ${img.width}x${img.height}');
    } catch (_) {
      // 없거나 깨졌으면 그냥 진짜 책장을 기다린다
    }
  }

  /// 굳힌 그림 위에 띠로 덧그릴 줄: 미리 보는 줄. 미리 보기 없이 책이 미끄러지는 동안(놓기를 그만둬 제자리로 돌아갈 때, 조작부로 기대기·자세를 바꾼 뒤)은
  /// 굳힌 그림과 모습이 다른 줄(그 밖의 줄은 굳힌 그림 그대로라 책장 전체를 셰이더로 다시 그리지 않는다. 2026-11-19 측정(에뮬): 그 0.23초 동안 프레임마다 0.3~0.45초)
  Set<int> _overlayRows(ShelfPainter p) {
    if (_shown != null) return _previewRows.keys.toSet();
    final c = _case;
    if (!_tweening || c == null || _frozenPainter == null || _frozenSigs.length != _rowSigs.length) return const {};
    return {
      for (var i = 0; i < _rowSigs.length; i++)
        if (_rowSigs[i] != _frozenSigs[i]) i,
      for (var i = 0; i < p.rows.length && i < c.rows.length; i++)
        if (!identical(p.rows[i], c.rows[i])) i,
    };
  }

  /// 시작 사진은 굳힌 그림이 3초 그대로일 때 저장한다(PNG로 읽어 내기가 무겁다: 책을 옮겨 놓자마자 하면 끊겼다).
  /// 꾸미는 동안은 머리글 없이 위로 붙은 책장이라 저장하지 않는다(꾸미기를 마치면 다시 굳히며 저장한다)
  Timer? _snapTimer;
  void _scheduleSnap() {
    _snapTimer?.cancel();
    _snapTimer = Timer(const Duration(seconds: 3), () {
      final img = _shelfImage;
      if (!mounted || img == null || _decorating || _liveYear != null || _drag != null) return;
      _saveSnap(img);
    });
  }

  /// 굳힌 그림을 그린 뒤 바뀐 줄(줄 차례). 줄 수·자리·스킨·표지 사진처럼 모두가 바뀌었거나 절반 넘게 바뀌었으면 null(전체를 다시 그린다)
  List<int>? _changedRows(ShelfPainter p, ui.Image? old, int w, int h) {
    final f = _frozenPainter;
    if (old == null || old.width != w || old.height != h || f == null) return null;
    if (f.look != p.look ||
        !identical(f.photos, p.photos) ||
        f.rows.length != p.rows.length ||
        f.contentTop != p.contentTop ||
        f.bottomInset != p.bottomInset ||
        f.viewport != p.viewport ||
        f.frostedFrom != p.frostedFrom ||
        _frozenSigs.length != _rowSigs.length ||
        _rowSigs.length != p.rows.length) {
      return null;
    }
    // 갈피 올리기로 뺐던(또는 뺄) 탭이 있는 줄도 다시 그린다
    bool hid(RowCase r) => f.hideRibbon != p.hideRibbon && r.books.any((b) => b.id == f.hideRibbon || b.id == p.hideRibbon);
    final changed = [for (var i = 0; i < _rowSigs.length; i++) if (_rowSigs[i] != _frozenSigs[i] || hid(p.rows[i])) i];
    return changed.length * 2 > _rowSigs.length ? null : changed;
  }

  Future<void> _saveSnap(ui.Image img) async {
    try {
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return;
      await (await _snapFile()).writeAsBytes(bytes.buffer.asUint8List(), flush: true);
    } catch (_) {
      // 다음에 굳힐 때 다시 저장한다
    }
  }

  Widget _shelfLayer(ShelfPainter painter, Size size, double dpr) {
    final w = (size.width * dpr).ceil(), h = (size.height * dpr).ceil();
    // 셰이더가 아직 안 올라왔거나 그림이 너무 크면(텍스처 한도) 그대로 그린다
    // 켤 때는 화면에 보이는 만큼만 바로 그린다(한 장으로 굳히면 안 보이는 아래 줄까지 그려 책장이 1초쯤 늦게 뜬다).
    // 가만히 있게 되면(6초 뒤) 또는 밀기 시작하면 그림으로 굳힌다
    _freezeTimer ??= Timer(const Duration(seconds: 6), () {
      if (mounted && !_frozen) setState(() => _frozen = true);
    });
    // 끄는 동안(미리 보기): 들기 전 굳힌 그림 위에, 바뀐 줄과 그 아래 줄(겹치는 띠를 같은 순서로 덮으려고)만 그 띠 크기 그림으로 굳혀 덧놓는다.
    // 놓을 자리가 바뀔 때만 다시 굳히고 프레임마다는 그림 두 장만 옮긴다.
    // 2026-11-18 측정(에뮬레이터, 책 끌 때 프레임마다 GPU): 책장 전체를 셰이더로 다시 그리기 400~500ms → 바뀐 두 줄만 다시 그리기 160~350ms.
    // 미리 보기마다 책장 전체를 새로 굳히기는 0.9~2.7초로 더 무거웠다. 끄는 책은 들기 전 굳힌 그림에서 떠 온다
    final frozen = _shelfImage;
    // 2026-11-19: 띠도 바뀐 곳만 다시 그린다. 같은 선반 빈 곳으로 끌면 0.5DU마다 띠 전체(두 줄)를 셰이더로 다시 굳혀 끄는 손이 드르륵 끊겼다.
    // 바탕(지난 띠 그림 또는 굳힌 책장 그림)과 자세가 다른 책 둘레의 세로 기둥만 그 위에 다시 그리고, 미끄러지는 동안도 그 기둥만 그대로 그린다
    final previews = frozen == null || !ShelfPainter.ready ? const <int>{} : _overlayRows(painter);
    if (frozen != null && previews.isNotEmpty) {
      final only = {for (final i in previews) ...[i, i + 1]};
      final band = painter.bandOf(only, size);
      final topPx = (band.$1 * dpr).floor(), bottomPx = math.min(h, (band.$2 * dpr).ceil());
      final top = topPx / dpr, bandH = (bottomPx - topPx) / dpr;
      final ov = _overlay;
      final onOverlay = ov != null && _overlayTopPx == topPx && _overlayBottomPx == bottomPx && ov.width == w && _overlayPainter != null && setEquals(_overlayPreviews, previews);
      // 기록용: 줄 하나 높이(다시 그린 넓이를 줄 수로)
      final rowH = qaFrames && _geom != null && _geom!.geo.isNotEmpty ? _geom!.geo.first.height : 1.0;
      final base = onOverlay ? _overlayPainter : (frozen.width == w ? _frozenPainter : null);
      final rows = painter.onlyRows(only);
      // 굳힌 그림은 제 높이 그대로 놓는다: 꾸미기에 들고 나며 책장 높이(아래 조작부 몫)가 바뀐 채 미리 보기가 뜨면 새 높이에 눌려 아래 선반이 어긋났다(2026-12-18 에뮬)
      Widget frozenImage() => Positioned(
            left: 0,
            top: 0,
            width: size.width,
            height: frozen.height / dpr,
            child: RawImage(image: frozen, width: size.width, height: frozen.height / dpr, scale: dpr, filterQuality: FilterQuality.none, fit: BoxFit.fill),
          );
      Widget bandImage(ui.Image img) => Positioned(
            left: 0,
            top: top,
            width: size.width,
            height: img.height / dpr,
            child: RawImage(image: img, width: size.width, height: img.height / dpr, scale: dpr, filterQuality: FilterQuality.none, fit: BoxFit.fill),
          );
      // 띠 그림은 지난 띠 그림(없거나 다른 띠면 굳힌 책장 그림)을 바탕으로, 그것과 자세가 다른 책 둘레만 다시 그려 고쳐 간다.
      // 미끄러지는 동안(약 0.25초)도 프레임마다 그 프레임에 움직인 책 둘레만 다시 그린다(처음 바탕과 견주면 밀린 책이 쌓여 다시 그릴 곳이 커졌다)
      final okey = ((only.toList()..sort()).join(','), topPx, bottomPx, identityHashCode(painter.rows), identityHashCode(painter.atlases), painter.look, identityHashCode(painter.photos));
      if (_tweening) _stats?.tweenFrames++;
      if ((ov == null || !onOverlay || _overlayKey != okey) && bottomPx > topPx) {
        final rects = qaTime('drag.rects', () => rows.dirtyRects(previews, base, size));
        if (onOverlay && rects.isEmpty) {
          _overlayKey = okey;
          _overlayPainter = painter.snapshot();
        } else {
          final rec = ui.PictureRecorder();
          final canvas = Canvas(rec)
            ..scale(dpr)
            ..translate(0, -top);
          // 바탕을 화소 그대로 옮기고(띠 위 끝은 화소 경계라 1:1) 바뀐 곳만 다시 그린다
          final src = onOverlay ? ov : frozen;
          canvas.drawImageRect(src, Rect.fromLTWH(0, onOverlay ? 0 : topPx.toDouble(), w.toDouble(), (bottomPx - topPx).toDouble()), Rect.fromLTWH(0, top, w / dpr, bandH),
              Paint()..filterQuality = FilterQuality.none);
          if (rects.isNotEmpty) _RectsPainter(rows, rects).paint(canvas, size);
          final pic = rec.endRecording();
          _overlay = pic.toImageSync(w, bottomPx - topPx);
          _overlayTopPx = topPx;
          _overlayBottomPx = bottomPx;
          _overlayKey = okey;
          _overlayPainter = painter.snapshot();
          _overlayPreviews = previews;
          pic.dispose();
          _stats?.band(rects, size.width, rowH);
          if (ov != null) WidgetsBinding.instance.addPostFrameCallback((_) => ov.dispose());
        }
      }
      final now = _overlay;
      return Stack(fit: StackFit.expand, children: [frozenImage(), if (now != null) bandImage(now)]);
    }
    if (_overlay != null) {
      final o = _overlay!;
      _overlay = null;
      _overlayKey = null;
      _overlayPainter = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => o.dispose());
    }
    if (_shown != null || _tweening || !_frozen || !ShelfPainter.ready || h > 8192 || w > 8192) return CustomPaint(painter: painter);
    final key = (
      _runs.length,
      painter.look,
      painter.rows,
      painter.atlases,
      painter.rowSpots,
      painter.photos,
      painter.bookKeys,
      painter.keys,
      painter.contentTop,
      painter.bottomInset,
      painter.viewport,
      painter.frostedFrom,
      painter.hideRibbon,
      w,
      h,
    );
    if (_shelfImage == null || _shelfKey != key) {
      final now = DateTime.now();
      final rapid = _shelfImage != null && now.difference(_shelfChangedAt) < const Duration(milliseconds: 250);
      _shelfChangedAt = now;
      if (rapid) {
        _settleFreeze?.cancel();
        _settleFreeze = Timer(const Duration(milliseconds: 300), () {
          if (mounted) setState(() {});
        });
        return CustomPaint(painter: painter);
      }
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      final old = _shelfImage;
      // 줄 자리·모습이 그대로인 줄은 지난 그림을 그대로 옮기고 바뀐 줄만 다시 그린다(책을 옮겨 놓은 뒤 두세 줄만 바뀐다: 전에는 놓을 때마다 책장 전체를 다시 그렸다).
      // 2026-11-19 에뮬에서 부분·전체 굳히기 화면이 화소까지 같았다(차이 최대 7/255)
      final changed = _changedRows(painter, old, w, h);
      if (changed != null) {
        canvas.drawImage(old!, Offset.zero, Paint()..filterQuality = FilterQuality.none);
        canvas.scale(dpr);
        // 이 줄들이 그리는 높이 안은 그 줄과 바로 아래 줄을 차례대로 그리면 전체를 그린 것과 같다(ShelfPainter.dirtyRects)
        final rects = painter.dirtyRects(changed.toSet(), null, size);
        if (rects.isNotEmpty) _RectsPainter(painter.onlyRows({for (final i in changed) ...[i, i + 1]}), rects).paint(canvas, size);
      } else {
        canvas.scale(dpr);
        painter.paint(canvas, size);
      }
      final pic = rec.endRecording();
      _shelfImage = pic.toImageSync(w, h);
      _shelfKey = key;
      _frozenPainter = painter.snapshot();
      _frozenSigs = List.of(_rowSigs);
      pic.dispose();
      if (qaFrames) {
        // ignore: avoid_print
        print('[flfreeze] ${changed == null ? 'all' : 'rows $changed'}');
      }
      _scheduleSnap();
      _scheduleWidget();
      // 시작 사진은 진짜 책장이 떴으니 놓는다
      final s0 = _snap;
      if (s0 != null) {
        _snap = null;
        WidgetsBinding.instance.addPostFrameCallback((_) => s0.dispose());
      }
      // 앞 장은 이번 화면이 다 그려진 뒤 놓는다
      if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    return RawImage(image: _shelfImage, width: size.width, height: size.height, scale: dpr, filterQuality: FilterQuality.none, fit: BoxFit.fill);
  }

  final List<Run> _runs = [];
  final List<ui.Image> _atlases = [];
  final List<List<Spot>> _rowSpots = [];
  final List<double> _spaces = [];
  final List<({PlaneKey wall, PlaneKey floor})> _keys = [];
  String _state = '준비 중…';

  /// 줄마다 책이 받는 창빛 그림자(책 id → 면 칸 그림)
  List<Map<String, BookKey>> _bookKeys = const [];

  /// 지금 책장의 책 정보(줄을 다시 만들 때)
  List<Book> _libBooks = const [];

  /// 지난 굽기의 줄별 결과(굽기 열쇠 → 그림·그림자 열쇠·갈피 손실). 다음 굽기에서 바뀌지 않은 줄은 그대로 쓴다
  Map<String, _RowDone> _rowDone = {};

  /// 받아 온 표지 사진(주소 → 그림). 받는 대로 다시 그린다(그 전까지는 코드로 그린 장정)
  Map<String, CoverPhoto> _photos = const {};
  bool _busy = false;

  /// 줄 가운데 맨 끝 몇 줄이 잠긴 칸인지
  int _lockedCount = 0;
  BakeCase? _case;
  ShaderSlots? _gridSlots;
  ShaderSlots? _bakeSlots;

  @override
  void initState() {
    super.initState();
    shelfRefresh.addListener(_refresh);
    spineLooks.addListener(_spineLookChanged);
    lookArrived.addListener(_lookArrived);
    focusBookOnShelf.addListener(_focusBook);
    showYearOnShelf.addListener(_showYear);
    LibraryModel.instance.addListener(_libraryChanged);
    Onboarding.instance.addListener(_onbChanged);
    BookcaseStore.instance.addListener(_bookcasesChanged);
    SyncService.instance.addListener(_syncChanged);
    AppNav.instance.shelfBack = _shelfBack;
    // 환불로 쓸 수 있는 선반 칸이 줄면 그 칸을 닫는다(책은 내 책에 보관)
    if (iapOn) EntitlementStore.instance.addListener(_entitlementChanged);
    // 앱을 켤 때의 구독 상태를 위젯에 알린다(구독이 앱 밖에서 끝났을 수 있다)
    if (iapOn) setShelfWidgetLocked(!EntitlementStore.instance.plus);
    if (!BookcaseStore.instance.loaded) BookcaseStore.instance.load();
    _loadSnap();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    WidgetsBinding.instance.addObserver(this);
    // 가만히 있으면 아래(하단 탭 · 작은 타이머 · 덮개 · 시스템 막대)를 비운다: 내려도 되는지는 이 화면이 정한다
    IdleBars.instance.canHide = _canIdle;
    IdleBars.instance.poke();
    MiniTimerPlace.instance.addListener(_applyStartBars);
  }

  /// 앱이 앞으로 오면 받지 못한 표지를 다시 받아 본다. 뒤로 가면 다시 받기를 멈춘다
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 끄는 중에 앱이 뒤로 가면 끌기를 그만둔다(책은 제자리로, 꾸미기는 그대로). 기기 뒤로와 같은 모양
    // (2026-12-16 QA: 끌다 홈으로 나갔다 오면 책이 공중에 뜬 채 남았다)
    if (state != AppLifecycleState.resumed) _dropHold();
    // 머리 손잡이 · 두 손가락 줄이기도 같다: 취소 이벤트가 안 오면 손잡이가 다시 안 잡히고 책장이 안 밀린 채로 남는다(2026-12-17 QA)
    if (state != AppLifecycleState.resumed) {
      _headPointer = null;
      if (_head != null) _headCancel();
      _pagerKey.currentState?.cancelTouch();
    }
    if (state == AppLifecycleState.resumed) {
      _retryCovers(reset: true);
      // 뒤로 가 있는 동안 책장을 굽다 실패했으면 다시
      if (_failed) _refresh();
    } else if (state == AppLifecycleState.paused) {
      _coverRetry?.cancel();
      _coverRetry = null;
    }
  }

  /// 받지 못한 표지(인터넷 없이 복원·추가한 책은 코드로 그린 표지로 그렸다)를 앱이 앞으로 올 때와 잠시 뒤마다(30초부터 10분까지 늘려 가며) 다시 받는다.
  /// 받는 대로 책장을 다시 그린다(2026-11-16 QA 현우 F2: 인터넷이 돌아와도 앱을 다시 켜야 표지가 돌아왔다)
  Timer? _coverRetry;
  int _coverTries = 0;

  void _retryCovers({bool reset = false}) {
    if (reset) _coverTries = 0;
    _coverRetry?.cancel();
    _coverRetry = null;
    if (!mounted) return;
    // 못 받은 표지, 그리고 '실물'인데 책등 사진만 못 받은 표지
    final missing = [
      for (final b in _libBooks)
        if (b.coverArtUri case final u? when !_photos.containsKey(u) || (_photos[u]!.spineMissed && spineLooks.of(b.id) == SpineLook.photo)) b,
    ];
    if (missing.isEmpty) return;
    _loadCovers(missing, again: true);
    _coverRetry = Timer(Duration(seconds: math.min(600, 30 << math.min(_coverTries, 5))), _retryCovers);
    _coverTries++;
  }

  /// 서재(갈피·장정·책 정보)가 바뀌면 책장 모습도 바뀔 수 있다: 책장에 보이는 값만 모은 열쇠가 바뀌었을 때만 다시 만든다
  /// (2026-11-15 QA: 갈피를 남겨도 책을 하나 더 넣기 전까지 갈피 탭이 안 보였다). 바뀌지 않은 줄의 구운 그림은 그대로 쓴다
  String? _lookSig;
  void _libraryChanged() {
    final model = LibraryModel.instance;
    if (!model.loaded) return;
    final sig = shelfLookSignature(model.lib);
    final changed = _lookSig != null && sig != _lookSig;
    _lookSig = sig;
    // DB에 다 쓴 뒤 읽는다(서재 모델은 먼저 바뀌고 쓰기는 뒤따른다)
    if (changed) model.flushPending().then((_) => _refresh());
  }

  // 표지 색·두께·갈피 색이 새로 맞춰졌다: 줄을 서재에서 다시 만들어 굽는다(굽는 중이면 끝난 뒤)
  bool _again = false;
  void _refresh() {
    if (!mounted) return;
    if (_busy) {
      _again = true;
      return;
    }
    _rebuild = true;
    _run();
  }

  /// 다음 굽기에서 줄을 서재로부터 새로 만든다(그동안 화면은 지난 줄·그림 그대로: 둘은 굽기가 끝날 때 함께 바꾼다)
  bool _rebuild = false;

  /// 마지막 굽기가 예외로 끝났다(앱이 뒤로 간 사이 그림을 못 만듦 · 저장 공간이 꽉 참 등). 앞으로 올 때와 잠시 뒤 다시 한다
  bool _failed = false;
  int _failures = 0;
  Timer? _failRetry;

  /// 책장을 (다시) 굽는다. 예외가 나도 '굽는 중'에 갇히지 않는다(2026-12-17 QA: 한 번 실패하면 앱을 다시 켤 때까지 책 추가 · 동기화가 책장에 안 보였다)
  Future<void> _run() async {
    if (_busy) return;
    _failRetry?.cancel();
    _failRetry = null;
    try {
      await _runOnce();
      _failed = false;
      _failures = 0;
    } catch (e, st) {
      ErrorLog.instance.capture(e, st);
      if (!mounted) return;
      _rebuild = true;
      _failed = true;
      _failures++;
      setState(() {
        _busy = false;
        // 지난해 책장을 아직 열지 못했으면 그만둔다(넘기기가 막힌 채로 남지 않게)
        if (_liveYear == null) _yearEdit = null;
      });
      if (_failures <= 5) _failRetry = Timer(Duration(seconds: 2 * _failures), _refresh);
    }
  }

  Future<void> _runOnce() async {
    setState(() {
      _busy = true;
      _state = '굽는 중…';
    });
    final t0 = DateTime.now();
    // 셰이더는 빌드할 때 미리 컴파일돼 있다(impellerc). 여기서는 읽어 올리기만 한다
    // 서재(SQLite)에서 책과 자리를 읽어 줄을 만든다. 비어 있으면 보기 책을 넣는다
    await prepareFirstShelf();
    // 읽는 동안 배치를 쓰면(여러 권 넣기 · 빠른 꽂기) 읽은 배치는 낡았다: 배치는 받지 않는다(그 쓰기가 다시 그리기를 한 번 더 부른다, 2026-12-16 QA)
    final edit = _yearEdit, place = _placement;
    final since = place.rev;
    final lib = await place.read();
    place.adopt(lib, since: since);
    if (edit == null) _syncOnboarding(lib);
    // 로딩 화면 글: 서재를 다 읽고 책장을 그리기 시작한다('책을 진열하는 중' → '책장을 정리하는 중')
    if (startStep.value == 2) startStep.value = 3;
    _loadCovers(lib.books);
    // 못 받은 표지는 잠시 뒤 다시(앞서 걸어 둔 다시 받기가 있으면 그대로)
    _coverRetry ??= Timer(const Duration(seconds: 30), _retryCovers);
    final shelves = placeShelves(lib);
    // 마지막 선반 아래 잠긴 칸(여섯 칸까지): 흐린 예시 책. 예시 줄은 세 줄을 돌려 쓴다
    final locked = [if (edit == null) for (var i = 0; i < lockedShelfCount(shelves.length); i++) await lockedRow(i)];
    final lockedCount = locked.length;
    final rebuild = _rebuild;
    _rebuild = false;
    final c = _case != null && !rebuild ? _case! : BakeCase([
      for (var i = 0; i < shelves.length; i++) rowFromBooks(shelves[i], lib.books, rowSpace, top: i == 0, last: i == shelves.length - 1 && locked.isEmpty),
      for (var i = 0; i < locked.length; i++) rowFromBooks(locked[i].bodies, locked[i].books, rowSpace, last: i == locked.length - 1),
      probeRow(),
    ]);
    await ShelfPainter.load();
    final gridSlots = _gridSlots ??= await ShaderSlots.load('shaders/grid.frag', gridUniformNames);
    final bakeSlots = _bakeSlots ??= await ShaderSlots.load('shaders/bake.frag', bakeUniformNames);
    final loadMs = DateTime.now().difference(t0).inMilliseconds;

    await loadBakeCache();
    final rows = <RowRun>[];
    final images = <ui.Image>[];
    final spots = <List<Spot>>[];
    final spaces = <double>[];
    final keys = <({PlaneKey wall, PlaneKey floor})>[];
    final bookKeys = <Map<String, BookKey>>[];
    final done = <String, _RowDone>{};
    final sigs = <String>[];
    for (var ri = 0; ri < c.rows.length; ri++) {
      final r = c.rows[ri];
      final probe = ri == c.rows.length - 1; // 맨 뒤는 값 확인용(시간에 넣지 않는다)
      final key = bakeKey(r);
      sigs.add('$key|${_looksSig(r)}');
      // 지난번과 같은 줄(책을 옮긴 줄 말고는 다 그렇다): 구운 그림·그림자 열쇠·갈피 손실을 그대로 쓴다(다시 읽거나 굽지 않는다)
      final kept = probe ? null : _rowDone[key] ?? done[key];
      if (kept != null) {
        r.tabLoss = kept.tabLoss;
        done[key] = kept;
        images.add(kept.image.clone());
        spots.add(kept.at);
        spaces.add(r.space);
        keys.add(kept.keys);
        bookKeys.add(kept.bookKeys);
        rows.add(RowRun(r.items.length, kept.image.width, kept.image.height, 0, 0));
        continue;
      }
      // 같은 값으로 구워 담아 둔 그림이 있으면 굽지 않는다(row_bake)
      final b = (await bakeRow(gridSlots, bakeSlots, c, r, probe: probe, stamp: true))!;
      images.add(b.image);
      if (probe) continue;
      final row = _RowDone(b.image.clone(), b.at, b.keys, b.bookKeys, r.tabLoss);
      done[key] = row;
      spots.add(b.at);
      spaces.add(r.space);
      keys.add(b.keys);
      bookKeys.add(b.bookKeys);
      rows.add(RowRun(r.items.length, b.image.width, b.image.height, b.gridMs, b.bakeMs));
    }
    final run = Run(rows, loadMs, DateTime.now().difference(bootAt).inMilliseconds);
    // ignore: avoid_print
    print('[fltotal] rows ${rows.length} bake ${run.bakeTotal}ms (grid ${run.gridTotal}) load ${run.loadMs}ms sinceBoot ${run.sinceBoot}ms');
    // 첫 책장을 다 그렸다: 앱 틀의 시작 그림 덮개를 걷는다(app/startup.dart)
    shelfReady.value = true;

    if (!mounted) {
      for (final i in images) {
        i.dispose();
      }
      return;
    }
    // 굽는 사이 지난해 책장 고치기를 시작했거나 마쳤다: 다른 책장의 줄이라 쓰지 않고 다시 굽는다
    if (!identical(edit?.store, _yearEdit?.store)) {
      for (final i in images) {
        i.dispose();
      }
      for (final e in done.entries) {
        if (!identical(_rowDone[e.key], e.value)) e.value.image.dispose();
      }
      _busy = _again = false;
      _refresh();
      return;
    }
    final opened = edit != null && _liveYear == null;
    final closed = edit == null && _liveYear != null;
    setState(() {
      _liveYear = edit?.year;
      _case = c;
      _lockedCount = lockedCount;
      for (final i in _atlases) {
        i.dispose();
      }
      _atlases
        ..clear()
        ..addAll(images);
      _rowSpots
        ..clear()
        ..addAll(spots);
      _spaces
        ..clear()
        ..addAll(spaces);
      _keys
        ..clear()
        ..addAll(keys);
      _bookKeys = bookKeys;
      for (final e in _rowDone.entries) {
        if (!identical(done[e.key], e.value)) e.value.image.dispose();
      }
      _rowDone = done;
      _rowSigs = sigs;
      _runs.add(run);
      _libBooks = lib.books;
      _state = '${_runs.length}번째';
      _busy = false;
      // 갈피 올리기: 꽂은 갈피가 이번 줄에 들어왔으면 바탕에서 그 탭만 빼고 위 겹이 올린다(동작 줄이기면 그냥 제자리에 보인다)
      final want = _riseWant;
      if (want != null && DateTime.now().difference(want.at) < const Duration(seconds: 15) && _hasRibbon(c.rows, want.id)) {
        _riseWant = null;
        if (!_reduceMotion) {
          _riseId = want.id;
          _rise.value = 0;
        }
      }
    });
    // 새 바탕 그림이 한 번 그려지고(그 프레임은 무겁다) 윤곽 빛 넘기기가 끝난 뒤 올린다
    if (_riseId != null && !_rise.isAnimating) {
      WidgetsBinding.instance.addPostFrameCallback((_) => Timer(const Duration(milliseconds: 350), () {
            if (mounted && _riseId != null && !_rise.isAnimating) _rise.forward(from: 0);
          }));
    }
    // 새 그림이 나왔으니 미리 보기는 걷는다(미리 보는 줄은 지난 그림의 자리를 쓰고 있었다). 끄는 중이면 다음 손가락 움직임에 다시 만든다
    _dragTarget = null;
    _dropCache.clear();
    _rowCache.clear();
    _clearPreview();
    if (_again) {
      _again = false;
      _refresh();
    }
    if (opened) WidgetsBinding.instance.addPostFrameCallback((_) => _yearReady());
    if (closed) WidgetsBinding.instance.addPostFrameCallback((_) => _yearClosed());
    if (showYearOnShelf.value != null) WidgetsBinding.instance.addPostFrameCallback((_) => _showYear());
    // 보여 달라던 책이 이번 굽기로 줄에 들어왔으면 그리로(줄 자리는 다음 화면을 그릴 때 정해진다)
    if (_pendingFocus != null) WidgetsBinding.instance.addPostFrameCallback((_) => _tryFocus());
  }

  void _entitlementChanged() {
    enforceShelfLimit().catchError((Object _) => 0);
    setShelfWidgetLocked(!EntitlementStore.instance.plus);
    if (!mounted) return;
    if (_skinPreview) {
      // 미리 보던 중에 구독했으면 보던 모양이 곧 고른 모양이다
      if (!skinLocked(skinChoice)) setState(() => _endSkinPreview());
      return;
    }
    // 구독이 시작되거나 끝났다: 구독 모양을 고른 값대로, 또는 기본 모양으로 다시 보인다(고른 값은 지우지 않는다)
    if (syncSkinEntitlement()) {
      dropHomeSnapshot();
      shelfRefresh.value++;
      setState(() {});
    }
  }

  /// 다른 폰에서 고른 선반 · 벽지 · 옆면을 받았다(store/adopt_prefs): 책장을 그 모양으로 다시 굽는다
  void _lookArrived() {
    if (!mounted) return;
    if (_skinPreview) {
      // 잠긴 모양을 미리 보는 중: 보던 것을 그대로 두고, 미리 보기를 끝내면 받은 모양으로 돌아간다
      _skinBeforePreview = shownSkin(wantedSkin);
      return;
    }
    syncSkinEntitlement();
    if (_decorating) {
      _skinChanged = true; // 다시 굽기는 꾸미기를 마칠 때
    } else {
      dropHomeSnapshot();
      shelfRefresh.value++;
    }
    setState(() {});
  }

  void _openLocked() => showShelfAccess(context, fallbackShelfCount: _rowSpots.length - _lockedCount);

  /// 책 옆면 모양(꾸미기 › 디자인 '책 옆면', 책마다)이 바뀌었다: 표지 사진을 그 모양으로 다시 준비한다(실물이면 책등 사진도 받는다). 오는 대로 바꿔 그린다
  void _spineLookChanged() {
    if (mounted) _loadCovers(_libBooks, again: true);
  }

  /// 이 책들의 표지 사진을 받는다(기기에 있으면 바로). 하나 올 때마다 다시 그린다.
  /// '실물'을 골랐는지는 넘겨받은 책으로 본다: 처음 그릴 때는 [_libBooks]가 아직 비어 있어 책등 사진 없이 받아 두고
  /// 다시 받지 않았다(2026-12-18 사용자 '실물로 하다가 앱 나갔다 오니까 실물 빠져' — 앱을 다시 켜면 단색으로 보였다)
  bool _pruned = false;
  void _loadCovers(Iterable<Book> books, {bool again = false}) {
    if (!_pruned) {
      _pruned = true;
      pruneCoverCache();
    }
    final t0 = DateTime.now();
    final uris = {for (final b in books) ?b.coverArtUri};
    var left = uris.length;
    final spineFor = spinePhotoCovers(books);
    for (final uri in uris) {
      if (!again && !coverNeedsLoad(_photos[uri], spine: spineFor.contains(uri))) {
        left--;
        continue;
      }
      loadCoverPhoto(uri, withSpine: spineFor.contains(uri)).then((photo) {
        // 먼저 부른 '책등 없는' 읽기가 늦게 끝나면 책등까지 찾은 그림을 덮지 않는다
        final late = photo != null && !photo.spineAsked && (_photos[uri]?.spineAsked ?? false);
        if (photo != null && !late && mounted) setState(() => _photos = {..._photos, uri: photo});
        if (--left == 0) debugPrint('[flcover] ${uris.length} covers ${DateTime.now().difference(t0).inMilliseconds}ms got ${_photos.length}');
      });
    }
  }

  @override
  void dispose() {
    MiniTimerPlace.instance.removeListener(_applyStartBars);
    if (IdleBars.instance.canHide == _canIdle) {
      IdleBars.instance.canHide = null;
      IdleBars.instance.stop();
    }
    _scroll.dispose();
    _shelfImage?.dispose();
    _overlay?.dispose();
    _settleFreeze?.cancel();
    _snap?.dispose();
    _freezeTimer?.cancel();
    _widgetTimer?.cancel();
    _snapTimer?.cancel();
    _dragSprite?.image.dispose();
    _tweenTicker?.dispose();
    _autoScroll?.cancel();
    _coverRetry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    shelfRefresh.removeListener(_refresh);
    spineLooks.removeListener(_spineLookChanged);
    lookArrived.removeListener(_lookArrived);
    focusBookOnShelf.removeListener(_focusBook);
    showYearOnShelf.removeListener(_showYear);
    _yearTimer?.cancel();
    LibraryModel.instance.removeListener(_libraryChanged);
    Onboarding.instance.removeListener(_onbChanged);
    _coachTimer?.cancel();
    _nextTimer?.cancel();
    _rise.dispose();
    _coachCover.dispose();
    _coachSheet.dispose();
    BookcaseStore.instance.removeListener(_bookcasesChanged);
    SyncService.instance.removeListener(_syncChanged);
    if (AppNav.instance.shelfBack == _shelfBack) AppNav.instance.shelfBack = null;
    _failRetry?.cancel();
    if (iapOn) EntitlementStore.instance.removeListener(_entitlementChanged);
    if (_decorating || _takeOn) MiniTimerPlace.instance.setHidden(false);
    for (final i in _atlases) {
      i.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => qaProbe('home', _qaBuild(context));

  Widget _qaBuild(BuildContext context) {
    final r = _runs.isEmpty ? null : _runs.last;
    // 아래 안전 여백은 시스템 아래 막대를 숨긴 동안(IdleBars)에도 숨기기 전 값: 줄 자리가 바뀌어 책장을 다시 그리지 않게
    final pad0 = MediaQuery.paddingOf(context);
    final pad = pad0.copyWith(bottom: IdleBars.instance.stableBottom(pad0.bottom));
    final scale = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);
    Widget header([double opacity = 1]) => Opacity(
      opacity: opacity,
      child: MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: scale),
      child: _Header(
        year: DateTime.now().year,
        // 측정 메뉴: 제목을 길게 누르면 다시 굽고 시간을 알린다(지금 앱 측정 번들의 책장 메뉴 자리). 시험 빌드(QA_FRAMES)에서만
        onLongPress: !qaFrames || _busy ? null : _run,
        onDecorate: () => _enterDecorate(),
        onAdd: _openPlace,
        icons: !_decorating,
        status: r == null ? _state : '굽기 ${r.bakeTotal}ms | 켠 뒤 ${r.sinceBoot}ms',
      ),
    ),
    );
    final ready = _atlases.length > 1 && _rowSpots.length == _spaces.length;
    final startOn = ready && _startOn;
    _syncStartBars(startOn);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final snap = _snap;
    // 지금 책장 쪽(머리글 불투명도: 모아 보기로 줄이면 사라진다)
    // 지금 앱: 스크롤 영역은 상태 표시줄 아래부터(위로 올라간 책은 상태 표시줄 밑에서 잘린다)
    // 상태 표시줄 칸은 맨 윗줄 벽만 그대로 그린 띠(멈춰 있다): 바탕 색 한 장이면 종이 결이 상태 표시줄 아래에서 시작해 금이 보였다(2026-11-25).
    // 밀어 올리면 책은 그 띠 밑으로 들어간다(결끼리 맞닿아 금이 보이지 않는다). 쪽 안에 있어 모아 보기에서 쪽과 함께 작아진다
    Widget shelfPage(double headerOpacity) => LayoutBuilder(
                  builder: (context, box) {
                    // 꾸미는 동안 머리줄 자리는 꾸미기 맨 위 줄(같은 높이)이 덮는다: 책장 자리는 그대로
                    final contentTop = pad.top + homeHeaderHeight;
                    final bottomInset = navigationShelfReserve + pad.bottom;
                    final m = makeMetrics(box.maxWidth);
                    final n = _rowSpots.length;
                    final geo = computeRows(n, m.scale, viewportHeight: box.maxHeight - contentTop, bottomInset: bottomInset, real: n - _lockedCount);
                    // 잠긴 칸까지 다 보이게 세로로 넘긴다(머리줄도 함께, 지금 앱 홈 스크롤)
                    final last = geo.isEmpty ? null : geo.last;
                    // 끝 여백(지금 앱 contentEnd): 판 그늘 몫과 하단바 블록 + 덮개 0.6 중 큰 것
                    final tail = math.max((shelfCastExtent + 8) * m.scale, pad.bottom + TabBarStyle.gap + TabBarStyle.height + TabBarStyle.fade * 0.6);
                    // 꾸미는 동안은 아래 조작부 뒤에 숨는 줄도 위로 밀어 볼 수 있게 끝 여백을 늘린다(책을 고른 조작부 약 330에 여유를 둬 360, 큰 글씨면 화면의 62%까지)
                    final panelH = largeText(context) ? MediaQuery.sizeOf(context).height * 0.62 : 360.0;
                    final height = math.max(box.maxHeight, last == null ? 0.0 : contentTop + last.top + last.height + tail + (_decorating ? panelH : 0));
                    final lockedFrom = n - _lockedCount;
                    _geom = (m: m, geo: geo, contentTop: contentTop, lockedFrom: lockedFrom);
                    final strip = ShelfPainter(
                      rows: _shown?.rows ?? _case!.rows,
                      atlases: _shown?.atlases ?? _atlases,
                      rowSpots: _shown?.spots ?? _rowSpots,
                      spaces: _spaces,
                      keys: _shown?.keys ?? _keys,
                      contentTop: contentTop,
                      bottomInset: bottomInset,
                      viewport: box.maxHeight,
                      frostedFrom: lockedFrom,
                      look: '${skinChoice.key}|${spineLooks.key}',
                      only: const {0},
                      wallOnly: true,
                    );
                    final shelf = ShelfPainter(
                      rows: _moving(_shown?.rows ?? _case!.rows),
                      atlases: _shown?.atlases ?? _atlases,
                      rowSpots: _shown?.spots ?? _rowSpots,
                      spaces: _spaces,
                      photos: _photos,
                      bookKeys: _shown?.bookKeys ?? _bookKeys,
                      keys: _shown?.keys ?? _keys,
                      contentTop: contentTop,
                      bottomInset: bottomInset,
                      viewport: box.maxHeight,
                      frostedFrom: lockedFrom,
                      look: '${skinChoice.key}|${spineLooks.key}',
                      hideRibbon: _riseId,
                    );
                    return Stack(children: [
                    ClipRect(
                    clipper: _BelowTop(pad.top),
                    child: NotificationListener<ScrollStartNotification>(
                      onNotification: (_) {
                        if (!_frozen) setState(() => _frozen = true);
                        return false;
                      },
                      child: SingleChildScrollView(
                        key: _viewportKey,
                        controller: _scroll,
                        physics: _head != null || _grab != null || _pinching ? const NeverScrollableScrollPhysics() : null,
                        child: SizedBox(
                          width: box.maxWidth,
                          height: height,
                          child: Stack(
                            children: [
                              // 책장은 화면 밀도 크기의 그림 한 장으로 한 번 그려 두고 밀 때는 옮기기만 한다(지금 앱 줄 캔버스와 같은 생각).
                              // 그대로 두면 밀 때마다 빛 셰이더를 모두 다시 돌려 에뮬에서 16fps였다. 셰이더 좌표는 그리는 면 기준이라 결과 화소는 같다
                              Positioned.fill(
                                child: RepaintBoundary(
                                  child: _shelfLayer(
                                    shelf,
                                    Size(box.maxWidth, height),
                                    MediaQuery.devicePixelRatioOf(context),
                                  ),
                                ),
                              ),
                              // 첫 갈피가 책 속에서 올라온다(바탕 그림은 그 탭을 빼고 그렸다). 다 올라오면 바탕에 다시 넣는다
                              if (_riseId case final rid?)
                                Positioned.fill(
                                  key: const ValueKey('rise'),
                                  child: IgnorePointer(child: RepaintBoundary(child: CustomPaint(painter: _RisePainter(shelf, rid, _riseCurve)))),
                                ),
                              // 고른 책 윤곽 빛(지금 앱 SelectGlow): 바깥으로 흰 얇은 선과 좁은 그림자 번짐, 책 면은 덮지 않고 바닥 면 아래로 새지 않는다
                              // 겹쳐 그리는 것은 있다 없다 하므로 키를 단다(없으면 아래 누르기 층이 새로 만들어져 끌던 손가락이 끊긴다)
                              // 책장과 같은 줄(미리 보기·미끄러지는 중)로 잰다: 확정된 배치로 재면 돌리거나 기댈 때 테두리만 먼저 가 있거나 제자리에 남았다(2026-12-17)
                              if (_drag == null ? _outlineOf(_decorating ? _editId : _popId, shelf.rows) : null case final path?)
                                Positioned.fill(key: const ValueKey('glow'), child: IgnorePointer(child: CustomPaint(painter: GlowPainter(path, _geom!.m.scale)))),
                              // 끄는 책: 잡은 책 윤곽이 손가락을 따라간다(놓을 수 없는 자리면 붉게)
                              if (_drag case final d?)
                                Positioned.fill(
                                  key: const ValueKey('drag'),
                                  child: IgnorePointer(
                                    child: CustomPaint(painter: _DragPainter(d.path, _dragNow - d.start, _geom!.m.scale, _dragOk, _shelfImage, MediaQuery.devicePixelRatioOf(context), _dragSprite)),
                                  ),
                                ),
                              // 누르기: 책 정보 시트(꾸미는 중이면 고르기), 꾹 누르기: 꾸미기
                              Positioned.fill(
                                key: const ValueKey('touch'),
                                // 꾸미는 중에는 책에 닿는 순간 잡는다(머리 손잡이처럼 Listener, 잡는 동안 스크롤을 끈다): 움직이면 바로 옮기고, 그대로 떼면 고르기
                                child: Listener(
                                  behavior: HitTestBehavior.translucent,
                                  onPointerDown: _grabDown,
                                  onPointerMove: _grabMove,
                                  onPointerUp: _grabUp,
                                  onPointerCancel: _grabCancel,
                                  child: RawGestureDetector(
                                  behavior: HitTestBehavior.translucent,
                                  // 화면 읽기에는 이름 없는 화면 전체 칸으로 잡혔다(2026-11-16 QA 영숙 F10): 책 누르기는 아래 책 칸이, 옮기기는 꾸미기 조작부가 맡는다
                                  excludeFromSemantics: true,
                                  gestures: {
                                    TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                                      TapGestureRecognizer.new,
                                      (g) => g.onTapUp = (e) => _onTap(e.localPosition),
                                    ),
                                    // 꾹 눌러(지금 앱 motion.longPress 350ms) 책을 집으면 꾸미기가 시작되고 손가락을 따라 옮긴다(놓으면 그 자리로)
                                    LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                                      () => LongPressGestureRecognizer(duration: const Duration(milliseconds: 350)),
                                      (g) => g
                                        ..onLongPressStart = ((e) {
                                          // 꾸미는 중 책에 닿은 손가락은 잡기가 맡는다
                                          if (_grab != null) return;
                                          _beginDrag(e.localPosition);
                                          if (_drag == null) return;
                                          _lpDrag = true;
                                          _dragGlobal = e.globalPosition;
                                          _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _autoScrollTick());
                                        })
                                        ..onLongPressMoveUpdate = ((e) {
                                          if (!_lpDrag) return;
                                          _dragGlobal = e.globalPosition;
                                          _moveDrag(_contentAt(e.globalPosition) ?? e.localPosition);
                                        })
                                        ..onLongPressEnd = ((_) {
                                          if (!_lpDrag) return;
                                          _lpDrag = false;
                                          _endDrag();
                                        })
                                        ..onLongPressCancel = (() {
                                          if (!_lpDrag) return;
                                          _lpDrag = false;
                                          _cancelDrag();
                                        }),
                                    ),
                                  },
                                ),
                                ),
                              ),
                              // 화면 읽기용 책 칸(누르기는 아래 누르기 층이 받는다: 이 칸은 손가락을 가로채지 않는다)
                              if (_drag == null && _head == null)
                                for (final (i, b) in _bookSemantics().indexed)
                                  Positioned.fromRect(
                                    key: ValueKey('sem:${b.id}'),
                                    rect: b.rect,
                                    child: Semantics(
                                      container: true,
                                      sortKey: OrdinalSortKey(1.0 + i),
                                      button: true,
                                      selected: _decorating && _editId == b.id,
                                      label: b.label,
                                      onTap: () => _tapBook(b.id),
                                      customSemanticsActions: _decorating
                                          ? {_moveLeft: () => _moveByA11y(b.id, -1), _moveRight: () => _moveByA11y(b.id, 1)}
                                          : null,
                                      child: const SizedBox.expand(),
                                    ),
                                  ),
                              // 표지 책 머리 손잡이: 보이는 점은 작게, 잡는 칸은 넓게. 끄는 동안 손가락을 따라 실제로 된 각도만큼 옮겨 가고, 제자리와 가는 선으로 잇는다
                              if (_handlePoint(shelf.rows) case final hp?) ...[
                                if (_headOff.distance >= 2)
                                  Positioned.fill(key: const ValueKey('tether'), child: IgnorePointer(child: CustomPaint(painter: _TetherPainter(hp, hp + _headOff)))),
                                Positioned(
                                  key: const ValueKey('handle'),
                                  left: hp.dx + _headOff.dx - _handleHit / 2,
                                  top: hp.dy + _headOff.dy - _handleHit / 2,
                                  width: _handleHit,
                                  height: _handleHit,
                                  child: Semantics(
                                    container: true,
                                    sortKey: const OrdinalSortKey(50000),
                                    label: '머리 손잡이: 위아래로 끌면 뒤로 젖히기, 좌우로 끌면 돌리기',
                                    // 닿는 순간 잡는다(지금 앱 manualActivation): 손가락 이벤트를 바로 받고, 잡는 동안은 스크롤을 끈다(스크롤 끌기가 손잡이를 가로채지 않게)
                                    child: Listener(
                                      behavior: HitTestBehavior.opaque,
                                      onPointerDown: (e) {
                                        if (_headPointer == null && _headBegin()) _headPointer = e.pointer;
                                      },
                                      onPointerMove: (e) {
                                        if (e.pointer == _headPointer) _headMove(e.delta);
                                      },
                                      onPointerUp: (e) {
                                        if (e.pointer != _headPointer) return;
                                        _headPointer = null;
                                        _headEnd();
                                      },
                                      onPointerCancel: (e) {
                                        if (e.pointer != _headPointer) return;
                                        _headPointer = null;
                                        _headCancel();
                                      },
                                      child: Center(child: _Knob(scale: _geom!.m.scale)),
                                    ),
                                  ),
                                ),
                              ],
                              // 머리줄은 책장과 함께 스크롤한다(2026-11-04 '상단 라인은 고정이 아니야').
                              // 자식 목록 자리는 그대로 둔다(있다 없다 하면 뒤의 누르기 층이 새로 만들어져 끌던 손가락이 끊긴다)
                              // 화면 읽기는 머리줄을 책보다 먼저 읽는다(2026-11-16 QA 영숙 F11: '내 정보'가 책 뒤로 밀렸다).
                              Positioned(
                                left: 0,
                                right: 0,
                                top: pad.top,
                                child: _decorating
                                    ? const SizedBox.shrink()
                                    : Semantics(
                                        container: true,
                                        explicitChildNodes: true,
                                        sortKey: const OrdinalSortKey(0),
                                        child: switch (_liveYear) {
                                          // 고치는 동안 그해 쪽의 머리줄과 같은 모양(누르는 것은 그해 쪽이 맡는다)
                                          final y? => YearHeader(year: y, editable: true),
                                          _ => header(headerOpacity),
                                        },
                                      ),
                              ),
                              // 잠긴 칸: 가운데 자물쇠, 누르면 선반 한 칸 더 열기
                              for (var i = lockedFrom; i < n && i < geo.length; i++)
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  top: contentTop + geo[i].top,
                                  height: geo[i].height,
                                  child: Semantics(
                                    container: true,
                                    sortKey: OrdinalSortKey(100000.0 + i),
                                    button: true,
                                    label: '잠긴 선반, 눌러서 열기',
                                    onTap: _openLocked,
                                    excludeSemantics: true,
                                    // 하단 탭이 내려간 동안 그 자리의 첫 누르기는 탭만 올린다(탭 자리 밑이 잠긴 칸, 2026-12-16 QA)
                                    child: IdleTapGuard(
                                      bar: pad.bottom + TabBarStyle.navHeight,
                                      child: Pressable(
                                        onPress: _openLocked,
                                        child: const Center(child: LockIcon()),
                                      ),
                                    ),
                                  ),
                                ),
                              // 모아 보기로 줄이면 잠긴 칸은 벽으로 덮는다: 화면 끝에서 잘려 마지막 선반 밑에 회색 띠로 남았다(2026-12-25 사용자 '2027쪽 맨 밑이 이상하네')
                              if (headerOpacity < 1 && lockedFrom > 0 && lockedFrom < geo.length)
                                Positioned(
                                  key: const ValueKey('overview-locked-cover'),
                                  left: 0,
                                  right: 0,
                                  top: contentTop + geo[lockedFrom].top,
                                  bottom: 0,
                                  child: IgnorePointer(child: ColoredBox(color: shelfWallColor.withValues(alpha: 1 - headerOpacity))),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    ),
                    if (pad.top > 0)
                      Positioned(left: 0, right: 0, top: 0, height: pad.top, child: IgnorePointer(child: ClipRect(child: CustomPaint(painter: strip)))),
                    ]);
                  },
                );
    // 꾸미는 동안은 책장을 조금 위로(꾸미기 맨 위 줄이 머리줄보다 낮다: 줄과 책장 사이가 넓었다, 2026-11-20 사용자 '밑에 책장 조금 위로 올려').
    // 배치(줄 높이 · 굽기)는 그대로 두고 그린 자리만 옮긴다(누르기 · 끌기도 같이 옮겨진다)
    Widget liftedPage(double headerOpacity) => TweenAnimationBuilder<double>(
          // 머리줄이 꾸미기 줄보다 낮으면 움직이지 않는다(머리줄을 52로 줄인 뒤로는 올라가지 않고 4 내려갔다, 2026-12-17 QA)
          tween: Tween(end: _decorating ? math.max(0.0, homeHeaderHeight - decoBarHeight) : 0),
          duration: _reduceMotion ? Duration.zero : const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          builder: (_, dy, child) => Transform.translate(offset: Offset(0, -dy), child: child),
          child: shelfPage(headerOpacity),
        );
    // 꾸미는 중 기기 뒤로 = 꾸미기 끝내기(끄던 책은 제자리로). 앱 껍데기는 꾸미는 동안(탭 바가 숨은 동안) 뒤로를 홈에 맡긴다(2026-11-15 QA 민혁 F2)
    return PopScope(
      canPop: !_decorating && !_placeOpen && !_takeOn && !startOn,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_placeOpen && !_decorating) {
          _closePlace();
          return;
        }
        if (_takeOn && !_decorating) return _skipTake();
        if (_startOn) return Onboarding.instance.startLater();
        if (!_decorating) return;
        _exitDecorate();
      },
      child: ColoredBox(
      // 책장 화면 바탕은 벽지 색(상태 표시줄 · 머리줄 · 하단바 뒤까지, 2026-11-25 사용자). 흰 벽이면 흰색 그대로
      color: shelfWallColor,
      // 누르면 아래를 다시 올리고, 밀면 내린다(IdleBars)
      child: IdleBarsListener(
      child: Stack(
        children: [
          // 시작 사진(지금 앱 LoadingScreen 스냅샷): 진짜 책장이 준비될 때까지 지난번에 굳힌 책장 그림을 먼저 보인다
          if (!ready && snap != null && snap.width == (MediaQuery.sizeOf(context).width * dpr).ceil()) ...[
            Positioned(
              left: 0,
              top: 0,
              child: IgnorePointer(
                child: RawImage(image: snap, width: snap.width / dpr, height: snap.height / dpr, scale: dpr, filterQuality: FilterQuality.none, fit: BoxFit.fill),
              ),
            ),
            Positioned(left: 0, right: 0, top: pad.top, child: header()),
          ],
          // 책장(머리글 아래부터, 맨 윗줄 벽은 머리글 뒤까지). 지금 앱 홈 화면과 같은 구도
          if (ready)
            Positioned.fill(
              // 지난 연도 책장이 있으면 옆으로 넘기고 두 손가락으로 모아 본다(지금 앱 YearPager)
              child: _bookcases.isEmpty
                  // 지난 책장이 아직 없을 때 옆으로 밀면 짧게 알린다(2026-11-15 QA: 밀어도 아무 반응이 없었다). 꾸미는 중에는 책 끌기와 겹치지 않게 듣지 않는다
                  ? GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      excludeFromSemantics: true, // 알림만 띄우는 밀기: 화면 읽기에 이름 없는 전체 칸을 만들지 않는다(영숙 F10)
                      onHorizontalDragEnd: _decorating ? null : _noPastShelf,
                      child: liftedPage(1),
                    )
                  : YearPager(
                      key: _pagerKey,
                      bookcases: _bookcases,
                      blocked: _decorating || _drag != null || _head != null || _yearEdit != null || _liveYear != null,
                      paused: _decorating || _placeOpen,
                      onPinch: (v) => setState(() => _pinching = v),
                      scroll: _scroll,
                      liveYear: _liveYear,
                      onEdit: _editYear,
                      onBaked: _yearBaked,
                      // 고친 뒤 그해 쪽이 새로 굽는 잠깐은 누르지 못하게(지금 책장의 책 정보가 열린다)
                      current: (o) => IgnorePointer(ignoring: _liveYear != null && !_decorating && !_placeOpen, child: liftedPage(o)),
                    ),
            ),
          // 화면 위 끝 덮개(HeaderVeil)는 뺐다: 내리면 위가 뿌옇게 덮였다(2026-11-18 사용자 '상단 블러는 없애'). 하단바 쪽 덮개만 남긴다
          // 하단바 쪽 덮개: 책장이 하단바 뒤로 들어갈 때 벽 색으로 서서히 덮는다(지금 앱 TabBarFade)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: pad.bottom + TabBarStyle.gap + TabBarStyle.height + TabBarStyle.fade,
            child: IgnorePointer(
              // 아래를 비운 동안(IdleBars)은 덮개도 걷어 맨 아래 줄까지 다 보인다
              child: ListenableBuilder(
                listenable: IdleBars.instance,
                builder: (context, child) => AnimatedOpacity(
                  opacity: IdleBars.instance.down ? 0 : 1,
                  duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 260),
                  child: child,
                ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment(0, -1 + 2 * TabBarStyle.fade / (pad.bottom + TabBarStyle.gap + TabBarStyle.height + TabBarStyle.fade)),
                    colors: [for (final a in _fadeStops) shelfWallColor.withValues(alpha: a.$2)],
                    stops: [for (final a in _fadeStops) a.$1],
                  ),
                ),
              ),
              ),
            ),
          ),
          if (_decorating) ...[
            // 맨 위 줄: 머리줄 자리(같은 높이, 벽지 색 바탕으로 덮어 밀린 책장이 비치지 않게)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: pad.top + decoBarHeight,
              child: ColoredBox(
                color: shelfWallColor,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(TabHeader.paddingH, pad.top, TabHeader.paddingH, 0),
                  child: Align(child: DecorateBar(year: _liveYear, tab: _decoTab, onTab: _setDecoTab, canUndo: _canUndo, onUndo: _undoTapped, onDone: _exitDecorate)),
                ),
              ),
            ),
            // 끄는 동안은 아래 조작부 대신 빼기 자리
            if (_drag == null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ToastAvoid(child: KeyedSubtree(key: _decoPanelKey, child: _decoBottom())),
              ),
          ],
          // 새 폰에서 로그인해 서재를 받는 동안: 까닭을 보인다('첫 책 꽂기' 자리, SCREENS 410). 그사이 책을 꽂아도 다 받을 때까지 남긴다(2026-12-17 QA: 한 권만 남은 책장으로 보였다)
          if (_firstPull && ready && !_decorating && !_placeOpen && _drag == null)
            Positioned(
              key: const ValueKey('first-pull'),
              left: Space.page,
              right: Space.page,
              bottom: pad0.bottom + TabBarStyle.gap + TabBarStyle.height + Space.l,
              child: const FloatHint('내 책장을 가져오는 중이에요'),
            ),
          // 첫 책 꽂기(2026-11-27 사용자): 시작 겹(맨 위 FirstStartCoach)에서 '다음에 할게요'를 누른 빈 책장이면
          // 선반 아래 · 하단 탭 바로 위에 갈색 단추. 책장은 평소처럼 밝고 다른 탭도 그대로 누른다.
          // 작은 타이머가 떠 있으면 그 위로
          if (Onboarding.instance.active && !startOn && ready && _shelfEmpty && !_decorating && !_placeOpen && _drag == null)
            ListenableBuilder(
              listenable: ReadingStore.instance,
              builder: (context, _) => Positioned(
                key: const ValueKey('first-book'),
                left: Space.page,
                right: Space.page,
                bottom: pad0.bottom + TabBarStyle.gap + TabBarStyle.height + Space.l + (ReadingStore.instance.active != null ? miniTimerSpace : 0),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: contentMax),
                    // 폭 가득(화면 아래 주요 단추, DESIGN 5-2)
                    child: SizedBox(width: double.infinity, child: Btn(label: '첫 책 꽂기', size: 'xlarge', onPress: _firstBook)),
                  ),
                ),
              ),
            ),
          if (_placeOpen && !_decorating)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: ToastAvoid(
                child: KeyedSubtree(
                  key: _coachSheetKey,
                  child: PlaceSheet(
                    lib: LibraryModel.instance.lib,
                    items: _placeItems(),
                    hidden: _sheetDrag,
                    onDragStart: _sheetDragStart,
                    onDragMove: _sheetDragMove,
                    onDragEnd: _endDrag,
                    onDragCancel: _cancelDrag,
                    onList: _liveYear != null ? null : () => openAddBook(context),
                    onClose: _closePlace,
                    onPlace: _tapPlace,
                    spot: _coachId == null ? null : (id: _coachId!, key: _coachCoverKey),
                  ),
                ),
              ),
            ),
          // 첫 안내의 시작 겹(2026-12-22 사용자): 가입하자마자 어두운 화면 위에 '첫 책 꽂기'부터
          if (startOn)
            Positioned.fill(
              key: const ValueKey('first-start-coach'),
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: _reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
                builder: (context, a, child) => Opacity(opacity: a, child: child),
                child: FirstStartCoach(top: pad.top + homeHeaderHeight, bottom: pad0.bottom, blocked: _plankBands(), onStart: _firstBook, onSkip: Onboarding.instance.startLater),
              ),
            ),
          // 첫 책 안내 겹(맨 위, 누르기는 아래로 지나간다): 화면 전체 반투명 차콜 + 들고 온 책 표지만 원래 밝기, 흰 글 · 화살표
          if (_coachOn)
            Positioned.fill(
              key: const ValueKey('first-book-coach'),
              child: ListenableBuilder(
                listenable: Listenable.merge([_coachCover, _coachSheet]),
                builder: (context, _) {
                  final t = _coachCover.value, sheet = _coachSheet.value;
                  if (t == null || sheet == null) return const SizedBox.shrink();
                  return TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: _reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
                    builder: (context, a, child) => Opacity(opacity: a, child: child),
                    child: FirstBookCoach(target: t, top: pad.top + homeHeaderHeight, floor: sheet.top - Space.s, blocked: _plankBands()),
                  );
                },
              ),
            ),
          // 책 빼기 안내 겹(첫 안내의 마지막 차례): 그 책과 아래 X만 밝게. 책을 들면 바로 걷힌다(_startDecorate)
          if (_takeOn && !_decorating && !_placeOpen && _drag == null)
            Positioned.fill(
              key: const ValueKey('first-take-coach'),
              child: ListenableBuilder(
                listenable: _scroll,
                builder: (context, _) {
                  final t = _takeRect();
                  if (t == null) return const SizedBox.shrink();
                  return TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: _reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
                    builder: (context, a, child) => Opacity(opacity: a, child: child),
                    child: FirstTakeCoach(target: t, top: pad.top + homeHeaderHeight, blocked: _plankBands(), onSkip: _skipTake),
                  );
                },
              ),
            ),
          if (_drag != null && _drag!.shelfId.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: pad.bottom + _removeLift * 2,
              child: IgnorePointer(child: RemoveZone(active: _overRemove, centerFromBottom: pad.bottom + _removeLift)),
            ),
        ],
      ),
      ),
      ),
    );
  }
}


/// top 아래만 보이게 자른다(상태 표시줄 밑부터)
class _BelowTop extends CustomClipper<Rect> {
  const _BelowTop(this.top);
  final double top;
  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, top, size.width, size.height);
  @override
  bool shouldReclip(_BelowTop old) => old.top != top;
}

/// 첫 갈피 올리기 겹: 책장 그림과 같은 자리에 그 책 갈피 탭만 그린다(ShelfPainter.paintRibbon)
class _RisePainter extends CustomPainter {
  _RisePainter(this.shelf, this.id, this.rise) : super(repaint: rise);
  final ShelfPainter shelf;
  final String id;
  final Animation<double> rise;

  @override
  void paint(Canvas canvas, Size size) => shelf.paintRibbon(canvas, size, id, rise.value);

  @override
  bool shouldRepaint(_RisePainter old) => !identical(old.shelf.rows, shelf.rows) || old.id != id;
}

class GlowPainter extends CustomPainter {
  GlowPainter(this.path, this.scale);
  final ui.Path path;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final b = path.getBounds();
    canvas.save();
    // 책 면은 덮지 않는다(선의 바깥 절반만), 받치는 면 아래로는 새지 않는다
    canvas.clipPath(ui.Path.combine(ui.PathOperation.difference, ui.Path()..addRect(Rect.fromLTRB(-4000, b.bottom - 4000, 8000, b.bottom)), path));
    canvas.drawPath(path, Paint()
      ..color = const Color(0x521F2533) // rgba(31,37,51,0.32)
      ..maskFilter = MaskFilter.blur(BlurStyle.outer, 3.2 * scale));
    canvas.drawPath(path, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3 * scale
      ..strokeJoin = StrokeJoin.round
      ..color = const Color(0xFFFFFFFF));
    canvas.restore();
  }

  @override
  bool shouldRepaint(GlowPainter old) => old.path != path || old.scale != scale;
}

/// 끄는 책: 굳힌 책장 그림(든 순간의 모습)에서 그 책 모양만 떠서 손가락을 따라 옮긴다(아래 그늘, 둘레 흰 선). 제자리는 그 줄에서 책을 빼고 다시 그린다.
/// 놓을 수 없는 자리면 붉게 덮는다. 굳힌 그림이 없으면 흰 윤곽만
class _DragPainter extends CustomPainter {
  _DragPainter(this.path, this.delta, this.scale, this.ok, this.image, this.dpr, [this.sprite]);
  final ui.Path path;
  final Offset delta;
  final double scale;
  final bool ok;
  final ui.Image? image;
  final double dpr;

  /// 들 때 굳힌 그늘·책 모양(있으면 옮겨 놓기만 한다)
  final ({ui.Image image, Rect rect})? sprite;

  /// 그늘과 책 모양(제자리 좌표): 굳힌 책장 그림에서 윤곽만 떠 온다. 굳힌 그림이 없으면 흰 윤곽만
  static void paintBook(Canvas canvas, ui.Path path, double scale, ui.Image? image, double dpr) {
    canvas.drawPath(path.shift(Offset(0, 4 * scale)), Paint()
      ..color = const Color(0x521F2533)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, 6 * scale));
    canvas.save();
    canvas.clipPath(path);
    if (image != null) {
      canvas.scale(1 / dpr);
      canvas.drawImage(image, Offset.zero, Paint()..filterQuality = FilterQuality.low);
    } else {
      canvas.drawPath(path, Paint()..color = const Color(0x66FFFFFF));
    }
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final moved = path.shift(delta);
    final sp = sprite;
    if (sp != null) {
      canvas.drawImageRect(sp.image, Rect.fromLTWH(0, 0, sp.image.width.toDouble(), sp.image.height.toDouble()), sp.rect.shift(delta), Paint()..filterQuality = FilterQuality.none);
    } else {
      canvas.save();
      canvas.translate(delta.dx, delta.dy);
      paintBook(canvas, path, scale, image, dpr);
      canvas.restore();
    }
    if (!ok) canvas.drawPath(moved, Paint()..color = const Color(0x40D9534F));
    canvas.drawPath(moved, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3 * scale
      ..strokeJoin = StrokeJoin.round
      ..color = const Color(0xFFFFFFFF));
  }

  @override
  bool shouldRepaint(_DragPainter old) => old.delta != delta || old.ok != ok || old.image != image || old.path != path || !identical(old.sprite?.image, sprite?.image);
}

/// 손잡이 점(지금 앱 knob: 옅은 종이색 원, 나무색 테두리·가운데 점, 옅은 그림자)
class _Knob extends StatelessWidget {
  const _Knob({required this.scale});
  final double scale;

  @override
  Widget build(BuildContext context) => Container(
        width: 16 * scale,
        height: 16 * scale,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: const Color(0xF2FFFCF6),
          border: Border.all(color: const Color(0x8CA07858)),
          boxShadow: const [BoxShadow(color: Color(0x2E3B3330), blurRadius: 3, offset: Offset(0, 1))],
        ),
        child: Center(
          child: Container(width: 5 * scale, height: 5 * scale, decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xCCA06E46))),
        ),
      );
}

/// 머리 위 제자리와 손잡이를 잇는 가는 선(무엇을 젖히거나 돌리는지 보이게)
class _TetherPainter extends CustomPainter {
  _TetherPainter(this.from, this.to);
  final Offset from, to;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawLine(from, to, Paint()
    ..strokeWidth = 1.5
    ..strokeCap = StrokeCap.round
    ..color = const Color(0x8CA07858));

  @override
  bool shouldRepaint(_TetherPainter old) => old.from != from || old.to != to;
}

class _PreviewRow {
  _PreviewRow(this.row, this.spots, this.sig, [this.atlas, this.keys, this.bookKeys]);
  final RowCase row;
  final List<Spot> spots;

  /// 책들의 보이는 모습 열쇠(같으면 다시 만들지 않는다)
  final String sig;

  /// 그 배치로 구운 그림(없으면 지난 그림을 쓴다). 이 미리 보기 것: 걷을 때 버린다
  final ui.Image? atlas;
  final ({PlaneKey wall, PlaneKey floor})? keys;
  final Map<String, BookKey>? bookKeys;
}

class _RowDone {
  _RowDone(this.image, this.at, this.keys, this.bookKeys, this.tabLoss);
  final ui.Image image;
  final List<Spot> at;
  final ({PlaneKey wall, PlaneKey floor}) keys;
  final Map<String, BookKey> bookKeys;
  final Map<String, C3> tabLoss;
}

/// 그해 책장을 보여 달라(새해 안내의 '2026년 책장으로 가기', features/home/year_notice.dart)
final showYearOnShelf = ValueNotifier<int?>(null);

/// 책장에서 이 책을 보여 달라(책 정보 '책장에서 보기', 지금 앱 uiBus.focusBook): 홈이 그 줄로 넘기고 잠깐 윤곽을 빛낸다
final focusBookOnShelf = ValueNotifier<String?>(null);

/// 책장에서 이 책 보기: 홈(첫 화면)까지 닫고 그 책 줄로 넘긴다(책 정보 '책장에서 보기'·책 추가 결과 '책장에서 보기'가 같이 쓴다)
void showBookOnShelf(BuildContext context, String id) {
  focusBookOnShelf.value = id;
  Navigator.of(context).popUntil((r) => r.isFirst);
  // 다른 탭(읽기·갈피 등)에서 책을 넣었어도 책장 탭으로
  AppNav.instance.goTab(AppTab.shelf);
}

/// 줄 책들의 그림 재료 열쇠(제목·색·갈피·재질·표지 사진 주소). 굽기 열쇠에 들지 않는 책 모습
String _looksSig(RowCase r) => [
      for (final l in r.looks) '${l.title}|${l.face}|${l.tone}|${l.ink}|${l.titleTop}|${l.coverUri}|${l.ribbons}|${l.ribbon}|${l.material}|${l.artwork}',
    ].join(';');

/// 책장에 보이는 서재 값만 모은 열쇠(장정·판본은 고친 때, 갈피 수·갈피 색·숨김). 이것이 바뀌면 홈이 줄을 다시 만든다
String shelfLookSignature(dl.Library lib) {
  final marks = <String, int>{};
  for (final m in lib.bookmarks.values) {
    marks[m.myBookId] = (marks[m.myBookId] ?? 0) + 1;
  }
  final b = StringBuffer();
  for (final x in lib.books.values) {
    final d = x.bindingId == null ? null : lib.bindings[x.bindingId];
    b.write('${x.id}|${x.hiddenAt}|${x.ribbonColor}|${x.bindingId}|${lib.editions[x.editionId]?.updatedAt}|${d?.updatedAt}|${marks[x.id] ?? 0};');
  }
  return b.toString();
}

/// 시작 사진 파일(굳힌 책장 그림, 다음에 켤 때 먼저 보인다)
Future<File> homeSnapshotFile() async => File('${(await imageDir()).parent.path}/home_snapshot.png');

/// 시작 사진을 버린다(스킨처럼 책장 모습이 바뀌었을 때: 다음에 켤 때 옛 모습이 먼저 뜨지 않게)
Future<void> dropHomeSnapshot() async {
  try {
    final f = await homeSnapshotFile();
    if (f.existsSync()) f.deleteSync();
  } catch (_) {
    // 못 지워도 다음 굳히기 때 덮어쓴다
  }
}

/// 하단바 덮개 농도(끝이 부드러운 곡선)
const _fadeStops = [(0.0, 0.0), (0.2, 0.05), (0.4, 0.2), (0.6, 0.48), (0.8, 0.8), (1.0, 1.0)];

/// 머리줄 높이(지금 앱은 배치에서 잰다) = 위 여백(TabHeader.paddingTop 4, 2026-11-23 사용자 '위쪽이 넓어서 줄이라고': 24였다) + 아이콘 줄(Space.touch 44, 해는 그 줄 왼쪽)
/// + 아래 4(홈만: 바로 아래가 책장 벽). 2026-11-24 사용자 6단계: '나의 책장' 글자를 빼(하단바에 이름) 해와 아이콘만 한 줄(전에는 제목 줄 + 해 줄)
const _headerBottom = 4.0;
double get homeHeaderHeight => TabHeader.paddingTop + Space.touch + _headerBottom;

/// 꾸미기 맨 위 줄 높이: 낮은 전환 칸(누르는 자리 48) + 위아래 4. 머리줄보다 낮아 꾸미는 동안 책장이 그만큼 위로 온다(liftedPage)
const decoBarHeight = Space.hit + Space.xs * 2;

/// 책장 줄 배치에서 하단바 몫(지금 앱 navigation.shelfReserve)
const navigationShelfReserve = 78.0;

/// 책장 머리 아이콘 그림 크기(지난 책장 공유 아이콘도 같이 쓴다)
const headerArtSize = 37.0;

// 2026-11-18 사용자: 점토 아이콘으로 바꾸고 크게(그림 31 → 37). 이어 '너무 우측에 몰려 있다, 간격 띄워 잘 배치':
// 아이콘 가운데 사이 40 → 52(그림 사이 빈 곳 3 → 15), 맨 끝 아이콘 가운데는 화면 끝에서 24.3 → 36
// (그림 몸통 오른쪽 끝이 제목 왼쪽 여백 24와 거울처럼 맞는다. 점토 그림은 그림자 몫이 있어 몸통 폭이 그림의 약 80%)
const _headerArt = headerArtSize;
const _headerPitch = 52.0;
const headerLastCenter = 36.0;

/// 시험용: 실제 책장 머리줄을 독립적으로 띄운다.
@visibleForTesting
Widget homeHeaderForTest({required int year, VoidCallback? onDecorate, VoidCallback? onAdd}) => _Header(year: year, status: '', onDecorate: onDecorate, onAdd: onAdd);

class _Header extends StatelessWidget {
  const _Header({required this.year, required this.status, this.onLongPress, this.onDecorate, this.onAdd, this.icons = true});
  final int year;
  final String status;
  final VoidCallback? onLongPress;
  final VoidCallback? onDecorate;

  /// '+': 책장에 꽂기 시트(2026-11-24 사용자. 책 추가 화면은 시트의 '새 책 찾기')
  final VoidCallback? onAdd;

  /// 꾸미는 동안은 오른쪽 아이콘을 숨긴다(지금 앱 editing ? null)
  final bool icons;

  @override
  Widget build(BuildContext context) {
    final showStore = iapOn && SyncService.instance.available;
    // 모두 오른쪽, 순서는 2026-12-14 · 그림은 2026-12-25 사용자 그림대로(tool/gen_header_icon_set.py): 스토어 · 꾸미기 · + · 알림 · 내 정보
    final items = [
      if (showStore) ('store', '스토어', () => openStore(context)),
      ('decorate', '꾸미기', onDecorate),
      ('add', '책장에 꽂기', onAdd ?? () => openAddBook(context)),
      if (showStore) ('notification', '알림', () => openNotices(context)),
      ('profile', '내 정보', () => openProfile(context)),
    ];
    return Padding(
      // 위아래 여백에서 2씩 누르는 칸으로 옮겨 머리줄 높이와 그림 중심을 유지한다.
      padding: EdgeInsets.fromLTRB(TabHeader.paddingH, TabHeader.paddingTop - HeaderIcons.slopY, headerLastCenter - Space.hit / 2, _headerBottom - HeaderIcons.slopY),
      child: SizedBox(
        height: Space.hit,
        child: Row(
        children: [
          Expanded(
            // 보이는 글자는 없다(2026-11-24 사용자 '2026도 없애버려': 제목에 이어 해도 뺌). 화면 읽기는 탭 제목 머리 '나의 책장, 2026'
            // (2026-11-16 QA 영숙 F9 · 2026-11-24 6단계). 지난 책장은 벽에 새긴 해가 그대로 있다. 길게 누르기는 측정 메뉴라 화면 읽기에서 뺀다
            child: Semantics(
              container: true,
              header: true,
              label: '나의 책장, $year',
              excludeSemantics: true,
              child: GestureDetector(
                excludeFromSemantics: true,
                // 빈 자리라 측정 메뉴가 있을 때만 누름을 받는다(아니면 아래로 지나간 책장 누르기를 막지 않게)
                behavior: onLongPress != null ? HitTestBehavior.opaque : HitTestBehavior.deferToChild,
                onLongPress: onLongPress,
                // 굽기 시간 툴팁은 측정용이라 시험 빌드(QA_FRAMES)에서만: 출시 빌드 사용자에게 개발 숫자를 보이지 않는다
                child: qaFrames ? Tooltip(message: status, child: const SizedBox.expand()) : const SizedBox.expand(),
              ),
            ),
          ),
          if (icons)
            ListenableBuilder(
              listenable: unreadAlertsChanged,
              builder: (context, _) => HeaderIcons(
                unread: showStore && unreadAlerts > 0,
                items: items,
              ),
            ),
        ],
        ),
      ),
    );
  }
}

/// 책장 머리 오른쪽 아이콘 줄(지금 책장 · 지난 책장이 같이 쓴다): (assets/header 그림 이름, 화면 읽기 이름, 누르면).
/// 칸 사이 빈 곳은 가까운 아이콘이 받는다. 화면 읽기 칸도 48×48
class HeaderIcons extends StatefulWidget {
  const HeaderIcons({super.key, required this.items, this.unread = false});
  final List<(String, String, VoidCallback?)> items;
  final bool unread;

  /// 머리줄 높이(44) 밖으로 넓힌 누르는 자리(위아래)
  static const slopY = (Space.hit - Space.touch) / 2;

  /// 아이콘 n개 줄의 폭(가운데 사이 _headerPitch, 양끝 누르는 칸 반씩)
  static double widthOf(int n) => _headerPitch * (n - 1) + Space.hit;

  @override
  State<HeaderIcons> createState() => _HeaderIconsState();
}

class _HeaderIconsState extends State<HeaderIcons> {
  int? _down;

  int _at(double x) => ((x - Space.hit / 2) / _headerPitch).round().clamp(0, widget.items.length - 1);

  @override
  Widget build(BuildContext context) {
    final n = widget.items.length;
    return SizedBox(
      width: HeaderIcons.widthOf(n),
      height: Space.hit,
      child: Stack(children: [
        for (final (i, it) in widget.items.indexed) ...[
          Positioned(
            left: i * _headerPitch,
            top: 0,
            width: Space.hit,
            height: Space.hit,
            child: Opacity(
              opacity: _down == i ? pressOpacity : 1,
              // 그림 역할을 빼야 화면 읽기가 '이미지'가 아니라 단추로 읽는다(2026-11-16 QA 영숙 F11)
              child: Center(child: Image.asset('assets/header/${it.$1}.png', width: _headerArt, height: _headerArt, excludeFromSemantics: true)),
            ),
          ),
          if (widget.unread && it.$1 == 'notification')
            Positioned(
              // 종 그림의 오른쪽 어깨에 걸친다(그림 가운데에서 오른쪽 7.5 · 위 9)
              left: i * _headerPitch + Space.hit / 2 + 3,
              top: Space.hit / 2 - 13.5,
              child: IgnorePointer(
                // 새 알림 점: 위험 색 토큰. 테두리는 머리 그림과 떼어 보이게 하는 밝은 띠(자물쇠 구멍과 같은 값)
                child: Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(color: AppColors.danger, shape: BoxShape.circle, border: Border.all(color: const Color(0xFFF4F3F2), width: 1.5)),
                ),
              ),
            ),
          Positioned(
            left: i * _headerPitch,
            top: 0,
            width: Space.hit,
            height: Space.hit,
            child: Semantics(container: true, button: true, label: widget.unread && it.$1 == 'notification' ? '${it.$2}, 새 알림 있음' : it.$2, onTap: it.$3, child: const SizedBox.expand()),
          ),
        ],
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTapDown: (e) => setState(() => _down = _at(e.localPosition.dx)),
            onTapCancel: () => setState(() => _down = null),
            onTapUp: (e) {
              final i = _at(e.localPosition.dx);
              setState(() => _down = null);
              widget.items[i].$3?.call();
            },
          ),
        ),
      ]),
    );
  }
}

/// 바뀐 기둥 둘레 여유(설계 단위): 갈피 탭·윤곽 빛·둥근 모서리 몫
const _dirtyPad = 8.0;

/// 바탕 그림 위 몇 네모(rects)만 줄들을 그린다(끄는 동안 띠의 바뀐 곳)
class _RectsPainter extends CustomPainter {
  _RectsPainter(this.rows, this.rects);
  final ShelfPainter rows;
  final List<Rect> rects;

  @override
  void paint(Canvas canvas, Size size) {
    if (rects.isEmpty) return;
    canvas.save();
    if (rects.length == 1) {
      canvas.clipRect(rects.single);
    } else {
      final clip = Path();
      for (final r in rects) {
        clip.addRect(r);
      }
      canvas.clipPath(clip);
    }
    rows.paint(canvas, size);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RectsPainter old) => !identical(old.rows.rows, rows.rows) || !listEquals(old.rects, rects) || rows.shouldRepaint(old.rows);
}

/// 시험 빌드 전용: 끌기 한 번의 기록([fldrag], 놓고 1.5초 뒤 프레임 시간까지)
class _DragStats {
  _DragStats() {
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }
  final _t0 = DateTime.now();
  int moves = 0, steps = 0, targets = 0, previews = 0, bakes = 0, tweenFrames = 0, cacheHits = 0;
  int _bands = 0;
  double _bandCover = 0;
  int _frames = 0, _slow = 0, _janky = 0, _worstBuild = 0, _worstRaster = 0, _rasterSum = 0;
  bool _open = true;

  /// 다시 그린 넓이(줄 하나 전체 = 1)
  static double _rowsCovered(List<Rect> rects, double width, double rowH) => rects.fold(0.0, (t, r) => t + r.width * r.height) / (width * rowH);

  void band(List<Rect> rects, double width, double rowH) {
    _bands++;
    _bandCover += _rowsCovered(rects, width, rowH);
  }

  void _onTimings(List<ui.FrameTiming> ts) {
    if (!_open) return;
    for (final t in ts) {
      _frames++;
      final b = t.buildDuration.inMilliseconds, r = t.rasterDuration.inMilliseconds;
      _rasterSum += r;
      if (b > _worstBuild) _worstBuild = b;
      if (r > _worstRaster) _worstRaster = r;
      if (t.totalSpan.inMilliseconds > 20) _slow++;
      if (math.max(b, r) > 32) _janky++;
    }
  }

  /// 놓았다: 프레임 시간은 묶어서 늦게 오니 1.5초 더 모은 뒤 찍는다
  void finish() {
    final ms = DateTime.now().difference(_t0).inMilliseconds;
    String pct(double v, int n) => n == 0 ? '-' : '${(v / n).toStringAsFixed(2)}줄';
    Timer(const Duration(milliseconds: 1500), () {
      _open = false;
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      // ignore: avoid_print
      print('[fldrag] ${ms}ms moves $moves steps $steps targets $targets previews $previews '
          'tween $tweenFrames bands $_bands(${pct(_bandCover, _bands)}) cache $cacheHits bakes $bakes | '
          'frames $_frames slow>20 $_slow janky>32 $_janky worstBuild ${_worstBuild}ms worstRaster ${_worstRaster}ms avgRaster ${_frames == 0 ? 0 : (_rasterSum / _frames).toStringAsFixed(1)}ms');
    });
  }

  void cancel() {
    _open = false;
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
  }
}

/// 구운 줄들을 실제 책장처럼 쌓아 그린다(지금은 뒷벽만, ui/scene). 줄마다 카메라가 따로다
class ShelfPainter extends CustomPainter {
  ShelfPainter({
    required this.rows,
    required this.atlases,
    required this.rowSpots,
    required this.spaces,
    required this.keys,
    this.photos = const {},
    this.bookKeys = const [],
    this.contentTop = 78,
    this.bottomInset = 0,
    this.viewport,
    this.frostedFrom = 1 << 30,
    this.look = '',
    this.only,
    this.wallOnly = false,
    this.bare = false,
    this.plank = true,
    this.hideRibbon,
  });

  /// 이 책의 갈피 탭은 그리지 않는다(첫 갈피가 책 위로 올라오는 동안 위 겹이 따로 그린다, paintRibbon)
  final String? hideRibbon;

  /// 이 차례 줄만 그린다(null이면 모두). 끄는 동안 굳힌 그림 위에 바뀐 줄만 덧그릴 때
  final Set<int>? only;

  /// 구멍 밖 평평한 벽만 그린다(상태 표시줄 칸: 맨 윗줄 벽을 결까지 그대로 잇는다, 2026-11-25)
  final bool wallOnly;

  /// 벽과 틀 없이 판 · 책 · 갈피만 그린다(바탕 투명, 스토어 · 위젯 그림)
  final bool bare;

  /// false면 판을 그리지 않는다(위젯 그림: 판은 넓힌 것을 따로 깐다)
  final bool plank;

  /// 그 줄들이 그리는 세로 띠(그리는 면 px, paint와 같은 줄 자리 계산)
  (double, double) bandOf(Set<int> which, Size size) {
    final m = makeMetrics(size.width);
    final geo = computeRows(rows.length, m.scale, viewportHeight: (viewport ?? size.height) - contentTop, bottomInset: bottomInset, real: math.min(rows.length, frostedFrom));
    var lo = double.infinity, hi = double.negativeInfinity;
    for (final i in which) {
      if (i < 0 || i >= geo.length) continue;
      final (y0, y1) = _band(i, geo[i], m.scale, size.height);
      lo = math.min(lo, contentTop + y0);
      hi = math.max(hi, contentTop + y1);
    }
    if (lo > hi) return (0, 0);
    return (lo.floorToDouble(), math.min(size.height, hi.ceilToDouble()));
  }

  /// 지금 값을 그대로 적어 둔다(목록은 복사: 줄 빛 그림 목록은 굽기가 끝나면 그 자리에서 바뀐다). 바탕 그림이 무엇으로 그려졌는지 견줄 때
  ShelfPainter snapshot() => ShelfPainter(
        rows: List.of(rows),
        atlases: List.of(atlases),
        rowSpots: rowSpots,
        spaces: spaces,
        keys: List.of(keys),
        photos: photos,
        bookKeys: List.of(bookKeys),
        contentTop: contentTop,
        bottomInset: bottomInset,
        viewport: viewport,
        frostedFrom: frostedFrom,
        look: look,
        only: only,
        hideRibbon: hideRibbon,
      );

  /// base 값으로 그린 바탕 그림과 이 값으로 그린 그림이 다른 곳(그리는 면 px 네모들, rows 줄만 본다).
  /// 네모는 그 줄이 그리는 높이(머리 위 headDu ~ 판 밑 그늘) × 가로 구간: 자세가 다르거나 있고 없는 책은 그 윤곽(옛 자리·새 자리) 둘레 _dirtyPad,
  /// 줄 빛 그림·창빛 그림자·표지 사진·스킨이 다르면 폭 전체. base가 없으면 줄마다 폭 전체.
  /// 이 네모 안은 그 줄과 바로 아래 줄을 차례대로 그리면 책장 전체를 그린 것과 같다(위 줄은 판 윤곽만 들어오는데 그 줄이 비워 둔다)
  List<Rect> dirtyRects(Set<int> which, ShelfPainter? base, Size size) {
    final m = makeMetrics(size.width);
    final cam = Cam(viewPitchMin);
    final geo = computeRows(rows.length, m.scale, viewportHeight: (viewport ?? size.height) - contentTop, bottomInset: bottomInset, real: math.min(rows.length, frostedFrom));
    final whole = base == null ||
        base.look != look ||
        !identical(base.photos, photos) ||
        base.rows.length != rows.length ||
        base.contentTop != contentTop ||
        base.bottomInset != bottomInset ||
        base.viewport != viewport ||
        base.frostedFrom != frostedFrom;
    T? at<T>(List<T> l, int i) => i < l.length ? l[i] : null;
    final pad = _dirtyPad * m.scale;
    final out = <Rect>[];
    for (final i in which.toList()..sort()) {
      if (i < 0 || i >= geo.length || i >= rows.length) continue;
      final r = geo[i];
      final band = _band(i, r, m.scale, size.height);
      final y0 = contentTop + band.$1, y1 = math.min(size.height, contentTop + band.$2);
      if (y1 <= y0) continue;
      if (whole || !identical(at(base.atlases, i), at(atlases, i)) || at(base.keys, i) != at(keys, i) || !identical(at(base.bookKeys, i), at(bookKeys, i))) {
        out.add(Rect.fromLTRB(0, y0, size.width, y1));
        continue;
      }
      final px = Affine(m.scale, m.originX + sideMargin * m.scale, contentTop + r.baseline);
      final spans = <(double, double)>[];
      void add(Book3 b) {
        final o = bookOutline(cam, px, b).getBounds();
        spans.add((o.left - pad, o.right + pad));
      }

      final was = {for (final b in base.rows[i].books) b.id: b};
      final now = {for (final b in rows[i].books) b.id: b};
      for (final e in was.entries) {
        final n = now[e.key];
        if (n != null && !RowTween.moved(e.value, n)) continue;
        add(e.value);
        if (n != null) add(n);
      }
      for (final e in now.entries) {
        if (!was.containsKey(e.key)) add(e.value);
      }
      // 겹치는 구간은 합친다
      spans.sort((a, b) => a.$1.compareTo(b.$1));
      final merged = <(double, double)>[];
      for (final (lo, hi) in spans) {
        final l = math.max(0.0, lo), h = math.min(size.width, hi);
        if (h <= l) continue;
        if (merged.isNotEmpty && l <= merged.last.$2) {
          merged[merged.length - 1] = (merged.last.$1, math.max(merged.last.$2, h));
        } else {
          merged.add((l, h));
        }
      }
      for (final (l, h) in merged) {
        out.add(Rect.fromLTRB(l, y0, h, y1));
      }
    }
    return out;
  }

  ShelfPainter onlyRows(Set<int> rows) => ShelfPainter(
        rows: this.rows,
        atlases: atlases,
        rowSpots: rowSpots,
        spaces: spaces,
        keys: keys,
        photos: photos,
        bookKeys: bookKeys,
        contentTop: contentTop,
        bottomInset: bottomInset,
        viewport: viewport,
        frostedFrom: frostedFrom,
        look: look,
        only: rows,
        hideRibbon: hideRibbon,
      );

  /// 스킨·책 옆면(그릴 때 셰이더 값으로 읽는다): 바뀌면 굽기를 기다리지 않고 지난 그림 위에 새 색으로 바로 다시 그린다
  /// (2026-11-15 QA: 선반·벽지 적용하기 뒤 2~4초 옛 모습이었다. 새로 구운 빛은 끝나는 대로 바뀐다)
  final String look;

  /// 줄 자리를 정하는 화면 높이(스크롤해도 줄 자리는 화면 기준, 지금 앱 computeRows)
  final double? viewport;

  /// i번째 줄이 그리는 세로 띠(contentTop 기준). 머리 위 headDu ~ 판 밑 그늘, 맨 윗줄은 그리는 면 위 끝부터 · 맨 아랫줄은 아래 끝까지(벽을 늘린 몫)
  (double, double) _band(int i, RowGeom r, double scale, double height) => (
        i == 0 ? -contentTop : math.max(0.0, r.top - headDu * scale),
        rows[i].last ? math.max(height - contentTop, r.top + r.height + shelfCastExtent * scale) : r.top + r.height + shelfCastExtent * scale,
      );

  /// 줄 하나가 그리는 자리: 그 줄의 띠([area])에서 윗선반 판([up])과 그 위를 뺀다. 판 위는 윗칸 책의 발치라 이 줄이 그릴 것이 없다.
  /// 그 좁은 띠를 남겨 두면, 섞기 모드(갈피 · 표지)가 떠 온 바탕이 덮이지 않고 거기 남는다. 막대나 손잡이로 책을 돌리는 동안은 지난 그림을 이어
  /// 고치므로 프레임마다 쌓여 윗칸 책 발치가 옆으로 번졌다(2026-12-17)
  @visibleForTesting
  static Path rowClip(Rect area, Path? up) => up == null
      ? (Path()..addRect(area))
      : Path.combine(PathOperation.difference, Path()..addRect(Rect.fromLTRB(area.left, math.max(area.top, up.getBounds().top), area.right, area.bottom)), up);

  /// 이 차례부터는 잠긴 칸(책을 흐리게)
  final int frostedFrom;

  /// 콘텐츠(책장 줄) 위 끝과 아래 하단바 몫(화면 px)
  final double contentTop;
  final double bottomInset;
  final Map<String, CoverPhoto> photos;
  final List<Map<String, BookKey>> bookKeys;
  final List<RowCase> rows;
  final List<ui.Image> atlases;
  final List<List<Spot>> rowSpots;
  final List<double> spaces;
  final List<({PlaneKey wall, PlaneKey floor})> keys;

  static ShaderSlots? _lit;
  static ShaderSlots? _book;
  static ShaderSlots? _tab;
  static GlyphMetrics? _glyphs;
  static Future<void>? _warm;

  /// 책 셰이더·제목 글꼴(선반 밖에서 한 권만 그릴 때도 쓴다)
  static ShaderSlots? get bookSlots => _book;

  /// 갈피 탭 셰이더(책 꾸미기 › 갈피 미리보기 책도 쓴다)
  static ShaderSlots? get tabSlots => _tab;
  static GlyphMetrics? get glyphs => _glyphs;

  /// 그리기 셰이더가 다 올라왔는지(그림으로 굳히기 전에 본다)
  static bool get ready => _lit != null && _book != null && _tab != null && _glyphs != null;

  /// 그리기 셰이더는 한 번만 올린다(미리 컴파일돼 있다)
  static Future<void> load() async {
    _lit ??= await ShaderSlots.load('shaders/lit.frag', litUniformNames);
    _book ??= await ShaderSlots.load('shaders/book.frag', bookUniformNames);
    _tab ??= await ShaderSlots.load('shaders/tab.frag', tabUniformNames);
    // 처음 그릴 때의 셰이더 컴파일을 책장이 보이기 전에(아이폰에서 첫 책장 프레임이 몇 초 멈췄다). 그림 칸: 벽·판 3 · 책 3 · 갈피 0
    _warm ??= warmShaders([(_lit!, 3), (_book!, 3), (_tab!, 0)]);
    await _warm;
    _glyphs ??= await GlyphMetrics.load(titleFontAsset);
    // 기본 정면 장정 그림(고른 책의 앞표지)
    await loadArtworkImages();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final lit = _lit;
    final book = _book;
    if (lit == null || book == null) return;
    final m = makeMetrics(size.width);
    final cam = Cam(viewPitchMin);
    // 머리글 아래가 콘텐츠 위 끝(지금 앱 홈 스크롤 영역)
    final contentY = contentTop;
    final geo = computeRows(rows.length, m.scale, viewportHeight: (viewport ?? size.height) - contentY, bottomInset: bottomInset, real: math.min(rows.length, frostedFrom));
    Affine pxOf(RowGeom r) => Affine(m.scale, m.originX + sideMargin * m.scale, contentY + r.baseline);
    for (var i = 0; i < rowSpots.length && i < atlases.length && i < geo.length; i++) {
      final r = geo[i];
      if (only != null && !only!.contains(i)) continue;
      final px = pxOf(r);
      // 줄 캔버스(지금 앱 RowCanvas): 칸 위로 맨 윗줄 벽 끝까지, 아래로 판 밑 벽까지. 윗선반 판 윤곽 안은 비운다(그 판이 보인다).
      // 맨 윗줄은 그리는 면 위 끝(머리줄 뒤)까지, 맨 아랫줄은 아래 끝(하단바 뒤)까지 벽을 늘린다(2026-11-25 벽지가 위에서 끊기지 않게)
      final (y0, y1) = _band(i, r, m.scale, size.height);
      canvas.save();
      canvas.clipPath(rowClip(Rect.fromLTRB(0, contentY + y0, size.width, contentY + y1), i > 0 ? plankOutlinePath((v) => toPx(cam, pxOf(geo[i - 1]), v), m.scale) : null));
      drawRow(
        canvas,
        lit,
        book,
        cam,
        px,
        rows[i],
        rowSpots[i],
        atlases[i],
        r.space,
        keys[i],
        glyphs: _glyphs,
        photos: photos,
        tab: _tab,
        bookKeys: i < bookKeys.length ? bookKeys[i] : const {},
        frosted: i >= frostedFrom,
        // 늘릴 길이는 넉넉히(원근으로 벽 면 배율이 조금 달라도 끝까지 덮게). 그리는 면 밖은 잘린다
        wallAbove: i == 0 ? (contentY + r.top) / m.scale * 1.2 + headDu : 0,
        // 맨 아랫줄은 rows[i].last로 센다: 홈 줄 목록 끝에는 그리지 않는 값 확인 줄(probeRow)이 붙어 'rows.length - 1'이면 벽이 판 밑에서 끊기고
        // 그 아래(하단바 자리)는 벽지 결 없는 단색 바탕이 보였다(2026-12-06 사용자 '책장 맨 밑에쪽은 벽지가 안 바뀌는데')
        wallBelow: rows[i].last ? (y1 - r.top - r.height) / m.scale * 1.2 + headDu : 0,
        wallOnly: wallOnly,
        bare: bare,
        plank: plank,
        hideRibbon: hideRibbon,
      );
      canvas.restore();
      if (contentY + y0 > size.height) break;
    }
  }

  /// 갈피 올리기(첫 갈피, 2026-11-27): 그 책의 갈피 탭만 rise(0 → 1)만큼 책 속에서 올려 그린다. 줄 그리기와 같은 자리 · 같은 잘림(윗선반 판 뒤로)
  void paintRibbon(Canvas canvas, Size size, String id, double rise) {
    final tab = _tab;
    if (tab == null) return;
    final m = makeMetrics(size.width);
    final cam = Cam(viewPitchMin);
    final contentY = contentTop;
    final geo = computeRows(rows.length, m.scale, viewportHeight: (viewport ?? size.height) - contentY, bottomInset: bottomInset, real: math.min(rows.length, frostedFrom));
    Affine pxOf(RowGeom r) => Affine(m.scale, m.originX + sideMargin * m.scale, contentY + r.baseline);
    for (var i = 0; i < rows.length && i < geo.length && i < frostedFrom; i++) {
      final row = rows[i];
      final k = row.books.indexWhere((b) => b.id == id);
      if (k < 0) continue;
      if (k >= row.looks.length) return;
      final r = geo[i];
      final (y0, y1) = _band(i, r, m.scale, size.height);
      canvas.save();
      canvas.clipPath(rowClip(Rect.fromLTRB(0, contentY + y0, size.width, contentY + y1), i > 0 ? plankOutlinePath((v) => toPx(cam, pxOf(geo[i - 1]), v), m.scale) : null));
      drawRibbons(canvas, tab, cam, pxOf(r), row.env.u, row.books[k], row.looks[k], row.tabLoss[id], rise: rise);
      canvas.restore();
      return;
    }
  }

  @override
  bool shouldRepaint(ShelfPainter old) =>
      // 줄 목록이 바뀌면(책이 미끄러지는 동안 프레임마다) 다시 그린다. 2026-11-19 전에는 보지 않아 미끄러지는 0.23초 동안 첫 장면에 멈춰 있다가 끝에 튀었다
      !identical(old.rows, rows) ||
      old.atlases != atlases ||
      old.photos != photos ||
      old.bookKeys != bookKeys ||
      old.contentTop != contentTop ||
      old.bottomInset != bottomInset ||
      old.viewport != viewport ||
      old.frostedFrom != frostedFrom ||
      old.look != look ||
      old.wallOnly != wallOnly ||
      old.bare != bare ||
      old.hideRibbon != hideRibbon ||
      !setEquals(old.only, only);
}
