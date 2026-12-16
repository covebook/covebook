// 스토어 · 책장한켠 플러스 화면의 책장 그림(2026-12-15 사용자 시안): 홈과 같은 굽기 · 같은 셰이더로 지금 책장의 위 두 줄을 그린다.
// - 화면 위 미리 보기: 첫 줄과 둘째 줄 위 끝. 고른 선반 색 · 벽지가 바로 보인다(빛은 구워 둔 것 그대로, 꾸미기의 실시간 스킨과 같다)
// - 칸 추가 카드의 선반: 책 없는 줄에서 판만(사용자 '선반만 실제 우리앱 선반 디자인')
// - 책장 위젯 비교: 첫 줄을 벽까지(기본 위젯) · 벽 없이(투명 위젯)
// 미리 보는 모양은 저장된 스킨을 건드리지 않는다: 그리는 동안만 바꿨다가 되돌린다.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../domain/camera.dart';
import '../../domain/place_books.dart';
import '../../domain/shelf_row.dart';
import '../../scene_config/skin.dart';
import '../../scene_config/spine_look.dart';
import '../../store/library_store.dart';
import '../../ui/bake.dart';
import '../../ui/bake_cache.dart';
import '../../ui/book_key.dart';
import '../../ui/cover_photo.dart';
import '../../ui/metrics.dart' as metrics;
import '../../ui/outline.dart';
import '../../ui/plane_key.dart';
import '../../ui/row_bake.dart';
import '../../ui/scene.dart';
import '../../ui/theme.dart';
import '../home/home_screen.dart' show ShelfPainter;

/// 그리는 동안만 스킨을 바꾼다(그리기가 전역 skinChoice를 읽는다)
T _withSkin<T>(SkinChoice skin, T Function() draw) {
  final before = skinChoice;
  if (before == skin) return draw();
  setSkin(skin);
  try {
    return draw();
  } finally {
    setSkin(before);
  }
}

/// 스토어 화면들이 나눠 쓰는 책장(스토어 → 플러스 → 완료로 넘어가도 다시 굽지 않는다). 마지막 화면이 닫히면 버린다
class StoreShelf extends ChangeNotifier {
  StoreShelf._();
  static StoreShelf? _live;
  static int _users = 0;

  static StoreShelf acquire() {
    _users++;
    return _live ??= StoreShelf._().._load();
  }

  static void release() {
    _users--;
    if (_users > 0) return;
    _live?.dispose();
    _live = null;
  }

  /// 0 · 1: 책장의 위 두 줄, 2: 책 없는 줄(판만 쓴다)
  final _rows = <RowCase>[];
  final _atlases = <ui.Image>[];
  final _spots = <List<Spot>>[];
  final _keys = <({PlaneKey wall, PlaneKey floor})>[];
  final _bookKeys = <Map<String, BookKey>>[];
  Map<String, CoverPhoto> _photos = const {};
  bool _gone = false;

  /// 그림이 바뀐 횟수(굽기가 끝남 · 표지 사진이 옴)
  int version = 0;
  bool get ready => _atlases.length == 3;

  Future<void> _load() async {
    final images = <ui.Image>[];
    try {
      final lib = await loadLibrary();
      final shelves = placeShelves(lib);
      final rows = [
        for (var i = 0; i < 2; i++)
          i < shelves.length ? rowFromBooks(shelves[i], lib.books, metrics.rowSpace, top: i == 0) : rowFromBooks(const [], const [], metrics.rowSpace, top: i == 0),
        rowFromBooks(const [], const [], metrics.rowSpace),
      ];
      final c = BakeCase(rows);
      await ShelfPainter.load();
      final grid = await ShaderSlots.load('shaders/grid.frag', gridUniformNames);
      final bake = await ShaderSlots.load('shaders/bake.frag', bakeUniformNames);
      await loadBakeCache();
      final baked = <BakedRow>[];
      for (final r in rows) {
        // 홈이 담아 둔 줄이면 굽지 않는다(row_bake)
        final b = await bakeRow(grid, bake, c, r, tag: ' store', wanted: () => !_gone);
        if (b == null) return;
        images.add(b.image);
        baked.add(b);
      }
      if (_gone) return;
      _rows.addAll(rows);
      for (final b in baked) {
        _spots.add(b.at);
        _keys.add(b.keys);
        _bookKeys.add(b.bookKeys);
      }
      _atlases.addAll(images);
      images.clear();
      _bump();
      final ids = {for (final r in rows) for (final b in r.books) b.id};
      for (final b in lib.books) {
        final uri = b.coverArtUri;
        if (uri == null || !ids.contains(b.id)) continue;
        loadCoverPhoto(uri, withSpine: spineLooks.of(b.id) == SpineLook.photo).then((p) {
          if (p == null || _gone) return;
          _photos = {..._photos, uri: p};
          _bump();
        });
      }
    } catch (e) {
      // 그림을 못 그려도 고르기와 구매는 그대로 된다(책장 자리가 벽 색으로 남는다)
      debugPrint('[store] shelf failed $e');
    } finally {
      for (final i in images) {
        i.dispose();
      }
    }
  }

