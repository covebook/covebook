// 쓰던 글 임시 저장(2026-12-17 사용자 '자동 저장하게 해'): 갈피 · 감상 · 문의를 쓰는 동안 기기에 남겨, 앱이 꺼지거나 화면을 나가도 다시 열면 이어 쓴다.
// 값은 KvStore 'draft:<열쇠>'(글), 앱 폴더 drafts/(새로 고른 사진의 사본). 저장하거나 지우면 둘 다 없앤다. 로그아웃 · 탈퇴 때도 지운다(local_reset)
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../db/kv_store.dart';
import '../domain/library.dart' show Library;
import 'files.dart';

/// 임시 저장한 글 하나. 사진은 'photos': [{uri, ratio}] 자리에 둔다(그 밖의 값은 그대로 담는다)
typedef Draft = Map<String, Object?>;

/// 열쇠: 새로 쓰는 것은 시작한 책(없으면 빈칸), 고치는 것은 그 기록
abstract final class DraftKeys {
  static String newBookmark(String? book) => 'bookmark-new:${book ?? ''}';
  static String editBookmark(String id) => 'bookmark-edit:$id';
  static String newEssay(String? book) => 'essay-new:${book ?? ''}';
  static String editEssay(String id) => 'essay-edit:$id';
  static const inquiry = 'inquiry';
}

const _prefix = 'draft:';
const _kept = 'draft-photo:';

class DraftStore {
  DraftStore._();
  static final instance = DraftStore._();

  /// 시험에서 바꾼다
  @visibleForTesting
  Future<Directory> Function() dirOf = _draftDir;

  /// 쓰기는 부른 차례대로 한다(나가며 저장한 것을 바로 지울 때 순서가 바뀌지 않게)
  Future<void>? _last;

  /// 이번 실행에서 사본을 만든 사진(원래 주소 → 사본 이름)
  final _copies = <String, String>{};

  Future<T> _queue<T>(Future<T> Function() job) {
    final prev = _last;
    final r = prev == null ? job() : prev.then((_) => job());
    final done = r.then<void>((_) {}, onError: (_) {});
    _last = done;
    done.whenComplete(() {
      if (identical(_last, done)) _last = null;
    });
    return r;
  }

  Future<Draft?> read(String key) => _queue(() async {
        final raw = await KvStore.get('$_prefix$key');
        if (raw == null) return null;
        final Draft d;
        try {
          d = (jsonDecode(raw) as Map).cast<String, Object?>();
        } catch (_) {
          await _drop(key); // 깨진 값
          return null;
        }
        final photos = d['photos'];
        if (photos is List) {
          final dir = await dirOf();
          d['photos'] = [
            for (final p in photos.cast<Map>())
              if (_open(p['uri'] as String?, dir) case final uri? when _exists(uri)) {'uri': uri, 'ratio': p['ratio']},
          ];
        }
        return d;
      });

  Future<void> write(String key, Draft value) => _queue(() async {
        final out = {...value};
        final photos = value['photos'];
        final dir = await dirOf();
        final names = <String>{};
        if (photos is List && photos.isNotEmpty) {
          final kept = <Map<String, Object?>>[];
          for (final p in photos.cast<Map>()) {
            final uri = await _keep(key, p['uri'] as String, dir);
            if (uri == null) continue;
            if (uri.startsWith(_kept)) names.add(uri.substring(_kept.length));
            kept.add({'uri': uri, 'ratio': p['ratio']});
          }
          out['photos'] = kept;
        }
        await KvStore.set('$_prefix$key', jsonEncode(out));
        await _sweepPhotos(key, dir, keep: names);
      });

  Future<void> remove(String key) => _queue(() => _drop(key));

  Future<void> _drop(String key) async {
    await KvStore.remove('$_prefix$key');
    await _sweepPhotos(key, await dirOf());
  }

  /// 임시 저장한 글이 가리키는 앱 사진 이름(store/photo_sweep이 지우지 않게)
  Future<Set<String>> photoNames() => _queue(() async => {
        for (final k in await KvStore.keys(_prefix))
          for (final m in RegExp(r'/images/([^"/]+)"').allMatches(await KvStore.get(k) ?? '')) Uri.decodeComponent(m.group(1)!),
      });

  /// 책 · 갈피 · 감상이 지워졌으면 그것을 쓰던 글도 지운다(앱을 켤 때 한 번)
  Future<void> sweep(Library lib) => _queue(() async {
        for (final k in await KvStore.keys(_prefix)) {
          final key = k.substring(_prefix.length), i = key.indexOf(':');
          if (i < 0) continue;
          final id = key.substring(i + 1);
          final alive = switch (key.substring(0, i)) {
            'bookmark-new' || 'essay-new' => id.isEmpty || lib.books.containsKey(id),
            'bookmark-edit' => lib.bookmarks.containsKey(id),
            'essay-edit' => lib.essays.containsKey(id),
            _ => true,
          };
          if (!alive) await _drop(key);
        }
      });

  static String _safe(String key) => key.replaceAll(RegExp('[^A-Za-z0-9-]'), '_');

  /// 새로 고른 사진(앱 밖 임시 파일)은 사본을 남긴다. 앱에 이미 있는 사진은 주소만. 읽을 수 없으면 null
  Future<String?> _keep(String key, String uri, Directory dir) async {
    final here = Uri.directory(dir.path).toString();
    if (uri.startsWith(here)) return '$_kept${uri.substring(here.length)}';
    if (!uri.startsWith('file://') || uri.contains('/images/')) return uri;
    final had = _copies[uri];
    if (had != null && File('${dir.path}/$had').existsSync()) return '$_kept$had';
    final src = File.fromUri(Uri.parse(uri));
    if (!src.existsSync()) return null; // 사진을 잃어도 글은 남긴다
    final ext = RegExp(r'\.(jpe?g|png|webp|heic)$', caseSensitive: false).firstMatch(src.path)?.group(0) ?? '.jpg';
    final name = '${_safe(key)}.${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}$ext';
    try {
      await src.copy('${dir.path}/$name');
    } catch (_) {
      return null; // 저장 공간이 없으면 글만
    }
    _copies[uri] = name;
    return '$_kept$name';
  }

  String? _open(String? uri, Directory dir) {
    if (uri == null) return null;
    return uri.startsWith(_kept) ? Uri.file('${dir.path}/${uri.substring(_kept.length)}').toString() : localImage(uri);
  }

  static bool _exists(String uri) => !uri.startsWith('file://') || File.fromUri(Uri.parse(uri)).existsSync();

  Future<void> _sweepPhotos(String key, Directory dir, {Set<String> keep = const {}}) async {
    if (!dir.existsSync()) return;
    for (final f in dir.listSync().whereType<File>()) {
      final name = f.uri.pathSegments.last;
      if (!name.startsWith('${_safe(key)}.') || keep.contains(name)) continue;
      try {
        await f.delete();
      } catch (_) {
        // 다음에 지운다
      }
      _copies.removeWhere((_, v) => v == name);
    }
  }
}

/// 임시 저장 사진 폴더(사진 보관 폴더 옆). 로그아웃 때 통째로 비운다
Future<Directory> draftDir() => DraftStore.instance.dirOf();

Future<Directory> _draftDir() async {
  final d = Directory('${(await imageDir()).parent.path}/drafts');
  if (!d.existsSync()) d.createSync(recursive: true);
  return d;
}
