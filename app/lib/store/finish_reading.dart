// 독서 끝내고 저장하기(지금 앱 store/finish-reading.ts): 기록이 디스크에 저장되기 전에는 복구용 초안을 지우지 않는다. 다시 해도 같은 세션 id
library;

import 'dart:async';

import '../domain/library.dart' show clipText, readingMemoMax, today;
import '../services/ambient.dart';
import '../domain/reading.dart';
import 'library_model.dart';
import 'reading_store.dart';
import 'settings_store.dart';
import 'timer_scene.dart';

/// startPage: 이번 독서를 시작한 쪽, pagesRead: 도달한 쪽. 둘 다 있을 때만 화면이 분량을 센다
Future<void> saveFinishedReading(FinishDraft draft, {num? startPage, num? pagesRead, String? memo}) async {
  if (draft.myBookId == null) _markNoBookDay(today(DateTime.parse(draft.startedAt)));
  await LibraryModel.instance.addSession(SessionInput(
    id: draft.id,
    myBookId: draft.myBookId,
    startedAt: draft.startedAt,
    endedAt: draft.endedAt,
    durationMs: draft.durationMs,
    startPage: startPage,
    pagesRead: pagesRead,
    memo: memo,
  ));
  await ReadingStore.instance.clearPending();
}

/// 쪽 칸 글자를 쪽 수로(숫자만 남겨 0보다 클 때만). 독서 끝 화면과 묻지 않고 저장하는 길이 같은 규칙을 쓴다
int? pageOf(String? v) {
  final n = int.tryParse((v ?? '').replaceAll(RegExp(r'[^\d]'), ''));
  return v != null && v.trim().isNotEmpty && n != null && n > 0 ? n : null;
}

/// 1분이 안 되는 독서는 기록으로 남기지 않는다(2026-12-17: 잘못 누른 몇 초가 달력의 '읽은 날'과 기록 목록에 남았다. 멈춰 둔 독서 · 책 바꾸기는 전부터 1분이 기준이었다).
/// 그동안 갈피를 남겼으면 짧아도 남긴다
bool _tooShort(FinishDraft d) => d.durationMs < staleMinMs && !LibraryModel.instance.lib.bookmarks.values.any((m) => m.sessionId == d.id);

/// 기록하지 않은 짧은 독서를 그래도 남긴다(토스트 '기록하기')
Future<void> keepShortReading(FinishDraft d) => LibraryModel.instance.addSession(SessionInput(id: d.id, myBookId: d.myBookId, startedAt: d.startedAt, endedAt: d.endedAt, durationMs: d.durationMs));

/// 적어 둔 그대로 저장(묻지 않고 거기까지 기록, 2026-11-26 사용자 '화면 나가면 그냥 거기까지 기록하고 (팝업이나 그렇게 떠서 하는 거면 그냥 기록하고)').
/// 칸 글자를 넘기지 않으면 초안에 남은 것(쪽 · 메모, 시작 쪽은 그 책의 지금 쪽)을 쓴다. 독서 끝 화면이 저장 단추에서 막는 쪽
/// (전체 쪽수보다 큼 · 시작 쪽보다 앞)은 빼고 시간과 메모는 남긴다. 저장하면 true.
/// 1분이 안 되고 적은 것도 없으면 기록하지 않는다(false. 부른 쪽이 '1분이 안 돼 기록하지 않았어요'를 알리고 '기록하기'를 준다)
Future<bool> saveDraftAsIs(FinishDraft draft, {String? startPage, String? pages, String? memo}) {
  final job = _saveDraftAsIs(draft, startPage: startPage, pages: pages, memo: memo);
  final wait = job.then<void>((_) {}, onError: (Object _) {});
  _saving = wait;
  return job.whenComplete(() {
    if (identical(_saving, wait)) _saving = null;
  });
}

/// 지금 기록하는 중인 독서가 있으면 끝날 때까지 기다린다(실패해도 끝난다: 그 기록은 초안으로 남는다).
/// 2026-12-17 QA 민혁: 정지 바로 뒤에 다시 읽기를 누르면, 저장이 끝나기 전이라 초안이 남은 것으로 보고 '끝낸 독서가 없어요' 화면을 열었다
Future<void> draftSettled() => _saving ?? Future.value();
Future<void>? _saving;

