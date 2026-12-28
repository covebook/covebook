// 긴 감상(2026-11-16 기록 > 감상): 목록 줄 · 읽기 화면 · 쓰기/수정 화면.
// 별점·한 줄 감상(책 정보 평가)·갈피 메모·독서 메모와 따로 저장한다(서재 essays). 책 정보 '평가'에서도 같은 감상을 그 책만 골라 본다.
// 읽기 화면은 본문이 주인공: 입력 칸 테두리·키보드·저장 단추 없이 글만 보이고, 수정은 머리줄 단추로 따로 연다.
// 2026-11-19 공통 규칙: 같은 동작은 갈피와 같은 이름('수정' · '삭제'), 책 줄은 BookRow(누르면 책 정보), ' | '는 MetaText,
// 삭제는 확인창 → 화면 닫고 토스트('삭제했어요.'), 저장 · 삭제 실패는 알린다(예외 원문 없이 errorText)
library;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../domain/library.dart';
import '../../services/photos.dart' show deniedMessage, pickPhotos;
import '../../store/files.dart' show imageDir, keepImage;
import '../../store/library_model.dart';
import '../../ui/alert.dart';
import '../../ui/feedback.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../book/book_screen.dart' show openBook;
import '../book/labels.dart';
import '../bookmark/book_picker.dart' show pickBook;
import '../bookmark/form_parts.dart';
import '../bookmark/photo_plate.dart' show BookmarkPhoto, showBookmarkPhoto;
import '../stats/stats_widgets.dart' show LinkedCover;

/// 감상 읽기 화면 열기. year: 지난 책장(그해 기록)에서 열면 보기만
Future<void> openEssay(BuildContext context, String id, {int? year}) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/essay'), builder: (_) => EssayScreen(id: id, year: year)));

/// 감상 쓰기(책을 정해 두면 그 책으로). 저장하면 그 감상 읽기 화면으로 바뀐다
Future<void> openNewEssay(BuildContext context, {String? book}) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/essay/new'), builder: (_) => EssayEditScreen(book: book)));

/// 감상 수정
Future<void> openEditEssay(BuildContext context, String id) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/essay/edit'), builder: (_) => EssayEditScreen(id: id)));

/// 감상 날짜 줄: 쓴 날(고쳤으면 고친 날도). 목록은 짧게, 읽기 화면은 길게
String essayDateLine(Essay e, {bool long = false}) {
  final f = long ? dateLong : dateShort;
  final made = f(e.createdAt), changed = f(e.updatedAt);
  return changed.isNotEmpty && changed != made ? '$made$metaSep$changed 고침' : made;
}

/// 감상 목록 한 줄(표지 · 책 제목 · 지은이 · 감상 제목 · 미리보기 · 쓴 날). 상자 없이 줄로 나눈다
class EssayRow extends StatelessWidget {
  const EssayRow({super.key, required this.lib, required this.essay, this.showBook = true, this.onOpen, this.compact = false});
  final Library lib;
  final Essay essay;

  /// 책 정보 › 평가의 짧은 줄: 제목 · 쓴 날 · 미리보기 한 줄 · 오른쪽 꺾쇠(2026-11-17 사용자 시안)
  final bool compact;

