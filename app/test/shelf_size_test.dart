// 책장에서 고친 책 크기 · 두께(2026-12-02 사용자 '책장에서 책 조정할 때 측면이랑 크기 조정')
import 'package:chaekjang/db/library_write.dart';
import 'package:chaekjang/domain/cover_url.dart' show rememberSpineRatio;
import 'package:chaekjang/domain/geometry.dart';
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/sync.dart';
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/scene_config/spine_look.dart' show SpineLook;
import 'package:chaekjang/store/library_read.dart';
import 'package:chaekjang/store/library_store.dart' show autoThickMm, baseDimsOf;
import 'package:flutter_test/flutter_test.dart';

const t0 = '2026-12-02T00:00:00.000Z';

void main() {
  group('그리는 크기', () {
    final base = realDimensions(128, 188, 300);
    test('고친 값이 없으면 판형 · 쪽수대로', () {
      expect(identical(shelfDims(base), base), isTrue);
    });
    test('높이를 바꾸면 폭도 같은 비율, 두께는 그대로', () {
      final d = shelfDims(base, heightMm: 200);
      expect(d.height, closeTo(mm(200), 1e-9));
      expect(d.coverWidth / d.height, closeTo(base.coverWidth / base.height, 1e-9));
      expect(d.thickness, base.thickness);
    });
    test('두께만 바꾸면 높이 · 폭은 그대로', () {
      final d = shelfDims(base, thickMm: 40);
      expect((d.height, d.coverWidth), (base.height, base.coverWidth));
      expect(d.thickness, closeTo(mm(40), 1e-9));
    });
    test('범위 밖 값은 책장 범위로', () {
      final d = shelfDims(base, heightMm: 999, thickMm: 1);
      expect(d.height, closeTo(mm(shelfHeightRange.hi), 1e-9));
      expect(d.thickness, closeTo(mm(20), 1e-9)); // 직접 줄이면 20mm까지(2026-12-28)
      expect(shelfDims(base, thickMm: 999).thickness, lessThanOrEqualTo(bookMaxT));
    });
  });

  // 2026-12-28 사용자 '기본값은 37mm로 하되 실물책등으로 바꾸면 20mm이하는 20mm로 하고 단색으로 하면 그냥 맞게'
  group('저절로 정하는 두께', () {
    const cover = 'https://image.yes24.com/goods/900000001/L';
    Book book({String? art = cover, int pages = 216}) =>
        Book(id: 'b', title: '책', coverUri: cover, coverArtUri: art, physical: Physical(widthMm: 128, heightMm: 188, pages: pages));
    void ratio(double thickMm) => rememberSpineRatio(cover, thickMm / 188);

    test('단색 · 겹무늬는 제목이 들어가는 37mm부터', () {
      ratio(26);
      expect(autoThickMm(book(), SpineLook.color), isNull);
      expect(autoThickMm(book(), SpineLook.stripe), isNull);
      expect(baseDimsOf(book()).thickness, bookMinT);
      expect((bookMinT / duPerMm).round(), 37);
    });
    test('실물은 책등 사진대로, 20mm보다 얇으면 20mm', () {
      ratio(26);
      expect(autoThickMm(book(), SpineLook.photo), 26);
      ratio(12);
      expect(autoThickMm(book(), SpineLook.photo), 20);
    });
    test('원래 37mm보다 두꺼운 책, 책등 사진이 없는 책, 다른 표지 그림을 고른 책은 그대로', () {
      ratio(48);
      expect(autoThickMm(book(), SpineLook.photo), isNull);
      expect(baseDimsOf(book()).thickness, closeTo(mm(48), 1e-6));
      rememberSpineRatio(cover, 0);
      expect(autoThickMm(book(), SpineLook.photo), isNull);
      ratio(26);
      expect(autoThickMm(book(art: null), SpineLook.photo), isNull);
      expect(autoThickMm(book(art: 'file:///my.jpg'), SpineLook.photo), isNull);
    });
  });

  group('저장 · 동기화', () {
    final b = MyBook(id: 'b1', editionId: 'e1', status: ReadStatus.reading, createdAt: t0, updatedAt: t0, shelfHeightMm: 196, shelfThickMm: 31);

    test('기기 DB: 열과 값이 짝이 맞고 읽으면 같은 값', () {
      final cols = libColumns[LibKind.books]!, vals = valuesOf(LibKind.books, b);
      expect(vals.length, cols.length);
      final row = Map.fromIterables(cols, vals);
      expect((row['shelf_height_mm'], row['shelf_thick_mm']), (196, 31));
      final back = myBookOf(row);
      expect((back.shelfHeightMm, back.shelfThickMm), (196, 31));
    });

    test('올리고 받기: 값이 오가고, 지운 값(null)은 다른 기기도 지운다', () {
      final w = bookToWire(b);
      expect((w['shelfHeightMm'], w['shelfThickMm']), (196, 31));
      final back = bookFromWire(w);
      expect((back.shelfHeightMm, back.shelfThickMm), (196, 31));
      final reset = bookFromWire({...bookToWire(b.patch(shelfHeightMm: null, shelfThickMm: null, updatedAt: t0)), 'shelfHeightMm': null, 'shelfThickMm': null}, b);
      expect((reset.shelfHeightMm, reset.shelfThickMm), (null, null));
    });

    test('이 칸을 모르는 옛 서버(V25 전)의 응답은 기기 값을 지키고, 고친 사본도 값을 지킨다', () {
      final old = Map.of(bookToWire(b))
        ..remove('shelfHeightMm')
        ..remove('shelfThickMm');
      final back = bookFromWire(old, b);
      expect((back.shelfHeightMm, back.shelfThickMm), (196, 31));
      final rated = b.patch(rating: 4, updatedAt: t0).copyWith(currentPage: 10, updatedAt: t0);
      expect((rated.shelfHeightMm, rated.shelfThickMm), (196, 31));
      expect(b.toJson()['shelfHeightMm'], 196);
    });
  });
}