Future<bool> _saveDraftAsIs(FinishDraft draft, {String? startPage, String? pages, String? memo}) async {
  final model = LibraryModel.instance;
  await model.load();
  final n = draft.notes;
  final typed = pageOf(pages ?? n?.pages) != null || (memo ?? n?.memo ?? '').trim().isNotEmpty;
  if (draft.durationMs < 1000 || (!typed && _tooShort(draft))) {
    await ReadingStore.instance.clearPending();
    return false;
  }
  final book = draft.myBookId == null ? null : model.lib.books[draft.myBookId];
  final total = book == null ? null : model.lib.editions[book.editionId]?.pageCount;
  final max = total != null && total > 0 ? total : null;
  var sp = book == null ? null : pageOf(startPage ?? n?.startPage ?? draft.startPage?.toString());
  var ep = book == null ? null : pageOf(pages ?? n?.pages);
  if (sp != null && max != null && sp > max) sp = null;
  if (ep != null && ((max != null && ep > max) || (sp != null && ep < sp))) ep = null;
  final m = clipText((memo ?? n?.memo ?? '').trim(), readingMemoMax); // 화면을 나가며 저장할 때도 한도 안으로(서버 한도를 넘으면 동기화가 멈춘다)
  await saveFinishedReading(draft, startPage: sp, pagesRead: ep, memo: m.isEmpty ? null : m);
  return true;
}

/// 앱을 다시 켰을 때 남아 있던 독서를 묻지 않고 거기까지 기록한다(2026-11-26 사용자 '멈춰 둔 독서가 있어요 이런 거 그냥 기록해').
/// 전에는 창 셋이 물었다: 저장하지 않은 독서 기록이 있어요 · 멈춰 둔 독서가 있어요 · 지난 독서가 중간에 멈췄어요.
/// - 끝내고 저장하지 않은 초안: 적어 둔 쪽 · 메모 그대로
/// - 멈춰 둔 독서(켤 때 일시정지였던 것, 1분 미만은 ReadingStore.load가 지운다): 멈춘 때까지
/// - 앱이 꺼져 멈춘 독서: 마지막으로 확인된 때까지(1분 미만 꺼졌던 것은 읽던 중이라 그 시간도 넣는다, askGapMs)
/// 저장한 기록을 돌려준다. 저장하지 못하면 예외(그 기록은 저장 전 초안으로 읽기 탭에 남고 다음에 켤 때 다시 저장한다)
Future<List<FinishDraft>> settleLeftoverReading() async {
  final rs = ReadingStore.instance;
  final saved = <FinishDraft>[];
  final p = rs.pending;
  if (p != null && rs.pendingRestored) {
    rs.ackPendingRestored();
    if (await saveDraftAsIs(p)) saved.add(p);
  }
  // 초안이 남아 있으면(지금 독서 끝 화면에서 적는 중 등) 진행 중 독서를 끝내지 않는다: 끝내면 그 초안을 덮는다
  if (rs.pending != null || rs.active == null) return saved;
  final it = rs.interrupted;
  FinishDraft? d;
  if (it != null) {
    d = rs.finishInterrupted(includeGap: it.gapMs < askGapMs);
  } else if (rs.stale) {
    rs.clearStale();
    d = rs.finish(rs.active!.lastBeat);
  }
  if (d != null && await saveDraftAsIs(d)) saved.add(d);
  return saved;
}

/// 독서 일시정지: 타이머와 함께 소리도 멈춘다. 고른 배경은 그대로라 이어 읽으면 소리도 다시 난다
/// (2026-11-21 사용자 '타이머 멈출 때 소리도 같이 멈추게'). 일시정지 단추(장면 · 작은 타이머)가 모두 이것을 쓴다
void pauseReading([num? at]) {
  ReadingStore.instance.pause(at);
  Ambient.instance.hold();
}

/// 이어 읽을 때 켜 둔 소리도 다시(소리를 꺼 둔 사람은 그대로 조용하다)
void _resumeSound() => unawaited(resumeTimerSound().catchError((Object _) {}));

