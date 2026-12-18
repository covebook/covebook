// 홈 화면 '읽는 책' 위젯(2026-12-02): 넘기는 값과, 위젯이 놓여 있을 때 앱이 꺼져 있던 동안의 시간
import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/reading.dart';
import 'package:chaekjang/services/reading_widget.dart';
import 'package:flutter_test/flutter_test.dart';

const t0 = '2026-12-02T00:00:00.000Z';

Edition ed(String id, String title, [List<String> authors = const ['손원평']]) =>
    Edition(id: id, title: title, authors: authors, source: 'manual', coverUri: 'https://image.yes24.com/$id.jpg', createdAt: t0, updatedAt: t0);
MyBook book(String id, String edition, {ReadStatus status = ReadStatus.reading, num? page, String updatedAt = t0}) =>
    MyBook(id: id, editionId: edition, status: status, currentPage: page, createdAt: t0, updatedAt: updatedAt);
Bookmark mark(String id, String bookId, String text, String at, {num? page}) => Bookmark(id: id, myBookId: bookId, text: text, page: page, createdAt: at, updatedAt: at, savedAt: at);
Session session(String id, String bookId, String at) => Session(id: id, myBookId: bookId, startedAt: at, endedAt: at, durationMs: 60000, createdAt: at, updatedAt: at);