  /// 책 정보 화면 안에서는 책이 정해져 있어 표지·제목을 빼고 감상만
  final bool showBook;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final b = lib.books[essay.myBookId];
    final e = b == null ? null : lib.editions[b.editionId];
    final head = essayHeadline(essay);
    final preview = essayPreview(essay);
    return Semantics(
      button: true,
      label: [if (showBook && e != null) e.title, head, dateShort(essay.updatedAt)].join(', '),
      excludeSemantics: true,
      child: Pressable(
        onPress: onOpen ?? () => openEssay(context, essay.id),
        child: compact
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.m),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      // 구역 제목 '감상'(19)과 같은 크기로 보여 구분이 안 됐다(2026-11-18 사용자): 한 단계 작게
                      _headline(head, lines: 1, style: AppType.labelStrong),
                      Padding(padding: const EdgeInsets.only(top: 2), child: _date()),
                      if (preview.isNotEmpty)
                        Padding(padding: const EdgeInsets.only(top: 4), child: Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppType.sub.copyWith(color: AppColors.ink))),
                    ]),
                  ),
                  const SizedBox(width: Space.s),
                  // 공통 규칙: 줄 끝 꺾쇠는 Chevron(옅은 회색이었다)
                  const Chevron(),
                ]),
              )
            : showBook && b != null && e != null
                ? _withCover(b.id, e.title, head, preview)
                : Padding(padding: const EdgeInsets.symmetric(vertical: Space.l), child: _text(head, preview)),
      ),
    );
  }

  Widget _headline(String head, {int lines = 2, TextStyle? style}) => Text(head.isEmpty ? '(빈 감상)' : head,
      maxLines: lines, overflow: TextOverflow.ellipsis, style: style ?? AppType.rowStrong);

  /// 목록 날짜는 마지막으로 고친 날 하나(2026-11-30 사용자 댓글, 안 고쳤으면 쓴 날). 읽기 화면은 쓴 날 | 고친 날. 감상 날짜는 caption
  Widget _date() => MetaText(dateShort(essay.updatedAt), maxLines: 1, style: AppType.caption);

  /// 책 정보 화면 안(표지 없이): 감상 제목 · 미리보기 · 쓴 날
  Widget _text(String head, String preview) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _headline(head),
        if (preview.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(preview, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppType.sub.copyWith(color: AppColors.ink)),
          ),
        Padding(padding: const EdgeInsets.only(top: Space.s), child: _date()),
      ]);

  /// 기록 탭 목록: 표지 · 감상 제목 · '책 제목 | 쓴 날' · 미리보기 두 줄(세 줄 묶음 높이가 표지 높이와 맞는다).
  /// 2026-11-16 사용자 '책 크기랑 옆에 글 내용이랑 맞춰야'. 2026-11-19 공통 규칙: 책 줄은 BookRow(감상 목록은 보통 64, 표지 80이었다)
  Widget _withCover(String bookId, String title, String head, String preview) => BookRow(
        size: BookRowSize.medium,
        cover: IgnorePointer(child: LinkedCover(lib: lib, id: bookId, width: BookRow.coverWidth(BookRowSize.medium))),
        title: head.isEmpty ? '(빈 감상)' : head,
        titleLines: 1,
        // 사진 수는 날짜 앞(날짜가 '고침'까지 길면 뒤가 잘린다)
        // 날짜는 마지막으로 고친 날 하나(2026-11-30 사용자 댓글 '마지막 수정일만, 왜 날짜가 여러 개지'). 안 고쳤으면 쓴 날
        meta: [title, if (essay.photos.isNotEmpty) '사진 ${essay.photos.length}장', dateShort(essay.updatedAt)].join(metaSep),
        third: preview,
      );
}

/// 감상 읽기: 책 줄 · 제목 · 날짜 · 본문. 수정·삭제는 머리줄에서
class EssayScreen extends StatefulWidget {
  const EssayScreen({super.key, required this.id, this.year});
  final String id;

  /// 지난 책장에서 연 감상: 수정 · 삭제가 없고, 책 줄도 그해 책으로
  final int? year;

  @override
  State<EssayScreen> createState() => _EssayScreenState();
}

class _EssayScreenState extends State<EssayScreen> {
  final _model = LibraryModel.instance;

  /// 마지막으로 보인 감상(삭제하고 화면이 닫히는 동안 '찾을 수 없어요'로 바뀌지 않게 그대로 그린다)
  Essay? _shown;

  /// 사진 여러 장을 펼쳤는지(접으면 크게 보이는 사진 하나 + 작은 사진 줄)
  bool _photosOpen = false;

  /// 접었을 때 크게 보이는 사진(작은 사진을 누르면 바뀐다, 처음은 대표). 보기만 바꾸고 저장된 대표는 그대로
  int _photoAt = 0;
  bool _deleted = false;

  @override
  void initState() {
    super.initState();
    _model.addListener(_changed);
  }