  void _bump() {
    version++;
    notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    for (final i in _atlases) {
      i.dispose();
    }
    super.dispose();
  }

  ShelfPainter _painter(List<int> rows, {bool bare = false}) => ShelfPainter(
        rows: [for (final i in rows) _rows[i]],
        atlases: [for (final i in rows) _atlases[i]],
        rowSpots: [for (final i in rows) _spots[i]],
        spaces: [for (final _ in rows) metrics.rowSpace],
        keys: [for (final i in rows) _keys[i]],
        bookKeys: [for (final i in rows) _bookKeys[i]],
        photos: _photos,
        contentTop: 0,
        viewport: 0,
        bare: bare,
      );

  static ui.Image _record(Size size, double scale, void Function(Canvas c) draw) {
    final rec = ui.PictureRecorder();
    draw(Canvas(rec)..scale(scale));
    final pic = rec.endRecording();
    final img = pic.toImageSync((size.width * scale).ceil(), (size.height * scale).ceil());
    pic.dispose();
    return img;
  }

  /// 미리 보기: 폭 size.width로 그린 책장의 위 size.height만큼
  ui.Image top(Size size, double dpr, SkinChoice skin) => _withSkin(skin, () => _record(size, dpr, (c) => _painter([0, 1]).paint(c, size)));

  /// 첫 줄의 구멍(위 끝 ~ 판 아래 끝)만 오린다. bare면 벽 없이 책 · 갈피 · 판만
  ui.Image firstRow(double scale, SkinChoice skin, {bool bare = false}) => _crop(0, scale, skin, bare: bare);

  /// 빈 줄의 판만
  ui.Image plank(double scale, SkinChoice skin) => _crop(2, scale, skin, bare: true, plankOnly: true);

  ui.Image _crop(int row, double scale, SkinChoice skin, {bool bare = false, bool plankOnly = false}) {
    const size = Size(_artWidth, 400);
    final (top, board) = _firstRow(size.width);
    final r = Rect.fromLTRB(board.left, plankOnly ? board.top : top, board.right, board.bottom);
    return _withSkin(
      skin,
      () => _record(r.size, scale, (c) {
        c.translate(-r.left, -r.top);
        _painter([row], bare: bare).paint(c, size);
      }),
    );
  }
}

/// 오린 그림을 그리는 책장 폭(dp, 시안 화면 폭)
const _artWidth = 393.0;

/// 폭 width로 그렸을 때 첫 줄 구멍의 위 끝과 판의 자리(화면 dp)
(double top, Rect board) _firstRow(double width) {
  final m = metrics.makeMetrics(width);
  final g = metrics.computeRows(1, m.scale).single;
  final cam = Cam(viewPitchMin);
  final px = Affine(m.scale, m.originX + sideMargin * m.scale, g.baseline);
  return (g.top, pathOf(plankShape((v) => toPx(cam, px, v), m.scale).outline).getBounds());
}

/// 둘째 줄이 화면 위 미리 보기에 걸치는 높이(판 아래 끝에서): 시안처럼 책 머리와 갈피가 보이게
const _peek = 42.0;

/// 폭 width일 때 미리 보기 높이: 첫 줄 전부와 둘째 줄 위 끝
double storeShelfHeight(double width) => _firstRow(width).$2.bottom + _peek;

/// StoreShelf를 쓰는 화면 조각의 공통 바탕: 잡고 놓기, 그림 굳히기(값이 같으면 다시 그리지 않는다)
abstract class _ArtState<W extends StatefulWidget> extends State<W> {
  late final StoreShelf shelf = StoreShelf.acquire();
  ui.Image? _image;
  Object? _key;

  @override
  void initState() {
    super.initState();
    shelf.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    shelf.removeListener(_changed);
    StoreShelf.release();
    _image?.dispose();
    super.dispose();
  }

  ui.Image? art(Object key, ui.Image Function() make) {
    if (!shelf.ready || !ShelfPainter.ready) return null;
    final k = (key, shelf.version);
    if (_key == k && _image != null) return _image;
    final old = _image;
    _image = make();
    _key = k;
    if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    return _image;
  }
}

