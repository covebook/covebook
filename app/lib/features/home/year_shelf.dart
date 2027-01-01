// 지난 연도 책장 한 쪽(지금 앱 features/home/YearShelf.tsx, 보기 전용. 다음 해 1월 7일까지는 머리의 '꾸미기' · '+'로 고친다, 2026-12-17): 그해 남긴 책장을 지금 책장과 같은 그림·카메라로 그린다.
// 저장된 모습 그대로(기대기를 다시 풀지 않는다), 한 번 구워 그림 한 장으로 굳힌다(끌기·꾸미기가 없어 다시 그릴 일이 없다).
// 책을 짧게 누르면 그해 기록(상태·한 줄 감상·그해까지의 최근 메모)으로 책 정보 시트를 연다. 숨긴 책은 '책 정보 보기'가 없다.
// 머리줄: 벽에 새긴 그해 숫자 가운데, 오른쪽 위 공유 아이콘 하나(보이는 책장을 그대로 찍어 보낸다). 고칠 수 있는 동안은 숫자가 왼쪽, 아이콘 셋
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/idle_bars.dart';
import '../../domain/bookcase.dart';
import '../../domain/book3.dart' show corners;
import '../../domain/camera.dart';
import '../../domain/place_books.dart';
import '../../domain/shelf_row.dart';
import '../../scene_config/skin.dart' show skinChoice;
import '../../scene_config/spine_look.dart';
import '../../services/share_image.dart';
import '../../store/library_model.dart';
import '../../store/library_store.dart';
import '../../ui/bake.dart';
import '../../ui/book_key.dart';
import '../../ui/cover_photo.dart';
import '../../ui/engraved_year.dart';
import '../../ui/feedback.dart' show shareFailAlert;
import '../../ui/kit.dart' show Space;
import '../../ui/metrics.dart';
import '../../ui/plane_key.dart';
import '../../ui/row_bake.dart';
import '../../ui/scene.dart';
import '../../ui/theme.dart';
import 'book_sheet.dart';
import 'overview_scroll.dart';
import 'home_screen.dart' show GlowPainter, HeaderIcons, ShelfPainter, headerLastCenter, homeHeaderHeight, navigationShelfReserve;

const _yearSize = 34.0; // 시안: 숫자 높이 약 24dp

ShaderSlots? _gridSlots, _bakeSlots;

class YearShelf extends StatefulWidget {
  const YearShelf({super.key, required this.bookcase, required this.active, this.paused = false, this.headerOpacity = 1, this.onEdit, this.onBaked, this.overview});
  final Bookcase bookcase;

  /// 고치기(꾸미기 · 책장에 꽂기): 고칠 수 있는 동안만 아이콘이 보인다. 세로 밀기를 넘겨 보던 자리에서 잇는다
  final void Function(Bookcase c, ScrollController scroll, {bool place})? onEdit;

  /// 이 책장을 다 그렸다(고친 뒤 새 모습이 나왔는지 홈이 본다)
  final ValueChanged<Bookcase>? onBaked;

  /// 꾸미는 중: 모양을 고르는 동안은 다시 굽지 않고 마친 뒤 한 번
  final bool paused;

  /// 지금 보이는 쪽(시트·누르기는 이때만)
  final bool active;

  /// 줄이면 머리글이 사라진다(모아 보기)
  final double headerOpacity;

  /// 모아 보기로 간 정도(0~1). 줄이는 만큼 맨 위로 올라간다(overview_scroll)
  final ValueListenable<double>? overview;

  @override
  State<YearShelf> createState() => _YearShelfState();
}

class _YearShelfState extends State<YearShelf> {
  Library? _lib;
  BakeCase? _case;
  final _atlases = <ui.Image>[];
  final _spots = <List<Spot>>[];
  final _spaces = <double>[];
  final _keys = <({PlaneKey wall, PlaneKey floor})>[];
  List<Map<String, BookKey>> _bookKeys = const [];
  Map<String, CoverPhoto> _photos = const {};
  ui.Image? _image;
  Object? _imageKey;
  String? _sel;
  bool _shooting = false;
  final _shot = GlobalKey();
  final _scroll = ScrollController();
  late final _toTop = OverviewScroll(_scroll);
  void _overviewMoved() => _toTop.follow(widget.overview?.value ?? 0);
  ({ShelfMetrics m, List<RowGeom> geo, double top})? _geom;

