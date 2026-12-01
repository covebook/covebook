// 갈피 수정의 사진 바꾸기(2026-11-16 QA 은서 F14): 사진을 찍거나 고른 뒤 간직할 부분을 자른다.
// - 2026-12-01 댓글 '1:1 3:4 자르기 · 되돌리기': 자르기 화면을 앱 안 화면(photo_crop_screen, 흰 바탕 · 비율 · 돌리기 · 되돌리기 · 원본으로)으로 바꿨다.
//   예전 image_cropper 화면은 검은 바탕 · 주황이었다. 자른 사진이면 원본 기록(source)도 돌려줘 저장할 때 기기에 남긴다.
// - 자르기를 닫으면 이유 'crop'으로 알려 화면이 안내를 띄운다(전에는 아무 말 없이 사진 고르기 전체가 취소됐다)
library;

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../domain/photo_crop.dart' show PageSource;
import '../../services/photos.dart';
import 'photo_crop_screen.dart';

/// 자르기를 취소했을 때 안내
const cropCanceledMessage = '자르기를 취소해서 사진을 넣지 않았어요. 다시 찍거나 골라 주세요.';

Future<({PhotoResult photo, PageSource? source})> pickPagePhoto(BuildContext context, String from) async {
  try {
    final x = await ImagePicker().pickImage(source: from == 'camera' ? ImageSource.camera : ImageSource.gallery, imageQuality: 80);
    if (x == null || !context.mounted) return (photo: const PhotoFail('canceled'), source: null);
    final c = await cropPagePhoto(context, uri: Uri.file(x.path).toString());
    if (c == null) return (photo: const PhotoFail('crop'), source: null);
    return (photo: PhotoOk(c.uri, width: c.size.width.round(), height: c.size.height.round()), source: c.source);
  } on PlatformException catch (e) {
    if (e.code.contains('denied') || e.code.contains('access')) return (photo: const PhotoFail('denied'), source: null);
    return (photo: PhotoFail('error', e.message), source: null);
  } catch (e) {
    return (photo: PhotoFail('error', '$e'), source: null);
  }
}
