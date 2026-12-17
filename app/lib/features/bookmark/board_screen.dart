// 갈피 보드(지금 앱 app/bookmark/board/[book].tsx, 2026-11-02 사용자 시안): 책 한 권의 갈피를 화면보다 넓은 보드에 흩어 붙인다. 확대는 읽기, 축소는 배치 확인.
// 빈 곳을 끌면 보드 이동, 두 손가락으로 확대·축소, 갈피를 꾹 눌러 끌면 옮겨 붙이기(다른 갈피 위에도, 화면 끝에 닿으면 보드가 넓어진다), 떼면 손잡이로 폭 바꾸기,
// 한 번 누르면 크게 읽기. '전체 보기'는 모든 갈피가 보이게, '+ 갈피'는 보던 곳의 빈 자리에. 새 갈피는 자동으로 놓이고(domain/bookmark_board)
// 옮긴 자리는 갈피 기록에 저장돼 다른 기기로 간다. 마지막 위치·배율은 기기마다 기억한다.
// 가로로 끌면 옆 책의 보드로 넘어간다(2026-11-05 사용자). 보드가 화면보다 넓으면 보드 끝까지 움직인 뒤 넘어간다. 두 손가락은 언제나 보드만 움직인다.
// 손가락 판정은 포인터를 직접 읽어 한곳에서 한다(지금 앱의 보드 끌기·두 손가락·카드 꾹 끌기·손잡이 네 몸짓이 서로 겨루지 않게)
// 머리 오른쪽 해 · 달 아이콘을 누르면 지금 시각의 하늘(domain/board_sky)이 보드 뒤에 깔리고, 다시 누르면 흰 바탕(2026-12-02 사용자 시안).
// 하늘 위에서는 글 카드가 조금 비치고, 초저녁 · 깊은 밤은 머리 · 책 줄 · 단추 글자가 흰색
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;

import '../../app/app_nav.dart';
import '../../db/kv_store.dart';
import '../../domain/board_sky.dart';
import '../../domain/bookmark_board.dart';
import '../../domain/library.dart';
import '../../store/library_model.dart';
import '../../ui/alert.dart';
import '../../ui/feedback.dart' show errorText;
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../stats/stats_widgets.dart' show LinkedCover;
import 'board_card.dart';
import 'bookmark_detail_screen.dart' show markInk, openBookmark;
import 'new_bookmark_screen.dart' show openNewBookmark;

const _reach = 2600.0; // 옮겨 붙일 수 있는 범위
const _liftScale = 1.04;
// 폭 손잡이 누르는 자리(공통 규칙 15장 48, 44였다. 보이는 원은 26 그대로)
const _handle = Space.hit;
// 카드를 끌다 화면 끝에 닿으면 보드가 넓어진다: 끝에서 이만큼 안쪽, 1초에 이 배율로. 글이 보일 만큼까지만(더 줄이려면 두 손가락)
const _edge = 44.0;
const _edgeZoom = 0.85;
const _edgeMinScale = 0.45;
// 책 넘기기: 이만큼 끌거나 이 속도로 튕기면 다음 책으로
const _turnAt = 0.22;
const _fling = 700.0;
const _turnMs = 240;
const _hold = Duration(milliseconds: 280);
// 아래 단추 줄 높이(작은 단추 40 + 누르는 자리 위아래 = 48. 44로 셌다, 2026-11-19)
const _barH = Space.hit;

