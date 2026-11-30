// 글꼴 파일 읽기(2026-11-30 사용자 '휴대폰이 가진 글꼴 연결, 글꼴 파일 넣기'): 파일 머리만 읽어 이름 · 한글 여부 · 굵기를 안다.
// TrueType · OpenType(.ttf · .otf)과 묶음(.ttc, 첫 글꼴)을 읽는다. 표: 'cmap'(글자 → 그림, '가' U+AC00이 있는지) · 'name'(이름) · 'OS/2'(굵기)
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// 글꼴 파일 하나의 정보
typedef FontFileInfo = ({String path, String name, bool hangul, int weight});

/// 파일의 일부를 읽는 곳(시험에서는 바이트 배열)
abstract class _Src {
  Uint8List read(int at, int n);
}

class _Bytes implements _Src {
  _Bytes(this.b);
  final Uint8List b;
  @override
  Uint8List read(int at, int n) => at < 0 || at + n > b.length ? throw const FormatException('범위 밖') : Uint8List.sublistView(b, at, at + n);
}

class _File implements _Src {
  _File(this.f);
  final RandomAccessFile f;
  @override
  Uint8List read(int at, int n) {
    f.setPositionSync(at);
    final out = f.readSync(n);
    if (out.length < n) throw const FormatException('범위 밖');
    return out;
  }
}

