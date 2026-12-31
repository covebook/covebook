// 얇은 책의 갈피(2026-12-30 사용자 '측면 두께 최소로 줄이면 갈피도 좀 줄여줘 측면을 볼수록 줄이던가 지금 측면에서 갈피들 막 튀어 나오고')
import 'dart:math' as math;

import 'package:chaekjang/domain/book3.dart';
import 'package:chaekjang/domain/cover_url.dart';
import 'package:chaekjang/domain/geometry.dart';
import 'package:chaekjang/domain/ribbon_design.dart';
import 'package:chaekjang/domain/vec3.dart';
import 'package:flutter_test/flutter_test.dart';

Book3 book(double thickMm, {String id = 'b', double yaw = 0, double roll = 0, double spin = 0}) =>
    Book3(id: id, dims: Dims(mm(thickMm), mm(188), mm(128)), t: const Vec3(0, 0, 0), yaw: yaw, roll: roll, spin: spin);

/// 갈피 한 장의 왼쪽 · 오른쪽 끝(책 두께 안의 자리, 기운 만큼 더한다)
({double l, double r}) edges(Book3 b, Tab t) {
  final c = b.dims.t * 0.55 + t.x, lean = (t.out + tabHidden) * math.sin(t.tilt.abs() * math.pi / 180);
  return (l: c - t.width / 2 - (t.tilt < 0 ? lean : 0), r: c + t.width / 2 + (t.tilt > 0 ? lean : 0));
}

void main() {
  test('표지를 볼 때는 그대로, 기본 두께(37mm)부터는 책등을 볼 때 ribbonSide만큼', () {
    for (final mmT in [bookMinT / duPerMm, 45.0]) {
      expect(ribbonFit(book(mmT)), closeTo(ribbonSide, 1e-9));
      final cover = book(mmT, spin: 90);
      expect(ribbonFit(cover), closeTo(1, 1e-9));
      expect([for (final t in tabsOf(cover, 2, null, '#5276B4')) t.width], [for (final d in ribbonDesign('b', 2)) closeTo(d.width, 1e-9)]);
    }
  });

  test('책등이 보이는 책은 얼마나 얇아도 갈피가 책등 안에 있다', () {
    for (final mmT in [20.0, 24.0, 28.0, 33.0]) {
      for (var i = 0; i < 200; i++) {
        final b = book(mmT, id: 'bk_$i', roll: i.isEven ? 0 : 9);
        for (final count in [1, 2]) {
          for (final t in tabsOf(b, count, null, '#5276B4')) {
            final e = edges(b, t);
            expect(e.l, greaterThan(0), reason: '$mmT mm ${b.id}');
            expect(e.r, lessThan(b.dims.t), reason: '$mmT mm ${b.id}');
          }
        }
      }
    }
  });

  test('책등 쪽으로 돌아설수록 좁아진다', () {
    final fits = [for (final spin in [0.0, 10.0, 20.0, 40.0, 70.0, 90.0]) ribbonFit(book(20, spin: spin))];
    expect(fits.first, closeTo(ribbonSide * mm(20) / bookMinT, 1e-9));
    for (var i = 1; i < fits.length; i++) {
      expect(fits[i], greaterThanOrEqualTo(fits[i - 1]));
    }
    expect(fits.last, closeTo(1, 1e-9));
  });

  test('눕힌 책도 두께만큼 줄인다', () {
    expect(ribbonFit(book(20, roll: 90)), closeTo(ribbonSide * mm(20) / bookMinT, 1e-9));
  });

  test("크기를 숫자로 적은 표지 주소('480x0')도 책등 사진을 찾는다", () {
    const base = 'https://image.yes24.com/goods/119697570';
    expect(spineOfCover('$base/480x0', 'XL'), '$base/SIDE/XL');
    expect(needsSpineRatio('$base/480x0'), isTrue);
    rememberSpineRatio('$base/480x0', 0.07);
    expect(spineRatioOf('$base/L'), 0.07);
    expect(coverAtSize('$base/480x0', 'M'), '$base/480x0'); // 표지는 고른 그림 그대로
    expect(spineOfCover('https://example.com/goods/1/480x0', 'XL'), isNull);
  });
}
