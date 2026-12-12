// 읽기 장면 배경 멈추기(2026-12-13 사용자 '타이머에서 배경 터치하면 배경 멈추게'): 장면을 누르면 영상이 멈추고 다시 누르면 움직인다.
// 소리 · 시간은 그대로, 조작부 단추를 누르는 것은 배경 멈추기가 아니다
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/features/reading/reading_screen.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const t1 = '2026-11-16T01:00:00.000Z';

/// 지금 장면(보이는 쪽) 영상이 도는가
bool playing(WidgetTester t) => t.widgetList<SceneVideo>(find.byType(SceneVideo)).any((v) => v.play);

void main() {
  testWidgets('장면을 누르면 배경이 멈추고 다시 누르면 움직인다', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final m = LibraryModel.instance;
    m.lib = Library(
      editions: {'ed1': Edition(id: 'ed1', title: '소년이 온다', authors: const ['한강'], source: 'photo', pageCount: 216, createdAt: t1, updatedAt: t1)},
      books: {'bk1': MyBook(id: 'bk1', editionId: 'ed1', status: ReadStatus.reading, createdAt: t1, updatedAt: t1)},
    );
    m.loaded = true;
    await t.pumpWidget(const MaterialApp(home: ReadingScreen(initialBookId: 'bk1')));
    await t.pump();
    expect(playing(t), isTrue);
    expect(find.bySemanticsLabel('배경 멈추기'), findsOneWidget);

    // 장면 가운데(위 줄 · 아래 조작부가 없는 곳)를 누른다
    await t.tapAt(const Offset(180, 400));
    await t.pump();
    expect(playing(t), isFalse);
    expect(find.bySemanticsLabel('배경 다시 움직이기'), findsOneWidget);

    await t.tapAt(const Offset(180, 400));
    await t.pump();
    expect(playing(t), isTrue);

    // 아래 시간(조작부 열기)을 눌러도 배경은 그대로, 펼친 조작부 위 장면을 누르면 멈춘다
    await t.tap(find.bySemanticsLabel(RegExp('^조작부 열기')));
    await t.pump();
    expect(playing(t), isTrue);
    expect(find.bySemanticsLabel('조작부 접기'), findsOneWidget);
    await t.tapAt(const Offset(180, 300));
    await t.pump();
    expect(playing(t), isFalse);
  });
}
