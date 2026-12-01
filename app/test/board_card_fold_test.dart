// 갈피 보드 긴 글 카드(2026-12-01 사용자 '더보기 기존처럼 하는 대신 회색으로'): 쪽수 줄 왼쪽 '더보기'는 쪽수와 같은 글자 · 색, 펼치면 같은 자리 '접기'
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/features/bookmark/board_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const t = '2026-12-01T00:00:00Z';
  final long = Bookmark(id: 'm1', myBookId: 'b1', text: '새는 알에서 나오려고 투쟁한다. ' * 12, page: 58, createdAt: t, updatedAt: t);
  final short = Bookmark(id: 'm2', myBookId: 'b1', text: '천천히 읽어야 보이는 문장이 있다.', page: 40, createdAt: t, updatedAt: t);

  Future<void> show(WidgetTester tester, Bookmark m, {bool open = false}) => tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: Center(child: SizedBox(width: 220, child: BoardCard(mark: m, width: 220, open: open))))),
      ));

  TextStyle styleOf(WidgetTester tester, String s) => tester.widget<Text>(find.text(s)).style!;

  testWidgets('일곱 줄을 넘으면 쪽수 줄 왼쪽에 회색 더보기(쪽수와 같은 모양), 글 끝에는 … 만', (tester) async {
    await show(tester, long);
    expect(find.text('더보기'), findsOneWidget);
    final more = styleOf(tester, '더보기'), page = styleOf(tester, 'p. 58');
    expect(more.color, page.color);
    expect(more.fontSize, page.fontSize);
    expect(more.fontWeight, page.fontWeight);
    expect(more.fontFamily, page.fontFamily);
    // 더보기는 쪽수와 같은 줄 왼쪽
    expect(tester.getCenter(find.text('더보기')).dy, closeTo(tester.getCenter(find.text('p. 58')).dy, 1));
    expect(tester.getCenter(find.text('더보기')).dx, lessThan(tester.getCenter(find.text('p. 58')).dx));
    expect(find.textContaining('… 더보기'), findsNothing);
  });

  testWidgets('줄바꿈으로 일곱 줄을 넘는 글도 일곱째 줄 끝에 …', (tester) async {
    final poem = Bookmark(id: 'm3', myBookId: 'b1', text: List.generate(10, (i) => '${i + 1}째 줄').join('\n'), page: 58, createdAt: t, updatedAt: t);
    await show(tester, poem);
    expect(find.text('더보기'), findsOneWidget);
    final shown = tester.widget<Text>(find.textContaining('1째 줄')).data!;
    expect(shown.endsWith('7째 줄…'), isTrue, reason: shown);
  });

  testWidgets('펼치면 같은 자리 접기, 짧은 글은 둘 다 없음', (tester) async {
    await show(tester, long, open: true);
    expect(find.text('접기'), findsOneWidget);
    expect(find.text('더보기'), findsNothing);
    expect(styleOf(tester, '접기').color, styleOf(tester, 'p. 58').color);
    await show(tester, short);
    expect(find.text('더보기'), findsNothing);
    expect(find.text('접기'), findsNothing);
  });
}
