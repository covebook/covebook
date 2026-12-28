// 책 목록 파일 가져오기(2026-11-15 사용자 'CSV·엑셀 가져오기 다 넣어', 페르소나 QA 장서가 F2 '엑셀·북적북적에서 옮겨 오기'):
// 파일 고르기 → 줄마다 검색(ISBN이 있으면 그 판, 없으면 제목·저자) → 확인 목록(찾은 책·이미 있는 책·못 찾은 책) → 한 번에 추가.
// 못 찾은 줄은 목록에 남겨 알려 주고, 누르면 그 검색어로 책 추가를 연다(넣고 오면 '추가한 책'으로). 읽기 상태 · 완독일 · 별점 열이 있으면 그대로 옮긴다.
// 2026-12-17 사용자 '폰에서 어떻게 가져왔는지 보여주고 수정 버튼 누르면 수정할 수 있게 하고 x하면 빠지게': 찾은 책 줄마다 연필(수정 시트) · ×(빼기),
// 뺀 책은 '뺀 책' 구역에서 다시 넣는다(2026-11-20의 고르는 원 · 전체 선택 대신). 앱이 읽지 못한 파일은 알리고 눌렀을 때만 AI로 읽는다(services/book_list_ai.dart)
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../domain/book_list_import.dart';
import '../../domain/library.dart' show ReadStatus, authorLine;
import '../../services/api_error.dart';
import '../../services/book_list_ai.dart';
import '../../services/book_search.dart';
import '../../store/library_model.dart';
import '../../ui/alert.dart';
import '../../ui/draft_guard.dart';
import '../../ui/feedback.dart' show errorText, showToast;
import '../../ui/josa.dart' show eulReul;
import '../../ui/kit.dart';
import '../../ui/tap_settle.dart';
import '../../ui/theme.dart';
import 'add_book_screen.dart' show openAddBook;
import 'book_match.dart';
import 'book_widgets.dart';
import 'labels.dart' show bookStatuses, dateShort, statusLabel;
import 'bulk_add.dart';

Future<void> openImportList(BuildContext context) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/book/import'), builder: (_) => const ImportListScreen()));

/// 한 번에 몇 권씩 찾을지(서버에 한꺼번에 몰리지 않게)
const _parallel = 3;
const _files = MethodChannel('app.covebook/files');

class _Line {
  _Line(this.row)
      : status = row.status ?? ReadStatus.want,
        finishedAt = row.finishedAt,
        rating = row.rating;
  final ImportRow row;
  BookCandidate? book;
  String? ownedId;
  bool searched = false, added = false;

  /// 사용자가 ×로 뺐다('뺀 책'에 남아 다시 넣을 수 있다)
  bool out = false;

  /// 넣을 값: 파일에서 읽은 대로 시작하고 수정 시트에서 바꾼다
  ReadStatus status;
  String? finishedAt;
  num? rating;

  /// 넣을 기록: 이 줄 것 + 같은 책으로 찾아진 뒷줄 것(_markSame이 맞춘다)
  late ImportExtras extras = row.extras;

  /// 앞줄과 같은 책(ISBN 열이 없는 표의 재독 줄 등). 한 번만 넣고 줄은 보이지 않는다
  bool same = false;

  /// 검색이 실패한 까닭: network(인터넷 없음) · error(검색 오류). '다시 찾기'로 다시 찾는다
  String? fail;

  /// 완독인데 파일에 완독일이 없다(오늘 완독으로 들어간다)
  bool get undated => status == ReadStatus.read && finishedAt == null;
}

typedef PickedFile = ({String name, List<int> bytes});

/// 화면 밖의 일(파일 고르기 · 책 검색 · AI). 시험에서만 바꾼다
@visibleForTesting
class ImportDeps {
  const ImportDeps({this.pick = _pickFile, this.search = searchBooks, this.aiReady = aiImportReady, this.aiRead = readBookListWithAi, this.add = addBooks});
  final Future<PickedFile?> Function() pick;
  final Future<SearchResult> Function(String query) search;
  final Future<bool> Function() aiReady;
  final Future<AiBookList> Function(List<int> bytes) aiRead;
  final Future<BulkResult> Function(BuildContext context, List<BulkPick> picks, {Map<int, BulkMark> marks}) add;
}

// 확장자 거르기는 기기마다 CSV·엑셀 형식을 다르게 알아 파일이 흐리게 막히기도 해서 모든 파일을 보이고 고른 뒤 확인한다
Future<PickedFile?> _pickFile() async {
  final f = await FilePicker.pickFile(type: FileType.any, dialogTitle: '책 목록 파일 고르기');
  return f == null ? null : (name: f.name, bytes: await f.xFile.readAsBytes());
}

class ImportListScreen extends StatefulWidget {
  const ImportListScreen({super.key, this.deps = const ImportDeps()});
  final ImportDeps deps;

  @override
  State<ImportListScreen> createState() => _ImportListScreenState();
}

class _ImportListScreenState extends State<ImportListScreen> {
  String? _file, _error;
  ImportParse? _parse;
  List<_Line> _lines = const [];
  bool _reading = false, _searching = false, _saving = false;
  LineSearch<_Line, SearchResult>? _job;

  /// AI로 읽기를 권하는 파일: 보낼 내용과, 앱이 열 이름 없이 짐작해 읽은 것(있으면 '이대로 찾기')
  ({String name, List<int> bytes, ImportParse? guess, String? error})? _ai;
  bool _aiReading = false;

  /// [_error]가 실패가 아니라 안내인지(열 이름이 없는 글자 파일)
  bool _hint = false;

  /// 지금 목록을 AI가 읽었는지와 읽지 못한 줄 수
  bool _byAi = false;
  int _unread = 0;

