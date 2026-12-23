// 읽기 탭(지금 앱 features/reading/ReadList.tsx): 맨 위 가운데 '‹ 11월 26일 목요일 ›'(전날 · 다음 날 기록 보기)와 그날 읽은 시간,
// 오늘이면 '최근 읽던 책' 큰 카드(표지 · 오늘 시간 · 이어서 읽기)와 '내 읽기 목록'(책마다 한 줄: 표지 · 제목 · 저자 · 오늘 읽은 시간이나 '읽기', 맨 아래 '+ 책 추가'),
// 다른 날이면 그날 독서 기록 줄(통계 캘린더 그날 기록과 같은 줄). 줄을 누르면 그 책으로 타이머가 시작되고 분위기 장면으로 넘어간다.
// 줄을 길게 누르면 메뉴(책 정보 · 독서 기록 · 목록에서 빼기). 장면에서 뒤로 나오면 이 목록이다(타이머는 계속 돈다).
// 다른 책을 재는 중에 다른 책을 누르면 묻는다(앞 책 시간이 설명 없이 새 책으로 옮겨 가지 않게).
// 읽는 중인 책과 읽을 책은 저절로 목록에 오른다(2026-12-23 사용자 '추가한 책들 다 정리해놓을까 사용자가 추가 안 눌러도', 전에는 골라서 더했다).
// 아직 읽은 기록이 없으면 방금 넣은 책이 큰 카드다(같은 말 '온보딩 때 책 추가하면 바로 맨 위에 크게'). 읽을 책은 다섯 권까지 보이고 '더 보기'로 편다.
// 아래 '+ 책 추가'는 내 책에 새 책을 넣는다. '책 없이 읽기'는 뺐다(같은 날 '책없이 읽음 항목 없애고'): 재고 있던 것만 끝낼 때까지 큰 카드로 남는다
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../../domain/library.dart';
import '../../domain/reading.dart';
import '../../store/library_model.dart';
import '../../store/reading_store.dart';
import '../../store/mini_timer_store.dart' show MiniTimerPlace;
import '../../store/settings_store.dart';
import '../../ui/feedback.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../../app/app_nav.dart';
import '../book/add_book_screen.dart' show openAddBook;
import '../book/book_screen.dart';
import '../stats/chart_data.dart' show dayTitle;
import '../stats/session_edit_screen.dart' show openSessionEdit;
import '../stats/session_edit_screen.dart' show openSessionAdd;
import '../stats/stats_screen.dart';
import '../stats/stats_widgets.dart';
import 'finish_screen.dart';
import 'reading_screen.dart';
import 'start_book.dart';

/// 오늘 읽은 시간: 저장한 기록 + 지금 재는 시간(시작한 날이 오늘일 때만)
class _Today {
  _Today(this.saved, this.active, this.activeMs);
  final TodayRead saved;
  final Active? active;
  final num activeMs;

  bool get noBookActive => active != null && active!.myBookId == null;
  num get total => saved.total + activeMs;

  /// 책 하나(null은 책 없이 읽기)의 오늘 시간
  num of(String? id) => id != null ? (saved.byBook[id] ?? 0) + (active?.myBookId == id ? activeMs : 0) : saved.noBook + (noBookActive ? activeMs : 0);
}

/// 접었을 때 보이는 읽을 책 수
const _waitingShown = 5;

class ReadList extends StatefulWidget {
  const ReadList({super.key});

  @override
  State<ReadList> createState() => _ReadListState();
}

class _ReadListState extends State<ReadList> {
  final _lib = LibraryModel.instance;
  final _reading = ReadingStore.instance;
  final _settings = SettingsStore.instance;
  String? _focusId;

  /// 읽을 책을 다 폈다('더 보기'). 다른 탭에 갔다 오면 다시 접는다
  bool _allWaiting = false;

  /// 보고 있는 날(null은 오늘): 머리 ‹ › 로 전날 · 다음 날 기록을 본다(2026-11-26 사용자 '중앙에 좀 더 큰 글씨로 두고 <> 둬서 전날이나 후 기록 볼 수 있게')
  String? _day;