void main() {
  group('위젯이 놓여 있으면 앱이 꺼져 있던 동안도 잰다', () {
    final running = Active(id: 'ss_1', startedAt: isoOf(0), accumulatedMs: 0, runningSince: 0, lastBeat: 600000);
    test('위젯 없음: 예전처럼 마지막 확인 시각까지(꺼진 동안은 빼고 묻는다)', () {
      final r = recoverOnLoad(running, 900000);
      expect(r.interrupted, isNotNull);
      expect(r.active!.runningSince, isNull);
    });
    test('위젯 있음: 계속 재는 중, 지난 시간은 실제 시계', () {
      final r = recoverOnLoad(running, 900000, wall: true);
      expect(r.interrupted, isNull);
      expect(r.active!.runningSince, 0);
      expect(elapsedMs(r.active!, 900000), 900000);
    });
    test('위젯에서 시작해 앱이 한 번도 확인하지 않은 독서(확인 시각 = 시작)도 실제 시계', () {
      final fromWidget = Active(id: 'ss_2', myBookId: 'b1', startedAt: isoOf(1000), accumulatedMs: 0, runningSince: 1000, lastBeat: 1000);
      final r = recoverOnLoad(fromWidget, 1000 + 25 * 60000, wall: true);
      expect(elapsedMs(r.active!, 1000 + 25 * 60000), 25 * 60000);
    });
    test('멈춰 둔 독서는 위젯이 있어도 그대로(멈춘 때까지)', () {
      final paused = Active(id: 'ss_3', startedAt: isoOf(0), accumulatedMs: 120000, runningSince: null, lastBeat: 120000);
      final r = recoverOnLoad(paused, 900000, wall: true);
      expect(r.active!.accumulatedMs, 120000);
      expect(r.active!.runningSince, isNull);
    });
  });

  group('위젯에 넘기는 값', () {
    final lib = Library(
      editions: {'e1': ed('e1', '아몬드'), 'e2': ed('e2', '채식주의자', ['한강']), 'e3': ed('e3', '다 읽은 책')},
      books: {
        'b1': book('b1', 'e1', page: 120),
        'b2': book('b2', 'e2', updatedAt: '2026-12-01T00:00:00.000Z'),
        'b3': book('b3', 'e3', status: ReadStatus.read),
      },
      sessions: {'s1': session('s1', 'b1', '2026-12-01T10:00:00.000Z'), 's2': session('s2', 'b2', '2026-11-30T10:00:00.000Z')},
      bookmarks: {
        'm1': mark('m1', 'b1', '비가 그치자 창문을 열었다.', '2026-11-01T00:00:00.000Z', page: 12),
        'm2': mark('m2', 'b1', '  젖은 나무 냄새가 방 안에 번졌다.  ', '2026-11-03T00:00:00.000Z'),
        'm3': mark('m3', 'b1', '', '2026-11-04T00:00:00.000Z'), // 사진만 남긴 갈피는 넘기지 않는다
        'm4': mark('m4', 'b2', '다른 책', '2026-11-05T00:00:00.000Z'),
      },
    );

    test('읽기 탭과 같은 책(최근에 읽은 책), 최근 남긴 문장부터', () {
      final d = readingWidgetData(lib, active: null, listIds: const ['b1', 'b2'], cover: '/x/cover.jpg');
      final b = d['book']! as Map;
      expect((b['id'], b['title'], b['author'], b['page'], b['canStart']), ('b1', '아몬드', '손원평', 120, true));
      expect(d['cover'], '/x/cover.jpg');
      expect([for (final m in d['marks']! as List) (m as Map)['text']], ['젖은 나무 냄새가 방 안에 번졌다.', '비가 그치자 창문을 열었다.']);
      expect(((d['marks']! as List).last as Map)['page'], 12);
      expect(d['timer'], isNull);
    });

    test('재는 중이면 그 책과 시계(시작 시각 · 쌓인 시간)', () {
      final a = Active(id: 'ss_9', myBookId: 'b2', startedAt: isoOf(5000), accumulatedMs: 30000, runningSince: 5000, lastBeat: 5000);
      final d = readingWidgetData(lib, active: a, listIds: const ['b2', 'b1']);
      expect((d['book']! as Map)['id'], 'b2');
      expect(d['timer'], {'id': 'ss_9', 'book': 'b2', 'running': true, 'since': 5000, 'acc': 30000});
    });

    test('완독한 책은 위젯에서 바로 재지 않는다(앱에서 다시 읽기를 묻는다)', () {
      final d = readingWidgetData(lib, active: null, listIds: const ['b3']);
      expect((d['book']! as Map)['canStart'], false);
    });

    test('책 없이 재는 중이면 타이머만, 고를 책이 없으면 빈 안내', () {
      final a = Active(id: 'ss_8', startedAt: isoOf(0), accumulatedMs: 0, runningSince: null, lastBeat: 0);
      final noBook = readingWidgetData(lib, active: a, listIds: const ['b1']);
      expect((noBook['book'], noBook['noBook'], (noBook['timer']! as Map)['running']), (null, true, false));
      final empty = readingWidgetData(Library(), active: null, listIds: const []);
      expect((empty['book'], empty['noBook'], empty['timer']), (null, false, null));
    });

    // Android: 책장 위젯에서 책을 누르면 그 책 읽기 화면(2026-12-03 사용자 '기존 위젯에서 책 클릭하면 그게 뜨는 거야')
    test('책장 위젯: 칸에 있는 책마다 제목 · 지은이 · 쪽 · 표지 · 갈피, 없는 책은 빼고 한 번씩', () {
      final d = shelfReadingData(lib, active: null, ids: const ['b2', 'b1', 'zz', 'b1'], covers: const {'b1': '/files/c1.jpg'});
      final books = d['books']! as Map<String, Object?>;
      expect(books.keys, ['b2', 'b1']);
      final b1 = books['b1']! as Map<String, Object?>;
      expect((b1['title'], b1['author'], b1['page'], b1['cover'], b1['canStart']), ('아몬드', '손원평', 120, '/files/c1.jpg', true));
      expect([for (final m in b1['marks']! as List) (m as Map)['text']], ['젖은 나무 냄새가 방 안에 번졌다.', '비가 그치자 창문을 열었다.']);
      expect((books['b2']! as Map)['cover'], isNull);
      expect(d['timer'], isNull);
    });

    test('책장 위젯: 완독한 책은 앱에서(재는 중인 그 책이면 위젯에서), 진행 중 독서는 하나', () {
      final idle = shelfReadingData(lib, active: null, ids: const ['b3']);
      expect(((idle['books']! as Map)['b3']! as Map)['canStart'], isFalse);
      final a = Active(id: 'ss_9', myBookId: 'b3', startedAt: isoOf(0), accumulatedMs: 5000, runningSince: 1000, lastBeat: 1000);
      final reading = shelfReadingData(lib, active: a, ids: const ['b3', 'b1']);
      expect(((reading['books']! as Map)['b3']! as Map)['canStart'], isTrue);
      expect(reading['timer'], {'id': 'ss_9', 'book': 'b3', 'running': true, 'since': 1000, 'acc': 5000});
      // 재는 동안은 지금 소리와, 스피커를 누를 때마다 도는 차례도(2026-12-18 사용자: 빗소리 → 벽난로 → 꺼짐). 재지 않으면 없다
      const all = [{'id': 'rain', 'name': '빗소리'}, {'id': 'fire', 'name': '벽난로'}];
      final rain = shelfReadingData(lib, active: a, ids: const ['b3'], sound: (now: 'rain'));
      expect((rain['timer']! as Map)['sound'], {'now': 'rain', 'all': all});
      final off = shelfReadingData(lib, active: a, ids: const ['b3'], sound: (now: null));
      expect((off['timer']! as Map)['sound'], {'now': null, 'all': all});
      expect(shelfReadingData(lib, active: null, ids: const ['b3'], sound: (now: null))['timer'], isNull);
    });
  });
}