  /// 찾아 본 줄 수(다시 찾는 줄은 찾기 전으로 돌려 세므로 전체를 넘지 않는다)
  int get _searched => _lines.where((l) => l.searched).length;

  Future<void> _pick() async {
    if (_aiReading) return;
    setState(() {
      _error = null;
      _hint = false;
      _ai = null;
      _reading = true;
    });
    try {
      final f = await widget.deps.pick();
      if (f == null || !mounted) return;
      final p = parseBookList(f.bytes, f.name);
      // 앱이 스스로 읽지 못했거나(형식 · 인코딩) 열 이름 없이 짐작만 한 글자 파일이면 AI로 읽기를 권한다. 여기서는 아무것도 보내지 않는다
      if (p.guessed || p.error == 'encoding' || p.error == 'format') {
        final send = aiBytesOf(f.bytes, f.name);
        final ready = send != null && await widget.deps.aiReady();
        if (!mounted) return;
        if (ready) {
          setState(() {
            _ai = (name: f.name, bytes: send, guess: p.error == null ? p : null, error: p.error);
            _hint = p.error == null;
            _error = switch (p.error) {
              'encoding' => '파일의 글자를 바로 읽지 못했어요. 엑셀에서 ‘CSV UTF-8’로 저장해 다시 고르거나 AI로 읽어 주세요.',
              'format' => '책 목록 모양을 알아보지 못했어요. 엑셀이나 CSV 파일을 고르거나 AI로 읽어 주세요.',
              _ => '‘제목’, ‘저자’ 같은 열 이름이 없어요. AI로 읽으면 더 정확하게 찾아요.',
            };
          });
          return;
        }
      }
      if (p.error != null) {
        setState(() => _error = _plainError(p.error!));
        return;
      }
      await _show(f.name, p);
    } catch (_) {
      if (mounted) setState(() => _error = '파일을 열지 못했어요. 다른 파일로 다시 골라 주세요.');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  /// AI 없이 읽지 못한 파일의 안내
  static String _plainError(String error) => switch (error) {
        'encoding' => '파일의 글자를 읽지 못했어요. 엑셀에서 ‘CSV UTF-8’로 저장하거나 엑셀 파일(.xlsx)을 그대로 골라 주세요.',
        'empty' => '가져올 책이 없어요. 제목이나 ISBN 열에 값이 있는지 확인해 주세요.',
        _ => 'CSV, 엑셀(.xlsx) 파일만 읽을 수 있어요.',
      };

  /// 읽은 줄을 미리 보기에 올리고 찾기 시작
  Future<void> _show(String name, ImportParse p, {bool byAi = false, int unread = 0}) {
    setState(() {
      _file = name;
      _parse = p;
      _byAi = byAi;
      _unread = unread;
      _ai = null;
      _error = null;
      _lines = [for (final r in p.rows) _Line(r)];
    });
    return _searchAll();
  }

  /// 'AI로 읽기': 무엇을 어디로 보내는지 알리고, 확인을 눌렀을 때만 보낸다. 2026-12-18 Gemini API 무료 이용 조건: Google이 받은 글을 AI 개선에 쓰고
  /// 사람이 읽을 수 있다는 것까지 알린다(제3자 제공 동의, privacy.html). 문구를 바꾸면 services/book_list_ai.dart aiNotice와 서버 importNotice를 함께 올린다
  void _askAi() => appAlert(context, 'AI로 읽을까요?', '파일에 적힌 글을 책장한켠 서버를 거쳐 Google(미국)의 AI로 보내 책 목록만 읽어요. Google은 받은 글을 AI 개선에 쓰고, 사람이 읽을 수도 있어요. 이메일과 전화번호는 지우고 보내요. 다른 개인정보가 있으면 빼고 골라 주세요. 보내지 않아도 책은 검색하거나 직접 추가할 수 있어요.', [
        const AlertButton('취소', style: AlertStyle.cancel),
        AlertButton('AI로 읽기', onPress: _readAi),
      ]);

  Future<void> _readAi() async {
    final f = _ai;
    if (f == null || _aiReading || !mounted) return;
    setState(() {
      _aiReading = true;
      _error = null;
      _hint = false;
    });
    try {
      final r = await widget.deps.aiRead(f.bytes);
      if (!mounted) return;
      if (r.parse.rows.isEmpty) {
        setState(() {
          _ai = null;
          _error = '파일에서 책 목록을 찾지 못했어요. 다른 파일로 다시 골라 주세요.';
        });
        return;
      }
      setState(() => _aiReading = false);
      await _show(f.name, r.parse, byAi: true, unread: r.unread);
    } catch (e) {
      if (!mounted) return;
      // 권하고 나서 서버의 AI가 꺼졌거나 한도가 다 됐다: 처음부터 AI가 없던 것처럼 평소대로 읽는다(2026-12-18 사용자 '안 되어 있으면 그냥 평소대로')
      if (e is ApiError && e.code == 'ai_off') {
        setState(() => _aiReading = false);
        final guess = f.guess;
        if (guess == null) {
          setState(() {
            _ai = null;
            _error = _plainError(f.error!);
          });
          return;
        }
        showToast(context, '지금은 AI를 쓸 수 없어 파일에 적힌 대로 찾아요.');
        await _show(f.name, guess);
        return;
      }
      setState(() {
        // 책 목록이 아니거나 글자 파일이 아니면 다시 보내도 같다
        if (e is ApiError && e.status == 422) _ai = null;
        _error = errorText(e);
      });
    } finally {
      if (mounted) setState(() => _aiReading = false);
    }
  }

  /// 줄마다 찾는다(한 번에 세 줄씩). 아직 안 찾은 줄과 검색이 실패한 줄을 찾는다. '그만 찾기'면 남은 줄은 찾지 않은 줄로 둔다
  Future<void> _searchAll() async {
    final todo = [for (final l in _lines) if (!l.searched || l.fail != null) l];
    _job?.stop();
    final job = _job = LineSearch<_Line, SearchResult>(todo, (l) => widget.deps.search(l.row.query), (l, r) {
      if (!mounted) return;
      final c = r.ok ? matchCandidate(l.row, r.items) : null;
      setState(() {
        l.searched = true;
        // 검색이 실패하면(인터넷 없음 · 서버 오류) 다시 찾을 줄로 둔다(2026-11-19 공통 규칙: 서버 오류는 그냥 '찾지 못한 책'이었다)
        l.fail = r.ok ? null : (r.reason == 'network' ? 'network' : 'error');
        l.book = c;
        l.ownedId = c == null ? null : ownedBookId(LibraryModel.instance.lib, c);
        _markSame();
      });
    }, parallel: _parallel);
    setState(() {
      _searching = true;
      // 다시 찾는 줄은 찾기 전으로(진행 수가 전체를 넘지 않게: 2026-11-19 '10권 중 12권'이 될 수 있었다)
      for (final l in todo) {
        l.searched = false;
        l.fail = null;
      }
    });
    await job.run();
    if (mounted && identical(_job, job)) setState(() => _searching = false);
  }

  /// 같은 책으로 찾아진 줄은 첫 줄만 남긴다(두 권으로 들어갔다, 2026-12-17 QA)
  void _markSame() {
    final seen = <String, _Line>{};
    for (final l in _lines) {
      final c = l.book;
      l.extras = l.row.extras;
      final first = c == null ? null : seen[sameBookKey(c.isbn13, c.title, c.authors)];
      l.same = first != null;
      if (first != null) {
        // 문장마다 · 다시 읽을 때마다 한 줄인 파일: 뒷줄의 기록을 첫 줄에 합친다
        first.extras = first.extras.merge(l.row.extras, finishedAt: l.row.finishedAt, main: first.row.finishedAt);
      } else if (c != null) {
        seen[sameBookKey(c.isbn13, c.title, c.authors)] = l;
      }
    }
  }

  /// '그만 찾기': 기다리던 검색은 버리고 바로 끝낸다(그 줄은 찾지 않은 줄로 남아 '이어서 찾기'로 다시 찾는다).
  /// 2026-11-20 QA: 응답이 멈춘 검색이 하나라도 있으면 그 검색이 끝날 때까지 단추가 '그만 찾기'에 멈춰 있었다
  void _stopSearch() {
    _job?.stop();
    setState(() => _searching = false);
  }

  @override
  void dispose() {
    _job?.stop();
    super.dispose();
  }

  /// 넣을 수 있는 줄(찾았고 · 내 책에 없고 · 아직 안 넣었고 · 앞줄과 다른 책) · 그중 빼지 않은 줄
  bool _found(_Line l) => l.book != null && l.ownedId == null && !l.added && !l.same;
  bool _toAdd(_Line l) => _found(l) && !l.out;

  /// 수정 시트: 고치는 대로 바뀐다(저장 단추 없음, DESIGN 12장 '한 칸짜리 값')
  void _edit(_Line l) => showSheet<void>(
        context,
        title: '가져올 책 수정',
        scroll: true,
        builder: (ctx) => StatefulBuilder(
          builder: (_, redraw) => _EditLine(
            l: l,
            onChange: (f) {
              if (!mounted) return;
              setState(f);
              redraw(() {});
            },
            onFind: () async {
              final c = await _findAgain(ctx, l);
              if (c == null || !mounted) return;
              setState(() {
                l.book = c;
                l.ownedId = ownedBookId(LibraryModel.instance.lib, c);
                _markSame();
              });
              if (!ctx.mounted) return;
              // 이미 있는 책 · 목록의 앞줄과 같은 책을 고르면 넣지 않는다: 이 시트에서 고칠 것이 없다
              if (_found(l)) {
                redraw(() {});
              } else {
                Navigator.pop(ctx);
                showToast(context, l.ownedId != null ? '이미 내 책에 있는 책이에요.' : '목록에 이미 있는 책이에요.');
              }
            },
          ),
        ),
      );

  Future<BookCandidate?> _findAgain(BuildContext ctx, _Line l) => showSheet<BookCandidate>(
        ctx,
        title: '책 다시 찾기',
        fit: true,
        maxHeight: 0.9,
        builder: (_) => _FindAgain(query: l.row.title.isNotEmpty ? [l.row.title, l.row.author].where((x) => x.isNotEmpty).join(' ') : l.row.query, search: widget.deps.search),
      );

  Future<void> _addAll() async {
    final chosen = [for (final l in _lines) if (_toAdd(l)) l];
    if (chosen.isEmpty || _saving) return;
    setState(() => _saving = true);
    final r = await widget.deps.add(context, [for (final l in chosen) (book: l.book!, status: l.status)],
        marks: {for (final (i, l) in chosen.indexed) i: (finishedAt: l.finishedAt, rating: l.rating, extras: l.extras)});
    if (!mounted) return;
    // 실제로 더한 줄만 '추가한 책'으로. 실패한 책 · '그만하기'로 안 한 책은 '찾은 책'에 남는다
    setState(() {
      _saving = false;
      for (final i in r.added) {
        chosen[i].added = true;
      }
    });
    final next = await showBulkDone(context, r);
    if (mounted) goAfterBulk(context, next);
  }

  /// 못 찾은 줄: 그 이름(없으면 ISBN)으로 책 추가를 열어 다시 찾거나 직접 등록한다. 넣었으면 '추가한 책'으로 옮긴다
  /// (2026-11-19 공통 규칙: 넣고 돌아와도 '찾지 못한 책'에 남았고, 추가 결과에서 '책장에서 보기'를 누르면 목록이 묻지 않고 사라졌다)
  Future<void> _addMissing(_Line l) async {
    final r = l.row;
    final id = await openAddBook(context, q: r.title.isNotEmpty ? [r.title, r.author].where((x) => x.isNotEmpty).join(' ') : r.query, fromList: true);
    if (id == null || !mounted) return;
    setState(() {
      l.added = true;
      l.fail = null;
    });
    // 파일의 별점 · 감상 · 태그 들을 함께 옮긴다(상태 · 완독일은 책 추가 화면에서 고른 대로)
    await LibraryModel.instance.addExtras(id, r.extras, rating: l.rating);
  }

  /// 나갈 때 물을지: 넣을 수 있는 책이나 아직 찾을 줄이 남았으면. 한 번 추가한 뒤에 남은 '뺀 책'은 안 넣기로 한 책이라 묻지 않는다
  bool get _dirty {
    final done = _lines.any((l) => l.added);
    return !_saving && _lines.any((l) => !l.added && !l.same && !(done && l.out) && (!l.searched || l.fail != null || (l.book != null && l.ownedId == null)));
  }

  @override
  Widget build(BuildContext context) {
    final parse = _parse;
    if (parse == null) return _intro();
    final found = [for (final l in _lines) if (_toAdd(l)) l];
    final out = [for (final l in _lines) if (_found(l) && l.out) l];
    final owned = [for (final l in _lines) if (l.book != null && l.ownedId != null && !l.added && !l.same) l];
    final added = [for (final l in _lines) if (l.added) l];
    final missing = [for (final l in _lines) if (l.searched && l.book == null && !l.added) l];
    final waiting = _lines.where((l) => !l.searched).length;
    final n = found.length;
    final undated = found.where((l) => l.undated).length;
    final same = parse.duplicates + _lines.where((l) => l.same).length;
    final failed = _lines.where((l) => l.fail != null && !l.added);
    // 찾은 책이 있으면 나갈 때 묻는다(docs/design/DESIGN.md 12장, 2026-11-19 공통 규칙: 묻지 않고 버렸다)
    return DraftGuard(
      dirty: () => _dirty,
      title: '가져오기를 그만할까요?',
      body: added.isEmpty ? '지금 나가면 찾은 책은 추가되지 않아요.' : '추가한 책은 그대로 있고, 남은 책은 추가되지 않아요.',
      child: Screen(
        title: '책 목록 가져오기',
        // 화면 아래 주요 단추 xlarge. 단추 글자는 하는 일 이름, 꺼진 이유는 단추 위 안내 글(DESIGN 5-2 · 9장)
        footer: _searching
            ? Btn(label: '그만 찾기', kind: 'secondary', size: 'xlarge', onPress: _stopSearch)
            : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (n == 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: Space.s),
                    child: NoticeText(
                        added.isNotEmpty
                            ? '고른 책을 모두 추가했어요.'
                            : out.isEmpty
                                ? '추가할 수 있는 책이 없어요.'
                                : '모두 뺐어요. 넣을 책을 ‘뺀 책’에서 다시 넣어 주세요.',
                        center: true),
                  ),
                Btn(label: n == 0 ? '추가' : '$n권 추가', size: 'xlarge', disabled: n == 0, busy: _saving, onPress: _addAll),
              ]),
        children: [
          Text(_file ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppType.rowStrong),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: MetaText(
              [
                '${_lines.where((l) => !l.same).length}권',
                if (_byAi) 'AI가 읽은 목록' else if (parse.columns.isNotEmpty) '열: ${parse.columns.values.join(metaSep)}',
                if (same > 0) '같은 책 $same줄은 한 번만',
                if (parse.skipped > 0) 'ISBN을 읽지 못한 ${parse.skipped}줄은 뺐어요',
                if (parse.lostNotes > 0) '어느 책인지 알 수 없는 문장 ${parse.lostNotes}개는 뺐어요',
              ].join(metaSep),
              style: AppType.caption,
            ),
          ),
          // AI는 틀리거나 빠뜨릴 수 있다: 넣기 전에 사람이 본다
          if (_byAi) NoticeText(['AI가 잘못 읽은 책이 있을 수 있어요. 넣기 전에 확인해 주세요.', if (_unread > 0) '파일의 $_unread줄은 읽지 못했어요.'].join(' ')),
          if (_searching || waiting > 0)
            Padding(
              padding: const EdgeInsets.only(top: Space.l),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                // 진행 숫자는 폭 고정(여러 권 추가 진행 창과 같게)
                Text(_searching ? '${_lines.length}권 중 $_searched권 찾았어요' : '$waiting권은 찾지 않았어요', style: AppType.sub.tnum),
                const SizedBox(height: Space.s),
                ProgressBar(value: _lines.isEmpty ? 0 : _searched / _lines.length),
                if (!_searching && waiting > 0) Padding(padding: const EdgeInsets.only(top: Space.s), child: Btn(label: '이어서 찾기', kind: 'secondary', size: 'medium', onPress: _searchAll)),
              ]),
            ),
          // 검색이 실패한 줄: 오류 글(화면 읽기가 바로 읽는다) + 다시 찾기. 찾지 않은 줄이 있으면 '이어서 찾기'가 함께 찾는다(단추 하나만)
          if (failed.isNotEmpty && !_searching)
            Padding(
              padding: const EdgeInsets.only(top: Space.s),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                NoticeText(failed.any((l) => l.fail == 'network') ? '인터넷에 연결되지 않아 찾지 못한 책이 있어요.' : '검색에 잠시 문제가 있어 찾지 못한 책이 있어요.', error: true),
                if (waiting == 0) Padding(padding: const EdgeInsets.only(top: Space.s), child: Btn(label: '다시 찾기', kind: 'secondary', size: 'medium', onPress: _searchAll)),
              ]),
            ),
          // 구역 제목 오른쪽 '모두 빼기' · '모두 넣기'(2026-11-20 사용자 '전체선택 버튼 넣어줘'를 이 모양으로 잇는다, 2026-12-17)
          if (found.isNotEmpty) ...[
            _Head(
              title: '찾은 책',
              count: '${found.length}권',
              note: undated > 0 ? '완독일이 없는 $undated권은 오늘 완독으로 넣어요' : null,
              link: '모두 빼기',
              onLink: () => _putAll(found, out: true),
            ),
            for (final l in found)
              _LineRow(
                l: l,
                onTap: () => _edit(l),
                actions: [
                  (icon: 'PenLine', label: '수정', run: () => _edit(l)),
                  (icon: 'X', label: '빼기', run: () => _put(l, out: true)),
                ],
              ),
          ],
          if (out.isNotEmpty) ...[
            _Head(title: '뺀 책', count: '${out.length}권', note: '넣지 않아요', link: '모두 넣기', onLink: () => _putAll(out, out: false)),
            for (final l in out) _LineRow(l: l, actions: [(icon: 'Plus', label: '다시 넣기', run: () => _put(l, out: false))]),
          ],
          if (owned.isNotEmpty) ...[
            _Head(title: '이미 내 책에 있는 책', count: '${owned.length}권', note: '중복으로 넣지 않아요'),
            for (final l in owned) _LineRow(l: l),
          ],
          if (missing.isNotEmpty) ...[
            _Head(title: '찾지 못한 책', count: '${missing.length}권', note: '누르면 그 이름으로 찾아요'),
            for (final l in missing) _LineRow(l: l, onTap: () => _addMissing(l)),
          ],
          if (added.isNotEmpty) ...[
            _Head(title: '추가한 책', count: '${added.length}권'),
            for (final l in added) _LineRow(l: l),
          ],
        ],
      ),
    );
  }

  void _put(_Line l, {required bool out}) {
    // 뺀 자리로 다음 줄이 올라온다: 두 번 눌려 다음 책까지 빠지지 않게
    TapSettle.changed();
    setState(() => l.out = out);
  }

  void _putAll(List<_Line> lines, {required bool out}) => setState(() {
        for (final l in lines) {
          l.out = out;
        }
      });

  // 예시 파일: 열 이름이 있는 CSV(UTF-8 BOM이라 엑셀에서도 한글이 안 깨진다). 안드로이드 10+는 다운로드/책장한켠에, 아니면 공유로
  Future<void> _sample() async {
    const name = '책장한켠 예시.csv';
    const csv = '\uFEFF제목,저자,ISBN,읽기 상태,시작일,완독일,별점,감상,태그,인상 깊은 구절,구절 쪽수\r\n소년이 온다,한강,9788936434120,읽은 책,2026-03-01,2026-03-05,4.5,오래 남는 책,"소설, 한국문학",책에서 옮겨 적은 문장,45\r\n데미안,헤르만 헤세,,읽는 중,2026-04-02,,,,,,\r\n모순,양귀자,,읽고 싶은,,,,,,,\r\n';
    try {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/$name');
      await f.writeAsString(csv);
      if (await _files.invokeMethod<bool>('canSaveDownload').catchError((_) => false) == true) {
        final saved = await _files.invokeMethod<String>('saveDownload', {'path': f.path, 'name': name, 'mime': 'text/csv'});
        f.delete().ignore();
        if (mounted) appAlert(context, '예시 파일을 저장했어요', sampleSavedText(saved, name));
      } else {
        await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'text/csv')], title: name));
      }
    } catch (e) {
      // 실패 본문은 errorText(DESIGN 9장 '실패 알림')
      if (mounted) appAlert(context, '예시 파일을 저장하지 못했어요', errorText(e));
    }
  }

  // 2026-11-17 사용자 시안: 큰 두 줄 제목 · 한 줄 설명 · 파일 고르기 · 예시 파일 · 펼치는 두 줄(지원하는 파일과 항목 / 가져오기 전 확인)
  Widget _intro() => Screen(
        title: '책 목록 가져오기',
        children: [
          const SizedBox(height: Space.s),
          // 밀어 넣은 화면 본문 맨 위 큰 안내 제목(DESIGN 2-2 introTitle, 탭 첫 화면 제목 역할을 빌려 쓰고 있었다)
          Semantics(header: true, child: Text('다른 곳의 책 목록을\n한 번에 가져오세요', style: AppType.introTitle)),
          const SizedBox(height: Space.m),
          WordText('엑셀이나 CSV 파일을 선택해 주세요.', style: AppType.body.copyWith(color: AppColors.inkSoft)),
          const SizedBox(height: Space.xl),
          Btn(label: '파일 고르기', busy: _reading, disabled: _aiReading, onPress: _pick),
          const SizedBox(height: Space.s),
          // 글자만 단추는 밑줄 없는 TextLink(2026-11-19 공통 규칙). 다른 곳으로 가는 보조라 회색
          TextLink(label: '예시 파일 내려받기', soft: true, onPress: _sample),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: Space.xs), child: NoticeText(_error!, error: !_hint)),
          if (_aiReading) const NoticeText('AI가 파일을 읽고 있어요. 1분쯤 걸릴 수 있어요.'),
          if (_ai != null) ...[
            const SizedBox(height: Space.m),
            Btn(label: 'AI로 읽기', kind: 'secondary', size: 'large', busy: _aiReading, onPress: _askAi),
            if (_ai!.guess != null && !_aiReading) SubAction(label: '이대로 찾기', onPress: () => _show(_ai!.name, _ai!.guess!)),
          ],
          const SizedBox(height: Space.xl),
          const _Fold(title: '지원하는 파일과 항목', lines: [
            '엑셀 파일(.xlsx)과 CSV 파일을 읽어요. 예전 엑셀 파일(.xls)은 .xlsx로 다시 저장해 주세요.',
            '북적북적, 북모리, 굿리즈, 스토리그래프, Hardcover, 라이브러리싱, Openreads, BookWyrm에서 내보낸 파일은 그대로 골라 주세요.',
            '첫 줄에 ‘제목’, ‘저자’, ‘ISBN’ 같은 열 이름이 있으면 더 정확하게 찾아요. 다른 독서 앱의 파일도 열 이름이 있으면 읽어요.',
            '‘읽기 상태’ 열(읽은 책, 읽는 중, 읽고 싶은)과 ‘시작일’, ‘완독일’, ‘별점’ 열이 있으면 함께 옮겨요. 별점은 10점이나 100점 만점이어도 별 다섯 개에 맞춰요.',
            '‘감상’, ‘메모’, ‘태그’, ‘인상 깊은 구절’ 열도 옮겨요. 구절은 갈피가 되고, 여러 번 읽은 날짜는 회차로 남아요.',
            '구절 옆에 ‘쪽’이나 ‘페이지’ 열이 있거나 구절 끝에 ‘p.123’처럼 적혀 있으면 갈피에 쪽수도 넣어요.',
          ]),
          const _Fold(title: '가져오기 전 확인해 주세요', last: true, lines: [
            'ISBN이 있으면 그 판으로, 없으면 제목과 저자로 찾아요.',
            '찾은 책은 넣기 전에 먼저 보여 드려요. 틀린 것은 수정하고, 넣지 않을 책은 뺄 수 있어요.',
            '이미 내 책에 있는 책은 중복으로 넣지 않아요.',
            '읽기 상태가 없으면 ‘읽기 전’으로, 읽은 책에 완독일이 없으면 오늘 완독으로 넣어요.',
          ]),
          const SizedBox(height: Space.m),
          Text('XLSX, CSV 파일 지원', style: AppType.caption),
        ],
      );
}