  @override
  void dispose() {
    _model.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  // 공통 규칙: 갈피와 같은 말('삭제', 2026-11-19. '지우기'였다). 보고 있던 것을 지우면 화면을 닫고 토스트, 실패는 확인창(실패 처리가 없었다)
  Future<void> _delete() => appAlert(context, '이 감상을 삭제할까요?', '되돌릴 수 없어요. 별점, 한줄평, 갈피는 그대로 남아요.', [
        const AlertButton('취소', style: AlertStyle.cancel),
        AlertButton('삭제', style: AlertStyle.destructive, onPress: () async {
          final nav = Navigator.of(context);
          setState(() => _deleted = true);
          final wrote = _model.deleteEssay(widget.id);
          if (nav.canPop()) nav.pop();
          try {
            await wrote;
            if (nav.mounted) showToast(nav.context, '삭제했어요.');
          } catch (e) {
            if (nav.mounted) appAlert(nav.context, '감상을 삭제하지 못했어요', errorText(e));
          }
        }),
      ]);

  // 더 보기 메뉴: 갈피 더 보기와 같은 묶음 · 같은 이름('수정' · '삭제')
  void _menu() => showSheet<void>(
        context,
        builder: (ctx) => ListGroup(children: [
          ListItem(
            label: '수정',
            onPress: () {
              Navigator.pop(ctx);
              openEditEssay(context, widget.id);
            },
          ),
          ListItem(
            label: '삭제',
            danger: true,
            onPress: () {
              Navigator.pop(ctx);
              _delete();
            },
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final lib = _model.lib;
    final essay = lib.essays[widget.id] ?? (_deleted ? _shown : null);
    // 다른 곳에서 지웠으면 찾을 수 없음(공통 규칙 9장 틀: '○○을 찾을 수 없어요' + '돌아가기')
    if (essay == null) {
      return Screen(children: [
        Empty(title: '감상을 찾을 수 없어요', action: '돌아가기', actionKind: 'secondary', onAction: () => Navigator.of(context).maybePop()),
      ]);
    }
    _shown = essay;
    // 고친 뒤 사진 수가 줄었으면 처음(대표)으로
    final shownAt = _photoAt < essay.photos.length ? _photoAt : 0;
    final b = lib.books[essay.myBookId];
    final e = b == null ? null : lib.editions[b.editionId];
    final title = essay.title?.trim() ?? '';
    return Screen(
      // 공통 규칙: 머리줄 아이콘은 HeadIcon, 나란히는 IconRow(2026-11-19 사이가 0 → 11-26 가운데 사이 40)
      right: widget.year != null ? null : IconRow(children: [
        IconBtn(label: '감상 수정', onPress: () => openEditEssay(context, widget.id), child: const HeadIcon('PenLine')),
        IconBtn(label: '더 보기', onPress: _menu, child: const HeadIcon('MoreHorizontal')),
      ]),
      children: [
        // 공통 규칙: 책 줄은 BookRow small(2026-11-19. 제목 16 · 저자 caption이었다). 다른 책 줄처럼 누르면 책 정보(눌러도 아무 일 없었다)
        if (b != null && e != null)
          BookRow(
            cover: IgnorePointer(child: LinkedCover(lib: lib, id: b.id, width: BookRow.coverWidth(BookRowSize.small))),
            title: e.title,
            meta: authorLine(e.authors),
            onPress: () => openBook(context, b.id, year: widget.year),
          ),
        Padding(
          padding: const EdgeInsets.only(top: Space.xl),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // 감상 제목 역할(탭 첫 화면 큰 제목 title과 따로, 값은 같은 26)
            if (title.isNotEmpty) Semantics(header: true, child: Text(title, style: AppType.essayTitle)),
            Padding(padding: EdgeInsets.only(top: title.isNotEmpty ? Space.s : 0), child: MetaText(essayDateLine(essay, long: true), style: AppType.caption)),
          ]),
        ),
        // 본문: 읽는 글꼴로 넉넉한 줄 간격. 고를 수 있게만(입력 칸이 아니다)
        Padding(
          padding: EdgeInsets.only(top: Space.xl, bottom: essay.photos.isEmpty ? Space.xxl : Space.xl),
          child: SelectableText(essay.body, style: AppType.reading),
        ),
        // 사진(2026-11-30 사용자 '감상평 → 이미지 기록 추가'): 본문 아래. 한 장이면 폭 가득 원래 비율(자르지 않는다).
        // 여러 장이면 사진 하나(처음은 대표)를 크게 다 보이게 + 그 아래 작은 사진 줄(누르면 위 큰 사진이 그 사진으로) + '사진 N장 펼치기'
        // (누르면 그 자리에서 붙인 차례로 폭 가득 모두 펼치고 '접기'). 2026-12-01 사용자 댓글 '대표 사진은 다 보이고 사진 여러 개 있는 거처럼
        // 밑에 좀 있고 누르면 그걸로 바뀌다가 펼치면 다 보이기'(대표를 4:3으로 잘라 보였다). 큰 사진을 누르면 크게(갈피 사진과 같은 보기)
        if (essay.photos.length == 1)
          Padding(padding: const EdgeInsets.only(bottom: Space.xxl), child: EssayPhotoView(photo: essay.photos.first, index: 0, total: 1))
        else if (essay.photos.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.xxl),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (_photosOpen)
                for (final (i, p) in essay.photos.indexed)
                  Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : Space.m), child: EssayPhotoView(photo: p, index: i, total: essay.photos.length))
              else ...[
                EssayPhotoView(photo: essay.photos[shownAt], index: shownAt, total: essay.photos.length),
                const SizedBox(height: Space.s),
                EssayPhotoStrip(photos: essay.photos, selected: shownAt, onPress: (i) => setState(() => _photoAt = i)),
              ],
              TextLink(
                label: _photosOpen ? '접기' : '사진 ${essay.photos.length}장 펼치기',
                soft: true,
                start: true,
                onPress: () => setState(() => _photosOpen = !_photosOpen),
              ),
            ]),
          ),
      ],
    );
  }
}