  /// 앱으로 돌아왔을 때 날이 바뀌었으면 새 오늘을 보인다(2026-12-17 QA: 켜 둔 채 자정을 넘기면 어제가 '오늘'로 남았다. 통계 탭과 같게)
  late final AppLifecycleListener _resume;

  @override
  void initState() {
    super.initState();
    for (final n in [_lib, _reading, _settings]) {
      n.addListener(_changed);
    }
    _resume = AppLifecycleListener(onResume: _changed);
    AppNav.instance.addListener(_navHandoff);
    MiniTimerPlace.instance.addListener(_tabChanged);
    _lib.load().then((_) => _navHandoff());
    _reading.load().catchError((_) {});
    _settings.load();
  }

  @override
  void dispose() {
    for (final n in [_lib, _reading, _settings]) {
      n.removeListener(_changed);
    }
    AppNav.instance.removeListener(_navHandoff);
    MiniTimerPlace.instance.removeListener(_tabChanged);
    _resume.dispose();
    super.dispose();
  }

  /// 다른 탭에 갔다 오면 다시 오늘(다른 날을 보던 채로 돌아오면 읽기 목록이 없어 헷갈린다, 2026-11-26 에뮬 확인)
  String _lastTab = '/read';
  void _tabChanged() {
    final tab = MiniTimerPlace.instance.tab;
    if (tab == _lastTab) return;
    _lastTab = tab;
    if (!mounted) return;
    // 돌아올 때는 그사이 날이 바뀌었을 수 있어 다시 그린다
    if (tab == '/read' || _day != null || _allWaiting) {
      setState(() {
        _day = null;
        _allWaiting = false;
      });
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  // 다른 화면이 '읽기'로 넘겨준 책(책 정보의 읽기 시작·이어서 읽기): 목록 맨 앞에 둔다(시작은 줄을 눌러서).
  // 다 읽은 책 · 멈춘 책은 저절로 오르지 않아 추가해 둔다
  void _navHandoff() {
    final id = AppNav.instance.readBook;
    if (id == null || !_lib.loaded) return;
    AppNav.instance.readBook = null;
    final b = _lib.lib.books[id];
    if (b == null || !mounted) return;
    setState(() => _focusId = id);
    if (b.status == ReadStatus.read || b.status == ReadStatus.paused) _addToList(id);
    if (!AppNav.instance.readBegin) return;
    AppNav.instance.readBegin = false;
    _reading.load().catchError((_) {}).whenComplete(() {
      if (mounted) _begin(id);
    });
  }

  void _addToList(String id) {
    final cur = _settings.readList;
    if (!cur.contains(id)) _settings.set({'readList': [...cur, id]});
  }

  void _openScene() => openReadingScene(context);

  // 그 책으로 읽기: 시작 규칙은 책 정보의 '읽기 시작'과 하나(start_book beginReading)
  void _begin(String? id) => beginReading(context, id, show: ({required bool finish}) => finish ? openFinish(context, root: true) : _openScene());

  // 줄을 누르면: 재는 책은 장면으로 돌아가고, 아니면 그 책으로 읽기
  void _tapRow(String? id) => _reading.active != null && _reading.active!.myBookId == id ? _openScene() : _begin(id);

  // 길게 누르기 메뉴: 메뉴 시트 줄에는 꺾쇠를 두지 않는다(2026-11-19 공통 규칙). 열리는 화면 이름과 같게 '독서 기록'
  void _menu(String id, String title, bool removable) => showSheet<void>(
        context,
        title: title,
        builder: (ctx) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ListItem(label: '책 정보', onPress: () {
            Navigator.pop(ctx);
            openBook(context, id);
          }),
          ListItem(label: '독서 기록', onPress: () {
            Navigator.pop(ctx);
            Navigator.of(context).push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/stats/book'), builder: (_) => StatsScreen(tab: false, initialBook: id)));
          }),
          // 줄이 목록에서 사라지는 일이라 토스트로 알린다(DESIGN 14장). 되돌리는 기능은 따로 없다
          if (removable)
            ListItem(label: '목록에서 빼기', onPress: () {
              Navigator.pop(ctx);
              _settings.set({'readList': _settings.readList.where((x) => x != id).toList()});
              if (_focusId == id) setState(() => _focusId = null);
              showToast(context, '읽기 목록에서 뺐어요.');
            }),
        ]),
      );

