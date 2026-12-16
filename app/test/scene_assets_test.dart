// 장면 영상 파일이 깨지지 않았는지: 첫 장면 표본이 avcC가 말한 길이 단위로 꼭 맞게 NAL로 나뉘어야 한다.
// 2026-12-06 앱 이름 일괄 바꾸기('책장 한켠' → '책장한켠')가 영상 안 제목 글자까지 바꿔 1바이트가 빠졌고,
// 모든 장면 자리가 한 칸 어긋나 아이폰에서 비 오는 창가 영상이 재생되지 않았다(안드로이드는 정지 그림으로 대신, 2026-12-08 사용자 '아이폰에서 영상재생 안 되는 거 같은데')
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

int _find(Uint8List b, String tag, [int from = 0]) {
  final t = tag.codeUnits;
  for (var i = from; i + 4 <= b.length; i++) {
    if (b[i] == t[0] && b[i + 1] == t[1] && b[i + 2] == t[2] && b[i + 3] == t[3]) return i;
  }
  return -1;
}

int _u32(ByteData d, int o) => d.getUint32(o);

void main() {
  for (final f in ['assets/scenes/rain-window-blur.mp4', 'assets/scenes/fireplace-blur.mp4']) {
    test('$f: 첫 장면이 NAL로 꼭 맞게 나뉜다', () {
      final b = File(f).readAsBytesSync();
      final d = ByteData.sublistView(b);
      final avcc = _find(b, 'avcC');
      expect(avcc, greaterThan(0), reason: 'H.264(avcC)가 아니다');
      final lenSize = (b[avcc + 4 + 4] & 3) + 1;
      final stsz = _find(b, 'stsz');
      final fixed = _u32(d, stsz + 8);
      final size = fixed != 0 ? fixed : _u32(d, stsz + 16);
      final stco = _find(b, 'stco');
      expect(stco, greaterThan(0), reason: 'stco(청크 자리)가 없다');
      final off = _u32(d, stco + 12);
      var p = off, types = <int>[];
      while (p < off + size) {
        var l = 0;
        for (var k = 0; k < lenSize; k++) {
          l = (l << 8) | b[p + k];
        }
        expect(l, greaterThan(0), reason: '길이 0인 NAL(자리 어긋남)');
        types.add(b[p + lenSize] & 0x1f);
        p += lenSize + l;
      }
      expect(p, off + size, reason: 'NAL 길이 합이 표본 크기와 다르다(파일이 바뀌어 자리가 어긋남)');
      expect(types, contains(5), reason: '첫 장면에 IDR(5)이 없다');
    });
  }
}
