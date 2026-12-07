// 책 태그 붙이기(2026-11-30 사용자 '내 책 → 태그 느낌으로 유저가 추가하고 필터에서 선택(복수선택 가능)해서 해당되는 책 보여주기').
// 책 정보 › 내 기록의 태그 줄에서 연다: 새 태그 칸(키보드 '완료' 또는 '추가'), 그 아래 서재의 모든 태그 칩(이 책에 붙은 것은 고른 칩).
// 칩을 누르면 바로 붙이고 뗀다(따로 저장 단추 없음). 태그를 붙인 책이 하나도 없으면 그 태그는 목록에서 사라진다
library;

import 'package:flutter/material.dart';

import '../../domain/library.dart';
import '../../store/library_model.dart';
import '../../ui/kit.dart';

/// 책 하나의 태그 붙이기 시트
Future<void> showTagSheet(BuildContext context, String bookId) => showSheet<void>(
      context,
      title: '태그',
      description: '태그를 붙이면 내 책 › 필터에서 골라 볼 수 있어요.',
      scroll: true,
      builder: (_) => _TagSheet(bookId: bookId),
    );

class _TagSheet extends StatefulWidget {
  const _TagSheet({required this.bookId});
  final String bookId;

  @override
  State<_TagSheet> createState() => _TagSheetState();
}

class _TagSheetState extends State<_TagSheet> {
  final _model = LibraryModel.instance;
  String _draft = '';
  String? _note;

  /// 시트를 연 동안 보인 태그(떼어도 칩이 사라지지 않게: 마지막 책에서 떼면 서재 목록에서 빠지지만 다시 누를 수 있다)
  late final List<String> _shown = {
    ...?_model.lib.books[widget.bookId]?.tags,
    for (final t in libraryTags(_model.lib)) t.name,
  }.toList();

  List<String> get _mine => _model.lib.books[widget.bookId]?.tags ?? const [];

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

  void _toggle(String t) {
    final mine = _mine;
    if (!mine.contains(t) && mine.length >= tagMaxPerBook) {
      setState(() => _note = '태그는 한 책에 $tagMaxPerBook개까지 붙일 수 있어요.');
      return;
    }
    setState(() => _note = null);
    _model.setTags(widget.bookId, mine.contains(t) ? [for (final x in mine) if (x != t) x] : [...mine, t]);
  }

  void _add() {
    final t = tidyTag(_draft);
    if (t == null) return;
    setState(() {
      _draft = '';
      if (!_shown.contains(t)) _shown.insert(0, t);
    });
    if (!_mine.contains(t)) _toggle(t);
  }

  @override
  Widget build(BuildContext context) {
    final mine = _mine;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Field(
            label: '새 태그',
            showLabel: false,
            value: _draft,
            placeholder: '새 태그 이름',
            hint: '$tagMaxChars자까지',
            // 태그가 아직 없으면 칸 아래 '20자까지' 바로 밑에 완료 단추(2026-12-06 사용자 '버튼 위쪽이 좀 비어있는 거 같은데': 칸 아래 28 + 16이 비었다)
            bottom: _shown.isEmpty ? 0 : Space.xl,
            onChange: (v) => setState(() => _draft = v),
            onSubmit: (_) => _add(),
          ),
        ),
        const SizedBox(width: Space.s),
        Btn(label: '추가', kind: 'secondary', size: 'large', disabled: tidyTag(_draft) == null, onPress: _add),
      ]),
      if (_shown.isNotEmpty) ...[
        const SheetLabel('내 태그'),
        TagChipRows(chips: [
          for (final t in _shown) TagChip(label: t, selected: mine.contains(t), onPress: () => _toggle(t)),
        ]),
      ],
      if (_note != null) Padding(padding: const EdgeInsets.only(top: Space.s), child: NoticeText(_note!)),
      SizedBox(height: _shown.isEmpty ? Space.block : Space.l),
      Btn(label: '완료', size: 'xlarge', onPress: () => Navigator.of(context).pop()),
      const SizedBox(height: Space.s),
    ]);
  }
}
