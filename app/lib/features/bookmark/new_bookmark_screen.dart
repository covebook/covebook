// 갈피 남기기(지금 앱 app/bookmark/new.tsx, 2026-11-05 사용자 '찍고 나야지 문장을 쓰는 것 아닌가'): 책 → 사진 버튼 → 문장 → 쪽수 → 메모 순서.
// - 문장은 바로 적어도 되고, '페이지 찍기'(앱 안 카메라) · '사진 고르기'를 하면 자르기 없이 '문장 고르기'로 가서 남길 구절을 손가락으로 긋는다
//   (2026-12-01 사용자 시안). 고른 구절만 문장 칸에 채우고, 고친 뒤 저장한다. 인식은 기기 안에서 사진 하나에 한 번(사진은 밖으로 보내지 않는다),
//   인식하지 못한 부분을 지어내지 않는다. 사진은 원본 구도 그대로 흰 테두리 · 테이프로 보이고, 형광펜은 문장 고르기에서만 그린다.
// - 사진을 고른 뒤 '사진만 저장'을 켜면 글자 없이 종이·테이프 갈피 모양의 사진으로 저장한다. 끄면 원본 사진을 함께 보관할지 고른다.
// 저장에 실패하면 글·사진을 그대로 두고 다시 시도할 수 있다. 적던 것은 자동으로 임시 저장하고 다시 열면 이어 쓴다(ui/auto_draft, 2026-12-17)
// 2026-11-16 QA 은서: 사진만 저장이면 숨은 인식 글을 저장하지 않는다(F2). 처음 방식은 사진 줄 모양으로 고르고(시면 줄바꿈 그대로, F6),
// 줄 끝 낱말 잇기를 고를 수 있다(F5). 사진의 쪽번호는 쪽수 칸이 비면 채운다. 고친 글은 방식을 바꿔도 지키고 다시 나누는 길을 알린다(F8).
// 비교하기 쉽게 사진은 잘라 내지 않고 다 보인다(F9). 저장할 때 첫 줄 들여쓰기를 지킨다(F10). 빈 결과·책 없음은 이유를 보인다(F14·F15).
// 줄바꿈 설정은 고른 구절의 줄을 잇는 방식이다(전체 인식과 같은 규칙)
// 2026-12-01 댓글: 사진 메뉴 '사진 자르기'(원본 위에서 자르고, 저장하면 원본도 기기에 남겨 갈피 수정에서 다시 자르거나 원본으로 돌린다).
// '밤티다' 댓글: 테이프는 얇고 연하게, 메뉴 '⋯'는 사진 밖 오른쪽 위 회색, 문장 칸은 흰 바탕 회색 테에 글 높이만큼, 사진과 문장 사이 28
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../services/qa_probe.dart';
import '../../domain/library.dart' show authorLine, markMemoMax, markTextMax;
import '../../domain/ocr_select.dart';
import '../../domain/ocr_text.dart';
import '../../domain/photo_crop.dart';
import '../../services/photo_crop_file.dart' show keepCropSource;
import '../../services/photos.dart' show PhotoFail, PhotoOk;
import '../../store/files.dart' show keepImage;
import '../../store/library_model.dart';
import '../../ui/alert.dart';
import '../../ui/feedback.dart' show errorText, showToast;
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'book_picker.dart' show pickBook;
import 'bookmark_detail_screen.dart' show BookmarkDetailScreen;
import 'form_parts.dart';
import 'mark_text.dart';
import 'page_camera_screen.dart';
import 'photo_crop_screen.dart';
import 'photo_plate.dart';
import 'sentence_pick_screen.dart';

/// 갈피 남기기 열기. book: 고른 책, session: 독서를 끝내고 저장한 기록에서 왔을 때 그 기록(갈피에 연결), photoOnly: '사진 갈피'로
Future<void> openNewBookmark(BuildContext context, {String? book, String? session, String? text, String? page, bool photoOnly = false, num? boardX, num? boardY}) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
      settings: const RouteSettings(name: '/bookmark/new'),
      builder: (_) => NewBookmarkScreen(book: book, session: session, text: text, page: page, photoOnly: photoOnly, boardX: boardX, boardY: boardY),
    ));