  /// 목록에서 빼기: 추가해 둔 다 읽은 책 · 멈춘 책만(읽는 중 · 읽을 책 · 오늘 읽은 책 · 재는 책은 그 까닭으로 목록에 있어 빼도 남는다)
  bool _removable(Library lib, _Today t, String id) {
    final st = lib.books[id]?.status;
    return _settings.readList.contains(id) && (st == ReadStatus.read || st == ReadStatus.paused) && !t.saved.byBook.containsKey(id) && t.active?.myBookId != id;
  }

  String _titleOf(Library lib, String? id) => id != null ? bookTitle(lib, id) ?? '' : NoBookCover.name;

  void _moreOf(Library lib, _Today t, String id) => _menu(id, _titleOf(lib, id), _removable(lib, t, id));

  /// 재는 중이면 '00:45'(장면·작은 타이머와 같은 시계, 1분이 넘으면 'N분'), 아니면 오늘 읽은 시간
  String _timeText(num ms, bool live) => live && ms < 60000 ? clock(ms) : formatDuration(ms);

  /// 내 읽기 목록 한 줄: 앱 공통 책 줄(BookRow 작게 40, 2026-11-19 공통 규칙). 오른쪽은 오늘 읽었으면 그 시간, 아니면 ▶ 읽기
  Widget _row(Library lib, _Today t, String id) {
    final active = t.active;
    final isActive = active != null && active.myBookId == id;
    final playing = isActive && _reading.running;
    final title = _titleOf(lib, id), author = bookAuthor(lib, id);
    // 재는 책은 적어도 지금 잰 시간(자정을 넘겨 재는 중이면 오늘 몫이 0이라 00:00에 멈춰 보였다, 점검 B2)
    final ms = isActive ? math.max(t.of(id), _reading.elapsed) : t.of(id);
    // 화면 읽기 이름과 '더 보기' 동작은 줄 하나에(BookRow 안 이름은 뺀다)
    return Semantics(
      key: ValueKey(id),
      container: true,
      button: true,
      label: '$title${author.isNotEmpty ? ', $author' : ''}${ms > 0 ? ', 오늘 ${formatDuration(ms)}' : ''}${isActive ? (playing ? ', 읽는 중' : ', 일시정지') : ', 읽기'}',
      customSemanticsActions: {
        CustomSemanticsAction(label: '$title 더 보기'): () => _moreOf(lib, t, id),
      },
      excludeSemantics: true,
      onTap: () => _tapRow(id),
      child: GestureDetector(
        onLongPress: () => _moreOf(lib, t, id),
        child: BookRow(
          // 위아래 4(2026-11-18 사용자 시안 '촘촘하게')
          dense: true,
          cover: LinkedCover(lib: lib, id: id, width: BookRow.coverWidth(BookRowSize.small)),
          title: title,
          meta: author,
          onPress: () => _tapRow(id),
          trailing: ms > 0 || isActive
              ? Text(_timeText(ms, isActive), style: AppType.rowStrong.tnum)
              // 회색(위 +와 같은 색, 2026-11-19 사용자 '읽기 회색으로 하는 게 낫지 않나'): 줄마다 책 제목이 먼저 보인다.
              // 글자 앞 ▶는 두지 않는다(DESIGN 5장 '단추 글자 앞 기호 없음', 2026-11-20 사용자 '삼각형 없애고')
              : Text('읽기', style: AppType.rowStrong.copyWith(color: AppColors.inkSoft)),
        ),
      ),
    );
  }