/// 예시 파일 저장 안내 글. 같은 이름 파일이 이미 있으면 기기가 'name (1).csv'처럼 이름을 바꿔 저장하므로 저장한 이름(saveDownload가 돌려준 것)을 쓴다.
/// 돌려준 값이 이름이 아니면(예전 앱의 content:// 주소) 고른 이름. 조사는 이름 끝소리로(2026-11-20 QA: ‘책장한켠 예시.csv’을, 실제 파일은 ‘책장한켠 예시 (4).csv’)
String sampleSavedText(String? saved, String name) {
  final shown = saved != null && saved.trim().isNotEmpty && !saved.contains('://') && !saved.contains('/') ? saved.trim() : name;
  return '다운로드 › 책장한켠 폴더의 ${eulReul('‘$shown’')} 엑셀에서 열어 내 책으로 고친 뒤 여기서 골라 주세요.';
}

/// 줄 찾기 한 번(파일을 고를 때 · 이어서 찾기 · 다시 찾기마다 새로): 한 번에 [parallel]줄씩 찾아 줄마다 [onResult].
/// [stop]을 부르면 남은 줄은 찾지 않고, 기다리던 검색의 결과도 버리며, [run]이 그 검색을 기다리지 않고 바로 끝난다
class LineSearch<T, R> {
  LineSearch(this.todo, this.search, this.onResult, {this.parallel = 3});
  final List<T> todo;
  final Future<R> Function(T item) search;
  final void Function(T item, R result) onResult;
  final int parallel;
  final _stopped = Completer<void>();

