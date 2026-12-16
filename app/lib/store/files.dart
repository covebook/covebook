// 앱 안 사진 보관(지금 앱 store/files.ts): 갈피 사진·표지 사진을 앱 폴더(files/images)로 옮겨 둔다(지금 앱 documentDirectory/images 와 같은 곳)
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:path_provider/path_provider.dart';

import '../services/photo_size.dart';

Future<Directory> imageDir() async {
  final base = Platform.isIOS ? await getApplicationDocumentsDirectory() : await getApplicationSupportDirectory();
  final d = Directory('${base.path}/images');
  if (!d.existsSync()) d.createSync(recursive: true);
  return d;
}

/// 나중에 받은 사진이 기기에 들어올 때마다 오른다(갈피 · 감상 사진이 빈칸이던 자리를 다시 읽는다, 2026-12-17)
final photosArrived = ValueNotifier<int>(0);

/// 지금 앱 사진 폴더 주소(file:///…/images/). 서재를 읽기 전에 [rememberImageBase]로 채운다
@visibleForTesting
String? imageBase;

Future<void> rememberImageBase() async {
  if (imageBase != null) return;
  try {
    imageBase = Uri.directory((await imageDir()).path).toString();
  } catch (_) {
    // 폴더를 알 수 없으면(시험 등) 저장된 주소를 그대로 쓴다
  }
}

/// 저장된 사진 주소를 지금 앱 폴더 주소로. 아이폰은 앱을 올릴 때마다 앱 폴더 주소가 바뀐다: 파일은 새 폴더로 옮겨져 있는데 저장된 전체 주소는
/// 옛 폴더를 가리켜, 업데이트하면 갈피 · 표지 · 감상 사진이 안 보이고 그 기록을 고치면 사진이 빠진 채 올라갔다(2026-12-17 QA)
String? localImage(String? uri) {
  final base = imageBase;
  if (uri == null || base == null || !uri.startsWith('file://') || uri.startsWith(base)) return uri;
  final i = uri.lastIndexOf('/images/');
  return i < 0 ? uri : '$base${uri.substring(i + '/images/'.length)}';
}

/// 고른 사진을 앱 안으로 복사하고 새 주소(file://)를 돌려준다.
/// 크면(긴 변 photoKeepSide · 파일 photoKeepBytes 넘음) 줄인 JPEG로 남긴다(2026-12-02 기록 한도: 서버 한 장 10MB · 올리는 용량)
Future<String> keepImage(String src, String prefix) async {
  final path = src.startsWith('file://') ? Uri.parse(src).toFilePath() : src;
  final m = RegExp(r'\.(jpe?g|png|webp)$', caseSensitive: false).firstMatch(path.split('?').first);
  final ext = (m?.group(1) ?? 'jpg').toLowerCase();
  final dir = await imageDir();
  final name = '${prefix}_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
  final small = File('${dir.path}/$name.jpg');
  if (await shrinkPhoto(path, small.path) != null) return Uri.file(small.path).toString();
  final dest = File('${dir.path}/$name.$ext');
  await File(path).copy(dest.path);
  return Uri.file(dest.path).toString();
}