int _u16(Uint8List b, int i) => (b[i] << 8) | b[i + 1];
int _u32(Uint8List b, int i) => (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
int _i16(Uint8List b, int i) {
  final v = _u16(b, i);
  return v >= 0x8000 ? v - 0x10000 : v;
}

/// 글꼴 정보 읽기(못 읽으면 null)
FontFileInfo? readFontInfo(String path, {Uint8List? bytes}) {
  RandomAccessFile? raf;
  try {
    final _Src src;
    if (bytes != null) {
      src = _Bytes(bytes);
    } else {
      raf = File(path).openSync();
      src = _File(raf);
    }
    var base = 0;
    final head = src.read(0, 12);
    if (_u32(head, 0) == 0x74746366) base = _u32(src.read(12, 4), 0); // 'ttcf': 첫 글꼴
    final dir = src.read(base, 12);
    final tag = _u32(dir, 0);
    if (tag != 0x00010000 && tag != 0x4F54544F && tag != 0x74727565) return null; // TrueType · 'OTTO' · 'true'
    final n = _u16(dir, 4);
    final recs = src.read(base + 12, n * 16);
    final tables = <String, ({int at, int len})>{};
    for (var i = 0; i < n; i++) {
      final t = String.fromCharCodes(recs.sublist(i * 16, i * 16 + 4));
      tables[t] = (at: _u32(recs, i * 16 + 8), len: _u32(recs, i * 16 + 12));
    }
    final cmap = tables['cmap'], name = tables['name'], os2 = tables['OS/2'];
    if (cmap == null || name == null) return null;
    final hangul = _hasChar(src.read(cmap.at, cmap.len), 0xAC00);
    final family = _family(src.read(name.at, name.len)) ?? File(path).uri.pathSegments.last;
    var weight = 400;
    if (os2 != null && os2.len >= 6) weight = _u16(src.read(os2.at, 6), 4);
    return (path: path, name: family, hangul: hangul, weight: weight);
  } catch (_) {
    return null;
  } finally {
    raf?.closeSync();
  }
}

/// cmap 표에서 글자 c가 그림을 가졌는지(윈도 유니코드 형식 12 · 4, 유니코드 플랫폼)
bool _hasChar(Uint8List t, int c) {
  final count = _u16(t, 2);
  final subs = <({int pid, int eid, int at})>[for (var i = 0; i < count; i++) (pid: _u16(t, 4 + i * 8), eid: _u16(t, 6 + i * 8), at: _u32(t, 8 + i * 8))];
  int score(({int pid, int eid, int at}) s) => s.pid == 3 && s.eid == 10 ? 0 : s.pid == 0 ? 1 : s.pid == 3 && s.eid == 1 ? 2 : 9;
  subs.sort((a, b) => score(a).compareTo(score(b)));
  for (final s in subs) {
    if (score(s) == 9) continue;
    final at = s.at;
    final format = _u16(t, at);
    if (format == 12) {
      final groups = _u32(t, at + 12);
      for (var g = 0; g < groups; g++) {
        final p = at + 16 + g * 12;
        final start = _u32(t, p), end = _u32(t, p + 4);
        if (c >= start && c <= end) return _u32(t, p + 8) + (c - start) != 0;
      }
      return false;
    }
    if (format == 4) {
      final segs = _u16(t, at + 6) ~/ 2;
      final ends = at + 14, starts = ends + segs * 2 + 2, deltas = starts + segs * 2, ranges = deltas + segs * 2;
      for (var i = 0; i < segs; i++) {
        final end = _u16(t, ends + i * 2);
        if (c > end) continue;
        final start = _u16(t, starts + i * 2);
        if (c < start) return false;
        final delta = _i16(t, deltas + i * 2), ro = _u16(t, ranges + i * 2);
        if (ro == 0) return ((c + delta) & 0xFFFF) != 0;
        final g = _u16(t, ranges + i * 2 + ro + (c - start) * 2);
        return g != 0;
      }
      return false;
    }
  }
  return false;
}

/// name 표의 가족 이름: 한국어 이름이 있으면 그것, 없으면 영어(윈도 플랫폼), 그것도 없으면 맥 플랫폼
String? _family(Uint8List t) {
  final count = _u16(t, 2), strings = _u16(t, 4);
  String? best;
  var bestScore = 99;
  for (var i = 0; i < count; i++) {
    final r = 6 + i * 12;
    final pid = _u16(t, r), lang = _u16(t, r + 4), id = _u16(t, r + 6), len = _u16(t, r + 8), off = _u16(t, r + 10);
    if (id != 1 && id != 16) continue; // 1 가족 · 16 대표 가족
    final s = strings + off;
    if (s + len > t.length) continue;
    final raw = t.sublist(s, s + len);
    String text;
    int score;
    if (pid == 3 || pid == 0) {
      final codes = [for (var k = 0; k + 1 < raw.length; k += 2) (raw[k] << 8) | raw[k + 1]];
      text = String.fromCharCodes(codes);
      score = lang == 0x0412 ? 0 : lang == 0x0409 ? 2 : 4;
    } else if (pid == 1) {
      text = String.fromCharCodes(raw);
      score = 6;
    } else {
      continue;
    }
    if (id == 16) score -= 1; // 대표 가족 이름이 더 짧고 깔끔하다
    if (text.trim().isNotEmpty && score < bestScore) {
      best = text.trim();
      bestScore = score;
    }
  }
  return best;
}

/// 휴대폰(안드로이드)에 깔린 글꼴 가운데 한글이 있는 것: 가족마다 보통 굵기(400에 가까운 것) 하나. 이름 차례
Future<List<FontFileInfo>> scanDeviceHangulFonts() => Isolate.run(() {
      const dirs = ['/system/fonts', '/product/fonts', '/system/product/fonts', '/system_ext/fonts'];
      final byName = <String, FontFileInfo>{};
      for (final d in dirs) {
        final dir = Directory(d);
        if (!dir.existsSync()) continue;
        List<FileSystemEntity> files;
        try {
          files = dir.listSync();
        } catch (_) {
          continue;
        }
        for (final f in files) {
          if (f is! File || !RegExp(r'\.(ttf|otf|ttc|otc)$', caseSensitive: false).hasMatch(f.path)) continue;
          final info = readFontInfo(f.path);
          if (info == null || !info.hangul) continue;
          final name = cleanFontName(info.name);
          final had = byName[name];
          if (had == null || (info.weight - 400).abs() < (had.weight - 400).abs()) byName[name] = (path: info.path, name: name, hangul: true, weight: info.weight);
        }
      }
      return byName.values.toList()..sort((a, b) => a.name.compareTo(b.name));
    });

/// 묶음 글꼴의 지역 꼬리(' JP' · ' KR' …)를 뗀 이름
String cleanFontName(String n) => n.replaceFirst(RegExp(r' (JP|KR|SC|TC|HK|J|K|C|T)$'), '').trim();