  bool get stopped => _stopped.isCompleted;

  void stop() {
    if (!stopped) _stopped.complete();
  }

  Future<void> run() async {
    var next = 0;
    Future<void> worker() async {
      while (!stopped && next < todo.length) {
        final item = todo[next++];
        final R r;
        try {
          r = await search(item);
        } catch (_) {
          // 검색 함수는 실패를 결과로 돌려준다. 그래도 던지면 이 줄은 찾지 않은 줄로 두고 다음 줄로
          continue;
        }
        if (stopped) return;
        onResult(item, r);
      }
    }

    await Future.any([Future.wait([for (var i = 0; i < parallel; i++) worker()]), _stopped.future]);
  }
}

/// 안내 접는 줄 하나(책 확인 '추가 정보'와 같은 FoldRow, 2026-11-19 공통 규칙). 펼치면 점 붙은 안내 글
class _Fold extends StatefulWidget {
  const _Fold({required this.title, required this.lines, this.last = false});
  final String title;
  final List<String> lines;
  final bool last;

  @override
  State<_Fold> createState() => _FoldState();
}

class _FoldState extends State<_Fold> {
  bool _open = false;

  @override
  Widget build(BuildContext context) => FoldRow(
        title: widget.title,
        open: _open,
        last: widget.last,
        onToggle: () => setState(() => _open = !_open),
        child: Padding(
          padding: const EdgeInsets.only(bottom: Space.l),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final t in widget.lines)
              Padding(
                padding: const EdgeInsets.only(bottom: Space.s),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(padding: const EdgeInsets.only(top: 10, right: Space.s), child: Container(width: 4, height: 4, decoration: const BoxDecoration(color: AppColors.inkSoft, shape: BoxShape.circle))),
                  Expanded(child: WordText(t, style: AppType.sub)),
                ]),
              ),
          ]),
        ),
      );
}