/// 타이머 위에서 아래에서 올라오는 시트로 갈피 남기기(2026-12-16 사용자 '갈피추가 누르면 밑에서 올라오는 느낌으로 갈피 추가할 수 있고').
/// 내용 · 저장은 화면과 같다. 저장하면 시트만 닫고 토스트를 띄운다: 읽던 타이머로 돌아와 이어 읽는다(화면은 새 갈피를 연다)
Future<void> openNewBookmarkSheet(BuildContext context, {String? book}) async {
  final id = await showSheet<String>(context, title: newBookmarkTitle, fit: true, maxHeight: 0.92, closeButton: true, drag: false, builder: (_) => NewBookmarkScreen(book: book, sheet: true));
  if (id != null && context.mounted) showToast(context, '갈피를 남겼어요.');
}

const newBookmarkTitle = '갈피 남기기';

class NewBookmarkScreen extends StatefulWidget {
  const NewBookmarkScreen({super.key, this.sheet = false, this.book, this.session, this.text, this.page, this.photoOnly = false, this.boardX, this.boardY, this.pickPage, this.repickPage, this.cropPage = cropPagePhoto});
  final String? book, session, text, page;
  final bool photoOnly;
  final num? boardX, boardY;

  /// 시트 안에 넣은 모양(제목 줄은 시트가 그린다). 저장하면 새 갈피 id로 닫힌다
  final bool sheet;

  /// 시험용: 페이지 찍기 · 사진 고르기 대신(from: camera · library) · 문장 다시 고르기 대신
  final Future<PagePick?> Function(String from)? pickPage;
  final Future<PagePick?> Function(String uri, OcrScan? scan, Span? span)? repickPage;

  /// 사진 자르기(시험에서 바꾼다)
  final Future<PageCrop?> Function(BuildContext context, {required String uri, Size? size, OcrScan? scan, PageSource? source}) cropPage;

  @override
  State<NewBookmarkScreen> createState() => _NewBookmarkScreenState();
}

typedef _Photo = ({String uri, double? ratio});

class _NewBookmarkScreenState extends State<NewBookmarkScreen> with AutoDraft {
  final _model = LibraryModel.instance;
  late String? _bookId = widget.book != null && _model.lib.books[widget.book] != null ? widget.book : null;
  late String _text = widget.text ?? '';
  late String _page = widget.page ?? '';
  String _memo = '';
  _Photo? _photo;
  late bool _photoOnly = widget.photoOnly;
  bool _keepPhoto = true; // 글자로 저장할 때 원본 사진도 함께 보관
  final _textKey = GlobalKey(), _memoKey = GlobalKey(); // 글 칸 한도를 넘으면 저장을 누를 때 그 칸으로
  LineMode _lineMode = LineMode.join;
  WordJoin _words = WordJoin.auto;
  bool _modeChosen = false; // 사용자가 방식을 고르면 다음 사진도 그 방식으로(안 고르면 사진 줄 모양으로 짐작)

  /// 문장 고르기에서 받은 인식 결과(사진 하나에 한 번)와 고른 구절. 구절이 없으면 직접 적기 · 사진만 저장
  OcrScan? _scan;
  OcrLayout? _layout;
  Span? _span;

  /// 자른 사진이면 그 원본(원본 사진 · 인식 · 자르기). 저장하면 원본도 기기에 남긴다
  PageSource? _source;

  /// 마지막으로 고른 구절로 채운 글. 칸 글이 이것과 다르면 사용자가 고친 것(방식을 바꿔도 덮어쓰지 않는다)
  String? _generated;
  bool _modeNote = false; // 고친 글이 있는데 방식을 바꿨다: '그대로 둬요·다시 나누기' 안내
  int? _photoPage; // 사진에서 찾아 쪽수 칸에 넣은 쪽번호
  ({String text, bool error})? _msg; // 사진을 넣지 못한 이유(권한 거부는 회색 안내, 오류는 빨강)
  String? _saveError;
  bool _saving = false;

