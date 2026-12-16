// 갈피 사진 자르기의 파일 일(2026-12-01 댓글 '자르기 · 되돌리기'):
// - 자른 사진 만들기: 원본을 기기 디코더로 풀고(돌림 정보를 따른 그림) 네모를 그려 JPEG로 저장한다. 긴 변은 4096까지.
// - 원본 남기기: 저장한 갈피의 사진 옆(images/originals)에 원본과 자르기 값을 둔다. 갈피 수정에서 다시 자르거나 원본으로 돌릴 때 읽는다.
//   원본은 이 기기에만 있다(동기화는 갈피가 가리키는 사진만 올린다). 다른 기기에서는 자른 사진을 원본으로 보고 자른다.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import '../domain/photo_crop.dart';
import '../store/files.dart';
import 'photo_size.dart';

String _pathOf(String uri) => uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri;

/// 자른 사진의 긴 변 한도(그리는 판 크기 한도 안)
const cropMaxSide = 4096;

/// 원본(uri)을 crop대로 잘라 새 JPEG 파일을 만들고 주소(file://)를 돌려준다. dir이 없으면 임시 폴더
Future<String> renderCrop(String uri, PhotoCrop crop, {Directory? dir, int quality = 88}) async {
  final bytes = await File(_pathOf(uri)).readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final src = frame.image;
  codec.dispose();
  try {
    final size = crop.size;
    final scale = math.min(1.0, cropMaxSide / math.max(size.width, size.height));
    final w = math.max(1, (size.width * scale).round()), h = math.max(1, (size.height * scale).round());
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    canvas.scale(w / size.width, h / size.height);
    // 원본 화소 → 자른 사진 화소: 네모 왼위를 0으로 옮긴 뒤 시계 방향으로 turns번(PhotoCrop.map과 같은 순서를 거꾸로 쌓는다)
    var bw = crop.rect.width, bh = crop.rect.height;
    final steps = <(double, double)>[];
    for (var i = 0; i < crop.turns; i++) {
      steps.add((bw, bh));
      final t = bw;
      bw = bh;
      bh = t;
    }
    for (final (_, sh) in steps.reversed) {
      canvas.translate(sh, 0);
      canvas.rotate(math.pi / 2);
    }
    canvas.translate(-crop.rect.left, -crop.rect.top);
    canvas.drawImageRect(src, crop.rect, crop.rect, ui.Paint()..filterQuality = ui.FilterQuality.high);
    final pic = rec.endRecording();
    final out = await pic.toImage(w, h);
    pic.dispose();
    final raw = await out.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    out.dispose();
    if (raw == null) throw StateError('자른 사진을 읽지 못했어요');
    final rgba = raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
    final jpg = await Isolate.run(() => _jpeg(rgba, w, h, quality));
    final d = dir ?? await getTemporaryDirectory();
    final f = File('${d.path}/crop_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}.jpg');
    await f.writeAsBytes(jpg, flush: true);
    return Uri.file(f.path).toString();
  } finally {
    src.dispose();
  }
}

Uint8List _jpeg(Uint8List rgba, int w, int h, int quality) =>
    img.encodeJpg(img.Image.fromBytes(width: w, height: h, bytes: rgba.buffer, bytesOffset: rgba.offsetInBytes, numChannels: 4), quality: quality);

/// 사진의 돌려 세운 가로 · 세로(그림을 풀어 잰다: 파일 머리 값은 돌림 정보를 안 따를 수 있다)
Future<ui.Size> imageSize(String uri) async {
  final codec = await ui.instantiateImageCodec(await File(_pathOf(uri)).readAsBytes());
  final f = await codec.getNextFrame();
  final s = ui.Size(f.image.width.toDouble(), f.image.height.toDouble());
  f.image.dispose();
  codec.dispose();
  return s;
}

/// 저장한 갈피 사진의 원본과 자르기 값
typedef CropSource = ({String uri, PhotoCrop crop});