/// 결과 묶음 머리: 공용 구역 머리(제목 19 · 개수 · 아래 설명 · 오른쪽 글자 단추, 2026-11-19 공통 규칙: 설명이 오른쪽 caption이었다)
class _Head extends StatelessWidget {
  const _Head({required this.title, this.count, this.note, this.link, this.onLink});
  final String title;
  final String? count, note, link;
  final VoidCallback? onLink;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: Space.xl, bottom: Space.xs),
        child: SectionHead(title: title, count: count, note: note, link: link, onLink: onLink),
      );
}

/// 줄 오른쪽 아이콘 단추 하나
typedef _Action = ({String icon, String label, VoidCallback run});

/// 가져온 한 줄(공용 책 줄 BookRow 작게, 바코드 찾은 책과 같은 모양): 찾은 책은 연필 · ×, 뺀 책은 +, 이미 있거나 추가한 책은 체크, 못 찾은 책은 꺾쇠(누르면 책 추가)
class _LineRow extends StatelessWidget {
  const _LineRow({required this.l, this.onTap, this.actions = const []});
  final _Line l;
  final VoidCallback? onTap;
  final List<_Action> actions;

  /// 오른쪽 끝 아이콘의 그림 끝을 내용 오른쪽 끝에 맞춘다(누르는 칸 48 가운데 22라 남는 만큼, 검색 결과 줄과 같다)
  static const _iconNudge = (Space.hit - IconSize.base) / 2;

