// 글꼴 파일 머리 읽기(2026-11-30): 이름 · 한글 여부 · 굵기
import 'dart:io';

import 'package:chaekjang/services/font_files.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('앱에 든 글꼴: Pretendard · 마루부리는 한글이 있고 이름 · 굵기를 읽는다', () {
    final p = readFontInfo('assets/fonts/Pretendard-Regular.otf')!;
    expect(p.hangul, isTrue);
    expect(p.name, contains('Pretendard'));
    expect(p.weight, 400);
    final b = readFontInfo('assets/fonts/Pretendard-Bold.otf')!;
    expect(b.weight, 700);
    final m = readFontInfo('assets/fonts/MaruBuri-Regular.ttf')!;
    expect(m.hangul, isTrue);
  });

  test('바이트로 받은 파일도 같고, 글꼴이 아니면 null', () {
    final bytes = File('assets/fonts/Hahmlet-SemiBold.ttf').readAsBytesSync();
    final h = readFontInfo('x.ttf', bytes: bytes)!;
    expect(h.hangul, isTrue);
    expect(readFontInfo('x.ttf', bytes: File('pubspec.yaml').readAsBytesSync()), isNull);
  });

  test('묶음 글꼴 지역 꼬리 떼기', () {
    expect(cleanFontName('Noto Sans CJK JP'), 'Noto Sans CJK');
    expect(cleanFontName('Noto Serif CJK KR'), 'Noto Serif CJK');
    expect(cleanFontName('본고딕'), '본고딕');
  });
}
