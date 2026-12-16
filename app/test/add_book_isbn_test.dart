// 직접 등록: 덜 적은 ISBN은 저장하지 않고, 접힌 '추가 정보'를 펼쳐 칸과 까닭을 보인다(2026-12-17 QA: 책 정보 수정만 막고 직접 등록은 그대로 저장했다)
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/features/book/add_book_screen.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/db/library_write.dart' show applyLocalChanges;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'all_books_select_toast_test.dart' show fakeDb;

void main() {
  testWidgets('덜 적은 ISBN으로는 추가하지 않고 칸을 보인다', (t) async {
    fakeDb();
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.625;
    addTearDown(t.view.reset);
    final m = LibraryModel.instance..useForTest(Library());
    m.writeChanges = (_) async {};
    addTearDown(() => m.writeChanges = applyLocalChanges);
    await t.pumpWidget(const MaterialApp(home: AddBookScreen(title: '느린 계절')));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('추가 정보'));
    await t.tap(find.text('추가 정보'));
    await t.pumpAndSettle();
    final isbn = find.descendant(of: find.byWidgetPredicate((w) => w.runtimeType.toString() == 'Field' && (w as dynamic).label == 'ISBN'), matching: find.byType(EditableText));
    await t.enterText(isbn, '97889364');
    await t.pumpAndSettle();
    expect(find.text('ISBN을 확인해 주세요(10자리 또는 13자리)'), findsNothing, reason: '적는 동안은 조용하다');
    await t.ensureVisible(find.text('추가 정보'));
    await t.tap(find.text('추가 정보')); // 접어 둔 채 추가
    await t.pumpAndSettle();
    await t.tap(find.text('추천 장정으로 추가'));
    await t.pumpAndSettle();
    expect(find.text('ISBN을 확인해 주세요(10자리 또는 13자리)'), findsOneWidget);
    expect(m.lib.books, isEmpty);
    expect(t.takeException(), isNull);
  });
}
