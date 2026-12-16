// 책 메모와 갈피 메모 나누기 · 넘김 점 · 통계의 오늘(2026-12-16 사용자)
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/sync.dart';
import 'package:chaekjang/features/book/all_books.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const t1 = '2026-12-01T00:00:00.000Z', t2 = '2026-12-02T00:00:00.000Z';

MyBook book({String? memo}) => MyBook(id: 'b1', editionId: 'e1', status: ReadStatus.reading, createdAt: t1, updatedAt: t1, memo: memo);

void main() {
  group('책 메모 동기화', () {
    test('적은 글은 그대로 오가고, 지우면 빈 글로 보낸다', () {
      expect(bookToWire(book(memo: '싱클레어\n데미안'))['memo'], '싱클레어\n데미안');
      expect(bookToWire(book())['memo'], '');
      expect(bookFromWire({...bookToWire(book(memo: '싱클레어'))}).memo, '싱클레어');
      expect(bookFromWire({...bookToWire(book())}, book(memo: '다른 기기에서 지움')).memo, isNull);
    });

    test('이 칸을 모르는 서버의 응답은 기기에 적은 글을 지우지 않는다', () {
      final w = {...bookToWire(book())}..remove('memo');
      expect(bookFromWire(w, book(memo: '남는다')).memo, '남는다');
    });

    test('다른 것을 고쳐도 남고, null을 주면 비운다', () {
      final b = book(memo: '남는다');
      expect(b.patch(rating: 4, updatedAt: t2).memo, '남는다');
      expect(b.copyWith(status: ReadStatus.read, updatedAt: t2).memo, '남는다');
      expect(b.patch(memo: null, updatedAt: t2).memo, isNull);
      expect(b.toJson()['memo'], '남는다');
    });
  });

  test('목록 메모: 책 메모가 맨 앞, 독서 기록 · 갈피는 최근 것부터', () {
    final lib = Library(
      books: {'b1': book(memo: '책 메모')},
      bookmarks: {'m1': Bookmark(id: 'm1', myBookId: 'b1', text: '문장', memo: '갈피 메모', createdAt: t2, updatedAt: t2)},
      sessions: {'s1': Session(id: 's1', myBookId: 'b1', startedAt: t1, endedAt: t1, durationMs: 1000, memo: '기록 메모', createdAt: t1, updatedAt: t1)},
    );
    expect([for (final m in memosByBook(lib)['b1']!) m.kind], [MemoKind.book, MemoKind.mark, MemoKind.session]);
  });

  testWidgets('내 책 줄: 메모 단추 그림의 위 끝이 표지 위 끝(제목 높이와 상관없이)', (t) async {
    for (final (third, below) in [(null, null), ('한줄평 첫 줄\n한줄평 둘째 줄', null), ('한줄평 첫 줄\n한줄평 둘째 줄', const SizedBox(height: 60))]) {
      await t.pumpWidget(MaterialApp(
        home: Material(
          child: Center(
            child: BookRow(
              size: BookRowSize.large,
              cover: const SizedBox(key: ValueKey('cover'), width: 64, height: 90),
              coverHeight: 90,
              below: below,
              title: '데미안',
              meta: '헤르만 헤세',
              third: third,
              topTrailing: const SizedBox(key: ValueKey('icon'), width: 18, height: 18),
            ),
          ),
        ),
      ));
      expect(t.getTopLeft(find.byKey(const ValueKey('icon'))).dy, moreOrLessEquals(t.getTopLeft(find.byKey(const ValueKey('cover'))).dy, epsilon: 0.01));
    }
  });

  testWidgets('넘김 점은 넘기는 손을 따라 그려지고 자리는 그대로', (t) async {
    final pager = PageController();
    addTearDown(pager.dispose);
    await t.pumpWidget(MaterialApp(
      home: Column(children: [
        Expanded(child: PageView(controller: pager, children: const [SizedBox(), SizedBox(), SizedBox()])),
        PageDots(count: 3, index: 0, color: const Color(0xFF000000), pager: pager),
      ]),
    ));
    final dots = find.byType(PageDots);
    final at = t.getRect(dots);
    await t.drag(find.byType(PageView), const Offset(-500, 0));
    await t.pump(const Duration(milliseconds: 60));
    expect(t.getRect(dots), at);
    expect(t.takeException(), isNull);
    await t.pumpAndSettle();
    expect(pager.page, 1);
  });
}