/// 아래 줄의 실제 크기: 글자를 키우면 단추가 높아지고(height), 책 넘김 점이 '전체 보기' 단추에 닿으면 점을 단추 줄 위로 올린다(dotsUp).
/// (2026-12-17 QA: 글자 2배에서 점이 양쪽 단추 위에 겹쳤다)
({double height, bool dotsUp}) _barOf(BuildContext context, int pages) {
  final tp = TextPainter(
    text: TextSpan(text: '전체 보기', style: DefaultTextStyle.of(context).style.merge(AppType.buttonSmall)),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final end = Space.page + tp.width + 2 * 16; // 왼쪽 단추(medium, 옆 여백 16)의 오른쪽 끝
  final height = math.max(_barH, tp.height + 16 + Space.hit - ControlSize.buttonS);
  tp.dispose();
  return (height: height, dotsUp: pages > 1 && MediaQuery.sizeOf(context).width / 2 - end < PageDots.widthOf(pages) / 2 + Space.xs);
}

/// 단추 줄 위로 올린 점 줄의 높이
const _dotsUpH = Space.xl;
const _slop = 6.0;
const _tapSlop = 8.0;
// '더보기' · '접기'로 치는 카드 아래 끝 높이(보드 좌표: 쪽수 줄 글 19.5 + 위 8 + 아래 여백 12에 손가락 여유).
// 2026-12-01 글 끝으로 옮겼다가 같은 날 사용자 '기존처럼'으로 다시 쪽수 줄 왼쪽 반
const _foldZone = 48.0;
// 하늘이 바뀔 때 겹쳐 바뀌는 시간
const _skyFadeMs = 400;
// 어두운 하늘: 위 상태 표시줄 · 아래 내비 막대 글자를 밝게(앱 기본은 어두운 글자, main.dart)
const _darkBars = SystemUiOverlayStyle(
  statusBarColor: Color(0x00000000),
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarColor: Color(0x00000000),
  systemNavigationBarDividerColor: Color(0x00000000),
  systemNavigationBarIconBrightness: Brightness.light,
  systemNavigationBarContrastEnforced: false,
);

Future<void> openBookmarkBoard(BuildContext context, String bookId) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/bookmark/board'), builder: (_) => BookmarkBoardScreen(first: bookId)));

class BookmarkBoardScreen extends StatefulWidget {
  const BookmarkBoardScreen({super.key, required this.first});
  final String first;

  @override
  State<BookmarkBoardScreen> createState() => _BoardScreenState();
}

class _BoardScreenState extends State<BookmarkBoardScreen> with SingleTickerProviderStateMixin {
  final _model = LibraryModel.instance;
  // 넘길 책: 연 순간의 순서로 고정한다(새 갈피를 남겼다고 책 순서가 바뀌어 화면이 튀지 않게)
  late final List<String> _order = boardBookIds(_model.lib, widget.first);
  late String _id = widget.first;
  double _drag = 0; // 넘기느라 끈 거리(왼쪽으로 끌면 음수 = 다음 책)
  double _width = 0;
  bool _settling = false, _near = false;
  late final AnimationController _anim = AnimationController(vsync: this);
  Timer? _nearTimer;

  /// 시간대별 하늘을 켰는지(기기에 기억, [boardSkyKey]). 처음 읽은 값은 앱이 떠 있는 동안 둔다(다시 열 때 흰 바탕이 먼저 보이지 않게)
  static bool? _skyCache;
  bool _skyOn = _skyCache ?? false;

  /// 보는 동안 시간대가 넘어가면 다시 그린다
  Timer? _skyTimer;

  List<String> get _pages => [for (final x in _order) if (_model.lib.books.containsKey(x)) x];
  int get _index => _pages.indexOf(_id);
  bool get canPrev => _index > 0;
  bool get canNext => _index >= 0 && _index < _pages.length - 1;
  bool get settling => _settling;
  double get drag => _drag;
  set drag(double v) {
    if (v != _drag) setState(() => _drag = v);
  }

  bool get _reduce => MediaQuery.of(context).disableAnimations;

  @override
  void initState() {
    super.initState();
    _model.addListener(_changed);
    // 옆 책은 처음 화면을 그린 뒤에 붙인다(여는 순간을 늦추지 않게)
    _nearTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) setState(() => _near = true);
    });
    if (_skyCache == null) {
      // 켜 둔 기록은 편의라 읽지 못하면 흰 바탕
      KvStore.get(boardSkyKey).then((v) {
        _skyCache ??= v == '1';
        if (mounted && _skyCache! != _skyOn) setState(() => _skyOn = _skyCache!);
      }, onError: (Object _) {
        _skyCache ??= false;
      });
    }
    _scheduleSky();
  }

  void _scheduleSky() {
    _skyTimer?.cancel();
    final now = DateTime.now();
    _skyTimer = Timer(boardSkyNextChange(now).difference(now) + const Duration(seconds: 1), () {
      if (!mounted) return;
      setState(() {});
      _scheduleSky();
    });
  }

  void _toggleSky() {
    final on = !_skyOn;
    _skyCache = on;
    setState(() => _skyOn = on);
    KvStore.set(boardSkyKey, on ? '1' : '0').ignore();
  }

  @override
  void dispose() {
    _model.removeListener(_changed);
    _nearTimer?.cancel();
    _skyTimer?.cancel();
    _anim.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _animateDrag(double to, int ms, [VoidCallback? done]) {
    _anim.stop();
    final from = _drag;
    if (_reduce || ms == 0) {
      setState(() => _drag = to);
      done?.call();
      return;
    }
    _anim.duration = Duration(milliseconds: ms);
    void tick() => setState(() => _drag = from + (to - from) * Curves.easeOutCubic.transform(_anim.value));
    _anim.addListener(tick);
    _anim.forward(from: 0).whenCompleteOrCancel(() {
      _anim.removeListener(tick);
      if (_anim.status == AnimationStatus.completed) done?.call();
    });
  }

  // 넘어간 순간 기준 칸과 끈 거리를 함께 바꾼다(그리는 자리는 그대로라 깜빡이지 않는다)
  void _go(int dir) {
    _settling = true;
    _animateDrag(-dir * _width, _turnMs, () {
      final pages = _pages, next = _index + dir;
      setState(() {
        if (next >= 0 && next < pages.length) _id = pages[next];
        _drag = 0;
        _settling = false;
      });
    });
  }

  /// 손을 뗐다: 충분히 끌었거나 튕겼으면 넘기고, 아니면 제자리로
  void settle(double vx, bool ok) {
    // 넘어가는 중에 손가락이 닿아 끊겼으면 '넘기는 중'을 푼다(그 뒤로 끌어서 책이 안 넘어갔다, 2026-12-17 QA)
    _settling = false;
    final d = _drag;
    if (d == 0) return;
    final dir = d < 0 ? 1 : -1;
    final can = dir > 0 ? canNext : canPrev;
    final fling = vx.abs() > _fling && (vx < 0) == (d < 0);
    if (ok && can && (d.abs() > _width * _turnAt || fling)) {
      _go(dir);
    } else {
      _animateDrag(0, 200);
    }
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.paddingOf(context);
    final lib = _model.lib;
    final pages = _pages, index = _index;
    if (index < 0) {
      // 공통 규칙: 위 줄은 다른 밀어 넣은 화면과 같은 NavBar(줄 60 · 꺾쇠 28, 2026-11-19. 줄 56 · 꺾쇠 22였다)
      const head = NavBar(title: '갈피 보드');
      // Material: 글자 기본 모양(없으면 제목·빈 화면 글에 노란 밑줄). 찾을 수 없음 틀(공통 규칙 9장, '책을 찾지 못했어요'였다)
      return Material(
        color: AppColors.bg,
        child: Padding(
          padding: EdgeInsets.only(top: insets.top),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            head,
            Expanded(
              child: Empty(title: '책을 찾을 수 없어요', action: '돌아가기', actionKind: 'secondary', onAction: () => Navigator.of(context).maybePop()),
            ),
          ]),
        ),
      );
    }
    final title = lib.editions[lib.books[_id]?.editionId]?.title ?? '';
    // 하늘은 볼 때마다 지금 시각으로(시간대가 넘어가면 _skyTimer가 다시 그린다)
    final sky = _skyOn ? boardSkyAt(DateTime.now()) : null;
    final dark = sky?.dark ?? false;
    final bar = _barOf(context, pages.length);
    final head = NavBar(title: '갈피 보드', onDark: dark, right: _skyButton(sky));
    final page = Material(
      color: AppColors.bg,
      child: Stack(children: [
        // 바탕: 흰색 또는 하늘 그림(머리 · 상태 표시줄 뒤까지). 바꿀 때는 겹쳐 바뀐다
        Positioned.fill(
          child: AnimatedSwitcher(
            duration: Duration(milliseconds: _reduce ? 0 : _skyFadeMs),
            layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, ?current]),
            child: sky == null
                ? const ColoredBox(key: ValueKey('white'), color: AppColors.bg)
                : Image.asset(sky.asset, key: ValueKey(sky), fit: BoxFit.cover, gaplessPlayback: true, excludeFromSemantics: true),
          ),
        ),
        Column(children: [
          // 다른 상세 화면과 같은 머리줄: 왼쪽 뒤로, 가운데 작은 제목(2026-11-17)
          Padding(padding: EdgeInsets.only(top: insets.top), child: head),
          Expanded(
            child: ClipRect(
              child: LayoutBuilder(builder: (_, box) {
                _width = box.maxWidth;
                return Stack(children: [
                  for (var i = 0; i < pages.length; i++)
                    if ((i - index).abs() <= (_near ? 1 : 0))
                      Positioned(
                        key: ValueKey(pages[i]),
                        left: (i - index) * box.maxWidth + _drag,
                        width: box.maxWidth,
                        top: 0,
                        bottom: 0,
                        child: _BoardPage(id: pages[i], host: this, lib: lib, sky: sky),
                      ),
                ]);
              }),
            ),
          ),
        ]),
        if (pages.length > 1)
          Positioned(
            left: 0,
            right: 0,
            bottom: insets.bottom + 16 + (bar.dotsUp ? bar.height : 0),
            height: bar.dotsUp ? _dotsUpH : _barH,
            child: Center(
              // 화면 낭독: 끌지 않고 위아래 조절 동작으로 넘긴다
              child: Semantics(
                label: '${pages.length}권 중 ${index + 1}번째 책, $title',
                onIncrease: canNext ? () => _go(1) : null,
                onDecrease: canPrev ? () => _go(-1) : null,
                child: PageDots(count: pages.length, index: index, color: dark ? AppColors.white : markInk(lib, _id)),
              ),
            ),
          ),
      ]),
    );
    return dark ? AnnotatedRegion<SystemUiOverlayStyle>(value: _darkBars, child: page) : page;
  }

  /// 머리 오른쪽 해 · 달(겹친 그림): 누르면 시간대별 하늘 ↔ 흰 바탕
  Widget _skyButton(BoardSky? sky) => IconBtn(
        label: sky == null ? '시간대별 하늘 켜기' : '시간대별 하늘 끄기, 지금 ${sky.label}',
        onPress: _toggleSky,
        child: HeadIcon('SunMoon', color: sky == null ? AppColors.icon : sky.dark ? AppColors.white : AppColors.title),
      );
}