  @override
  void initState() {
    super.initState();
    spineLooks.addListener(_loadPhotos);
    widget.overview?.addListener(_overviewMoved);
    _load();
  }

  /// 구운 때의 선반 · 벽지와 책장. 달라지면 다시 굽는다(2026-12-17 QA: 앱을 다시 켤 때까지 지난 책장만 옛 벽지 · 옛 선반이었다)
  String? _bakedLook;
  int _gen = 0;
  Timer? _reload;

  String get _look => '${skinChoice.key}|${widget.bookcase.id}|${widget.bookcase.updatedAt}|${widget.bookcase.createdAt}';

  @override
  void didUpdateWidget(YearShelf old) {
    super.didUpdateWidget(old);
    if (widget.paused || _bakedLook == _look) return;
    _reload?.cancel();
    _reload = Timer(const Duration(milliseconds: 400), _load);
  }

  @override
  void dispose() {
    _reload?.cancel();
    spineLooks.removeListener(_loadPhotos);
    widget.overview?.removeListener(_overviewMoved);
    for (final i in _atlases) {
      i.dispose();
    }
    _image?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final gen = ++_gen, look = _look, bookcase = widget.bookcase;
    _bakedLook = look;
    final lib = await loadYearShelf(bookcase);
    final shelves = placeShelves(lib, frozen: true);
    final c = BakeCase([for (var i = 0; i < shelves.length; i++) rowFromBooks(shelves[i], lib.books, rowSpace, top: i == 0, last: i == shelves.length - 1)]);
    await ShelfPainter.load();
    _gridSlots ??= await ShaderSlots.load('shaders/grid.frag', gridUniformNames);
    _bakeSlots ??= await ShaderSlots.load('shaders/bake.frag', bakeUniformNames);
    final images = <ui.Image>[], spots = <List<Spot>>[], spaces = <double>[], keys = <({PlaneKey wall, PlaneKey floor})>[], bookKeys = <Map<String, BookKey>>[];
    for (final r in c.rows) {
      // 지금 책장과 같은 줄이면 담아 둔 그림을 쓴다(row_bake)
      final b = (await bakeRow(_gridSlots!, _bakeSlots!, c, r, stamp: true))!;
      images.add(b.image);
      spots.add(b.at);
      spaces.add(r.space);
      keys.add(b.keys);
      bookKeys.add(b.bookKeys);
    }
    if (!mounted || gen != _gen) {
      for (final i in images) {
        i.dispose();
      }
      return;
    }
    final old = [..._atlases];
    setState(() {
      _lib = lib;
      _case = c;
      _atlases
        ..clear()
        ..addAll(images);
      _spots
        ..clear()
        ..addAll(spots);
      _spaces
        ..clear()
        ..addAll(spaces);
      _keys
        ..clear()
        ..addAll(keys);
      _bookKeys = bookKeys;
    });
    if (old.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final i in old) {
          i.dispose();
        }
      });
    }
    _loadPhotos();
    widget.onBaked?.call(bookcase);
  }

  /// 표지 사진: 받는 대로 다시 그린다(그 전까지는 코드로 그린 장정). 책 옆면 모양이 바뀌어도 다시
  void _loadPhotos() {
    final lib = _lib;
    if (lib == null) return;
    // '실물'을 고른 책의 표지는 책등 사진도 받는다
    final spineFor = spinePhotoCovers(lib.books);
    for (final uri in {for (final b in lib.books) ?b.coverArtUri}) {
      loadCoverPhoto(uri, withSpine: spineFor.contains(uri)).then((p) {
        if (p != null && mounted) setState(() => _photos = {..._photos, uri: p});
      });
    }
  }

  /// 그린 책마다 화면 윤곽(콘텐츠 좌표)과 가장 앞 깊이(지금 책장과 같은 카메라·변환)
  Iterable<({String id, ui.Path path, double z})> _outlines([String? only]) sync* {
    final g = _geom, c = _case;
    if (g == null || c == null) return;
    final cam = Cam(viewPitchMin);
    for (var i = 0; i < g.geo.length && i < c.rows.length; i++) {
      final px = Affine(g.m.scale, g.m.originX + sideMargin * g.m.scale, g.top + g.geo[i].baseline);
      for (final b in c.rows[i].books) {
        if (only != null && b.id != only) continue;
        yield (id: b.id, path: bookOutline(cam, px, b), z: corners(b).map((v) => v.z).reduce(math.min));
      }
    }
  }

  Future<void> _tap(Offset p) async {
    if (!widget.active) return;
    String? best;
    var bestZ = double.infinity;
    for (final o in _outlines()) {
      if (o.z < bestZ && o.path.contains(p)) {
        bestZ = o.z;
        best = o.id;
      }
    }
    if (best == null) return;
    final model = LibraryModel.instance;
    await model.load();
    if (!mounted) return;
    // 그해 서재(그때 상태·한 줄 감상·그해까지의 메모)로 연다
    final view = bookcaseLibrary(model.lib, widget.bookcase);
    final mine = view.books[best];
    if (mine == null) return;
    setState(() => _sel = best);
    await showBookSheet(context, best, view: view, year: widget.bookcase.year);
    if (mounted) setState(() => _sel = null);
  }

  // 공유: 보이는 책장을 그대로 찍어 보낸다(찍는 동안 아이콘은 숨긴다)
  Future<void> _share() async {
    setState(() {
      _sel = null;
      _shooting = true;
    });
    final dpr = MediaQuery.devicePixelRatioOf(context);
    try {
      await WidgetsBinding.instance.endOfFrame;
      final boundary = _shot.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) throw ShareImageError('image', '책장 그림을 뜨지 못했어요.');
      final img = await boundary.toImage(pixelRatio: dpr);
      final png = await pngOf(img);
      img.dispose();
      if (mounted) setState(() => _shooting = false);
      await sharePng(png, name: 'bookcase_${widget.bookcase.year}', title: '${widget.bookcase.year}년 책장');
    } catch (e) {
      // 책 공유와 같은 창: 앱이 만든 안내는 그대로, 그 밖 예외는 사람 문장. 취소 · 다시 시도
      if (mounted) shareFailAlert(context, e, _share);
    } finally {
      if (mounted) setState(() => _shooting = false);
    }
  }

  Widget _shelf(Size size, double top, double bottomInset, double viewport, double dpr) {
    final c = _case!;
    final painter = ShelfPainter(
      rows: c.rows,
      atlases: _atlases,
      rowSpots: _spots,
      spaces: _spaces,
      photos: _photos,
      bookKeys: _bookKeys,
      keys: _keys,
      contentTop: top,
      bottomInset: bottomInset,
      viewport: viewport,
    );
    final w = (size.width * dpr).ceil(), h = (size.height * dpr).ceil();
    if (w > 8192 || h > 8192) return CustomPaint(painter: painter);
    // 한 번 그려 굳힌다(표지가 올 때만 다시)
    final key = (_photos, w, h, _gen);
    if (_image == null || _imageKey != key) {
      final rec = ui.PictureRecorder();
      painter.paint(Canvas(rec)..scale(dpr), size);
      final pic = rec.endRecording();
      final old = _image;
      _image = pic.toImageSync(w, h);
      _imageKey = key;
      pic.dispose();
      if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    return RawImage(image: _image, width: size.width, height: size.height, scale: dpr, filterQuality: FilterQuality.none, fit: BoxFit.fill);
  }

  @override
  Widget build(BuildContext context) {
    // 아래 안전 여백은 시스템 아래 막대를 숨긴 동안에도 숨기기 전 값(책장 줄 자리가 바뀌지 않게, IdleBars)
    final pad0 = MediaQuery.paddingOf(context);
    final pad = pad0.copyWith(bottom: IdleBars.instance.stableBottom(pad0.bottom));
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final year = widget.bookcase.year;
    final lib = _lib;
    final finished = lib == null ? 0 : _finishedIn(year);
    final edit = widget.onEdit;
    final editable = edit != null && bookcaseEditable(year, DateTime.now());
    final header = Opacity(
      opacity: widget.headerOpacity,
      child: YearHeader(
        year: year,
        editable: editable,
        icons: !_shooting,
        // 벽에 새긴 그해 숫자(2026-11-10 사용자 '2026 같은 건 작년 책장에 파서')
        a11yLabel: '$year년 책장, ${lib?.books.length ?? 0}권, 그해 완독 $finished권',
        onShare: _share,
        onDecorate: !editable || lib == null ? null : () => edit(widget.bookcase, _scroll),
        onAdd: !editable || lib == null ? null : () => edit(widget.bookcase, _scroll, place: true),
      ),
    );
    return RepaintBoundary(
      key: _shot,
      child: ColoredBox(
        color: shelfWallColor,
        child: ClipRect(
          clipper: _BelowTop(pad.top),
          child: LayoutBuilder(builder: (context, box) {
            final top = pad.top + homeHeaderHeight;
            final bottomInset = navigationShelfReserve + pad.bottom;
            final m = makeMetrics(box.maxWidth);
            final n = _case?.rows.length ?? 0;
            final geo = computeRows(n, m.scale, viewportHeight: box.maxHeight - top, bottomInset: bottomInset);
            final last = geo.isEmpty ? null : geo.last;
            final tail = math.max((shelfCastExtent + 8) * m.scale, pad.bottom + TabBarStyle.gap + TabBarStyle.height + TabBarStyle.fade * 0.6);
            final height = math.max(box.maxHeight, last == null ? 0.0 : top + last.top + last.height + tail);
            _geom = (m: m, geo: geo, top: top);
            final glow = _sel == null ? null : _outlines(_sel).firstOrNull?.path;
            return SingleChildScrollView(
              controller: _scroll,
              child: SizedBox(
                width: box.maxWidth,
                height: height,
                child: Stack(children: [
                  if (_case != null && _atlases.length == n && ShelfPainter.ready) Positioned.fill(child: _shelf(Size(box.maxWidth, height), top, bottomInset, box.maxHeight, dpr)),
                  if (glow != null) Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: GlowPainter(glow, m.scale)))),
                  Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.translucent, onTapUp: (e) => _tap(e.localPosition))),
                  Positioned(left: 0, right: 0, top: pad.top, child: header),
                ]),
              ),
            );
          }),
        ),
      ),
    );
  }

  int _finishedIn(int year) {
    final full = LibraryModel.instance.lib;
    final view = bookcaseLibrary(full, widget.bookcase);
    final done = <String>{};
    for (final r in view.rounds.values) {
      if (r.finishedAt != null && r.finishedAt!.startsWith('$year')) done.add(r.myBookId);
    }
    return done.length;
  }
}

