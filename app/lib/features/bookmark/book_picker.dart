// 책 고르기 시트 하나(docs/design/DESIGN.md 13장, 지금 앱 features/bookmark/BookPicker.tsx에서 시작): 앱에서 책을 하나 고르는 시트는 모두 이것.
// 갈피 남기기 · 감상 쓰기 · 독서 끝 · 기록 수정 · 읽기 장면(내 책 전부, 최근 읽은 책 먼저)과 기록 탭 거르기 · 갈피 보드 · 통계(고를 책을 정해 준다)가
// 같은 모양: 제목 '책 고르기', 지금 고른 것은 고르는 원, '모든 책'은 책이 아니라 맨 위 하나 고르기 줄, 책이 많으면 검색, 검색 0건 안내(2026-11-19 공통 규칙: 세 벌이었다).
// '책 없이 읽기'와 여러 권 고르기(읽기 목록에 추가)는 2026-12-23 사용자 '책없이 읽음 항목 없애고'로 뺐다: 읽기 목록에는 책이 저절로 오른다
library;

// 읽기 상태 이름은 features/book/labels.dart(책장 홈 파일들이 이 파일에서 가져다 써서 다시 내보낸다)
export '../book/labels.dart' show statusLabel;
import '../book/labels.dart' show statusLabel;
import 'package:flutter/material.dart';

import '../book/add_book_screen.dart' show openAddBook;

import '../../domain/library.dart';
import '../../domain/reading.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../stats/stats_widgets.dart';


/// 고를 책이 이보다 많으면 위에 검색칸(기록 탭 책 고르기가 쓰던 기준)
const _searchFrom = 5;

/// 한 권 고르기: 고른 책 id(모든 책이면 null)를 돌려준다. 닫으면 (picked: false)
/// - current: 지금 고른 것((id: null)은 모든 책 · 아직 책 없음). 주면 줄마다 고르는 원, 고른 줄은 채운 원
/// - books: 고를 책(순서 그대로). 없으면 숨기지 않은 내 책 전부(최근 읽은 책 먼저). meta: 책 줄 둘째 줄(없으면 '저자 | 읽기 상태')
/// - all: 맨 위 '모든 책' 줄(고르면 null, allSub는 그 아래 작은 글)
/// - addNew: 맨 위 '+ 새 책 등록'(책 추가로 갔다가 등록한 책을 고른 것으로 돌아온다). 책을 기록에 잇는 고르기(갈피 · 감상 · 읽기 장면 · 독서 끝 · 기록 수정)는
///   모두 켠다(2026-11-21 사용자 '여기는 왜 책 추가 없어'). 이미 있는 기록을 거르는 고르기(기록 탭 · 통계)는 끈다.
///   holdNew: 새로 등록한 책을 책장에 진열하지 않고 들고 온다(첫 책 꽂기, openAddBook hold)
Future<({bool picked, String? id})> pickBook(
  BuildContext context,
  Library lib, {
  bool addNew = false,
  ({String? id})? current,
  List<String>? books,
  String Function(String id)? meta,
  bool all = false,
  String? allSub,
  String? description,
  bool holdNew = false,
}) async {
  final r = await showSheet<({bool picked, String? id})>(
    context,
    title: '책 고르기',
    description: description,
    // 검색할 때는 시트가 화면 맨 위까지 올라간다(_Picker가 높이를 다 쓴다, 2026-11-20 사용자). 평소에는 목록 길이만큼
    maxHeight: 0.95,
    fit: true,
    builder: (ctx) => _Picker(
      lib: lib,
      current: current,
      books: books,
      meta: meta,
      all: all,
      allSub: allSub,
      onPick: (id) => Navigator.pop(ctx, (picked: true, id: id)),
      onAddNew: addNew ? () => Navigator.pop(ctx, (picked: false, id: _addNew)) : null,
    ),
  );
  if (r?.id == _addNew && context.mounted) {
    final id = await openAddBook(context, pick: !holdNew, hold: holdNew);
    return id != null ? (picked: true, id: id) : (picked: false, id: null);
  }
  return r ?? (picked: false, id: null);
}

const _addNew = '\u0000new';

class _Picker extends StatefulWidget {
  const _Picker({
    required this.lib,
    this.onPick,
    this.onAddNew,
    this.current,
    this.books,
    this.meta,
    this.all = false,
    this.allSub,
  });
  final Library lib;
  final ValueChanged<String?>? onPick;
  final VoidCallback? onAddNew;
  final ({String? id})? current;
  final List<String>? books;
  final String Function(String id)? meta;
  final bool all;
  final String? allSub;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  String _q = '';

  /// 검색칸에 초점이 있다(검색 중): 시트를 화면 위까지 키운다
  bool _searchFocus = false;

  void _choose(String? id) => widget.onPick?.call(id);

