// 문장 고르기(2026-12-01 시안): 인식 결과의 글자 자리로 그은 구절을 고른다 — 읽는 차례 · 누른 자리의 글자 · 여러 줄 · 형광펜 길이 · 기운 사진 · 글 잇기
import 'dart:math' as math;

import 'package:chaekjang/domain/ocr_select.dart';
import 'package:chaekjang/domain/ocr_text.dart';
import 'package:chaekjang/services/text_recognition.dart' show parseScan;
import 'package:flutter_test/flutter_test.dart';

OcrLine ln(String text, int left, int top, int right, int bottom, [double conf = 0.9]) => (text: text, left: left, top: top, right: right, bottom: bottom, confidence: conf);
OcrBlock bl(List<OcrLine> lines) => (text: lines.map((l) => l.text).join('\n'), lines: lines);

/// 시안 사진과 같은 쪽: 본문 세 문단 + 맨 아래 쪽번호, 왼쪽 끝에 옆 쪽 글자 조각(본문 줄과 높이가 겹친다)
OcrScan page() => OcrScan((
      width: 1000,
      height: 1400,
      blocks: [
        // 옆 쪽 조각이 먼저 와도(인식 모델은 차례를 보장하지 않는다) 본문 줄 사이에 끼지 않는다
        bl([ln('라도', 0, 320, 60, 360), ln('다.', 0, 380, 40, 420), ln('는고', 0, 440, 60, 480)]),
        bl([
          ln('계절은 늘 조금씩 늦게 왔다. 이곳의 봄도', 120, 300, 880, 340),
          ln('그랬다. 창밖의 나무는 아직 연둣빛을 망설이고', 120, 360, 880, 400),
          ln('있었고, 골목은 밤새 내린 비로 촉촉했다.', 120, 420, 860, 460),
          ln('그래도 이상하게 마음은 한결 가벼워졌다.', 120, 480, 840, 520),
        ]),
        bl([ln('나는 창가에 앉아', 120, 580, 380, 620), ln('빗소리가 멎기를 기다렸다.', 120, 640, 528, 680)]),
        bl([ln('비가 그치면, 그동안 미뤄 두었던 일들을', 120, 740, 860, 780), ln('하나씩 시작할 수 있을 것 같았다. 서랍 속에', 120, 800, 880, 840)]),
        bl([ln('32', 820, 1300, 860, 1330)]),
      ],
    ));

/// 줄 l(읽는 차례)에서 글자 c(줄 글 안 자리)의 가운데(사진 화소)
Offset mid(OcrLayout l, String text, {int nth = 0}) {
  final li = l.lines.indexWhere((x) => x.text.contains(text));
  final line = l.lines[li];
  var at = -1;
  for (var k = 0; k <= nth; k++) {
    at = line.text.indexOf(text, at + 1);
  }
  final g = l.glyphs.indexWhere((x) => x.line == li && x.char == at);
  final x = l.glyphs[g];
  return line.at((x.u0 + x.u1) / 2, line.h / 2);
}

/// text가 시작하는 글자 · 끝나는 글자 번호
Span spanOf(OcrLayout l, String first, String last) {
  int g(String s, bool end) {
    final li = l.lines.indexWhere((x) => x.text.contains(s));
    final at = l.lines[li].text.indexOf(s) + (end ? s.length - 1 : 0);
    return l.glyphs.indexWhere((x) => x.line == li && x.char == at);
  }

  return (g(first, false), g(last, true));
}