/// 크기를 잰 뒤 알린다(카드 실제 높이: 손잡이 자리·누르기 판정)
class _Measured extends SingleChildRenderObjectWidget {
  const _Measured({required this.onSize, super.child});
  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasured(onSize);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasured renderObject) => renderObject.onSize = onSize;
}

class _RenderMeasured extends RenderProxyBox {
  _RenderMeasured(this.onSize);
  ValueChanged<Size> onSize;

  @override
  void performLayout() {
    super.performLayout();
    onSize(size);
  }
}

class _BoardPage extends StatefulWidget {
  const _BoardPage({required this.id, required this.host, required this.lib, this.sky});
  final String id;
  final _BoardScreenState host;
  final Library lib;

  /// 하늘 바탕(없으면 흰 바탕)
  final BoardSky? sky;

  @override
  State<_BoardPage> createState() => _BoardPageState();
}

class _BoardPageState extends State<_BoardPage> with TickerProviderStateMixin {
  final _model = LibraryModel.instance;
  Size _vp = Size.zero;
  BoardView _v = const BoardView(0, 0, 1);
  bool _ready = false, _shown = false;

  // 갈피·자리(서재나 글자 크기가 바뀔 때만 다시 계산)
  Library? _for;
  double _text = 1;
  List<Bookmark> _marks = const [];
  List<BoardSpot> _spots = const [];
  Map<String, BoardSpot> _spotOf = const {};
  BoardBounds _bounds = boardBounds(const []);

  // 고른 갈피(꾹 눌렀다 떼면 고르고, 빈 곳이나 카드를 한 번 누르면 풀린다)와 끄는 갈피
  String? _picked, _held;
  double _dx = 0, _dy = 0;
  Offset _finger = Offset.zero, _grab = Offset.zero;
  double? _resizeW;

  /// 각도 손잡이로 돌리는 동안의 각(도, 2026-11-30 사용자 '갈피보드에서 각도 조절도'). 놓으면 저장
  double? _turnR;
  double _turnFrom = 0, _turnStartR = 0;
  final _heights = <String, double>{};

  /// '더보기'로 펼친 글 카드(이 보드를 보는 동안만)
  final _unfolded = <String>{};
  late final AnimationController _lift = AnimationController(vsync: this, duration: const Duration(milliseconds: 120), reverseDuration: const Duration(milliseconds: 180))
    ..addListener(_redraw);
  late final AnimationController _place = AnimationController(vsync: this, duration: const Duration(milliseconds: 260))..addListener(_redraw);
  late final Ticker _edgeTicker = createTicker(_edgeTick);
  Duration _lastTick = Duration.zero;