  /// 맨 위 가운데 날 넘기기 '‹ 11월 26일 목요일 ›': 통계 달 넘기기와 같은 모양(글자 heading, 양옆 아이콘 단추. 2026-11-26 사용자
  /// '11월 26일 목요일 저렇게 있는 거 좀 애매하지 않나 차라리 중앙에 좀 더 큰 글씨로 두고 <> 이거 둬서 전날이나 후 기록 볼 수 있는 게 나은듯').
  /// 다음 날은 오늘까지. 날짜 글자는 앱 공통 날짜 머리 함수(DESIGN 4장 dayTitle)
  Widget _dayBar(String date, String todayDay) => Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        IconBtn(label: '이전 날', onPress: () => _shiftDay(date, -1), child: const LucideIcon('ChevronLeft', color: AppColors.icon)),
        // 좁은 화면 · 큰 글씨에서도 한 줄(넘치면 글자만 줄인다)
        Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: Semantics(header: true, child: Text(dayTitle(date), maxLines: 1, style: AppType.heading.tnum)))),
        IconBtn(label: '다음 날', disabled: date == todayDay, onPress: () => _shiftDay(date, 1), child: const LucideIcon('ChevronRight', color: AppColors.icon)),
      ]);

  void _shiftDay(String date, int dir) {
    final p = date.split('-').map(int.parse).toList();
    final next = today(DateTime(p[0], p[1], p[2] + dir));
    final now = today();
    if (next.compareTo(now) > 0) return;
    setState(() => _day = next == now ? null : next);
  }

  /// 날 넘기기 아래 한 줄: 왼쪽 '오늘 N'(2026-11-27 사용자 '오늘 읽은 시간 말고 그냥 오늘', 다른 날은 '읽은 시간 N'), 오른쪽 '시간 추가'(그 날짜로 독서 기록 추가, 타이머 없이 읽은 시간).
  /// 2026-11-25 사용자 시안 '수동 시간 추가는 오른쪽에'. '시간 추가'는 회색 글자 단추(누르는 높이 48)
  Widget _totalLine(String date, bool isToday, num total, Active? active) {
    final name = isToday ? '오늘' : '읽은 시간';
    final label = '$name ${formatDuration(total)}${isToday && active != null ? (_reading.running ? ', 읽는 중' : ', 일시정지') : ''}';
    final ink = AppType.sub.copyWith(color: AppColors.ink);
    return Row(children: [
      Expanded(
        child: Semantics(
          label: label,
          excludeSemantics: true,
          child: Text.rich(TextSpan(text: '$name ', style: ink, children: [TextSpan(text: formatDuration(total), style: AppType.rowStrong.tnum)])),
        ),
      ),
      const SizedBox(width: Space.m),
      TextLink(label: '시간 추가', soft: true, end: true, onPress: () => openSessionAdd(context, day: date)),
    ]);
  }

  /// 다른 날의 독서 기록 줄(통계 캘린더 그날 기록과 같은 줄, 누르면 기록 수정). 기록이 없으면 한 줄 안내
  List<Widget> _dayRecords(Library lib, String date) {
    final list = [for (final s in lib.sessions.values) if (sessionDay(s) == date) s]..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    return [
      const SizedBox(height: Space.l),
      if (list.isEmpty) const EmptyLine('이날은 독서 기록이 없어요'),
      for (final s in list) SessionRow(lib: lib, session: s, onPress: () => openSessionEdit(context, s.id)),
    ];
  }

  /// 최근 읽던 책 큰 카드(표지 92 · 제목 · 오늘 시간 · 이어서 읽기, 위에 이름 글자 없음): 사용자 시안의 큰 카드라 책 줄(BookRow)로 바꾸지 않는다
  List<Widget> _featured(Library lib, _Today t, String? featured) {
    final active = t.active;
    final running = _reading.running;
    final fActive = active != null && active.myBookId == featured;
    final fMs = active != null && active.myBookId == featured ? math.max(t.of(featured), _reading.elapsed) : t.of(featured);
    final fRead = featured != null && lib.sessions.values.any((x) => x.myBookId == featured);
    // 완독한 책은 '다시 읽기'(책 정보 아래 단추와 같은 말. 완독으로 바꾼 책이 '이어서 읽기'로 보였다, 2026-11-20 QA)
    final fDone = featured != null && lib.books[featured]?.status == ReadStatus.read;
    final fLabel = fActive ? (running ? '읽기 화면으로' : '이어서 읽기') : (fDone ? '다시 읽기' : fRead ? '이어서 읽기' : '읽기 시작');
    final title = _titleOf(lib, featured), author = bookAuthor(lib, featured);
    void open() => openBook(context, featured!);
    return [
      // 카드 위 '최근 읽던 책 · 읽는 중 · 잠깐 멈춘 책' 글자는 없다(2026-11-25 사용자 시안 · '지워'). 재는 중인지는 단추 이름과 시간 글자로 보인다.
      // 오늘 줄 글자 아래 ~ 표지 28(Space.xl): 오늘 줄은 '시간 추가'가 누르는 높이 48이라 글자 아래로 12가 비어 16만 더한다
      const SizedBox(height: Space.l),
      // 표지 92(2026-11-25 사용자 '썸네일 저 정도로 줄이고, 줄이면서 버튼 좌우 길이 늘려'), 제목은 표지 위 끝 줄에서(사용자 '썸네일 상단 라인에 맞춰'),
      // 오늘 시간은 전처럼 단추 오른쪽 위, 단추 아래 끝은 표지 아래 끝. 글이 표지보다 길면(큰 글씨 · 두 줄 제목) 줄이 그만큼 길어지고 표지는 위에 붙는다
      IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Align(
            alignment: Alignment.topCenter,
            child: featured == null
                ? const NoBookCover(width: CoverSize.feature)
                : Semantics(
                    button: true,
                    label: '$title 책 정보',
                    excludeSemantics: true,
                    onTap: open,
                    child: Pressable(onPress: open, child: LinkedCover(lib: lib, id: featured, width: CoverSize.feature)),
                  ),
          ),
          const SizedBox(width: Space.l),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              WordText(title, maxLines: 2, style: AppType.bookFeatureTitle),
              if (author.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text(author, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppType.bookAuthor)),
              const Spacer(),
              Text(_timeText(fMs, fActive), textAlign: TextAlign.right, style: AppType.section.tnum),
              const SizedBox(height: Space.s),
              // 다른 화면 단추와 같은 보통 높이(large 48, 2026-11-18 사용자 '박스 세로 높이 다른 버튼처럼')
              Btn(label: fLabel, size: 'large', onPress: () => fActive && running ? _openScene() : _begin(featured)),
            ]),
          ),
        ]),
      ),
    ];
  }

  /// 목록 아래 '+ 책 추가'(회색, 누르는 높이 48): + 그림 왼쪽 끝을 내용 왼쪽 끝(위 표지 줄)에 맞춘다(Lucide + 획은 24칸의 4.2부터).
  Widget _addRow() => Semantics(
        button: true,
        label: '책 추가',
        excludeSemantics: true,
        onTap: () => openAddBook(context),
        child: Pressable(
          onPress: () => openAddBook(context),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: Space.hit),
            child: Transform.translate(
              offset: const Offset(-IconSize.base * 4.2 / 24, 0),
              child: Row(children: [
                const LucideIcon('Plus', color: AppColors.icon),
                const SizedBox(width: Space.s),
                Expanded(child: Text('책 추가', style: AppType.subLink)),
              ]),
            ),
          ),
        ),
      );

  // 재는 동안은 1초마다 다시 그린다(줄 시간 · 오늘 총 · 화면 읽기 이름이 함께 바뀐다)
  @override
  Widget build(BuildContext context) => ElapsedTicker(running: _reading.running, builder: (_) => _screen(context));

  Widget _screen(BuildContext context) {
    // 서재를 읽기 전에는 빈 목록 안내가 잠깐 보이지 않게 불러오는 중(DESIGN 11장)
    if (!_lib.loaded) return const Screen(back: false, title: '읽기', hideTitle: true, children: [Loading()]);
    final lib = _lib.lib;
    final active = _reading.active;
    final added = _settings.readList;
    final now = DateTime.now();
    final day = today(now);
    final saved = todayRead(lib, day);
    final ids = readListIds(lib, day: day, activeId: active?.myBookId, focusId: _focusId, added: added);
    // 지금 재는 시간은 시작한 날의 몫으로 더한다(자정을 넘겨도 끝낼 때 시작 날짜로 저장되는 것과 같게)
    final t = _Today(saved, active, active != null && today(DateTime.parse(active.startedAt)) == day ? _reading.elapsed : 0);
    // 읽을 책은 저절로 그 아래에(새로 넣은 책이 앞)
    final waiting = waitingIds(lib, ids);

    // 최근 읽던 책: 재는 책 → 오늘·최근에 읽은 책 → 목록 첫 책(읽은 기록이 없으면 방금 넣은 책)
    final (id: featured, has: hasFeatured) = featuredRead(lib, [...ids, ...waiting], active);
    final rest = [for (final id in ids) if (id != featured) id];
    final wait = [for (final id in waiting) if (id != featured) id];
    final folded = !_allWaiting && wait.length > _waitingShown;

    // 머리: 왼쪽 위 제목 '읽기'는 없다(하단바에 이름, 2026-11-24 사용자 6단계. 화면 읽기 머리로만), 맨 위가 가운데 날 넘기기와 그날 총 시간.
    // 소리만 듣기 아이콘은 뺐다(2026-11-17 사용자 '위에 음악 아이콘 없애')
    final shown = _day != null && _day!.compareTo(day) < 0 ? _day! : day;
    if (shown != day) {
      // 다른 날: 날 넘기기 · 그날 읽은 시간 · 그날 기록 줄만(최근 읽던 책 · 읽기 목록은 오늘만)
      return Screen(
        back: false,
        title: '읽기',
        hideTitle: true,
        bottomPad: TabBarStyle.contentPad - Space.section,
        children: [_dayBar(shown, day), _totalLine(shown, false, todayRead(lib, shown).total, null), ..._dayRecords(lib, shown)],
      );
    }
    return Screen(
      back: false,
      title: '읽기',
      hideTitle: true,
      bottomPad: TabBarStyle.contentPad - Space.section,
      children: [
        _dayBar(day, day),
        _totalLine(day, true, t.total, t.active),
        // 끝냈지만 저장하지 않은 기록(독서 끝 화면에서 뒤로 나왔을 때 등): 여기서 다시 연다(2026-11-15 QA 민혁 F3)
        if (_reading.pending != null)
          Padding(
            padding: const EdgeInsets.only(top: Space.m),
            child: ListItem(
              label: '저장하지 않은 독서 기록이 있어요',
              sub: [bookTitle(lib, _reading.pending!.myBookId) ?? NoBookCover.name, formatDurationPrecise(_reading.pending!.durationMs)].join(metaSep),
              chevron: true,
              onPress: () => openFinish(context, root: true),
            ),
          ),
        if (hasFeatured) ..._featured(lib, t, featured),
        // 내 읽기 목록. 책 넣기는 목록 아래 '+ 책 추가' 줄 하나(제목 오른쪽 +는 2026-11-26 사용자 '내 읽기 목록 옆에 있는 + 지워줘')
        Padding(
          padding: const EdgeInsets.only(top: Space.xl),
          // 구역 제목은 앱 공통 구역 제목. 줄 높이는 누르는 높이(+가 있던 때와 아래 목록 자리가 같게)
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: Space.hit),
            child: Align(alignment: Alignment.centerLeft, child: Semantics(header: true, child: Text('내 읽기 목록', style: AppType.section))),
          ),
        ),
        if (rest.isNotEmpty || wait.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Space.xs),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final id in rest) _row(lib, t, id),
              for (final id in folded ? wait.take(_waitingShown) : wait) _row(lib, t, id),
              // 접기는 두지 않는다: 다른 탭에 갔다 오면 다시 다섯 권
              if (folded) TextLink(label: '더 보기', soft: true, start: true, onPress: () => setState(() => _allWaiting = true)),
            ]),
          ),
        if (hasFeatured)
          _addRow()
        else
          // 첫 사용(2026-11-17 시안: 안내 한 줄 + 단추). 목록이 비었으니 아래 '+ 책 추가' 줄은 두지 않는다(2026-11-20 사용자 '+랑 책 추가랑 무슨 차이야')
          Padding(
            padding: const EdgeInsets.only(top: Space.l),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              WordText('읽을 책을 추가하면 여기서 바로 시간을 잴 수 있어요', style: AppType.sub),
              const SizedBox(height: Space.m),
              Btn(label: '책 추가', onPress: () => openAddBook(context)),
            ]),
          ),
      ],
    );
  }
}
