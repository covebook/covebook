// 첫 안내의 시트 둘: 꾸미기(두 번째 차례, 2026-12-18 사용자 '책 추가 및 꾸미기') · 첫 갈피(세 번째 차례).
// 꾸미기: '꾸며 보기'를 누르면 그 책을 고른 채 꾸미기가 열린다. 첫 갈피(2026-11-27 사용자 '방금 꽂은 책에서 예시 문장 하나를 탭하면 책 위로 갈피가 살짝 나와.
// 직접 입력하는 건 건너뛸 수 있게 하고'): 예시 한 줄을 누르면 그 책에 갈피로 꽂는다(책 위로 갈피가 올라온다, home_screen 갈피 올리기).
// '직접 쓰기' · '다음에 할게요'도 다음 차례(책 빼기, first_book_coach.dart)로 간다.
// 예시는 책 본문이 아니라 이 책을 두고 적는 짧은 한 줄이다(앱에는 책 본문이 없고, YES24 책 소개 글은 기기에 저장할 수 없다)
library;

import 'package:flutter/material.dart';

import '../../ui/kit.dart';

/// 꾸미기 차례: '꾸며 보기'면 true, 닫거나 '다음에 할게요'면 null
Future<bool?> showFirstDecoSheet(BuildContext context) => showSheet<bool>(
      context,
      title: '책을 꾸며 볼까요',
      description: '돌리거나 눕히고, 선반과 벽지도 바꿀 수 있어요.',
      builder: (ctx) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Btn(label: '꾸며 보기', size: 'large', onPress: () => Navigator.pop(ctx, true)),
        Center(child: SubAction(label: '다음에 할게요', onPress: () => Navigator.pop(ctx))),
      ]),
    );

/// 예시 한 줄(누르면 그대로 첫 갈피 글이 된다)
const firstMarkLines = ['끝까지 읽어 보고 싶은 책', '천천히 아껴 읽을 책', '오늘 내 책장에 처음 꽂은 책'];

/// 고른 것: 예시 한 줄(line) · 직접 쓰기(write). 닫거나 '다음에 할게요'면 null
typedef FirstMarkPick = ({String? line, bool write});

Future<FirstMarkPick?> showFirstMarkSheet(BuildContext context, {required String title}) => showSheet<FirstMarkPick>(
      context,
      title: '첫 갈피를 꽂아 볼까요',
      description: '‘$title’에 꽂아 둘 한 줄을 눌러 보세요.',
      scroll: true,
      builder: (ctx) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        for (final line in firstMarkLines)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.s),
            child: Choice(label: line, selected: false, onPress: () => Navigator.pop(ctx, (line: line, write: false))),
          ),
        const SizedBox(height: Space.s),
        Btn(label: '직접 쓰기', kind: 'secondary', size: 'large', onPress: () => Navigator.pop(ctx, (line: null, write: true))),
        Center(child: SubAction(label: '다음에 할게요', onPress: () => Navigator.pop(ctx))),
      ]),
    );
