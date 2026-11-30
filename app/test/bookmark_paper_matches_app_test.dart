// 갈피 종이 결·테이프 경로·갈피 색·문장 크기·날짜·낱말 줄바꿈이 옛 앱(RN)과 같은지(tool/dump_bookmark.test.ts가 뽑은 값)
// (옛 앱 값을 뽑아 고정한 기준값이다. 계산이 바뀌면 이 시험이 알린다. 뜻을 바꾸려면 test/fixtures 기준값을 함께 바꾼다 — app/tool/README.md)
import 'dart:convert';
import 'dart:io';

import 'package:chaekjang/domain/color.dart';
import 'package:chaekjang/features/book/labels.dart';
import 'package:chaekjang/features/bookmark/bookmark_card.dart';
import 'package:chaekjang/features/bookmark/paper_grain.dart';
import 'package:chaekjang/ui/keep_all.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final d = jsonDecode(File('test/fixtures/bookmark_cases.json').readAsStringSync()) as Map<String, dynamic>;

  test('종이 결 경로', () {
    for (final c in (d['paper'] as List).cast<Map<String, dynamic>>()) {
      final g = makeGrain(c['seed'] as String);
      expect(g.fine, c['fine'], reason: '${c['seed']} fine');
      expect(g.broad, c['broad'], reason: '${c['seed']} broad');
      expect(g.pulp, c['pulp'], reason: '${c['seed']} pulp');
      expect(g.cloud, c['cloud'], reason: '${c['seed']} cloud');
    }
  });

  test('테이프 경로', () {
    for (final c in (d['tape'] as List).cast<Map<String, dynamic>>()) {
      final t = tapeMaterial(c['seed'] as String);
      final s = c['seed'];
      expect(t.shape, c['shape'], reason: '$s shape');
      expect(t.torn, c['torn'], reason: '$s torn');
      expect(t.swirl, c['swirl'], reason: '$s swirl');
      expect(t.short, c['short'], reason: '$s short');
      expect(t.long, c['long'], reason: '$s long');
      expect(t.pulp, c['pulp'], reason: '$s pulp');
      expect(t.flecks, c['flecks'], reason: '$s flecks');
      expect(t.fringe, c['fringe'], reason: '$s fringe');
    }
  });

  test('갈피 색', () {
    for (final c in (d['colors'] as List).cast<Map<String, dynamic>>()) {
      final p = paperColors(c['accent'] as String?, c['key'] as String);
      expect(p.paper, c['paper'], reason: '${c['accent']} ${c['key']}');
      expect(p.tape, c['tape'], reason: '${c['accent']} ${c['key']}');
    }
  });

  test('문장 크기·날짜·낱말 줄바꿈', () {
    // 글자 수 구간은 지금 앱 그대로, 크기는 2026-11-30 사용자 '본문 폰트 사이즈 너무 큼'으로 구간마다 한 단계 작게
    final smaller = <double, (double, double)>{27.5: (22, 37), 25: (20, 34), 22: (18, 31), 19: (17, 29)};
    for (final c in (d['quotes'] as List).cast<Map<String, dynamic>>()) {
      final q = quoteType(c['text'] as String);
      final want = smaller[(c['size'] as num).toDouble()]!;
      expect([q.size, q.lh], [want.$1, want.$2], reason: c['text'] as String);
    }
    for (final c in (d['dates'] as List).cast<Map<String, dynamic>>()) {
      expect(ymd(c['iso'] as String), c['ymd']);
    }
    for (final c in (d['keep'] as List).cast<Map<String, dynamic>>()) {
      expect(keepAll(c['text'] as String), c['out']);
    }
  });
}