  // 손가락
  final _ptrs = <int, Offset>{};
  String _mode = 'idle'; // idle · pending · pan · pinch · card · resize · turn
  Offset _begin = Offset.zero;
  String? _pressCard;
  Timer? _press;
  bool _paging = false;
  VelocityTracker? _vt;
  double _pinchDist = 1, _pinchS = 1;
  Offset _focal = Offset.zero;

  void _redraw() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _press?.cancel();
    _edgeTicker.dispose();
    _lift.dispose();
    _place.dispose();
    super.dispose();
  }

  void _sync(Library lib) {
    final text = MediaQuery.textScalerOf(context).scale(18) / 18; // 문장 글자(18) 기준 배율
    if (identical(lib, _for) && text == _text) return;
    _for = lib;
    _text = text;
    _marks = lib.books[widget.id] != null ? bookmarksOf(lib, widget.id) : const [];
    _spots = boardSpots([for (final m in _marks) BoardMark.of(m)], tallOf: text > 1 ? (m, w) => boardNoteHeight(context, m.text, w) : null);
    _spotOf = {for (final s in _spots) s.id: s};
    _bounds = boardBounds(_spots);
  }

  /// 아래 '전체 보기·+ 갈피' 줄(큰 글씨면 그 위 점 줄까지)이 덮는 높이
  double get _bottomBar {
    final bar = _barOf(context, widget.host._pages.length);
    return MediaQuery.paddingOf(context).bottom + 16 + bar.height + (bar.dotsUp ? _dotsUpH : 0);
  }

  // 처음 열 때: 마지막에 보던 곳, 없으면 전체 보기
  Future<void> _open() async {
    if (_ready || !mounted) return;
    _ready = true;
    BoardView? v;
    try {
      final raw = await KvStore.get(boardViewKey(widget.id));
      final o = raw == null ? null : jsonDecode(raw);
      if (o is Map && [o['x'], o['y'], o['s']].every((n) => n is num && n.isFinite)) {
        v = boardClamp(BoardView((o['x'] as num).toDouble(), (o['y'] as num).toDouble(), (o['s'] as num).toDouble()), _bounds, _vp.width, _vp.height);
      }
    } catch (_) {
      v = null;
    }
    if (!mounted) return;
    setState(() {
      _v = v ?? boardFit(_spots, _vp.width, _vp.height, _bottomBar);
      _shown = true;
    });
  }

  // 마지막 보던 곳은 다음에 열 때의 편의라 저장하지 못해도 알리지 않는다(처리하지 않은 실패로 남지 않게)
  void _saveView() => KvStore.set(boardViewKey(widget.id), jsonEncode({'x': _v.x, 'y': _v.y, 's': _v.s})).ignore();

  void _animateTo(BoardView to) {
    final from = _v;
    if (MediaQuery.of(context).disableAnimations) {
      setState(() => _v = to);
      return;
    }
    void tick() {
      final t = Curves.easeOutCubic.transform(_place.value);
      _v = BoardView(from.x + (to.x - from.x) * t, from.y + (to.y - from.y) * t, from.s + (to.s - from.s) * t);
    }

    _place.addListener(tick);
    _place.forward(from: 0).whenCompleteOrCancel(() => _place.removeListener(tick));
  }

  // ---------- 카드 자리 ----------
  double _widthOf(BoardSpot o) => o.id == _picked && _resizeW != null ? _resizeW! : o.w;

  /// 지금 그릴 각(도): 돌리는 중이면 손잡이 각
  double _rotOf(BoardSpot o) => o.id == _picked && _turnR != null ? _turnR! : o.rot;
  // 사진 갈피 판정은 카드 · 필터와 같은 isPhotoMark(글이 있으면 사진을 곁들여도 문장 갈피, 2026-11-19)
  double _minHeightOf(Bookmark m, double w) => boardHeightAt(w, boardTextChars(m.text), isPhotoMark(m.text, m.photoUri) ? boardPhotoRatio(m.photoRatio) : 0);

  /// 카드 가운데(보드 좌표): 왼쪽 위는 추정 높이로 놓고, 돌리기 가운데는 실제 크기의 가운데
  ({Offset c, double w, double h}) _box(Bookmark m, BoardSpot o) {
    final w = _widthOf(o);
    final h = _heights[m.id] ?? _minHeightOf(m, w);
    final held = m.id == _held;
    return (c: Offset(o.x - o.w / 2 + w / 2 + (held ? _dx : 0), o.y - o.h / 2 + h / 2 + (held ? _dy : 0)), w: w, h: h);
  }

  Offset _toBoard(Offset p) => Offset((p.dx - _v.x) / _v.s, (p.dy - _v.y) / _v.s);
  Offset _toScreen(Offset b) => Offset(b.dx * _v.s + _v.x, b.dy * _v.s + _v.y);

  /// 그리는 차례: 나중에 만지거나 고친 갈피가 위(기기가 달라도 같은 순서), 펼친 갈피(아래 카드를 덮는다), 고른 갈피, 드는 갈피가 맨 위
  List<Bookmark> get _drawOrder {
    final list = [..._marks]..sort((p, q) => p.updatedAt.compareTo(q.updatedAt));
    for (final top in [..._unfolded, _picked, _held]) {
      final i = list.indexWhere((m) => m.id == top);
      if (i >= 0) list.add(list.removeAt(i));
    }
    return list;
  }

  String? _cardAt(Offset p) {
    final b = _toBoard(p);
    for (final m in _drawOrder.reversed) {
      final o = _spotOf[m.id];
      if (o == null) continue;
      final box = _box(m, o);
      final a = -_rotOf(o) * math.pi / 180, d = b - box.c;
      final lx = d.dx * math.cos(a) - d.dy * math.sin(a), ly = d.dx * math.sin(a) + d.dy * math.cos(a);
      if (lx.abs() <= box.w / 2 && ly.abs() <= box.h / 2) return m.id;
    }
    return null;
  }

  /// 손잡이: 돌아간 카드의 오른쪽 아래 모서리(화면 좌표)
  Offset? _handleAt() {
    final id = _picked;
    final m = id == null ? null : _marks.where((x) => x.id == id).firstOrNull;
    final o = id == null ? null : _spotOf[id];
    if (m == null || o == null) return null;
    final box = _box(m, o);
    final r = _rotOf(o) * math.pi / 180, hw = box.w / 2, hh = box.h / 2;
    return _toScreen(box.c + Offset(hw * math.cos(r) - hh * math.sin(r), hw * math.sin(r) + hh * math.cos(r)));
  }

  /// 각도 손잡이: 돌아간 카드의 오른쪽 위 모서리(화면 좌표). 폭 손잡이(오른쪽 아래)와 같은 모양, 왼쪽 위는 테이프 자리
  Offset? _turnAt() {
    final id = _picked;
    final m = id == null ? null : _marks.where((x) => x.id == id).firstOrNull;
    final o = id == null ? null : _spotOf[id];
    if (m == null || o == null) return null;
    final box = _box(m, o);
    final r = _rotOf(o) * math.pi / 180, hw = box.w / 2, hh = -box.h / 2;
    return _toScreen(box.c + Offset(hw * math.cos(r) - hh * math.sin(r), hw * math.sin(r) + hh * math.cos(r)));
  }

  /// 카드 가운데(화면 좌표): 손가락이 이 점을 도는 각만큼 카드를 돌린다
  Offset _centerOnScreen(String id) {
    final m = _marks.firstWhere((x) => x.id == id);
    return _toScreen(_box(m, _spotOf[id]!).c);
  }

  // ---------- 손가락 ----------
  /// 먼저 닿은 손가락. 카드 옮기기 · 폭 · 각도는 이 손가락만 따른다(손바닥이나 다른 손가락이 닿으면 카드가 그리로 튀었다, 2026-12-17 QA)
  int _lead = -1;
  bool get _one => _mode == 'card' || _mode == 'resize' || _mode == 'turn';

  void _down(PointerDownEvent e) {
    _ptrs[e.pointer] = e.localPosition;
    if (_ptrs.length == 1) {
      _lead = e.pointer;
      _place.stop();
      _vt = VelocityTracker.withKind(e.kind)..addPosition(e.timeStamp, e.localPosition);
      _begin = e.localPosition;
      final h = _handleAt();
      if (h != null && _held == null && (e.localPosition - h).distance <= _handle / 2 + 4) {
        _mode = 'resize';
        _resizeW = _spotOf[_picked]!.w;
        return;
      }
      final t = _turnAt();
      if (t != null && _held == null && (e.localPosition - t).distance <= _handle / 2 + 4) {
        _mode = 'turn';
        final c = _centerOnScreen(_picked!);
        _turnFrom = math.atan2(e.localPosition.dy - c.dy, e.localPosition.dx - c.dx);
        _turnStartR = _spotOf[_picked]!.rot;
        _turnR = _turnStartR;
        return;
      }
      _mode = 'pending';
      _pressCard = _cardAt(e.localPosition);
      _press?.cancel();
      if (_pressCard != null) _press = Timer(_hold, _startCard);
    } else if (_ptrs.length == 2 && (_mode == 'pending' || _mode == 'pan')) {
      _press?.cancel();
      if (widget.host.drag != 0) widget.host.settle(0, false);
      _paging = false;
      _mode = 'pinch';
      final p = _ptrs.values.toList();
      _pinchDist = math.max(1, (p[0] - p[1]).distance);
      _pinchS = _v.s;
      _focal = (p[0] + p[1]) / 2;
    }
  }

  void _move(PointerMoveEvent e) {
    if (!_ptrs.containsKey(e.pointer)) return;
    _ptrs[e.pointer] = e.localPosition;
    if (_ptrs.length == 1) _vt?.addPosition(e.timeStamp, e.localPosition);
    if (_one && e.pointer != _lead) return;
    switch (_mode) {
      case 'pending':
        final d = e.localPosition - _begin;
        if (d.distance <= _slop) return;
        _press?.cancel();
        _mode = 'pan';
        // 가로로 시작한 한 손가락 끌기만 책을 넘긴다. 세로 끌기와 두 손가락은 보드만 움직인다
        final host = widget.host;
        _paging = !host.settling && (host.canPrev || host.canNext) && _ptrs.length <= 1 && d.dx.abs() > d.dy.abs();
        _panBy(e.localDelta);
      case 'pan':
        _panBy(e.localDelta);
      case 'pinch':
        if (_ptrs.length < 2) return;
        final p = _ptrs.values.take(2).toList();
        final focal = (p[0] + p[1]) / 2;
        final next = math.max(boardMinScale, math.min(boardMaxScale, _pinchS * (p[0] - p[1]).distance / _pinchDist));
        final k = next / _v.s;
        final moved = focal - _focal;
        _focal = focal;
        setState(() {
          _v = boardClamp(BoardView(focal.dx - (focal.dx - _v.x) * k + moved.dx, focal.dy - (focal.dy - _v.y) * k + moved.dy, next), _bounds, _vp.width, _vp.height);
        });
      case 'card':
        setState(() {
          _finger = e.localPosition;
          _followFinger();
        });
      case 'resize':
        final d = e.localDelta.dx.abs() >= e.localDelta.dy.abs() ? e.localDelta.dx : e.localDelta.dy;
        setState(() => _resizeW = math.max(boardMinW, math.min(boardMaxW, _resizeW! + d / _v.s)));
      case 'turn':
        final c = _centerOnScreen(_picked!);
        final now = math.atan2(e.localPosition.dy - c.dy, e.localPosition.dx - c.dx);
        setState(() => _turnR = boardTurned(_turnStartR, (now - _turnFrom) * 180 / math.pi));
    }
  }

  void _panBy(Offset delta) {
    final host = widget.host;
    var dx = delta.dx;
    if (_paging) {
      // 넘기다 되돌아오면 책이 제자리에 온 뒤에야 보드가 움직인다
      final d = host.drag;
      if (d != 0) {
        final nd = d + dx;
        if (nd * d > 0) {
          host.drag = math.max(-_vp.width, math.min(_vp.width, nd));
          return;
        }
        host.drag = 0;
        dx = nd;
      }
      final slide = boardPageSlide(_v.x, dx, _v.s, (x0: _bounds.x0, x1: _bounds.x1), _vp.width);
      if (slide.left != 0 && (slide.left < 0 ? host.canNext : host.canPrev)) host.drag = slide.left;
      dx = slide.x - _v.x;
    }
    setState(() => _v = boardClamp(BoardView(_v.x + dx, _v.y + (host.drag != 0 ? 0 : delta.dy), _v.s), _bounds, _vp.width, _vp.height));
  }

  void _up(PointerEvent e, {required bool ok}) {
    if (!_ptrs.containsKey(e.pointer)) return;
    final at = _ptrs.remove(e.pointer)!;
    if (_one && e.pointer != _lead) return;
    switch (_mode) {
      case 'pending':
        _press?.cancel();
        _mode = 'idle';
        if (ok && (at - _begin).distance <= _tapSlop) _tap(_pressCard, at);
      case 'pan':
      case 'pinch':
        if (_ptrs.length == 1) {
          // 두 손가락 중 하나를 뗐다: 남은 손가락으로 보드만 움직인다
          _mode = 'pan';
          _paging = false;
          return;
        }
        if (_ptrs.isNotEmpty) return;
        _mode = 'idle';
        _saveView();
        final vx = _vt?.getVelocity().pixelsPerSecond.dx ?? 0;
        widget.host.settle(vx, ok);
      case 'card':
        _mode = 'idle';
        _drop(ok);
      case 'resize':
        _mode = 'idle';
        _commitWidth(ok);
      case 'turn':
        _mode = 'idle';
        _commitTurn(ok);
    }
  }

  void _tap(String? card, Offset at) {
    if (_picked != null) {
      setState(() => _picked = null);
    } else if (card != null) {
      // 긴 글 카드의 '더보기' · '접기'(쪽수 줄 왼쪽 자리): 그 자리에서 아래로 펼치거나 접는다(2026-11-30 사용자)
      if (_onFold(card, at)) {
        setState(() => _unfolded.contains(card) ? _unfolded.remove(card) : _unfolded.add(card));
        return;
      }
      openBookmark(context, card);
    }
  }

  /// 누른 자리가 그 카드의 '더보기' · '접기' 자리인지(카드 아래 끝 줄의 왼쪽 반, 돌린 카드 안 좌표로)
  bool _onFold(String id, Offset at) {
    final m = _marks.where((x) => x.id == id).firstOrNull;
    final o = _spotOf[id];
    if (m == null || o == null || isPhotoMark(m.text, m.photoUri)) return false;
    final w = _widthOf(o);
    if (!_unfolded.contains(id) && !boardTextCut(context, m.text, w)) return false;
    final box = _box(m, o);
    final a = -_rotOf(o) * math.pi / 180, d = _toBoard(at) - box.c;
    final lx = d.dx * math.cos(a) - d.dy * math.sin(a), ly = d.dx * math.sin(a) + d.dy * math.cos(a);
    return ly >= box.h / 2 - _foldZone && lx <= 0;
  }

  void _startCard() {
    if (_mode != 'pending' || _pressCard == null || !mounted) return;
    _mode = 'card';
    setState(() {
      _held = _pressCard;
      _dx = 0;
      _dy = 0;
      _finger = _ptrs[_lead] ?? _ptrs.values.first;
      _grab = _toBoard(_finger);
    });
    _lift.forward();
    _lastTick = Duration.zero;
    _edgeTicker.start();
  }

  // 끄는 자리는 손가락 위치로 바로 계산한다(끌다가 화면 끝에 닿아 보드가 넓어져도 카드가 손가락 아래에 남는다)
  void _followFinger() {
    final b = _toBoard(_finger);
    _dx = b.dx - _grab.dx;
    _dy = b.dy - _grab.dy;
  }

  void _edgeTick(Duration now) {
    final dt = _lastTick == Duration.zero ? 16 : (now - _lastTick).inMicroseconds / 1000;
    _lastTick = now;
    final f = _finger;
    final near = f.dx < _edge || f.dx > _vp.width - _edge || f.dy < _edge || f.dy > _vp.height - _edge;
    if (!near || _v.s <= _edgeMinScale) return;
    final k = math.max(_edgeMinScale / _v.s, math.pow(_edgeZoom, dt / 1000).toDouble());
    setState(() {
      _v = boardZoomAt(_v, k, _vp.width / 2, _vp.height / 2);
      _followFinger();
    });
  }

  List<({String id, double x, double y, double rot})> get _spotList => [for (final s in _spots) (id: s.id, x: s.x, y: s.y, rot: s.rot)];

  /// 자리 · 폭 저장: 화면에는 바로 보이고, 기기에 저장하지 못하면 서재가 앞 자리로 되돌아가(카드도 돌아간다) 알린다
  /// (공통 규칙 11장: 결과를 기다리지 않고 실패를 버렸다. 2026-11-20 QA: 옮긴 채 아무 알림 없다가 다시 켜면 앞 자리였다).
  /// 그사이 이 쪽이 닫혔으면(옆 책으로 넘김) 보드 화면이 알린다
  void _saveSpot(String id, {required double x, required double y, required double rot, double? w}) {
    final host = widget.host;
    _model.updateBoard(_spotList, id, x: x, y: y, rot: rot, w: w).catchError((Object e) {
      final title = w != null ? '갈피 크기를 저장하지 못했어요' : '갈피 자리를 저장하지 못했어요';
      if (mounted) {
        appAlert(context, title, errorText(e));
      } else if (host.mounted) {
        final c = host.context;
        if (c.mounted) appAlert(c, title, errorText(e));
      }
    });
  }

  void _drop(bool ok) {
    _edgeTicker.stop();
    _lift.reverse();
    _saveView();
    final id = _held!, o = _spotOf[id]!;
    if (ok && _dx.abs() + _dy.abs() >= 2) {
      final nx = math.max(-_reach, math.min(_reach, o.x + _dx)).roundToDouble();
      final ny = math.max(-_reach, math.min(_reach, o.y + _dy)).roundToDouble();
      _saveSpot(id, x: nx, y: ny, rot: o.rot);
    }
    setState(() {
      _held = null;
      _dx = 0;
      _dy = 0;
      if (ok) _picked = id;
    });
  }

  // 손잡이: 폭이 바뀌면 글은 그 폭에 맞춰 다시 줄 바꿈된다. 왼쪽 위 모서리는 그대로
  void _commitWidth(bool ok) {
    final id = _picked, nw = _resizeW;
    final m = id == null ? null : _marks.where((x) => x.id == id).firstOrNull;
    final o = id == null ? null : _spotOf[id];
    if (ok && m != null && o != null && nw != null && nw.round() != o.w) _resize(m, o, nw.roundToDouble());
    setState(() => _resizeW = null);
  }

  // 각도 손잡이를 놓으면 그 각으로 저장(가운데 자리 · 폭은 그대로)
  void _commitTurn(bool ok) {
    final id = _picked, r = _turnR;
    final o = id == null ? null : _spotOf[id];
    if (ok && o != null && r != null && (r - o.rot).abs() >= 0.05) _saveSpot(o.id, x: o.x, y: o.y, rot: r);
    setState(() => _turnR = null);
  }

  /// 화면 읽기 · 키보드로 돌리기(5도씩)
  void _turnBy(double d) {
    final id = _picked;
    final o = id == null ? null : _spotOf[id];
    if (o == null) return;
    final r = boardTurned(o.rot, d);
    if ((r - o.rot).abs() >= 0.05) _saveSpot(o.id, x: o.x, y: o.y, rot: r);
  }

  void _resize(Bookmark m, BoardSpot o, double width) {
    final r = boardResized(BoardMark.of(m), o, width);
    _saveSpot(m.id, x: r.boardX, y: r.boardY, rot: r.boardRot, w: r.boardW);
  }

  void _fit() {
    final v = boardFit(_spots, _vp.width, _vp.height, _bottomBar);
    _animateTo(v);
    KvStore.set(boardViewKey(widget.id), jsonEncode({'x': v.x, 'y': v.y, 's': v.s})).ignore();
  }

  void _addHere() {
    final size = boardCardSize(text: '갈피에 남길 문장 두 줄 정도');
    final spot = boardFreeSpot(boardRects(_spots), _v, _vp.width, _vp.height, size);
    openNewBookmark(context, book: widget.id, boardX: spot.x, boardY: spot.y);
  }

  // ---------- 그리기 ----------
  Widget _card(Bookmark m, BoardSpot o, String? color, Color ring) {
    final w = _widthOf(o);
    final held = m.id == _held;
    final lift = held || (_held == null && m.id == _picked) ? _lift.value : 0.0;
    final page = m.page != null && m.page != 0 ? ', ${m.page}쪽' : '';
    return Positioned(
      key: ValueKey(m.id),
      left: o.x - o.w / 2,
      top: o.y - o.h / 2,
      width: w,
      child: Transform.translate(
        offset: held ? Offset(_dx, _dy) : Offset.zero,
        child: Transform.rotate(
          angle: _rotOf(o) * math.pi / 180,
          child: Transform.scale(
            scale: 1 + (_liftScale - 1) * lift,
            child: Semantics(
              button: true,
              label: '${m.text.trim().isEmpty ? '사진 갈피' : m.text.trim()}$page',
              hint: '눌러서 크게 읽기, 꾹 눌러 옮기기',
              onTap: () => openBookmark(context, m.id),
              child: _Measured(
                onSize: (s) {
                  final old = _heights[m.id];
                  _heights[m.id] = s.height;
                  // 고른 갈피의 높이가 바뀌면 손잡이 자리도 다시
                  if (m.id == _picked && old != null && (old - s.height).abs() > 0.5) WidgetsBinding.instance.addPostFrameCallback((_) => _redraw());
                },
                child: Stack(clipBehavior: Clip.none, children: [
                  // 들어 올린 동안만 깊은 그림자
                  if (lift > 0.01)
                    Positioned.fill(
                      child: Opacity(
                        opacity: lift,
                        child: const DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.all(Radius.circular(4)),
                            boxShadow: [BoxShadow(color: Color.fromRGBO(60, 50, 45, 0.28), offset: Offset(0, 12), blurRadius: 24)],
                          ),
                        ),
                      ),
                    ),
                  BoardCard(mark: m, color: color, minHeight: _minHeightOf(m, w), width: w, open: _unfolded.contains(m.id), glass: widget.sky != null),
                  if (m.id == _picked)
                    Positioned(
                      left: -3,
                      top: -3,
                      right: -3,
                      bottom: -3,
                      child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: ring, width: 1.5), borderRadius: BorderRadius.circular(5))),
                    ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    _sync(lib);
    final b = lib.books[widget.id];
    final e = b == null ? null : lib.editions[b.editionId];
    if (b == null || e == null) return const SizedBox.shrink();
    final color = ribbonOf(lib, b.id);
    final ring = markInk(lib, b.id);
    final handle = _held == null ? _handleAt() : null;
    final turn = _held == null ? _turnAt() : null;
    return Stack(children: [
      Column(children: [
        _bookRow(lib, e),
        Expanded(
          child: LayoutBuilder(builder: (_, box) {
            final vp = box.biggest;
            _vp = vp;
            // 빈 보드에서 첫 갈피를 남기고 돌아온 때도 연다(화면 크기가 바뀔 때만 열어 갈피가 안 보였다, 2026-12-17 QA)
            if (!_ready && _spots.isNotEmpty && vp.width > 0) WidgetsBinding.instance.addPostFrameCallback((_) => _open());
            return Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _down,
              onPointerMove: _move,
              onPointerUp: (e) => _up(e, ok: true),
              onPointerCancel: (e) => _up(e, ok: false),
              child: ClipRect(
                child: Stack(children: [
                  if (_marks.isEmpty)
                    Center(child: Empty(title: '아직 남긴 갈피가 없어요', onDark: _dark))
                  else
                    Positioned.fill(
                      child: Opacity(
                        opacity: _shown ? 1 : 0,
                        child: Transform(
                          transform: Matrix4.translationValues(_v.x, _v.y, 0)..scaleByDouble(_v.s, _v.s, 1, 1),
                          child: Stack(clipBehavior: Clip.none, children: [
                            for (final m in _drawOrder)
                              if (_spotOf[m.id] case final o?) _card(m, o, color, ring),
                          ]),
                        ),
                      ),
                    ),
                  // 손잡이는 확대·축소와 상관없이 같은 크기로
                  if (handle != null && _shown) _handleKnob(handle, ring),
                  if (turn != null && _shown) _turnKnob(turn, ring),
                ]),
              ),
            );
          }),
        ),
      ]),
      _bottomButtons(),
    ]);
  }

  bool get _dark => widget.sky?.dark ?? false;

  /// 단추 모양: 흰 바탕은 회색 선, 하늘 위는 비치는 흰 막
  String get _btnKind => widget.sky == null ? 'secondary' : _dark ? 'glassDark' : 'glass';

  /// 보드 위 책 줄: 표지 · 제목 · '저자 | 갈피 N개' · 목록 보기
  /// 공통 규칙: 책 줄은 BookRow small, 저자는 모두(2026-11-19. 표지 34 · 첫 저자만이었다)
  Widget _bookRow(Library lib, Edition e) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.page),
        child: BookRow(
          cover: LinkedCover(lib: lib, id: widget.id, width: BookRow.coverWidth(BookRowSize.small)),
          title: e.title,
          meta: [if (e.authors.isNotEmpty) authorLine(e.authors), '갈피 ${_marks.length}개'].join(metaSep),
          onDark: _dark,
          trailing: Btn(
            label: '목록 보기',
            kind: _btnKind,
            size: 'medium',
            onPress: () {
              Navigator.of(context).popUntil((r) => r.isFirst);
              AppNav.instance.goBookmarks(widget.id);
            },
          ),
        ),
      );

  /// 고른 갈피의 폭 손잡이(화면 좌표)
  Widget _handleKnob(Offset at, Color ring) => Positioned(
        left: at.dx - _handle / 2,
        top: at.dy - _handle / 2,
        width: _handle,
        height: _handle,
        child: Semantics(
          slider: true,
          label: '갈피 크기',
          onIncrease: () => _resizeBy(24),
          onDecrease: () => _resizeBy(-24),
          child: Center(
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(color: AppColors.bg, shape: BoxShape.circle, border: Border.all(color: ring, width: 1.5)),
              child: const Center(child: LucideIcon('MoveDiagonal2', size: 14)),
            ),
          ),
        ),
      );

  /// 고른 갈피의 각도 손잡이(화면 좌표): 폭 손잡이와 같은 흰 원, 안은 돌리기 그림. 끌면 카드 가운데를 축으로 돈다
  Widget _turnKnob(Offset at, Color ring) => Positioned(
        left: at.dx - _handle / 2,
        top: at.dy - _handle / 2,
        width: _handle,
        height: _handle,
        child: Semantics(
          slider: true,
          label: '갈피 각도',
          value: '${(_spotOf[_picked]?.rot ?? 0).round()}도',
          onIncrease: () => _turnBy(5),
          onDecrease: () => _turnBy(-5),
          child: Center(
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(color: AppColors.bg, shape: BoxShape.circle, border: Border.all(color: ring, width: 1.5)),
              child: const Center(child: LucideIcon('RotateCw', size: 14)),
            ),
          ),
        ),
      );

  /// 아래 '전체 보기 · + 갈피'. 작은 타이머가 이 줄 위에 뜨게 높이(아래 여백 포함)를 알린다('+ 갈피'를 가렸다, 2026-11-16)
  Widget _bottomButtons() => Positioned(
        // 공통 규칙: 옆 여백은 화면 여백(2026-11-19. 16이었다)
        left: Space.page,
        right: Space.page,
        bottom: 0,
        child: FooterReport(
          child: Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom + 16),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Btn(label: '전체 보기', kind: _btnKind, size: 'medium', disabled: _marks.isEmpty, onPress: _fit),
              // 화면 읽기 이름은 '갈피 추가'(단추 글은 '+ 갈피'라 '갈피'로만 읽혔다. Btn에 이름을 따로 줄 길이 없어 바깥에서 준다)
              Semantics(
                button: true,
                label: '갈피 추가',
                onTap: _addHere,
                excludeSemantics: true,
                child: Btn(label: '갈피', kind: _btnKind, size: 'medium', icon: LucideIcon('Plus', size: 18, color: _dark ? AppColors.white : AppColors.ink), onPress: _addHere),
              ),
            ]),
          ),
        ),
      );

  void _resizeBy(double d) {
    final id = _picked;
    final m = id == null ? null : _marks.where((x) => x.id == id).firstOrNull;
    final o = id == null ? null : _spotOf[id];
    if (m == null || o == null) return;
    final nw = math.max(boardMinW, math.min(boardMaxW, o.w + d));
    if (nw.round() != o.w) _resize(m, o, nw.roundToDouble());
  }
}
