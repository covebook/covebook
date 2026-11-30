// 사진 찍기·고르기(지금 앱 services/photos.ts). 권한을 거절해도 앱은 계속 쓸 수 있게 결과로 알려 준다.
// crop: 찍은 뒤 문장 부분만 자를 수 있게 자르기 화면을 연다(사진 갈피)
library;

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';

sealed class PhotoResult {
  const PhotoResult();
}

class PhotoOk extends PhotoResult {
  const PhotoOk(this.uri, {this.width, this.height});
  final String uri;
  final int? width, height;
}

class PhotoFail extends PhotoResult {
  const PhotoFail(this.reason, [this.message]);

  /// denied · canceled · error
  final String reason;
  final String? message;
}

Future<PhotoResult> pickPhoto(String from, {bool crop = false}) async {
  try {
    final x = await ImagePicker().pickImage(source: from == 'camera' ? ImageSource.camera : ImageSource.gallery, imageQuality: 80);
    if (x == null) return const PhotoFail('canceled');
    var path = x.path;
    if (crop) {
      final c = await ImageCropper().cropImage(sourcePath: path, uiSettings: [AndroidUiSettings(toolbarTitle: '사진 자르기', lockAspectRatio: false), IOSUiSettings(title: '사진 자르기')]);
      if (c == null) return const PhotoFail('canceled');
      path = c.path;
    }
    final bytes = await XFile(path).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final f = await codec.getNextFrame();
    final w = f.image.width, h = f.image.height;
    f.image.dispose();
    return PhotoOk(Uri.file(path).toString(), width: w, height: h);
  } on PlatformException catch (e) {
    if (e.code.contains('denied') || e.code.contains('access')) return const PhotoFail('denied');
    debugPrint('[photo] ${e.code} ${e.message}');
    return const PhotoFail('error', _failMessage);
  } catch (e) {
    debugPrint('[photo] $e');
    return const PhotoFail('error', _failMessage);
  }
}

/// 사진 여러 장 고르기(감상 사진, 2026-11-30): 사진 보관함에서 max장까지. 큰 사진은 긴 변 2000으로 줄여 받는다(올리기 크기).
/// 하나도 안 고르면 canceled
Future<({List<PhotoOk> photos, PhotoFail? fail})> pickPhotos(int max) async {
  if (max <= 0) return (photos: const <PhotoOk>[], fail: const PhotoFail('canceled'));
  try {
    final picker = ImagePicker();
    // 여러 장 고르기는 2장부터 정할 수 있다(한 장 남았으면 한 장 고르기)
    final xs = max >= 2
        ? await picker.pickMultiImage(maxWidth: 2000, maxHeight: 2000, imageQuality: 85, limit: max)
        : [?await picker.pickImage(source: ImageSource.gallery, maxWidth: 2000, maxHeight: 2000, imageQuality: 85)];
    if (xs.isEmpty) return (photos: const <PhotoOk>[], fail: const PhotoFail('canceled'));
    final out = <PhotoOk>[];
    for (final x in xs.take(max)) {
      final buf = await ui.ImmutableBuffer.fromUint8List(await x.readAsBytes());
      final d = await ui.ImageDescriptor.encoded(buf);
      out.add(PhotoOk(Uri.file(x.path).toString(), width: d.width, height: d.height));
      d.dispose();
      buf.dispose();
    }
    return (photos: out, fail: null);
  } on PlatformException catch (e) {
    if (e.code.contains('denied') || e.code.contains('access')) return (photos: const <PhotoOk>[], fail: const PhotoFail('denied'));
    debugPrint('[photo] ${e.code} ${e.message}');
    return (photos: const <PhotoOk>[], fail: const PhotoFail('error', _failMessage));
  } catch (e) {
    debugPrint('[photo] $e');
    return (photos: const <PhotoOk>[], fail: const PhotoFail('error', _failMessage));
  }
}

/// 사진을 못 읽었을 때(권한 말고) 사람이 읽는 문장(예외 원문은 로그로, DESIGN 9장)
const _failMessage = '사진을 불러오지 못했어요. 다른 사진으로 다시 시도해 주세요.';

/// 권한 거부 안내(회색 안내 글, DESIGN 11장: 사용자가 고른 것이라 오류 빨강이 아니다)
String deniedMessage(String from) => from == 'camera'
    ? '카메라 권한이 꺼져 있어요. 기기 설정에서 켜거나, 사진 보관함에서 고르거나, 직접 입력해 주세요.'
    : '사진 보관함 권한이 꺼져 있어요. 기기 설정에서 켜 주세요.';