/// 멈춰 둔 독서를 이어 읽기. 시작한 날이 오늘이 아니면 지난 몫은 그날(멈춘 때 끝난) 기록으로 저장하고 같은 책으로 오늘 새로 시작한다
/// (2026-11-19 타이머 점검 B1: 어제 멈춘 독서를 오늘 이어 읽으면 오늘 읽은 시간까지 어제 기록이 되고 읽기 탭은 00:00이었다).
/// 이어 읽기 단추(장면 · 작은 타이머 · 읽기 시작 · 멈춰 둔 독서 창)가 모두 이것을 쓴다.
/// 지난 몫을 저장하지 못하면 그 예외를 돌려준다(부른 화면이 알린다: 실패는 조용히 끝나지 않는다, docs/design/DESIGN.md 11장). 아니면 null
/// [at]: 누른 때(아이폰 위젯). 없으면 지금
Future<Object?> resumeReading([num? at]) async {
  final rs = ReadingStore.instance;
  final a = rs.active;
  if (a == null || a.runningSince != null) return null;
  final day = at == null ? today() : today(DateTime.fromMillisecondsSinceEpoch(at.toInt()));
  if (today(DateTime.parse(a.startedAt)) == day) {
    rs.resume(at);
    _resumeSound();
    return null;
  }
  final draft = rs.finish(a.lastBeat);
  try {
    if (draft != null && draft.durationMs >= 1000) {
      await saveFinishedReading(draft, startPage: draft.startPage);
    } else {
      await rs.clearPending();
    }
  } catch (e) {
    // 저장하지 못하면 지난 몫은 저장 전 초안으로 남는다(다음 '읽기 시작'이 독서 끝 화면으로 간다). 새로 시작하지 않는다
    return e;
  }
  final page = a.myBookId == null ? null : LibraryModel.instance.lib.books[a.myBookId]?.currentPage;
  rs.start(a.myBookId, page, at);
  // 보던 배경 · 소리도 새 기록으로(2026-12-17 QA: 날짜가 바뀐 뒤 이어 읽으면 켜 둔 빗소리가 꺼졌다)
  carryTimerScene(a.id);
  _resumeSound();
  return null;
}

/// 홈 화면 위젯의 시작 · 멈춤 · 이어 하기. 앱 안 단추와 같은 길이다(2026-12-17 QA: 위젯만 타이머를 바로 고쳐, 멈춰도 빗소리가 계속 나고
/// 어제 멈춘 독서를 오늘 이으면 오늘 읽은 시간까지 어제 기록이 됐다).
/// [at]: 누른 때, [run]: 누른 뒤 위젯에 보인 상태(아이폰은 앱이 나중에 따라 하므로, 그사이 이미 그 상태가 됐으면 건너뛴다)
Future<void> widgetToggle({String? book, num? page, num? at, bool? run}) async {
  final rs = ReadingStore.instance;
  if (run != null && rs.running == run) return;
  if (rs.active == null) {
    // 끝내고 저장하지 않은 기록이 있으면 그것부터 적어 둔 대로 저장한다(새 독서를 끝낼 때 그 기록을 덮는다)
    final p = rs.pending;
    if (p != null) {
      try {
        await saveDraftAsIs(p);
      } catch (_) {
        return;
      }
    }
    return rs.start(book, page, at);
  }
  if (rs.running) return pauseReading(at);
  await resumeReading(at);
}

/// 다른 책 읽기: 지금까지의 독서를 그 책(또는 책 없음)의 기록으로 저장하고, 새 책으로 타이머를 새로 시작한다
Future<String?> saveAndStartOther(String? nextBookId) async {
  final rs = ReadingStore.instance;
  final draft = rs.finish();
  if (draft == null) return null;
  if (draft.durationMs >= 1000) {
    await saveFinishedReading(draft, startPage: draft.startPage);
  } else {
    await rs.clearPending();
  }
  final page = nextBookId == null ? null : LibraryModel.instance.lib.books[nextBookId]?.currentPage;
  rs.start(nextBookId, page);
  carryTimerScene(draft.id);
  _resumeSound(); // 멈춰 둔 채 책을 바꾸면 시계만 가고 켜 둔 소리는 멈춘 채였다
  return draft.id;
}

/// 직접 추가한 독서 기록 저장(2026-11-23 사용자: 타이머를 켜지 않고 읽은 사람도 기록을 쉽게): 타이머 저장과 같은 길
/// (addSession: 책이 있으면 회차를 확보하고 읽기 전 → 읽는 중, 도달한 쪽은 현재 쪽을 앞으로만). 책 없이 오늘 읽은 기록이면
/// 타이머처럼 읽기 탭에 '책 없이 읽기' 줄을 띄운다(지난 날 기록은 오늘 줄과 상관없어 남기지 않는다). 새 기록 id를 돌려준다
Future<String> saveManualReading(SessionInput input) async {
  final day = today(DateTime.parse(input.startedAt));
  if (input.myBookId == null && day == today()) _markNoBookDay(day);
  return LibraryModel.instance.addSession(input);
}

/// 책 없이 읽어 저장한 날(설정 noBookDay)을 남긴다. 읽기 탭은 그날만 오늘 책 없는 시간으로 '책 없이 읽기' 줄을 띄운다:
/// 책을 지워 책 연결이 빈 독서 시간만으로는 줄이 생기지 않게(2026-11-16 QA 현우 F4)
void _markNoBookDay(String day) {
  final s = SettingsStore.instance;
  if (s.loaded && s.noBookDay == day) return;
  s.load().then((_) {
    if (s.noBookDay != day) s.set({'noBookDay': day});
  });
}