  /// 고른 줄인지(id null = 모든 책). current를 받았을 때만 안다
  bool _on(String? id) => widget.current != null && widget.current!.id == id;

  /// 책 줄: BookRow 작게 하나가 이름 · 고른 상태 · 누르기를 함께 가진다(바깥에 이름을 또 달아 두 번 읽혔다, 2026-11-19).
  /// 지금 고른 것을 받았으면 오른쪽에 고르는 원
  Widget _book(String id) {
    final lib = widget.lib;
    final b = lib.books[id]!;
    final e = lib.editions[b.editionId];
    final title = e?.title ?? '';
    final meta = widget.meta?.call(id) ?? [if (e != null && e.authors.isNotEmpty) authorLine(e.authors), statusLabel[b.status]!].join(metaSep);
    final marks = widget.current != null;
    return BookRow(
      cover: IgnorePointer(child: LinkedCover(lib: lib, id: id, width: BookRow.coverWidth(BookRowSize.small))),
      title: title,
      meta: meta,
      trailing: marks ? RadioMark(on: _on(id)) : null,
      label: [title, ...meta.split(metaSep)].where((s) => s.isNotEmpty).join(', '),
      selected: marks ? _on(id) : null,
      onPress: () => _choose(id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final List<String> ids;
    if (widget.books != null) {
      ids = [for (final id in widget.books!) if (lib.books.containsKey(id)) id];
    } else {
      // 숨긴 책(연도 책장에만 남긴 책)은 고를 책에서 뺀다(지금 앱 서재에는 숨긴 책이 없다)
      final recent = [for (final id in recentBookIds(lib)) if (lib.books[id]?.hiddenAt == null) id];
      ids = [...recent, ...lib.books.keys.where((id) => !recent.contains(id) && lib.books[id]!.hiddenAt == null)];
    }
    final t = _q.trim();
    // 제목과 저자에서 찾는다. 판은 한 번만 찾는다(두 번 찾다 판이 없으면 'null' 글자가 검색에 걸렸다, 2026-11-19)
    bool hit(String id) {
      final e = lib.editions[lib.books[id]!.editionId];
      return e != null && '${e.title} ${e.authors.join(' ')}'.contains(t);
    }

    final list = [for (final id in ids) if (t.isEmpty || hit(id)) id];
    // 검색 중이면 시트가 높이를 다 쓴다(맨 위까지): 목록이 남은 높이를 채운다
    final tall = _searchFocus || t.isNotEmpty;
    final listView = ListView(shrinkWrap: !tall, keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, children: [
          if (widget.onAddNew != null)
            Semantics(
              button: true,
              label: '새 책 등록',
              onTap: widget.onAddNew,
              excludeSemantics: true,
              child: Pressable(
                onPress: widget.onAddNew,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: Space.hit),
                  // 회색 글자(갈색은 주요 단추 · 고른 것에만, 2026-11-20 사용자 '갈색 말고 그냥 회색으로')
                  child: Padding(padding: const EdgeInsets.symmetric(vertical: Space.m), child: Text('+ 새 책 등록', style: AppType.row.copyWith(color: AppColors.inkSoft))),
                ),
              ),
            ),
          // '모든 책'은 책이 아니라 조건이라 하나 고르기 줄(표지 자리 없이)
          if (widget.all) FilterOption(label: '모든 책', sub: widget.allSub, selected: _on(null), onPress: () => _choose(null)),
          for (final id in list) _book(id),
          // 공통 규칙 11장: 검색 0건은 검색어를 넣은 제목(다시 찾을 칸이 바로 위에 있어 본문 없음)
          if (list.isEmpty && t.isNotEmpty)
            Empty(title: '‘$t’에 맞는 책이 없어요')
          else if (ids.isEmpty && widget.books == null)
            const Empty(title: '내 책이 없어요', body: '먼저 책을 추가해 주세요.'),
        ]);
    final search = ids.length > _searchFrom;
    // 제목 아래 검색칸은 Space.s 아래에서 시작한다(2026-11-21 사용자 '책 고르기랑 간격이 여기서도 원래 그런가')
    return Column(mainAxisSize: tall ? MainAxisSize.max : MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (search)
        Padding(
          padding: const EdgeInsets.only(top: Space.s, bottom: Space.s),
          child: Focus(
            onFocusChange: (f) => setState(() => _searchFocus = f),
            child: SearchField(value: _q, onChange: (v) => setState(() => _q = v), placeholder: '제목, 저자', label: '책 찾기'),
          ),
        ),
      // 줄 사이 선 없이
      if (tall) Expanded(child: listView) else Flexible(child: listView),
      // 줄을 누르면 닫힌다. 시트에 '닫기' 단추를 두지 않는다(밖 누르기 · 내려 닫기, 공통 규칙 7장)
    ]);
  }
}
