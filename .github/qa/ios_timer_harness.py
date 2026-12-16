# 아이폰 시뮬레이터 점검(ios-sim-check.yml, open=timer)에서만 CI 작업 복사본에 덧붙인다. 저장소의 앱 코드는 바꾸지 않는다.
# 시험 서재의 책으로 읽기를 시작해 타이머를 20초씩 차례로 연다: 책 표지(무음) · 비 오는 창가 · 벽난로 · 갈피 남기기 시트.
import sys

p = f'{sys.argv[1]}/lib/main.dart'
s = open(p, encoding='utf-8').read()
for a, b in [
    ("import 'services/iap.dart' show configureIap;\n", """import 'services/iap.dart' show configureIap;
import 'features/bookmark/new_bookmark_screen.dart' show openNewBookmarkSheet;
import 'features/reading/reading_screen.dart' show readingSceneRoute;
import 'features/reading/start_book.dart' show startNewReading;
import 'store/library_model.dart';
import 'store/timer_scene.dart';
"""),
    ("  runApp(const ChaekjangApp());\n", """  runApp(const ChaekjangApp());
  // 앞 화면을 연 뒤 20초 지나 다음 화면(까닭은 ios_store_harness.py)
  var step = Future<void>.delayed(const Duration(seconds: 30));
  void next(String name, void Function(NavigatorState nav) f) => step = step.then((_) {
        // ignore: avoid_print
        print('QA_TIMER $name');
        f(appNavigator.currentState!);
        return Future<void>.delayed(const Duration(seconds: 20));
      });
  late String book;
  void open(NavigatorState nav) {
    nav.popUntil((r) => r.isFirst);
    nav.push(readingSceneRoute());
  }
  next('cover', (n) {
    final lib = LibraryModel.instance.lib;
    book = lib.books.values.firstWhere((b) => lib.editions[b.editionId]?.coverUri != null, orElse: () => lib.books.values.first).id;
    startNewReading(book);
    open(n);
  });
  next('rain', (n) {
    showTimerPage(timerPages[1]);
    open(n);
  });
  next('fire', (n) {
    showTimerPage(timerPages[2]);
    open(n);
  });
  next('sheet', (n) => openNewBookmarkSheet(appNavigator.currentContext!, book: book));
"""),
]:
    assert s.count(a) == 1, (a, s.count(a))
    s = s.replace(a, b)
open(p, 'w', encoding='utf-8').write(s)
print('timer harness ok')