/// 감상 쓰기·수정: 책(새로 쓸 때만 고른다) · 제목(선택) · 본문
class EssayEditScreen extends StatefulWidget {
  const EssayEditScreen({super.key, this.id, this.book});

  /// 수정할 감상(없으면 새로 쓴다)
  final String? id;

  /// 새로 쓸 때 정해 둔 책
  final String? book;

  @override
  State<EssayEditScreen> createState() => _EssayEditScreenState();
}

class _EssayEditScreenState extends State<EssayEditScreen> with AutoDraft {
  final _model = LibraryModel.instance;
  late final Essay? _old = widget.id == null ? null : _model.lib.essays[widget.id];
  late String? _bookId = _old?.myBookId ?? (widget.book != null && _model.lib.books[widget.book] != null ? widget.book : null);
  late String _title = _old?.title ?? '';
  late String _body = _old?.body ?? '';
  late List<EssayPhoto> _photos = [...?_old?.photos];
  bool _saving = false;
  String? _error;

  /// 사진 고르기 결과 안내(권한 꺼짐 · 못 읽음): 사진 칸 바로 아래 회색 글
  String? _photoNote;

  bool get _canSave => _bookId != null && _body.trim().isNotEmpty && !_saving;
  final _titleKey = GlobalKey(), _bodyKey = GlobalKey(); // 글 칸 한도를 넘으면 저장을 누를 때 그 칸으로
  bool get _dirty => _old == null
      ? (_title.trim().isNotEmpty || _body.trim().isNotEmpty || _photos.isNotEmpty)
      : (_title.trim() != (_old.title ?? '') || _body != _old.body || !listEquals(_photos, _old.photos));

  // ── 임시 저장(AutoDraft): 고칠 때는 고친 칸만 ──
  @override
  late final String draftKey = widget.id != null ? DraftKeys.editEssay(widget.id!) : DraftKeys.newEssay(widget.book);

  @override
  Draft? get draft {
    if (!_dirty) return null;
    final old = _old;
    return {
      if (old == null) 'book': _bookId,
      if (old == null || _title.trim() != (old.title ?? '')) 'title': _title,
      if (old == null || _body != old.body) 'body': _body,
      if (old == null ? _photos.isNotEmpty : !listEquals(_photos, old.photos)) 'photos': [for (final p in _photos) {'uri': p.uri, 'ratio': p.ratio}],
    };
  }

  @override
  void applyDraft(Draft d) {
    final book = d['book'] as String?;
    if (_old == null && book != null && _model.lib.books[book] != null) _bookId = book;
    _title = (d['title'] as String?) ?? _title;
    _body = (d['body'] as String?) ?? _body;
    final photos = d['photos'] as List?;
    if (photos != null) _photos = [for (final p in photos.cast<Map>()) EssayPhoto(p['uri'] as String, p['ratio'] as num?)];
  }

  @override
  void resetDraft() {
    if (_old == null) _bookId = widget.book != null && _model.lib.books[widget.book] != null ? widget.book : null;
    _title = _old?.title ?? '';
    _body = _old?.body ?? '';
    _photos = [...?_old?.photos];
    _photoNote = null;
  }