  @override
  Widget build(BuildContext context) {
    final b = l.book;
    final r = l.row;
    // 못 찾은 줄은 파일의 제목 · 저자를 책 줄 제목 · 저자 자리에(2026-11-19 공통 규칙: '제목 | 저자'를 제목 한 줄로 그렸다)
    final title = b?.title ?? (r.title.isNotEmpty ? r.title : (r.isbn != null ? 'ISBN ${r.isbn}' : '(제목 없음)'));
    final author = b != null ? (b.authors.isEmpty ? null : authorLine(b.authors)) : (r.author.isEmpty ? null : r.author);
    final meta = [?author, if (b != null) ?publisherLine(b)].join(metaSep);
    final sub = b == null
        ? (l.fail == 'network'
            ? '인터넷에 연결되지 않았어요'
            : l.fail != null
                ? '검색하지 못했어요'
                : ['${r.line}번째 줄', if (r.isbn != null && r.title.isNotEmpty) 'ISBN ${r.isbn}'].join(metaSep))
        // 이미 있는 책은 파일이 아니라 내 책의 상태(가져와도 바뀌지 않는다, 2026-12-17 QA)
        : l.ownedId != null
            ? statusLabel[LibraryModel.instance.lib.books[l.ownedId]?.status] ?? ''
            : _marks(l);
    return BookRow(
      cover: RealCover(uri: b?.coverUrl, title: title, width: BookRow.coverWidth(BookRowSize.small), ratio: 0.72),
      title: title,
      meta: meta,
      third: sub,
      trailing: actions.isNotEmpty
          ? Transform.translate(
              offset: const Offset(_iconNudge, 0),
              child: IconRow(children: [
                for (final a in actions) IconBtn(label: '‘$title’ ${a.label}', onPress: a.run, child: LucideIcon(a.icon, color: AppColors.icon)),
              ]),
            )
          : b == null && !l.added
              ? const Chevron()
              : const AddedMark(),
      onPress: onTap,
      // 화면 읽기에는 세로줄 대신 쉼표(DESIGN 15장)
      label: [title, if (meta.isNotEmpty) meta.split(metaSep).join(', '), if (sub.isNotEmpty) sub.split(metaSep).join(', ')].join(', '),
    );
  }
}