  /// 문장 칸(고른 구절로 채울 때 바꾼다)
  int _textVersion = 0;

  bool get _asPhoto => _photo != null && _photoOnly;
  bool get _canSave => _bookId != null && !_saving && (_asPhoto || _text.trim().isNotEmpty);
  bool get _dirty => _text.trim().isNotEmpty || _memo.trim().isNotEmpty || _photo != null;
  // ── 임시 저장(AutoDraft) ── 사진의 글자 인식과 고른 구절은 남기지 않는다(다시 열면 '사진에서 문장 고르기'로 또 고를 수 있다)
  String? _session;

  @override
  late final String draftKey = DraftKeys.newBookmark(widget.book);

  @override
  Draft? get draft {
    if (!_dirty) return null;
    final p = _photo;
    return {
      'book': _bookId,
      'session': widget.session ?? _session,
      'text': _text,
      'page': _page,
      'memo': _memo,
      'photoOnly': _photoOnly,
      'keepPhoto': _keepPhoto,
      if (p != null) 'photos': [{'uri': p.uri, 'ratio': p.ratio}],
    };
  }

  @override
  void applyDraft(Draft d) {
    final book = d['book'] as String?;
    if (book != null && _model.lib.books[book] != null) _bookId = book;
    _session = d['session'] as String?;
    _text = (d['text'] as String?) ?? '';
    _page = (d['page'] as String?) ?? '';
    _memo = (d['memo'] as String?) ?? '';
    final photos = (d['photos'] as List?) ?? const [];
    _photo = photos.isEmpty ? null : (uri: (photos.first as Map)['uri'] as String, ratio: ((photos.first as Map)['ratio'] as num?)?.toDouble());
    _photoOnly = d['photoOnly'] == true && _photo != null;
    _keepPhoto = d['keepPhoto'] != false;
    _generated = null;
    _textVersion++;
  }

  @override
  void resetDraft() {
    _bookId = widget.book != null && _model.lib.books[widget.book] != null ? widget.book : null;
    _session = null;
    _text = widget.text ?? '';
    _page = widget.page ?? '';
    _memo = '';
    _photo = null;
    _source = null;
    _scan = null;
    _layout = null;
    _span = null;
    _generated = null;
    _photoPage = null;
    _modeNote = false;
    _photoOnly = widget.photoOnly;
    _keepPhoto = true;
    _textVersion++;
  }

  bool get _edited => _generated == null ? _text.trim().isNotEmpty : _text != _generated;

  void _setText(String t) => setState(() {
        _text = t;
        _textVersion++;
      });

  void _fill(String t) {
    _generated = t;
    _setText(t);
  }

  /// 앨범 칸에 보일 사진: 이 앱에서 마지막으로 남긴 페이지 사진
  String? get _lastPagePhoto {
    final marks = _model.lib.bookmarks.values.where((b) => b.photoUri != null && !b.photoUri!.startsWith('http')).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return marks.isEmpty ? null : marks.first.photoUri;
  }

  /// 페이지 찍기 → 문장 고르기, 또는 사진 고르기 → 문장 고르기(2026-12-01 시안: 자르기 단계 없음). 사진만 저장이면 문장 고르기를 건너뛴다
  Future<void> _fromPhoto(String from) async {
    // 빠르게 두 번 누르면 사진 고르기 창이 이미 떠 있다는 오류 글이 떴다(2026-12-17 QA)
    if (_picking) return;
    _picking = true;
    try {
      await _pickFrom(from);
    } finally {
      _picking = false;
    }
  }

  bool _picking = false;