void main() {
  test('읽는 차례: 가로로 겹치는 블록이 한 단, 단은 왼쪽부터 · 단 안은 위부터', () {
    final order = OcrLayout.readingOrder(page());
    expect(order, [0, 1, 2, 3, 4], reason: '옆 쪽 조각 단(0) → 본문 단(1 · 2 · 3 · 쪽번호 4)');
    final l = OcrLayout(page());
    expect(l.lines.map((x) => x.text).take(4).toList(), ['라도', '다.', '는고', '계절은 늘 조금씩 늦게 왔다. 이곳의 봄도']);
  });

  test('누른 자리의 글자 · 그 낱말', () {
    final l = OcrLayout(page());
    final g = l.hit(mid(l, '창가에'))!;
    expect(l.lines[l.glyphs[g].line].text[l.glyphs[g].char], '창');
    final w = l.wordOf(g);
    expect(l.text(w, LineMode.join), '창가에');
    // 줄 사이 빈 곳은 가까운 줄, 멀리 떨어진 빈 곳은 reach 밖
    expect(l.hit(const Offset(500, 1100), reach: 1.5), isNull);
  });

  test('여러 줄: 첫 낱말부터 끝 낱말까지 읽는 차례로 잇고, 형광펜은 줄마다 고른 글자 길이만큼', () {
    final l = OcrLayout(page());
    final s = spanOf(l, '나는', '기다렸다.');
    expect(l.text(s, LineMode.join), '나는 창가에 앉아 빗소리가 멎기를 기다렸다.');
    expect(l.text(s, LineMode.keep), '나는 창가에 앉아\n빗소리가 멎기를 기다렸다.');
    final m = l.marks(s, pad: 0);
    expect(m, hasLength(2));
    expect(m[0][0].dx, closeTo(120, 0.5));
    expect(m[0][1].dx, closeTo(380, 0.5), reason: '첫 줄은 그 줄 글자 끝까지(본문 폭 880이 아니다)');
    expect(m[1][1].dx, closeTo(528, 0.5));
    expect(m[0][0].dy, closeTo(580, 0.5));
    expect(m[1][2].dy, closeTo(680, 0.5));
  });

  test('줄 가운데에서 시작해 다음 줄 가운데에서 끝나는 구절', () {
    final l = OcrLayout(page());
    final s = spanOf(l, '조금씩', '창밖의');
    expect(l.text(s, LineMode.join), '조금씩 늦게 왔다. 이곳의 봄도 그랬다. 창밖의');
    final m = l.marks(s, pad: 0);
    expect(m, hasLength(2));
    expect(m[0][0].dx, greaterThan(200), reason: '첫 줄은 고른 글자부터');
    expect(m[1][1].dx, lessThan(400), reason: '끝 줄은 고른 글자까지');
  });

  test('문단을 건너면 빈 줄로 나누고, 쪽번호처럼 보여도 고른 것은 빼지 않는다', () {
    final l = OcrLayout(page());
    expect(l.text(spanOf(l, '가벼워졌다.', '앉아'), LineMode.join), '가벼워졌다.\n\n나는 창가에 앉아');
    expect(l.text(spanOf(l, '32', '32'), LineMode.join), '32');
  });

  test('문단은 줄 사이 · 들여쓰기로 나눈다(인식 모델이 한 문단을 두 블록으로 줘도 잇는다)', () {
    final r = page().result;
    final blocks = [...r.blocks];
    // 2026-12-01 에뮬: '나는 창가에 앉아' · '빗소리가 …'가 서로 다른 블록으로 왔다
    final b2 = blocks.removeAt(2);
    blocks.insertAll(2, [bl([b2.lines[0]]), bl([b2.lines[1]])]);
    // 들여 쓴 문단 첫 줄(줄 사이는 보통): 앞 줄이 문장으로 끝나면 새 문단
    blocks.add(bl([ln('그래서 나는 다시 걸었다.', 120, 860, 560, 900), ln('그날 밤은 길었다.', 170, 920, 460, 960), ln('끝이 없을 것 같았다.', 120, 980, 480, 1020)]));
    final l = OcrLayout(OcrScan((width: r.width, height: r.height, blocks: blocks)));
    expect(l.text(spanOf(l, '나는', '기다렸다.'), LineMode.join), '나는 창가에 앉아 빗소리가 멎기를 기다렸다.');
    expect(l.text(spanOf(l, '앉아', '그치면,'), LineMode.join), '앉아 빗소리가 멎기를 기다렸다.\n\n비가 그치면,');
    expect(l.text(spanOf(l, '걸었다.', '없을'), LineMode.join), '걸었다.\n\n그날 밤은 길었다. 끝이 없을', reason: '들여 쓴 줄 앞에서만 나눈다');
  });

  test('기운 사진: 줄 · 낱말 꼭짓점을 따라 글자를 찾고 형광펜도 기울어진다', () {
    const deg = 8.0;
    final a = deg * math.pi / 180;
    Offset rot(num x, num y) {
      final dx = x - 500, dy = y - 700;
      return Offset(500 + dx * math.cos(a) - dy * math.sin(a), 700 + dx * math.sin(a) + dy * math.cos(a));
    }

    Quad q(num l, num t, num r, num b) => [rot(l, t), rot(r, t), rot(r, b), rot(l, b)];
    final flat = page();
    // 낱말 상자(띄어 쓴 덩어리): 글자 폭은 한글 34 · 빈칸 12로 가정
    List<OcrWordBox> words(OcrLine x) {
      final out = <OcrWordBox>[];
      var u = x.left.toDouble();
      for (final w in x.text.split(' ')) {
        final width = w.length * 34.0;
        out.add((text: w, quad: q(u, x.top, u + width, x.bottom)));
        u += width + 12;
      }
      return out;
    }

    final geo = [
      for (final b in flat.result.blocks) [for (final x in b.lines) (quad: q(x.left, x.top, x.right, x.bottom), words: words(x))],
    ];
    // 줄 상자(left/top/right/bottom)는 기운 줄을 감싼 큰 상자라 믿지 않는다(꼭짓점이 우선)
    final tilted = OcrScan(flat.result, geo);
    final l = OcrLayout(tilted);
    // '앉아'의 '앉' 가운데: 기울기 전 (120 + 5*34 + 2*12 + 17, 600)
    final p = rot(120 + 5 * 34 + 2 * 12 + 17, 600);
    final g = l.hit(p)!;
    expect(l.text(l.wordOf(g), LineMode.join), '앉아');
    final s = spanOf(l, '창가에', '빗소리가');
    expect(l.text(s, LineMode.join), '창가에 앉아 빗소리가');
    final m = l.marks(s, pad: 0);
    final top = m[0][1] - m[0][0];
    expect(math.atan2(top.dy, top.dx) * 180 / math.pi, closeTo(deg, 0.01), reason: '형광펜 위 변이 줄 방향을 따른다');
    // 낱말 상자의 시작(창가에) = 기울기 전 120 + 2*34 + 12
    expect((m[0][0] - rot(120 + 2 * 34 + 12, 580)).distance, lessThan(0.5));
  });

  test('기운 사진(7° · 20° · 거꾸로): 짧은 줄이 섞여도 위에서 아래 차례, 머리글이 본문 사이에 끼지 않는다(2026-12-17 QA)', () {
    // 대화 쪽: 블록마다 한 줄, 짧은 줄과 긴 줄이 번갈아 온다
    const texts = ['작별의 밤', '문을 연 사람은 그녀였다.', '"왔어?"', '"응, 눈이 많이 와서 길이 막혔어. 오래 기다렸', '지."', '나는 대답 대신 주전자에 물을 올렸다.', '"앉아."'];
    const lefts = [700, 120, 120, 120, 120, 120, 120], rights = [880, 560, 240, 880, 190, 820, 240];
    for (final deg in [3.0, -3.0, 7.0, -7.0, 20.0, -20.0, 90.0, 180.0]) {
      final a = deg * math.pi / 180;
      Offset rot(num x, num y) {
        final dx = x - 500, dy = y - 700;
        return Offset(500 + dx * math.cos(a) - dy * math.sin(a), 700 + dx * math.sin(a) + dy * math.cos(a));
      }

      final blocks = <OcrBlock>[];
      final geo = <List<OcrLineGeo>>[];
      // 인식 모델이 주는 차례는 믿지 않는다: 뒤섞어 넣는다
      for (final i in [3, 0, 5, 2, 6, 1, 4]) {
        final top = 200 + i * 60;
        final q = [rot(lefts[i], top), rot(rights[i], top), rot(rights[i], top + 40), rot(lefts[i], top + 40)];
        int lo(Iterable<double> v) => v.reduce(math.min).round();
        int hi(Iterable<double> v) => v.reduce(math.max).round();
        final xs = q.map((p) => p.dx), ys = q.map((p) => p.dy);
        blocks.add(bl([ln(texts[i], lo(xs), lo(ys), hi(xs), hi(ys))]));
        geo.add([(quad: q, words: const [])]);
      }
      final l = OcrLayout(OcrScan((width: 1000, height: 1400, blocks: blocks), geo));
      expect(l.lines.map((x) => x.text).toList(), texts, reason: '$deg°');
      expect(l.text(spanOf(l, '"왔어', '지."'), LineMode.join), isNot(contains('작별의 밤')), reason: '$deg°');
    }
  });

  test('낱말 상자 수가 줄 글과 다르면 줄 상자를 글자 폭으로 나눈다', () {
    final flat = page();
    final geo = [
      for (final b in flat.result.blocks)
        [for (final _ in b.lines) (quad: null, words: const <OcrWordBox>[(text: '하나', quad: [Offset(0, 0), Offset(1, 0), Offset(1, 1), Offset(0, 1)])])],
    ];
    final l = OcrLayout(OcrScan(flat.result, geo));
    expect(l.text(l.wordOf(l.hit(mid(l, '창가에'))!), LineMode.join), '창가에');
  });

  test('채널 결과의 꼭짓점 · 낱말을 읽고, 모자란 것은 비운다', () {
    final s = parseScan({
      'width': 100,
      'height': 50,
      'blocks': [
        {
          'text': '나는 앉아',
          'lines': [
            {
              'text': '나는 앉아',
              'left': 1, 'top': 2, 'right': 90, 'bottom': 20, 'confidence': 0.8,
              'corners': [1, 2, 90, 2, 90, 20, 1, 20],
              'words': [
                {'text': '나는', 'corners': [1, 2, 40, 2, 40, 20, 1, 20]},
                {'text': '앉아', 'corners': [50, 2, 90, 2, 90, 20, 50, 20]},
              ],
            },
            {'text': '빈', 'left': 1, 'top': 30, 'right': 20, 'bottom': 45, 'confidence': 0.5, 'corners': [1, 2], 'words': [{'text': '빈', 'corners': []}]},
            {'text': '옛', 'left': 1, 'top': 30, 'right': 20, 'bottom': 45, 'confidence': 0.5},
          ],
        },
      ],
    });
    expect(s.result.blocks.single.lines, hasLength(3));
    expect(s.geoAt(0, 0)!.quad, const [Offset(1, 2), Offset(90, 2), Offset(90, 20), Offset(1, 20)]);
    expect(s.geoAt(0, 0)!.words.map((w) => w.text), ['나는', '앉아']);
    expect(s.geoAt(0, 1)!.quad, isNull);
    expect(s.geoAt(0, 1)!.words, isEmpty);
    expect(s.geoAt(0, 2)!.words, isEmpty);
    final l = OcrLayout(s);
    // 낱말 상자 사이 빈칸(40~50)을 누르면 가까운 글자
    expect(l.text(l.wordOf(l.hit(const Offset(47, 10))!), LineMode.join), '앉아');
  });

  test('빈 인식 결과', () {
    final l = OcrLayout(const OcrScan((width: 10, height: 10, blocks: [])));
    expect(l.isEmpty, isTrue);
    expect(l.all, isNull);
    expect(l.hit(const Offset(5, 5)), isNull);
  });
}
