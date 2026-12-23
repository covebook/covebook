# 아이폰 시뮬레이터 점검(ios-sim-check.yml, open=read)에서만 CI 작업 복사본에 덧붙인다. 저장소의 앱 코드는 바꾸지 않는다.
# 시험 서재의 책 여덟 권을 '읽을 책'으로 바꿔 읽기 탭을 20초씩 차례로 본다(2026-12-23 저절로 오르는 목록):
# 책 여러 권 · '더 보기'를 편 것 · 맨 아래 · 재는 중 · 첫 책 한 권(온보딩 직후) · 책이 없을 때.
import sys

p = f'{sys.argv[1]}/lib/main.dart'
s = open(p, encoding='utf-8').read()
for a, b in [
    ("import 'services/iap.dart' show configureIap;\n", """import 'services/iap.dart' show configureIap;
import 'app/app_nav.dart' show AppNav, AppTab;
import 'domain/library.dart';
import 'features/reading/read_list.dart' show ReadList;
import 'store/library_model.dart';
import 'store/reading_store.dart';
import 'ui/kit.dart' show TextLink;
"""),
    ("  runApp(const ChaekjangApp());\n", """  runApp(const ChaekjangApp());
  // 앞 화면을 연 뒤 20초 지나 다음 화면(까닭은 ios_store_harness.py)
  var step = Future<void>.delayed(const Duration(seconds: 30));
  void next(String name, void Function() f) => step = step.then((_) {
        // ignore: avoid_print
        print('QA_READ $name');
        f();
        return Future<void>.delayed(const Duration(seconds: 20));
      });
  // 읽기 탭 안의 부품을 찾는다
  void inTab(void Function(Element e) f) {
    void walk(Element e, bool inside) {
      final now = inside || e.widget is ReadList;
      if (now) f(e);
      e.visitChildren((c) => walk(c, now));
    }
    WidgetsBinding.instance.rootElement!.visitChildren((c) => walk(c, false));
  }
  // 서재를 바꿔 끼우고 다른 탭에 갔다 온다(읽기 탭이 다시 그려진다)
  void show(Library l) {
    // ignore: invalid_use_of_visible_for_testing_member
    LibraryModel.instance.useForTest(l);
    AppNav.instance.goTab(AppTab.books);
    Future<void>.delayed(const Duration(seconds: 2), () => AppNav.instance.goTab(AppTab.read));
  }
  late Library full;
  next('many', () {
    final lib = LibraryModel.instance.lib;
    final seen = {for (final x in lib.sessions.values) x.myBookId};
    var n = 0;
    full = lib.copy(books: {
      for (final b in lib.books.values) b.id: !seen.contains(b.id) && n++ < 8 ? b.copyWith(status: ReadStatus.want, updatedAt: b.updatedAt) : b,
    });
    show(full);
  });
  next('more', () => inTab((e) {
        final w = e.widget;
        if (w is TextLink && w.label == '더 보기') w.onPress();
      }));
  next('bottom', () => inTab((e) {
        if (e is StatefulElement && e.state is ScrollableState) {
          final pos = (e.state as ScrollableState).position;
          if (pos.axis == Axis.vertical) pos.jumpTo(pos.maxScrollExtent);
        }
      }));
  next('timing', () {
    ReadingStore.instance.start(full.books.values.firstWhere((b) => b.status == ReadStatus.want).id, null);
    show(full);
  });
  next('first', () {
    ReadingStore.instance.discardActive();
    final b = full.books.values.firstWhere((b) => b.status == ReadStatus.want && full.editions[b.editionId]?.coverUri != null, orElse: () => full.books.values.first);
    show(Library(editions: {b.editionId: full.editions[b.editionId]!}, books: {b.id: b}));
  });
  next('empty', () => show(Library()));
"""),
]:
    assert s.count(a) == 1, (a, s.count(a))
    s = s.replace(a, b)
open(p, 'w', encoding='utf-8').write(s)
print('read harness ok')