  Future<void> _pickFrom(String from) async {
    final pick = widget.pickPage;
    PagePick? r;
    if (pick != null) {
      r = await pick(from);
    } else if (from == 'camera') {
      r = await openPageCamera(context, pickText: !_photoOnly, albumThumb: _lastPagePhoto);
    } else {
      final p = await pickAlbumPhoto();
      if (!mounted) return;
      switch (p) {
        case PhotoFail(:final reason, :final message):
          final notice = photoFailNotice(from, reason, message);
          if (notice != null) setState(() => _msg = notice);
          return;
        case PhotoOk(:final uri, :final width, :final height):
          final ratio = width != null && height != null && height > 0 ? width / height : null;
          r = _photoOnly ? (uri: uri, ratio: ratio, scan: null, span: null, photoOnly: true, source: null) : await openSentencePick(context, uri: uri, ratio: ratio);
      }
    }
    if (!mounted || r == null) return;
    _apply(r);
  }

  /// 같은 사진에서 문장을 다시 고른다(인식은 다시 돌리지 않는다)
  Future<void> _repick() async {
    final p = _photo;
    if (p == null) return;
    final pick = widget.repickPage;
    final r = pick != null ? await pick(p.uri, _scan, _span) : await openSentencePick(context, uri: p.uri, ratio: p.ratio, scan: _scan, span: _span, source: _source);
    if (!mounted || r == null) return;
    _apply(r);
  }

  /// 사진 자르기(원본 위에서, 인식은 옮긴다). 고른 구절은 같은 글자로 옮기고 문장 칸 글은 그대로 둔다
  Future<void> _cropPhoto() async {
    final p = _photo;
    if (p == null) return;
    final r = _scan?.result;
    final c = await widget.cropPage(context, uri: p.uri, size: r != null && r.width > 0 && r.height > 0 ? Size(r.width.toDouble(), r.height.toDouble()) : null, scan: _scan, source: _source);
    if (!mounted || c == null) return;
    final layout = c.scan == null ? null : OcrLayout(c.scan!);
    final span = carrySpan(_span, from: _layout, fromSource: _source, to: layout, toSource: c.source);
    setState(() {
      _photo = (uri: c.uri, ratio: c.size.height > 0 ? c.size.width / c.size.height : p.ratio);
      _source = c.source;
      // 원본의 글자 인식이 없던 사진이면 비운다(앞 사진의 글자 자리를 쓰지 않는다)
      _scan = c.scan;
      _layout = layout;
      _span = span;
    });
  }

  void _apply(PagePick r) {
    final scan = r.scan;
    final res = scan?.result;
    // 사진 비율은 인식이 돌려 세운 크기로(사진 머리의 가로 · 세로는 돌림 정보를 안 따를 수 있다)
    final ratio = res != null && res.width > 0 && res.height > 0 ? res.width / res.height : r.ratio;
    final layout = scan == null ? null : (identical(scan, _scan) ? _layout : OcrLayout(scan));
    final span = r.span;
    // 다른 사진으로 바꾸고 문장을 고르지 않았으면 앞 사진에서 채운 글 · 쪽번호를 비운다(손으로 적거나 고친 것은 둔다, 2026-12-17 QA)
    final stale = _photo != null && r.uri != _photo!.uri && span == null && _generated != null && !_edited;
    final stalePage = _photo != null && r.uri != _photo!.uri && _photoPage != null && _page.trim() == '$_photoPage';
    setState(() {
      if (stale) {
        _text = '';
        _generated = null;
        _textVersion++;
      }
      if (stalePage) {
        _page = '';
        _photoPage = null;
      }
      _photo = (uri: r.uri, ratio: ratio);
      _source = r.source;
      _scan = scan;
      _layout = layout;
      _span = span;
      _photoOnly = r.photoOnly;
      _msg = null;
      _modeNote = false;
      if (res != null) {
        if (!_modeChosen) _lineMode = guessLineMode(res);
        // 쪽수 칸이 비었거나 앞 사진에서 넣은 그대로면 이 사진의 쪽번호로
        final page = readOcr(res, _lineMode, words: _words).page;
        if (page != null && (_page.trim().isEmpty || _page.trim() == '$_photoPage')) {
          _page = '$page';
          _photoPage = page;
        }
      }
    });
    // 고른 구절로 칸을 채운다(직접 적거나 고친 글은 덮지 않는다: 다시 고르면 고친 글을 버릴지 묻는다)
    if (span != null && layout != null) {
      final t = layout.text(span, _lineMode, words: _words);
      if (!_edited) {
        _fill(t);
      } else if (t != _text) {
        appAlert(context, '고친 글을 바꿀까요?', '새로 고른 문장으로 칸을 채워요. 고친 곳은 사라져요.', [
          const AlertButton('그대로 두기', style: AlertStyle.cancel),
          AlertButton('바꾸기', style: AlertStyle.destructive, onPress: () => _fill(t)),
        ]);
      }
    }
  }