/// 화면 위 책장 미리 보기. 화면 읽기에는 지금 보이는 선반 · 벽지 이름을 알린다
class StoreShelfPreview extends StatefulWidget {
  const StoreShelfPreview({super.key, required this.skin, required this.height});
  final SkinChoice skin;
  final double height;

  @override
  State<StoreShelfPreview> createState() => _StoreShelfPreviewState();
}

class _StoreShelfPreviewState extends _ArtState<StoreShelfPreview> {
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final size = Size(box.maxWidth, widget.height);
        final skin = widget.skin;
        final img = art((size, dpr, skin), () => shelf.top(size, dpr, skin));
        return Semantics(
          image: true,
          label: '내 책장 미리 보기, 선반 ${plankSkins[skin.plank]!.name}, 벽지 ${wallSkins[skin.wall]!.name}',
          child: SizedBox(
            width: size.width,
            height: size.height,
            child: img == null ? null : RawImage(image: img, width: size.width, height: size.height, fit: BoxFit.fill, filterQuality: FilterQuality.none),
          ),
        );
      });
}

/// 첫 줄 그림(책장 위젯 비교): bare면 투명 위젯처럼 책과 판만. 폭에 맞춰 그린다
class StoreRowArt extends StatefulWidget {
  const StoreRowArt({super.key, required this.skin, this.bare = false});
  final SkinChoice skin;
  final bool bare;

  /// 가로:세로
  static final double aspect = () {
    final (top, b) = _firstRow(_artWidth);
    return b.width / (b.bottom - top);
  }();

  @override
  State<StoreRowArt> createState() => _StoreRowArtState();
}

class _StoreRowArtState extends _ArtState<StoreRowArt> {
  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final img = art((dpr, widget.skin, widget.bare), () => shelf.firstRow(dpr * 0.6, widget.skin, bare: widget.bare));
    return AspectRatio(
      aspectRatio: StoreRowArt.aspect,
      child: img == null ? null : RawImage(image: img, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
    );
  }
}

/// 칸 추가 카드의 선반 그림: 지금 책장과 같은 판 count장. 긴 판에서 양 끝을 같은 비율로 오려 짧은 판으로 잇는다(두께와 끝 모양은 그대로)
class StorePlankArt extends StatefulWidget {
  const StorePlankArt({super.key, required this.count, required this.skin});
  final int count;
  final SkinChoice skin;

  /// 그림 칸 높이(세 장일 때도 카드 높이가 같다)
  static const height = 64.0;

  @override
  State<StorePlankArt> createState() => _StorePlankArtState();
}

class _StorePlankArtState extends _ArtState<StorePlankArt> {
  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final img = art((dpr, widget.skin), () => shelf.plank(dpr, widget.skin));
    return SizedBox(height: StorePlankArt.height, child: img == null ? null : CustomPaint(painter: _PlankPainter(img, dpr, widget.count)));
  }
}

class _PlankPainter extends CustomPainter {
  _PlankPainter(this.image, this.dpr, this.count);
  final ui.Image image;
  final double dpr;
  final int count;

  /// 시안: 판 폭 78, 판 사이 16.5. 책장의 판을 이만큼 줄여 그린다
  static const _width = 78.0, _pitch = 16.5, _scale = 0.46, _fade = 32.0;

  @override
  void paint(Canvas canvas, Size size) {
    final h = image.height / dpr * _scale;
    final left = (size.width - _width) / 2;
    final first = (size.height - h - _pitch * (count - 1)) / 2;
    final paint = Paint()..filterQuality = FilterQuality.medium;
    final src = dpr / _scale; // 그림 화소 / 화면 dp
    for (var i = 0; i < count; i++) {
      final y = first + i * _pitch;
      canvas.drawRect(
        Rect.fromLTWH(left + 2, y + h - 2, _width - 4, 3),
        Paint()
          ..color = AppColors.ink.withValues(alpha: 0.12)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
      );
      final half = _width / 2 + _fade / 2;
      canvas.drawImageRect(image, Rect.fromLTWH(0, 0, half * src, image.height.toDouble()), Rect.fromLTWH(left, y, half, h), paint);
      // 오른쪽 반은 가운데에서 왼쪽 반 위로 스며들게 잇는다(창 쪽이 밝아 그냥 붙이면 색이 갈린다)
      final right = Rect.fromLTWH(left + _width - half, y, half, h);
      canvas.saveLayer(right, Paint());
      canvas.drawImageRect(image, Rect.fromLTWH(image.width - half * src, 0, half * src, image.height.toDouble()), right, paint);
      canvas.drawRect(
        right,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = ui.Gradient.linear(right.topLeft, right.topLeft + const Offset(_fade, 0), const [Color(0x00000000), Color(0xFF000000)]),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_PlankPainter old) => old.image != image || old.dpr != dpr || old.count != count;
}