/// 넣을 값 한 줄: '완독 | 3월 5일 | 별점 4.5'(완독일이 없으면 '오늘')
String _marks(_Line l) => [
      statusLabel[l.status]!,
      if (l.status == ReadStatus.read) l.finishedAt == null ? '오늘' : dateShort(l.finishedAt),
      if (l.rating != null) '별점\u00A0${Stars.label(l.rating!)}', // 좁은 폭에서 숫자만 다음 줄로 떨어지지 않게
      ...extraNames(l.extras),
    ].join(metaSep);

/// 함께 옮기는 기록의 이름들: '한줄평' · '감상' · '메모' · '태그 2개' · '갈피 3개' · '지난 완독 1번'
List<String> extraNames(ImportExtras x) => [
      if (x.note != null) '한줄평',
      if (x.essay != null) '감상',
      if (x.memo != null) '메모',
      if (x.tags.isNotEmpty) '태그\u00A0${x.tags.length}개',
      if (x.quotes.isNotEmpty) '갈피\u00A0${x.quotes.length}개',
      if (x.past.isNotEmpty) '지난\u00A0완독\u00A0${x.past.length}번',
    ];

/// 수정 시트 내용: 찾은 책(다시 찾기) · 읽기 상태 · 완독일(완독일 때만) · 별점 · 갈피로 들어갈 문장(있을 때만)
class _EditLine extends StatelessWidget {
  const _EditLine({required this.l, required this.onChange, required this.onFind});
  final _Line l;
  final void Function(VoidCallback) onChange;
  final VoidCallback onFind;