  void _choosePhotoOnly(bool on) => setState(() => _photoOnly = on);

  void _changeLineMode(LineMode m) {
    setState(() {
      _lineMode = m;
      _modeChosen = true;
    });
    _reflow();
  }

  void _changeWords(WordJoin w) {
    setState(() => _words = w);
    _reflow();
  }

  String? get _spanText {
    final l = _layout, s = _span;
    return l == null || s == null ? null : l.text(s, _lineMode, words: _words);
  }

  // 방식이 바뀌면 고치지 않은 글만 다시 잇는다. 고친 글은 그대로 두고 안내한다(QA F8)
  void _reflow() {
    final t = _spanText;
    if (t == null) return;
    if (_edited) {
      setState(() => _modeNote = true);
    } else {
      _fill(t);
    }
  }

  Future<void> _redo() => appAlert(context, '고친 글을 버리고 다시 나눌까요?', '고른 문장을 고른 방식으로 다시 채워요. 고친 곳은 사라져요.', [
        const AlertButton('그대로 두기', style: AlertStyle.cancel),
        AlertButton('다시 나누기', style: AlertStyle.destructive, onPress: () {
          final t = _spanText;
          if (t == null) return;
          setState(() => _modeNote = false);
          _fill(t);
        }),
      ]);

  /// 사진만 저장인데 손으로 적거나 고친 문장이 있으면 묻는다(문장 칸이 접혀 있어 적은 글이 말없이 사라졌다, 2026-12-17 QA).
  /// 사진에서 읽은 그대로인 글은 묻지 않고 뺀다
  void _onSave() {
    if (_canSave && _asPhoto && _edited && _text.trim().isNotEmpty) {
      appAlert(context, '적은 문장도 함께 저장할까요?', '사진만 저장하면 문장 칸에 적은 글은 남지 않아요.', [
        AlertButton('함께 저장', onPress: () {
          _choosePhotoOnly(false);
          _save();
        }),
        AlertButton('사진만 저장', onPress: _save),
        const AlertButton('취소', style: AlertStyle.cancel),
      ]);
    } else {
      _save();
    }
  }

