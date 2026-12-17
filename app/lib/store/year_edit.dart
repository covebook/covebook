// 지난해 책장 고치기(1월 1일 ~ 7일, 2026-12-17 사용자 '1월 1일에 알림해서 1월 7일까지 수정 가능하게'):
// 지금 책장과 같은 편집 규칙(PlacementStore)을 그해 책장에 건다. 저장은 그해 책장에만 하고 지금 책장은 그대로다.
// 그해 책장에 없는 지금 서재의 책도 함께 읽어, 빠뜨린 책을 꽂을 수 있게 한다(꽂은 책만 그해 책장에 들어간다, domain relayBookcase)
library;

import '../domain/layout_engine.dart';
import '../domain/shelf_scene.dart' show resolveLeans;
import 'bookcase_store.dart';
import 'library_store.dart';
import 'placement_store.dart';

PlacementStore yearPlacement(int year) => PlacementStore.of(
      read: () async {
        final kept = await loadYearShelf(BookcaseStore.instance.of(year)!);
        final had = {for (final b in kept.books) b.id};
        final books = [...kept.books, for (final b in (await loadLibrary()).books) if (!had.contains(b.id)) b];
        final map = {for (final b in books) b.id: b};
        var layout = kept.layout;
        // 남긴 뒤 책 크기를 바꿔 칸이 넘치면 지금 크기에 맞춘다(안 맞으면 그 뒤 편집이 모두 거절된다). 고치기 전에는 저장하지 않는다
        if (checkSpace(layout, map) != null) layout = resolveLeans(fitToShelf(layout, map).layout, map);
        return Library(books, layout);
      },
      writeLayout: (_, next) => BookcaseStore.instance.saveYear(year, next),
    );
