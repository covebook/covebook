// 큰 글씨의 갈피 보드와 구역 머리(2026-12-17 아이폰 시뮬레이터 점검): 쪽지끼리 겹쳐 글이 가려지고, 검색 결과 '8권'이 '8 / 권'으로 갈라졌다
import 'dart:io';

import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/features/bookmark/board_card.dart';
import 'package:chaekjang/features/bookmark/board_screen.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/ui/kit.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

String at(int d) => '2026-11-1${d}T01:00:00.000Z';
const texts = ['새는 알에서 나오려고 투쟁한다. 알은 세계다. 태어나려는 자는 하나의 세계를 깨뜨려야 한다.', '내 안에서 솟아 나오려는 것, 바로 그것을 나는 살아 보려 했다.', '천천히 읽어야 보이는 문장이 있다.', '삶은 누구에게나 한 번뿐이다'];

Library lib({int books = 1}) => Library(
      editions: {'e1': Edition(id: 'e1', title: '모순', authors: const ['양귀자'], source: 'photo', createdAt: at(1), updatedAt: at(1))},
      books: {for (var i = 1; i <= books; i++) 'b$i': MyBook(id: 'b$i', editionId: 'e1', status: ReadStatus.reading, createdAt: at(1), updatedAt: at(1))},
      bookmarks: {for (var i = 0; i < texts.length; i++) 'm$i': Bookmark(id: 'm$i', myBookId: 'b1', text: texts[i], page: 40 + i, createdAt: at(i + 1), updatedAt: at(i + 1)),
        for (var i = 2; i <= books; i++) 'n$i': Bookmark(id: 'n$i', myBookId: 'b$i', text: '글', createdAt: at(1), updatedAt: at(1))},
    );

void main() {
  for (final scale in [1.0, 1.4, 1.8, 2.0]) {
    testWidgets('글자 $scale배에서 새로 놓인 쪽지끼리 겹치지 않는다', (t) async {
      t.view.physicalSize = const Size(1179, 2556);
      t.view.devicePixelRatio = 3;
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearAllTestValues);
      LibraryModel.instance.useForTest(lib());
      await t.pumpWidget(const MaterialApp(home: BookmarkBoardScreen(first: 'b1')));
      await t.pumpAndSettle();
      // 보드 좌표의 실제 크기(기울기 빼고): 카드가 그려진 칸끼리 본다
      final boxes = [for (final e in find.byType(BoardCard).evaluate()) (e.renderObject! as RenderBox)];
      expect(boxes, hasLength(texts.length));
      final rects = [for (final b in boxes) Rect.fromCenter(center: b.localToGlobal(b.size.center(Offset.zero)), width: b.size.width * _zoom(b), height: b.size.height * _zoom(b))];
      for (var i = 0; i < rects.length; i++) {
        for (var j = i + 1; j < rects.length; j++) {
          expect(rects[i].overlaps(rects[j]), isFalse, reason: '$i ${rects[i]} · $j ${rects[j]}');
        }
      }
    });
  }

  // 2026-12-17 QA: 글자 2배에서 책 넘김 점이 '전체 보기' · '+ 갈피' 단추 위에 겹쳤다
  testWidgets('책 넘김 점은 아래 단추와 겹치지 않는다', (t) async {
    await t.runAsync(() => (FontLoader('PretendardSemiBold')..addFont(Future.value(ByteData.sublistView(File('assets/fonts/Pretendard-SemiBold.otf').readAsBytesSync())))).load());
    await t.pump();
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    for (final width in [360.0, 412.0]) {
      for (final scale in [1.0, 1.15, 1.3, 1.5, 2.0]) {
        t.view.physicalSize = Size(width * 3, 2400);
        t.view.devicePixelRatio = 3;
        t.platformDispatcher.textScaleFactorTestValue = scale;
        LibraryModel.instance.useForTest(lib(books: 9));
        await t.pumpWidget(MaterialApp(key: ValueKey((width, scale)), home: const BookmarkBoardScreen(first: 'b1')));
        await t.pumpAndSettle();
        final dots = t.getRect(find.byType(PageDots));
        for (final label in ['전체 보기', '갈피']) {
          final b = t.getRect(find.widgetWithText(Btn, label));
          expect(dots.overlaps(b), isFalse, reason: '폭 $width 글자 $scale: 점 $dots, $label $b');
        }
        if (scale == 1) expect((dots.center.dy - t.getRect(find.widgetWithText(Btn, '전체 보기')).center.dy).abs(), lessThan(3), reason: '보통 글자는 단추와 한 줄');
      }
    }
    // 글꼴을 넣으면 '시스템 글꼴 바뀜' 알림이 늦게 와 다시 그리기를 예약한다. 새 Flutter(3.50)는 그 예약이 남은 채 끝나면 시험을 실패로 본다: 한 프레임 더 돌려 비운다
    await t.pump();
  });

  testWidgets('좁은 화면 큰 글씨에서 구역 머리의 개수는 한 덩이로 다음 줄에 간다', (t) async {
    var wrapped = false;
    // '8'만 들어가고 '권'은 안 들어가는 폭을 지나가게 조금씩 넓혀 본다
    for (var w = 420.0; w < 560; w += 6) {
      await t.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.8)),
          child: Center(child: SizedBox(width: w, child: SectionHead(title: '검색 결과', count: '8권', link: '여러 권 고르기', onLink: () {}))),
        ),
      ));
      final p = t.renderObject<RenderParagraph>(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().startsWith('검색 결과')).first);
      final text = p.text.toPlainText();
      double y(String c) => p.getBoxesForSelection(TextSelection(baseOffset: text.lastIndexOf(c), extentOffset: text.lastIndexOf(c) + 1)).first.top;
      wrapped |= y('8') > y('과') + 20;
      expect((y('8') - y('권')).abs(), lessThan(4), reason: '폭 $w');
    }
    expect(wrapped, isTrue); // 줄이 바뀌는 폭을 실제로 지났는지
  });
}

double _zoom(RenderBox b) => (b.localToGlobal(const Offset(100, 0)) - b.localToGlobal(Offset.zero)).distance / 100;