  Future<void> _save() async {
    final bookId = _bookId;
    if (!_canSave || bookId == null) return;
    if (revealOverLimit(context, [if (!_asPhoto) (key: _textKey, text: _text, max: markTextMax), (key: _memoKey, text: _memo, max: markMemoMax)])) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final n = num.tryParse(_page.trim());
      final p = _photo;
      final photoUri = p != null && (_asPhoto || _keepPhoto) ? await keepImage(p.uri, 'page') : null;
      // 자른 사진이면 원본도 기기에 남긴다(갈피 수정에서 다시 자르기 · 원본으로). 못 남겨도 갈피는 저장한다
      final src = _source;
      if (photoUri != null && src != null) {
        try {
          await keepCropSource(photoUri, src.uri, src.crop);
        } catch (e) {
          debugPrint('[crop] 원본을 남기지 못함 $e');
        }
      }
      final s = widget.session ?? _session;
      final session = s != null && _model.lib.sessions[s]?.myBookId == bookId ? s : null;
      final id = await _model.addBookmark(
        myBookId: bookId,
        // 사진만 저장이면 숨은 인식 글은 저장하지 않는다(QA F2). 글은 앞 빈 줄·끝 공백만 정리(F10)
        text: _asPhoto ? '' : tidyMarkText(_text),
        page: n != null && n > 0 ? n.round() : null,
        memo: _memo.trim().isEmpty ? null : tidyMarkText(_memo),
        photoUri: photoUri,
        photoRatio: photoUri != null ? p?.ratio : null,
        sessionId: session,
        // 갈피 보드의 '+ 갈피'에서 왔으면 그때 보던 곳의 빈 자리에 붙인다. 그 밖에는 자리를 비워 두면 보드가 자동으로 놓는다
        boardX: widget.boardX,
        boardY: widget.boardY,
      );
      endDraft();
      if (!mounted) return;
      if (widget.sheet) return Navigator.of(context).pop(id);
      Navigator.of(context).pushReplacement(MaterialPageRoute<void>(settings: const RouteSettings(name: '/bookmark'), builder: (_) => BookmarkDetailScreen(id: id)));
    } catch (e) {
      // 적은 글·사진은 이 화면에 그대로 있다
      // 공통 규칙 11장: 예외 원문 대신 errorText(다시 시도 안내가 들어 있다)
      if (mounted) {
        setState(() {
          _saveError = '갈피를 저장하지 못했어요. 적은 내용과 사진은 그대로 있어요. ${errorText(e)}';
          _saving = false;
        });
      }
    }
  }


  @override
  Widget build(BuildContext context) => qaProbe('newmark', _qaBuild(context));

  Widget _qaBuild(BuildContext context) {
    final lib = _model.lib;
    final b = _bookId == null ? null : lib.books[_bookId];
    final e = b == null ? null : lib.editions[b.editionId];
    final photo = _photo;
    // 공통 규칙: 쓰던 글 지킴은 갈피 수정·감상과 같은 부품(2026-11-19)
    // 책을 안 골라 저장이 꺼졌으면 단추 바로 위에 이유를 보인다(QA F15, 공통 규칙 9장 NoticeText · 마침표)
    final footer = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_bookId == null) const Padding(padding: EdgeInsets.only(bottom: Space.s), child: NoticeText('책을 골라야 저장할 수 있어요.', center: true)),
      Btn(label: '갈피 저장', size: 'xlarge', onPress: _onSave, busy: _saving, disabled: !_canSave),
    ]);
    final children = [
      if (!widget.sheet) const SizedBox(height: Space.m),
      ...draftNotice(),
      SelectField(
        label: '책',
        value: e?.title,
        sub: e != null && e.authors.isNotEmpty ? authorLine(e.authors) : null,
        placeholder: '책을 골라 주세요',
        onPress: () async {
          final r = await pickBook(context, lib, addNew: true, current: (id: _bookId));
          if (r.picked && r.id != null && mounted) setState(() => _bookId = r.id);
        },
      ),
      if (photo == null)
        Padding(
          padding: const EdgeInsets.only(bottom: Space.l),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(padding: const EdgeInsets.only(bottom: Space.s), child: WordText('페이지를 찍고 남길 문장을 그으면 아래에 채워요.', style: AppType.sub)),
            Row(children: [
              Expanded(child: Btn(label: '페이지 찍기', kind: 'secondary', size: 'medium', onPress: () => _fromPhoto('camera'))),
              const SizedBox(width: Space.s),
              Expanded(child: Btn(label: '사진 고르기', kind: 'secondary', size: 'medium', onPress: () => _fromPhoto('library'))),
            ]),
            if (_msg case final msg?) NoticeText(msg.text, error: msg.error),
          ]),
        )
      else
        _photoSection(context, photo),
      // 사진이 있으면 '문장' 이름 줄 오른쪽에 '사진만 저장'(2026-11-21 갈피 남기기 시안). 사진만 저장이면 문장 칸은 접는다
      if (photo != null) _textHead(),
      if (photo != null && !_photoOnly) ..._pickParts(),
      if (!_asPhoto)
        // 갈피 수정과 같은 칸(form_parts). 사진이 있으면 이름은 위 줄이 대신한다
        KeyedSubtree(
          key: _textKey,
          child: Field(
          key: ValueKey(('text', _textVersion)),
          label: markTextLabel,
          showLabel: photo == null,
          value: _text,
          onChange: (t) {
            _text = t;
            setState(() {});
          },
          placeholder: markTextHint,
          multiline: true,
          // 사진 아래 문장 칸은 흰 바탕 회색 테에 글 높이만큼(시안). 사진 없이 적을 때는 다른 칸과 같은 회색 칸 160
          outlined: photo != null,
          minHeight: photo != null ? markTextPickedHeight : markTextHeight,
          maxLength: markTextMax,
        ),
        ),
      // 줄바꿈 설정: 고른 구절의 줄을 어떻게 이을지(시트에서 고른다. 칸 두 줄을 늘 펼쳐 두지 않는다, 시안)
      if (photo != null && !_photoOnly && _span != null) ...[
        ListItem(label: '줄바꿈 설정', value: _lineLabel, chevron: true, onPress: _lineSheet),
        if (_modeNote && _edited) ...[
          const NoticeText('고친 글은 그대로 둬요. 고른 방식으로 다시 나누려면 아래 \'다시 나누기\'를 눌러 주세요. 고친 곳은 사라져요.'),
          TextLink(label: '다시 나누기', onPress: _redo, start: true),
        ],
      ],
      if (photo != null && !_photoOnly) ListItem(label: '원본 사진도 보관', right: Toggle(label: '원본 사진도 보관', value: _keepPhoto, onChange: (v) => setState(() => _keepPhoto = v))),
      if (photo != null) const SizedBox(height: Space.l),
      Field(
        label: '쪽수 (선택)',
        unit: '쪽',
        value: _page,
        onChange: (t) => setState(() => _page = t),
        number: true,
        digits: pageDigits,
        hint: _photoPage != null && _page.trim() == '$_photoPage' ? '사진의 쪽번호를 넣었어요' : null,
      ),
      Field(key: _memoKey, label: markMemoLabel, value: _memo, onChange: (t) => setState(() => _memo = t), placeholder: markMemoHint, multiline: true, minHeight: markMemoHeight, maxLength: markMemoMax),
      if (_saveError != null) NoticeText(_saveError!, error: true),
    ];
    return DraftGuard.keep(
      dirty: () => _dirty && !draftEnded,
      onKept: () => draftLeft(context),
      saving: _saving,
      child: widget.sheet
          ? Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Flexible(child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: children))),
              const SizedBox(height: Space.s),
              footer,
            ])
          : Screen(title: newBookmarkTitle, footer: footer, children: children),
    );
  }

  /// 사진을 넣은 뒤: 테이프로 붙인 사진 + 오른쪽 아래 '⋯'(문장 다시 고르기 · 다시 찍기 · 다른 사진 · 사진 빼기)
  Widget _photoSection(BuildContext context, _Photo photo) {
    final width = MediaQuery.sizeOf(context).width;
    return Padding(
      // 사진과 '문장' 줄 사이 28(시안, 16이라 답답했다)
      padding: const EdgeInsets.only(bottom: Space.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // 사진(눌러서 크게 보기). 사진만 저장이면 이 모양 그대로 저장된다. 글로 남길 때는 원본 구도 그대로(자르지 않음, QA F9 · 2026-12-01 시안 폭)
        Center(
          child: PhotoWithMenu(
            // 글로 남길 때 폭 280(시안), 세로로 긴 사진은 높이 약 320에 맞춰 좁힌다(문장 칸이 화면 아래로 밀리지 않게).
            // 양옆에 사진 메뉴 '⋯' 자리(PhotoWithMenu.side)를 남긴다(360 폭 기기에서 232)
            plate: PhotoPlate(
              uri: photo.uri,
              ratio: photo.ratio,
              width: math.min(_photoOnly ? 300 : math.min(280, 320 * (photo.ratio ?? 0.75).clamp(0.5, 2.0)), width - Space.page * 2 - PhotoWithMenu.side * 2),
              seed: 'new',
              whole: !_photoOnly,
              lightTape: true,
            ),
            onPickText: _photoOnly ? null : _repick,
            onCrop: _cropPhoto,
            onCamera: () => _fromPhoto('camera'),
            onLibrary: () => _fromPhoto('library'),
            onRemove: () => setState(() {
              _photo = null;
              _source = null;
              _scan = null;
              _layout = null;
              _span = null;
              _modeNote = false;
            }),
          ),
        ),
        if (_msg case final msg?) NoticeText(msg.text, error: msg.error, center: true),
      ]),
    );
  }

  /// '문장' 이름 줄: 왼쪽 이름, 오른쪽 '사진만 저장' 스위치(줄 전체가 아니라 오른쪽 글자 + 스위치만 누른다)
  Widget _textHead() => Padding(
        padding: const EdgeInsets.only(bottom: Space.xs),
        child: Row(children: [
          Expanded(child: ExcludeSemantics(child: Text(markTextLabel, style: AppType.label))),
          Semantics(
            container: true,
            toggled: _photoOnly,
            label: '사진만 저장',
            onTap: () => _choosePhotoOnly(!_photoOnly),
            excludeSemantics: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _choosePhotoOnly(!_photoOnly),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: Space.hit),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text('사진만 저장', style: AppType.sub),
                  const SizedBox(width: Space.s),
                  IgnorePointer(child: Toggle(label: '사진만 저장', value: _photoOnly, onChange: (_) {})),
                ]),
              ),
            ),
          ),
        ]),
      );

  /// 줄바꿈 설정 값 이름(시안 '자동으로 잇기')
  String get _lineLabel => _lineMode == LineMode.keep
      ? '줄바꿈 그대로'
      : switch (_words) {
          WordJoin.auto => '자동으로 잇기',
          WordJoin.attach => '붙여 잇기',
          WordJoin.space => '띄어 잇기',
        };

  /// 줄바꿈 설정 시트: 하나 고르기 넷(줄 끝 낱말을 알아서 · 붙여 · 띄어 잇기, 줄바꿈 그대로(시)). 고르면 바로 닫히고 글을 다시 나눈다
  Future<void> _lineSheet() => showSheet<void>(
        context,
        title: '줄바꿈 설정',
        description: '사진의 줄이 바뀐 곳을 어떻게 이을지 골라요.',
        builder: (ctx) {
          void pick(LineMode m, [WordJoin? w]) {
            Navigator.pop(ctx);
            if (w != null && w != _words) _changeWords(w);
            if (m != _lineMode) _changeLineMode(m);
          }

          final join = _lineMode == LineMode.join;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            FilterOption(label: '자동으로 잇기', sub: '낱말 가운데서 끊긴 곳만 붙여요', selected: join && _words == WordJoin.auto, onPress: () => pick(LineMode.join, WordJoin.auto)),
            FilterOption(label: '붙여 잇기', selected: join && _words == WordJoin.attach, onPress: () => pick(LineMode.join, WordJoin.attach)),
            FilterOption(label: '띄어 잇기', selected: join && _words == WordJoin.space, onPress: () => pick(LineMode.join, WordJoin.space)),
            FilterOption(label: '줄바꿈 그대로', sub: '시처럼 사진의 줄을 그대로 둬요', selected: !join, onPress: () => pick(LineMode.keep)),
          ]);
        },
      );

  /// 사진 아래: 고른 구절이 없으면 '사진에서 문장 고르기'(직접 적기로 왔거나 사진만 저장을 끈 때), 흐릿하게 읽힌 줄 안내
  List<Widget> _pickParts() {
    final l = _layout, s = _span;
    final unsure = l != null && s != null ? lowConfidenceLines(l.part(s)) : 0;
    return [
      if (s == null) Padding(padding: const EdgeInsets.only(bottom: Space.xs), child: TextLink(label: '사진에서 문장 고르기', onPress: _repick, start: true)),
      // 흐릿하게 읽힌 줄이 있으면 사진과 견줘 보라고 알린다(읽은 글을 사진과 비교해 고치는 화면)
      if (unsure > 0) Padding(padding: const EdgeInsets.only(bottom: Space.s), child: NoticeText('흐릿하게 읽힌 줄이 $unsure개 있어요. 사진을 누르면 크게 볼 수 있어요.')),
    ];
  }
}
