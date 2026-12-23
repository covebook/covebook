// 아이폰 투명 위젯의 배경 맞추기: 홈 화면 캡처에서 색으로 칠한 위젯 자리를 찾는다
import 'dart:typed_data';

import 'package:chaekjang/domain/backdrop.dart';
import 'package:flutter_test/flutter_test.dart';

const w = 402, h = 874;

/// 배경(여러 색이 섞인 벽지) 위에 모서리가 둥근 네모를 칠한 화면. color null이면 벽지만
Uint8List screen({int? color, int x = 27, int y = 78, int bw = 349, int bh = 164, int corner = 28, bool text = false}) {
  final px = Uint8List(w * h * 4);
  for (var yy = 0; yy < h; yy++) {
    for (var xx = 0; xx < w; xx++) {
      final i = (yy * w + xx) * 4;
      px[i] = (xx * 255) ~/ w;
      px[i + 1] = (yy * 255) ~/ h;
      px[i + 2] = 90;
      px[i + 3] = 255;
      if (color == null || xx < x || yy < y || xx >= x + bw || yy >= y + bh) continue;
      final dx = xx < x + corner ? x + corner - xx : (xx >= x + bw - corner ? xx - (x + bw - corner - 1) : 0);
      final dy = yy < y + corner ? y + corner - yy : (yy >= y + bh - corner ? yy - (y + bh - corner - 1) : 0);
      if (dx * dx + dy * dy > corner * corner) continue;
      final white = text && (yy - y - bh ~/ 2).abs() < 8 && (xx - x - bw ~/ 2).abs() < 70 && xx.isEven;
      // 캡처의 색 공간을 옮기며 색이 조금 달라진다
      px[i] = white ? 255 : (((color >> 16) & 0xFF) - 14).clamp(0, 255);
      px[i + 1] = white ? 255 : (((color >> 8) & 0xFF) + 18).clamp(0, 255);
      px[i + 2] = white ? 255 : ((color & 0xFF) - 9).clamp(0, 255);
    }
  }
  return px;
}

void main() {
  test('중간 위젯: 둥근 모서리와 안내 글이 있어도 네모 자리를 화소까지 찾는다', () {
    final px = screen(color: backdropMarks['cut-m']!.color, text: true);
    expect(findMark(px, w, h, 'cut-m'), (x: 27, y: 78, w: 349, h: 164));
    expect(findMark(px, w, h, 'cut-l'), isNull);
  });
  test('큰 위젯을 화면 아래에 놓아도 찾는다', () {
    final px = screen(color: backdropMarks['cut-l']!.color, y: 400, bh: 365);
    expect(findMark(px, w, h, 'cut-l'), (x: 27, y: 400, w: 349, h: 365));
    expect(findMark(px, w, h, 'cut-m'), isNull);
  });
  test('위젯이 없는 화면 · 모양이 다른 같은 색 네모는 찾지 않는다', () {
    expect(findMark(screen(), w, h, 'cut-m'), isNull);
    expect(findMark(screen(color: backdropMarks['cut-m']!.color, bh: 60, corner: 10), w, h, 'cut-m'), isNull);
  });

  test('둘레의 배경이 같으면 빈 화면, 앱 보관함처럼 흐려진 화면이면 아니다', () {
    const w = 400, h = 860, r = (x: 26, y: 90, w: 348, h: 363);
    Uint8List wall(double contrast) {
      final px = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final i = (y * w + x) * 4, v = (128 + contrast * (((x + y) ~/ 40).isEven ? 60 : -60)).round();
          px.setAll(i, [v, v, v, 255]);
        }
      }
      return px;
    }

    expect(sameAround(wall(1), wall(1), w, h, r), isTrue);
    expect(sameAround(wall(1), wall(0.98), w, h, r), isTrue); // 캡처마다 조금 다른 값
    expect(sameAround(wall(1), wall(0.7), w, h, r), isFalse);
  });

  test('아이폰이 위젯에 얹는 흰빛을 미리 빼서, 얹힌 뒤에는 빈 화면과 같다', () {
    const w = 400, h = 860;
    int lit(num v, double k) => (v + (255 - v) * k).round();
    double sheen(PxRect r, int y) => 0.12 - 0.07 * (y - r.y) / r.h; // 위 12% → 아래 5%
    for (final (slot, r, color) in [('cut-l', (x: 26, y: 90, w: 348, h: 363), [0, 200, 255]), ('cut-m', (x: 26, y: 90, w: 348, h: 163), [255, 0, 180])]) {
      final empty = Uint8List(w * h * 4), marked = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final i = (y * w + x) * 4, inside = x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h;
          empty.setAll(i, [60 + (x ~/ 3), 80 + (y ~/ 8), 200, 255]);
          // 안내 글(흰 글자) 자리가 있어도 잰 값이 흔들리지 않는다
          final text = inside && (y - r.y - r.h ~/ 2).abs() < 10 && (x - w ~/ 2).abs() < 70;
          final c = text ? const [255, 255, 255] : color;
          marked.setAll(i, inside ? [for (final v in c) lit(v, sheen(r, y)), 255] : empty.sublist(i, i + 4));
        }
      }
      final cut = cutBackdrop(marked, empty, w, r, slot);
      var worst = 0;
      for (var y = 0; y < r.h; y++) {
        for (var x = 0; x < r.w; x++) {
          for (var c = 0; c < 3; c++) {
            final d = (lit(cut[(y * r.w + x) * 4 + c], sheen(r, r.y + y)) - empty[((r.y + y) * w + r.x + x) * 4 + c]).abs();
            if (d > worst) worst = d;
          }
        }
      }
      expect(worst, lessThanOrEqualTo(2), reason: slot);
    }
  });
}
