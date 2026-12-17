// 지운 기록의 사진을 폰에서도 지운다(2026-12-17 사용자 '지워'). 전에는 갈피 · 감상 · 책을 지워도 앱 안 사진 파일은 로그아웃할 때까지 남았다.
// - 이 폰에서 지우거나 사진을 바꿨으면: 저장이 끝난 뒤 바로(store/library_model _commit)
// - 다른 기기에서 지웠거나 전부터 남아 있던 것: 앱을 켤 때 한 번([sweepPhotos]). 그사이 열어 둔 수정 화면이 되살릴 수 있어 받은 즉시 지우지 않는다
// 다른 기록이 함께 쓰는 사진 · 쓰던 글(임시 저장)에 붙은 사진 · 책 없이 읽기 그림은 남긴다
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import '../domain/library.dart';
import 'draft_store.dart';
import 'files.dart';

/// 앱 사진 폴더 안 파일 이름(폴더 밖 · 인터넷 주소면 null)
String? photoNameOf(String? uri) {
  if (uri == null || !uri.startsWith('file://')) return null;
  final i = uri.lastIndexOf('/images/');
  if (i < 0) return null;
  final name = Uri.decodeComponent(uri.substring(i + '/images/'.length));
  return name.isEmpty || name.contains('/') ? null : name;
}

/// 기록 하나가 쓰는 사진들
Set<String> photosOf(Object? item) => {
      ...switch (item) {
        Bookmark(:final photoUri) => [photoNameOf(photoUri)],
        Edition(:final coverUri) => [photoNameOf(coverUri)],
        Binding(:final coverArtUri, :final spineArtUri) => [photoNameOf(coverArtUri), photoNameOf(spineArtUri)],
        Essay(:final photos) => [for (final p in photos) photoNameOf(p.uri)],
        _ => const <String?>[],
      }.nonNulls,
    };

/// 서재가 쓰는 사진 전부
Set<String> photosIn(Library lib) => {
      for (final m in lib.bookmarks.values) ...photosOf(m),
      for (final e in lib.editions.values) ...photosOf(e),
      for (final b in lib.bindings.values) ...photosOf(b),
      for (final e in lib.essays.values) ...photosOf(e),
    };

/// 방금 지운(바꾼) 기록의 사진 가운데 이제 아무 데서도 쓰지 않는 것을 지운다
Future<void> dropPhotos(Set<String> names, {required Set<String> Function() used}) async {
  if (names.isEmpty) return;
  try {
    if (names.difference(used()).isEmpty) return;
    final gone = names.difference(await DraftStore.instance.photoNames()).difference(used());
    if (gone.isEmpty) return;
    final dir = await imageDir();
    for (final n in gone) {
      await _delete(File('${dir.path}/$n'));
    }
    await _sweepOriginals(dir, gone: gone.contains);
  } catch (e) {
    debugPrint('[photos] 지운 기록의 사진을 지우지 못함 $e'); // 남은 것은 다음에 켤 때 정리한다
  }
}

/// 아무 기록도 쓰지 않는 사진을 정리한다(앱을 켤 때 한 번, 서재를 제대로 읽은 뒤). 막 넣은 파일은 건드리지 않는다
Future<int> sweepPhotos(Library atStart, {required Library Function() now, Set<String> keep = const {}, Duration fresh = const Duration(minutes: 10)}) async {
  final dir = await imageDir();
  final used = {...photosIn(atStart), ...photosIn(now()), ...await DraftStore.instance.photoNames(), ...keep};
  final before = DateTime.now().subtract(fresh);
  bool idle(File f) => f.lastModifiedSync().isBefore(before);
  var n = 0;
  for (final f in dir.listSync().whereType<File>()) {
    if (used.contains(f.uri.pathSegments.last) || !idle(f)) continue;
    await _delete(f);
    n++;
  }
  await _sweepOriginals(dir, gone: (name) => !used.contains(name), idle: idle);
  return n;
}

/// 자르기 원본(services/photo_crop_file: originals/<사진 이름>.json + src_…): 사진이 없어진 기록과, 남은 기록이 쓰지 않는 원본을 지운다
Future<void> _sweepOriginals(Directory images, {required bool Function(String photo) gone, bool Function(File f)? idle}) async {
  final dir = Directory('${images.path}/originals');
  if (!dir.existsSync()) return;
  final files = dir.listSync().whereType<File>().toList();
  final kept = <String>{}, dead = <String>{};
  for (final f in files) {
    final name = f.uri.pathSegments.last;
    if (!name.endsWith('.json')) continue;
    String? source;
    try {
      source = ((jsonDecode(f.readAsStringSync()) as Map)['source'] as String?)?.split('/').last;
    } catch (_) {
      // 깨진 기록: 사진이 있으면 그대로 둔다
    }
    if (gone(name.substring(0, name.length - '.json'.length)) && (idle == null || idle(f))) {
      if (source != null) dead.add(source);
      await _delete(f);
    } else if (source != null) {
      kept.add(source);
    }
  }
  for (final f in files) {
    final name = f.uri.pathSegments.last;
    if (name.endsWith('.json') || kept.contains(name)) continue;
    // 방금 지운 기록의 원본은 바로, 주인을 모르는 원본은 앱을 켤 때만(저장하는 중일 수 있다)
    if (dead.contains(name) || (idle != null && idle(f))) await _delete(f);
  }
}

Future<void> _delete(File f) async {
  try {
    if (f.existsSync()) await f.delete();
  } catch (_) {
    // 쓰는 중인 파일은 다음에
  }
}