  Future<void> _addPhotos() async {
    final r = await pickPhotos(essayPhotoMax - _photos.length);
    if (!mounted) return;
    final fail = r.fail;
    setState(() {
      _photos = [..._photos, for (final p in r.photos) EssayPhoto(p.uri, p.width != null && p.height != null && p.height! > 0 ? p.width! / p.height! : null)];
      _photoNote = fail == null || fail.reason == 'canceled' ? null : fail.reason == 'denied' ? deniedMessage('library') : fail.message;
    });
  }

  /// 저장 전에 새로 고른 사진(앱 밖 임시 파일)을 앱 보관 폴더로 옮긴다. 이미 붙어 있던 사진은 그대로
  Future<List<EssayPhoto>> _keptPhotos() async {
    final dir = Uri.file('${(await imageDir()).path}/').toString();
    return [for (final p in _photos) p.uri.startsWith(dir) ? p : EssayPhoto(await keepImage(p.uri, 'essay'), p.ratio)];
  }

  Future<void> _save() async {
    final book = _bookId;
    if (!_canSave || book == null) return;
    if (revealOverLimit(context, [(key: _titleKey, text: _title, max: essayTitleMax), (key: _bodyKey, text: _body, max: essayBodyMax)])) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final old = _old;
      final photos = await _keptPhotos();
      if (old != null) {
        await _model.updateEssay(old.id, title: _title, body: _body, photos: photos, was: old);
        endDraft();
        if (mounted) Navigator.of(context).pop();
      } else {
        final id = await _model.addEssay(myBookId: book, title: _title, body: _body, photos: photos);
        endDraft();
        if (mounted) {
          Navigator.of(context).pushReplacement(MaterialPageRoute<void>(settings: const RouteSettings(name: '/essay'), builder: (_) => EssayScreen(id: id)));
        }
      }
    } catch (e) {
      // 공통 규칙 11장: 쓰던 글이 있는 화면의 실패는 화면 안 글(예외 원문 대신 errorText)
      if (mounted) setState(() => _error = '감상을 저장하지 못했어요. 쓴 글은 그대로 있어요. ${errorText(e)}');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lib = _model.lib;
    final b = _bookId == null ? null : lib.books[_bookId];
    final e = b == null ? null : lib.editions[b.editionId];
    // 쓰던 글 지킴: 갈피 남기기 · 갈피 수정과 같은 부품(form_parts). 새로 쓰기는 묻지 않고 임시 저장, 수정은 '수정을 그만할까요?'(공통 규칙 12장).
    // 저장 뒤 닫기는 pop이라 묻지 않는다
    final screen = Screen(
        title: _old == null ? '감상 쓰기' : '감상 수정',
        // 책을 안 골라 저장이 꺼졌으면 단추 바로 위에 이유(갈피 남기기와 같게, 공통 규칙 9장)
        footer: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_bookId == null) const Padding(padding: EdgeInsets.only(bottom: Space.s), child: NoticeText('책을 골라야 저장할 수 있어요.', center: true)),
          Btn(label: '감상 저장', size: 'xlarge', onPress: _save, busy: _saving, disabled: !_canSave),
        ]),
        children: [
          const SizedBox(height: Space.m),
          ...draftNotice(editing: _old != null),
          SelectField(
            label: '책',
            value: e?.title,
            sub: e != null && e.authors.isNotEmpty ? authorLine(e.authors) : null,
            placeholder: '책을 골라 주세요',
            // 쓴 감상의 책은 바꾸지 않는다(다른 책 감상이면 새로 쓴다)
            disabled: _old != null,
            onPress: () async {
              final r = await pickBook(context, lib, addNew: true, current: (id: _bookId));
              if (r.picked && r.id != null && mounted) setState(() => _bookId = r.id);
            },
          ),
          Field(key: _titleKey, label: '제목 (선택)', value: _title, onChange: (t) => setState(() => _title = t), placeholder: '없으면 첫 문장이 제목처럼 보여요', maxLength: essayTitleMax),
          Field(
            key: _bodyKey,
            label: '감상',
            value: _body,
            onChange: (t) => setState(() => _body = t),
            placeholder: '이 책을 읽고 남기고 싶은 생각을 적어 보세요',
            multiline: true,
            minHeight: 280,
            maxLength: essayBodyMax,
            // 사진 줄은 감상 칸 바로 아래에 붙인다(2026-12-01 사용자 댓글 '감상문 밑에 바로')
            bottom: Space.s,
          ),
          EssayPhotoField(
            photos: _photos,
            onAdd: _addPhotos,
            onRemove: (i) => setState(() {
              _photos = [..._photos]..removeAt(i);
              _photoNote = null;
            }),
            // 누른 사진이 맨 앞(대표)으로 올라간다(2026-11-30 사용자 댓글)
            onCover: (i) => setState(() => _photos = [_photos[i], for (final (k, p) in _photos.indexed) if (k != i) p]),
            note: _photoNote,
          ),
          if (_error != null) NoticeText(_error!, error: true),
        ],
      );
    return _old == null
        ? DraftGuard.keep(dirty: () => _dirty && !draftEnded, onKept: () => draftLeft(context), saving: _saving, child: screen)
        : DraftGuard.edit(dirty: () => _dirty, saving: _saving, onDiscard: endDraft, child: screen);
  }
}