Future<Directory> _originals() async {
  final d = Directory('${(await imageDir()).path}/originals');
  if (!d.existsSync()) d.createSync(recursive: true);
  return d;
}

Future<File> _noteOf(String photoUri) async => File('${(await _originals()).path}/${_pathOf(photoUri).split('/').last}.json');

/// 저장한 사진(photoUri) 옆에 원본(앱 안으로 복사)과 자르기 값을 남긴다.
/// 원본은 긴 변 cropMaxSide까지 줄여 남기고(카메라 최대 해상도 원본이 갈피마다 수십 MB씩 쌓이지 않게, 2026-12-02 기록 한도) 자르기 값도 같은 배율로 옮긴다
Future<void> keepCropSource(String photoUri, String sourceUri, PhotoCrop crop) async {
  final dir = await _originals();
  final src = _pathOf(sourceUri);
  var c = crop;
  final String kept;
  if (src.startsWith(dir.path)) {
    // 이미 원본 폴더에 있는 원본이면 다시 복사하지 않는다(갈피 수정에서 다시 자를 때)
    kept = src;
  } else {
    final name = '${dir.path}/src_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    final s = await shrinkPhoto(src, '$name.jpg', maxSide: cropMaxSide, maxBytes: 8 * 1024 * 1024, quality: 90);
    if (s != null) {
      kept = '$name.jpg';
      final r = crop.rect;
      c = PhotoCrop(ui.Rect.fromLTRB(r.left * s.sx, r.top * s.sy, r.right * s.sx, r.bottom * s.sy), crop.turns);
    } else {
      kept = (await File(src).copy('$name.${_ext(src)}')).path;
    }
  }
  await (await _noteOf(photoUri)).writeAsString(jsonEncode({'source': Uri.file(kept).toString(), 'crop': c.toJson()}), flush: true);
}

String _ext(String path) => RegExp(r'\.(jpe?g|png|webp|heic)$', caseSensitive: false).firstMatch(path)?.group(1)?.toLowerCase() ?? 'jpg';

/// 기록에 적힌 원본 주소(source) → 지금 원본 폴더의 그 파일
Future<File> _originalOf(String source) async => File('${(await _originals()).path}/${_pathOf(source).split('/').last}');

/// 저장한 사진(photoUri)의 원본과 자르기 값(없거나 원본 파일이 지워졌으면 null)
Future<CropSource?> readCropSource(String photoUri) async {
  if (photoUri.startsWith('http')) return null;
  try {
    final f = await _noteOf(photoUri);
    if (!f.existsSync()) return null;
    final j = jsonDecode(await f.readAsString());
    if (j is! Map) return null;
    final s = j['source'], c = PhotoCrop.fromJson(j['crop']);
    if (s is! String || c == null) return null;
    // 아이폰은 앱을 올리면 앱 폴더 주소가 바뀐다: 원본은 늘 지금 원본 폴더에서 이름으로 찾는다(store/files localImage와 같은 까닭)
    final o = await _originalOf(s);
    return o.existsSync() ? (uri: Uri.file(o.path).toString(), crop: c) : null;
  } catch (_) {
    return null;
  }
}

/// 저장한 사진(photoUri)의 원본 기록을 지운다(원본으로 돌렸을 때는 원본 파일이 갈피 사진이 되니 파일은 keep이면 남긴다)
Future<void> dropCropSource(String photoUri, {String? keep}) async {
  try {
    final f = await _noteOf(photoUri);
    if (!f.existsSync()) return;
    final j = jsonDecode(await f.readAsString());
    final s = j is Map ? j['source'] : null;
    await f.delete();
    if (s is String) {
      final o = await _originalOf(s);
      if (keep != null && _pathOf(keep) == o.path) return;
      if (o.existsSync()) await o.delete();
    }
  } catch (_) {
    // 남은 파일은 다음 정리 때(갈피 저장은 계속한다)
  }
}