  @override
  Widget build(BuildContext context) {
    final b = l.book!;
    final r = l.row;
    final from = [if (r.title.isNotEmpty) r.title, if (r.author.isNotEmpty) r.author, if (r.title.isEmpty && r.isbn != null) 'ISBN ${r.isbn}'].join(metaSep);
    final x = l.extras;
    final more = [
      if (x.startedAt != null && l.status != ReadStatus.want) '${dateShort(x.startedAt)} 시작',
      if (x.currentPage != null && (l.status == ReadStatus.reading || l.status == ReadStatus.paused)) '${x.currentPage}쪽까지',
      ...extraNames(x),
    ];
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      BookRow(
        cover: RealCover(uri: b.coverUrl, title: b.title, width: BookRow.coverWidth(BookRowSize.small), ratio: 0.72),
        title: b.title,
        titleLines: 2,
        meta: b.authors.isEmpty ? null : authorLine(b.authors),
        third: publisherLine(b),
      ),
      // 다른 책이 찾아졌는지 견줄 수 있게 파일에 적힌 그대로
      if (from.isNotEmpty) MetaText(['파일 ${r.line}번째 줄', from].join(metaSep), maxLines: 2, overflow: TextOverflow.ellipsis, style: AppType.caption),
      if (more.isNotEmpty) MetaText(['함께 옮겨요', ...more].join(metaSep), style: AppType.caption),
      const SizedBox(height: Space.m),
      Btn(label: '책 다시 찾기', kind: 'secondary', size: 'medium', onPress: onFind),
      const SizedBox(height: Space.xl),
      const FieldLabel('읽기 상태', null),
      Segmented<ReadStatus>(items: [for (final s in bookStatuses) (s, statusLabel[s]!)], value: l.status, onChange: (s) => onChange(() => l.status = s)),
      const SizedBox(height: Space.xl),
      if (l.status == ReadStatus.read)
        DateField(label: '완독일', value: l.finishedAt ?? '', placeholder: '오늘', clearable: true, onChange: (d) => onChange(() => l.finishedAt = d.isEmpty ? null : d)),
      const FieldLabel('별점', '선택'),
      Align(
        alignment: Alignment.centerLeft,
        child: Semantics(label: '별점', child: Stars(value: l.rating, onChange: (v) => onChange(() => l.rating = v))),
      ),
      if (x.quotes.isNotEmpty) ...[
        const SizedBox(height: Space.xl),
        _Quotes(x.quotes),
      ],
    ]);
  }
}

/// 갈피로 들어갈 문장과 쪽수(보기만, 책 정보 '남긴 갈피' 줄과 같은 모양). 다섯 개부터는 세 개만 보이고 '더 보기'로 편다
/// (2026-12-24 사용자 '문장 가져오는 것도 있나 페이지랑': 넣기 전에 문장과 쪽수가 맞는지 보인다)
class _Quotes extends StatefulWidget {
  const _Quotes(this.quotes);
  final List<ImportQuote> quotes;

  @override
  State<_Quotes> createState() => _QuotesState();
}

class _QuotesState extends State<_Quotes> {
  static const _first = 3;

  /// 하나만 남으면 접지 않는다('더 보기' 한 줄과 자리가 같다)
  late bool _all = widget.quotes.length <= _first + 1;

  @override
  Widget build(BuildContext context) {
    final all = widget.quotes;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Semantics(header: true, label: '갈피 ${all.length}개', child: FieldLabel('갈피', null, trailing: '${all.length}개')),
      for (final q in _all ? all : all.take(_first))
        Semantics(
          label: [q.text, if (q.page != null) '${q.page}쪽'].join(', '),
          excludeSemantics: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.rowM),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              WordText(q.text, maxLines: 4, overflow: TextOverflow.ellipsis, style: AppType.quote),
              if (q.page != null) Padding(padding: const EdgeInsets.only(top: Space.s), child: Text('${q.page}쪽', style: AppType.caption)),
            ]),
          ),
        ),
      if (!_all) TextLink(label: '더 보기', soft: true, start: true, onPress: () => setState(() => _all = true)),
    ]);
  }
}

/// 책 다시 찾기 시트: 검색칸 + 결과. 고르면 그 책을 돌려준다(서재에는 아직 넣지 않는다)
class _FindAgain extends StatefulWidget {
  const _FindAgain({required this.query, required this.search});
  final String query;
  final Future<SearchResult> Function(String query) search;

  @override
  State<_FindAgain> createState() => _FindAgainState();
}

class _FindAgainState extends State<_FindAgain> {
  late String _q = widget.query;
  String _asked = '';
  SearchResult? _r;
  bool _busy = false;
  int _run = 0;

  @override
  void initState() {
    super.initState();
    _go();
  }

  Future<void> _go() async {
    final q = _q.trim();
    if (q.isEmpty) return;
    final run = ++_run;
    setState(() => _busy = true);
    final r = await widget.search(q);
    // 늦게 온 앞 검색의 결과는 버린다
    if (!mounted || run != _run) return;
    setState(() {
      _busy = false;
      _asked = q;
      _r = r;
    });
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final items = r?.items ?? const <BookCandidate>[];
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SearchField(value: _q, onChange: (t) => setState(() => _q = t), onSubmit: _go, busy: _busy, placeholder: '제목, 저자', label: '제목이나 저자로 찾기'),
      Flexible(
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (r == null)
              const Loading(label: '책을 찾는 중이에요')
            else if (!r.ok)
              Empty(title: '검색하지 못했어요', body: r.message, action: '다시 찾기', actionKind: 'secondary', onAction: _go)
            else if (items.isEmpty)
              Empty(title: '‘$_asked’에 맞는 책이 없어요', body: '제목이나 저자 이름을 짧게 줄여 찾아보세요.')
            else ...[
              // 출처 표시는 늘 보인다(YES24 약관)
              Padding(
                padding: const EdgeInsets.only(top: Space.l),
                child: SectionHead(title: '검색 결과', count: '${items.length}권', note: r.provider == null ? null : '${r.provider} 제공'),
              ),
              for (final c in items)
                BookRow(
                  cover: RealCover(uri: c.coverUrl, title: c.title, width: BookRow.coverWidth(BookRowSize.small), ratio: 0.72),
                  title: c.title,
                  titleLines: 2,
                  meta: c.authors.isEmpty ? null : authorLine(c.authors),
                  third: publisherLine(c),
                  onPress: () => Navigator.pop(context, c),
                  label: [c.title, if (c.authors.isNotEmpty) authorLine(c.authors), ?publisherLine(c)?.split(metaSep).join(', '), '이 책으로 바꾸기'].join(', '),
                ),
            ],
          ]),
        ),
      ),
    ]);
  }
}