/// 감상 쓰기의 사진 칸(2026-11-30 사용자 '감상평 → 이미지 기록 추가'): 감상 칸 바로 아래 옆으로 넘기는 네모 칸 한 줄
/// (맨 앞 '사진 추가' 칸(아이콘 + 'N/10', 다 차면 흐리게) → 붙인 사진, 사진마다 오른쪽 위 X). 맨 앞 사진이 대표(갈색 테 + 왼쪽 아래 '대표'),
/// 다른 사진을 누르면 그 사진이 대표로 올라간다. 2026-12-01 사용자 댓글 '대표 사진 크게보다 이게 낫다' · '감상문 밑에 바로':
/// 위에 대표 사진을 크게 보이던 칸과 '사진 선택  N/10' 이름 줄을 뺐다
class EssayPhotoField extends StatelessWidget {
  const EssayPhotoField({super.key, required this.photos, required this.onAdd, required this.onRemove, required this.onCover, this.note});
  final List<EssayPhoto> photos;
  final VoidCallback onAdd;
  final ValueChanged<int> onRemove;

  /// 그 사진을 대표(맨 앞)로
  final ValueChanged<int> onCover;
  final String? note;

  @override
  Widget build(BuildContext context) {
    const size = ControlSize.photo;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          height: size,
          // 화면 좌우 여백까지 넘겨 보이게(첫 칸은 내용 왼쪽 끝에 맞춘다)
          child: Bleed(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: Space.page),
              children: [
                _addTile(size),
                for (final (i, p) in photos.indexed) Padding(padding: const EdgeInsets.only(left: Space.s), child: _thumb(context, p, i, size)),
              ],
            ),
          ),
        ),
        if (note != null) Padding(padding: const EdgeInsets.only(top: Space.s), child: NoticeText(note!)),
      ]),
    );
  }

  Widget _addTile(double size) {
    final full = photos.length >= essayPhotoMax;
    return Semantics(
      button: true,
      enabled: !full,
      label: '사진 추가, ${photos.length}/$essayPhotoMax',
      excludeSemantics: true,
      onTap: full ? null : onAdd,
      child: Pressable(
        onPress: full ? null : onAdd,
        child: Opacity(
          opacity: full ? disabledOpacity : 1,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(color: AppColors.input, borderRadius: BorderRadius.circular(Shape.input)),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              const LucideIcon('ImagePlus', color: AppColors.icon),
              const SizedBox(height: Space.xs),
              Text('${photos.length}/$essayPhotoMax', style: AppType.caption.tnum),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _thumb(BuildContext context, EssayPhoto p, int i, double size) => SizedBox(
        width: size,
        height: size,
        child: Stack(children: [
          Positioned.fill(
            child: Semantics(
              button: true,
              label: i == 0 ? '대표 사진, 크게 보기' : '사진 ${i + 1}, 대표로 정하기',
              excludeSemantics: true,
              onTap: () => i == 0 ? showBookmarkPhoto(context, p.uri) : onCover(i),
              child: Pressable(
                onPress: () => i == 0 ? showBookmarkPhoto(context, p.uri) : onCover(i),
                child: EssayThumb(photo: p, ring: i == 0, badge: i == 0),
              ),
            ),
          ),
          // 빼기: 누르는 자리 48(오른쪽 위), 보이는 것은 어두운 작은 원 안 흰 X
          Positioned(
            top: 0,
            right: 0,
            child: Semantics(
              button: true,
              label: '사진 ${i + 1} 빼기',
              excludeSemantics: true,
              onTap: () => onRemove(i),
              child: Pressable(
                onPress: () => onRemove(i),
                child: SizedBox(
                  width: Space.hit,
                  height: Space.hit,
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Container(
                      margin: const EdgeInsets.all(Space.xs + 2),
                      width: IconSize.base,
                      height: IconSize.base,
                      decoration: const BoxDecoration(color: AppColors.scrim, shape: BoxShape.circle),
                      child: const Center(child: LucideIcon('X', size: 14, color: AppColors.white, stroke: 2.4)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ]),
      );
}

/// 감상 사진 작은 네모(쓰기 사진 줄 · 읽기 작은 사진 줄): 채워 자르고 둥근 모서리. ring이면 갈색 테(쓰기: 대표, 읽기: 지금 크게 보이는 사진),
/// badge면 왼쪽 아래 연한 '대표'
class EssayThumb extends StatelessWidget {
  const EssayThumb({super.key, required this.photo, this.ring = false, this.badge = false});
  final EssayPhoto photo;
  final bool ring, badge;

  @override
  Widget build(BuildContext context) => Container(
        foregroundDecoration: ring ? BoxDecoration(borderRadius: BorderRadius.circular(Shape.input), border: Border.all(color: AppColors.accent, width: 2)) : null,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(Shape.input),
          child: Stack(fit: StackFit.expand, children: [
            ColoredBox(color: AppColors.input, child: BookmarkPhoto(uri: photo.uri)),
            if (badge)
              Positioned(
                left: Space.xs + 2,
                bottom: Space.xs + 2,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: Space.s - 2, vertical: 1),
                  decoration: BoxDecoration(color: AppColors.bg.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(Shape.pill)),
                  child: Text('대표', style: AppType.caption.copyWith(color: AppColors.inkSub)),
                ),
              ),
          ]),
        ),
      );
}

/// 감상 읽기의 작은 사진 줄(사진이 여러 장일 때 큰 사진 아래): 쓰기 사진 줄과 같은 크기 네모, 지금 크게 보이는 사진은 갈색 테.
/// 누르면 위 큰 사진이 그 사진으로 바뀐다(2026-12-01 사용자 댓글)
class EssayPhotoStrip extends StatelessWidget {
  const EssayPhotoStrip({super.key, required this.photos, required this.selected, required this.onPress});
  final List<EssayPhoto> photos;
  final int selected;
  final ValueChanged<int> onPress;

  @override
  Widget build(BuildContext context) {
    const size = ControlSize.photo;
    return SizedBox(
      height: size,
      child: Bleed(
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: Space.page),
          children: [
            for (final (i, p) in photos.indexed)
              Padding(
                padding: EdgeInsets.only(left: i == 0 ? 0 : Space.s),
                child: Semantics(
                  button: true,
                  selected: i == selected,
                  label: '사진 ${i + 1}/${photos.length}${i == 0 ? ', 대표' : ''}, 크게 보이기',
                  excludeSemantics: true,
                  onTap: () => onPress(i),
                  child: Pressable(
                    onPress: () => onPress(i),
                    child: SizedBox(width: size, height: size, child: EssayThumb(photo: p, ring: i == selected)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 감상 읽기 화면의 사진 한 장: 폭 가득, 원래 비율, 둥근 모서리, 자르지 않는다(아주 긴 사진은 3:4 칸 안에 다 보이게 맞추고 옆은 바탕색,
/// 2026-12-01 사용자 댓글 '대표 사진은 다 보이고'). 누르면 크게
class EssayPhotoView extends StatelessWidget {
  const EssayPhotoView({super.key, required this.photo, required this.index, required this.total});
  final EssayPhoto photo;
  final int index, total;

  @override
  Widget build(BuildContext context) {
    final r = photo.ratio?.toDouble();
    final ratio = r == null || r <= 0 ? 4 / 3 : r.clamp(0.75, 3.0);
    return Semantics(
      button: true,
      image: true,
      label: total > 1 ? '감상 사진 ${index + 1}/$total, 크게 보기' : '감상 사진, 크게 보기',
      excludeSemantics: true,
      onTap: () => showBookmarkPhoto(context, photo.uri),
      child: Pressable(
        onPress: () => showBookmarkPhoto(context, photo.uri),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(Shape.card),
          child: AspectRatio(aspectRatio: ratio, child: ColoredBox(color: AppColors.input, child: BookmarkPhoto(uri: photo.uri, fit: BoxFit.contain))),
        ),
      ),
    );
  }
}