/// 지난 책장의 머리줄: 가운데에 벽에 새긴 그해 숫자, 오른쪽에 공유(그림 · 간격 · 자리는 지금 책장과 같다).
/// 고칠 수 있는 동안은 공유 앞에 꾸미기 · 책장에 꽂기가 더 있어 숫자를 왼쪽에 둔다
/// (2026-12-25 사용자 '2026은 왼쪽에 있고 아이콘은 오른쪽에 몰아넣는 게 낫겠다' · '공유만 있을 때는 중간')
class YearHeader extends StatelessWidget {
  const YearHeader({super.key, required this.year, this.a11yLabel, this.editable = false, this.icons = true, this.onShare, this.onDecorate, this.onAdd});
  final int year;
  final String? a11yLabel;
  final bool editable, icons;
  final VoidCallback? onShare, onDecorate, onAdd;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: homeHeaderHeight,
        child: Stack(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: TabHeader.paddingH),
            child: Align(
              alignment: icons && editable ? Alignment.centerLeft : Alignment.center,
              child: EngravedYear(label: '$year', size: _yearSize, header: true, a11yLabel: a11yLabel ?? '$year년 책장'),
            ),
          ),
          if (icons)
            Positioned(
              right: headerLastCenter - Space.hit / 2,
              top: 0,
              bottom: 0,
              child: Center(
                child: HeaderIcons(items: [
                  if (editable) ('decorate', '꾸미기', onDecorate),
                  if (editable) ('add', '책장에 꽂기', onAdd),
                  ('share', '$year년 책장 공유', onShare),
                ]),
              ),
            ),
        ]),
      );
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

