// 책장에 꽂기 시트(2026-11-24 사용자 시안: 홈 머리 '+'를 누르면 아래에서 올라온다).
// 내 책 표지를 옆으로 넘겨 보고, 표지를 위로 끌어 책장 원하는 자리에 꽂는다(놓을 자리 계산 · 미리 보기는 책장 끌기와 같다).
// 표지를 한 번 누르면 자동 자리(책 추가의 '책장에 진열'과 같은 규칙)에 꽂는다(2026-11-27 사용자 첫 책 안내 '표지를 한 번 누르면 기존 자동 배치 방식으로').
// 누르기와 끌기는 한 손가락에서 하나만 된다(움직이면 끌기, 꾹 누르면 들기, 그대로 떼면 누르기).
// 책장에 없는 책이 앞, 이미 책장에 있는 책은 맨 끝(오른쪽)이고 표지 오른쪽 아래에 책장 표시(하단 '책장' 탭 그림). 책장에 있는 책은 끌지 않는다.
// 오른쪽 위 '새 책 찾기'는 예전 '+'가 열던 책 추가 화면(2026-11-26 사용자 '목록 보기 그거 새 책 찾기 이걸로 바꿔줘'). 끄는 동안 시트는 숨어 책장이 다 보인다(끄는 손가락은 계속 이 시트가 받는다).
// 닫기: 손잡이를 누르거나 아래로 밀기, 기기 뒤로
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../domain/library.dart';
import '../../services/sync.dart' show SyncService;
import '../../ui/book_cover.dart' show bookTitle;
import '../../ui/book_visual.dart';
import '../../ui/keep_all.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';

/// 시트에 보이는 책 한 권(책장에 있는지)
typedef PlaceItem = ({String id, bool onShelf});

/// 책장에 없는 책이 앞, 책장에 있는 책은 끝(각각 최근에 넣은 책부터). [placedNow]는 이 시트를 연 동안 꽂은 책(꽂은 차례):
/// 책장에 있으면 맨 오른쪽 끝으로 간다(2026-11-24 사용자 '넣은 책은 맨 우측으로 가서 우측 하단에 책장 표시').
/// [lead]는 고르고 돌아온 책(첫 책 안내): 책장에 없으면 맨 앞
List<PlaceItem> placeItems(Library lib, Iterable<String> ids, bool Function(String id) onShelf, {List<String> placedNow = const [], String? lead}) {
  int newer(String a, String b) => (lib.books[b]?.createdAt ?? '').compareTo(lib.books[a]?.createdAt ?? '');
  final all = ids.toSet();
  final just = [for (final id in placedNow) if (all.contains(id) && onShelf(id)) id];
  final off = [for (final id in all) if (!onShelf(id)) id]..sort((a, b) => a == lead ? -1 : b == lead ? 1 : newer(a, b));
  final on = [for (final id in all) if (onShelf(id) && !just.contains(id)) id]..sort(newer);
  return [for (final id in off) (id: id, onShelf: false), for (final id in [...on, ...just]) (id: id, onShelf: true)];
}

class PlaceSheet extends StatefulWidget {
  const PlaceSheet({
    super.key,
    required this.lib,
    required this.items,
    required this.hidden,
    required this.onDragStart,
    required this.onDragMove,
    required this.onDragEnd,
    required this.onDragCancel,
    required this.onList,
    required this.onClose,
    this.onPlace,
    this.spot,
  });
  final Library lib;
  final List<PlaceItem> items;

  /// 표지를 한 번 눌렀다: 그 책을 자동 자리에 꽂는다
  final ValueChanged<String>? onPlace;

  /// 이 책 표지에 다는 열쇠(첫 책 안내가 그 표지 자리를 재어 그 자리만 밝게 비운다)
  final ({String id, GlobalKey key})? spot;

  /// 끄는 동안 숨는다(손가락은 계속 받는다)
  final bool hidden;

  /// 표지를 들었다: 책, 손가락 자리(화면 좌표), 표지 그림(끄는 동안 손가락을 따라간다)과 크기
  final void Function(String id, Offset global, ui.Image image, Size size) onDragStart;
  final ValueChanged<Offset> onDragMove;
  final VoidCallback onDragEnd, onDragCancel, onClose;

  /// '새 책 찾기'. 없으면 단추를 두지 않는다(지난해 책장: 새로 찾은 책은 지금 책장에 들어간다)
  final VoidCallback? onList;

  @override
  State<PlaceSheet> createState() => _PlaceSheetState();
}

class _PlaceSheetState extends State<PlaceSheet> {
  final _covers = <String, GlobalKey>{};

  /// 이 손가락이 표지를 들었는지(들기 전 취소는 알리지 않는다)
  bool _lifted = false;

  void _start(String id, Offset global) {
    final box = _covers[id]?.currentContext?.findRenderObject();
    if (box is! RenderRepaintBoundary || _lifted) return;
    final image = box.toImageSync(pixelRatio: MediaQuery.devicePixelRatioOf(context));
    _lifted = true;
    widget.onDragStart(id, global, image, box.size);
  }

  void _move(Offset global) {
    if (_lifted) widget.onDragMove(global);
  }

  void _end() {
    if (!_lifted) return;
    _lifted = false;
    widget.onDragEnd();
  }

  void _cancel() {
    if (!_lifted) return;
    _lifted = false;
    widget.onDragCancel();
  }

  /// 표지 줄 높이를 잡는 보이지 않는 한 칸: 표지 + 선반 판 자리 + 제목 한 줄(글자 크기에 따라). 표지가 모두 같은 크기라 한 칸이면 된다
  Widget _rowProbe() {
    final rect = coverRect(null, null, CoverSize.place, uniform: true);
    return ExcludeSemantics(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(height: rect.h + rect.edge * 2 + Space.s + shelfPlankBelow(rect)),
        Text(keepAll(' '), maxLines: 1, style: AppType.bookGridTitle),
      ]),
    );
  }

  Widget _item(PlaceItem it) {
    final lib = widget.lib;
    final title = bookTitle(lib, it.id) ?? '';
    final key = _covers.putIfAbsent(it.id, GlobalKey.new);
    final rect = coverRect(null, null, CoverSize.place, uniform: true);
    final cover = Stack(clipBehavior: Clip.none, children: [
      // 이미 책장에 있는 책: 표지 밑 선반 판(내 책 격자와 같은 표시, 2026-11-25 사용자 '원 안 책장 아이콘 말고 책 밑에 선반 디자인').
      // 들어 올리는 그림(RepaintBoundary)에는 들어가지 않게 표지 뒤에 따로
      if (it.onShelf) shelfPlankUnder(rect),
      // 모두 같은 크기 틀(가장 큰 책에 맞춰 아래로 정렬하면 작은 책 위가 크게 비었다)
      RepaintBoundary(key: key, child: BookVisual(lib: lib, id: it.id, width: CoverSize.place, uniform: true)),
    ]);
    final spot = widget.spot;
    final shown = spot != null && spot.id == it.id ? KeyedSubtree(key: spot.key, child: cover) : cover;
    final body = SizedBox(
      width: CoverSize.place,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        shown,
        SizedBox(height: Space.s + shelfPlankBelow(rect)),
        Text(keepAll(title), maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: AppType.bookGridTitle),
      ]),
    );
    if (it.onShelf) {
      return Semantics(container: true, label: '$title, 책장에 있어요', excludeSemantics: true, child: body);
    }
    // 위아래로 끌거나 꾹 눌러 들면 책장으로(옆으로 밀면 목록이 넘어간다). 그대로 떼면 자동 자리에 꽂는다(끌기 · 들기가 이기면 누르기는 오지 않는다)
    final place = widget.onPlace;
    void tap() {
      if (!_lifted) place?.call(it.id);
    }

    return Semantics(
      container: true,
      button: place != null,
      label: place != null ? '$title, 눌러서 꽂거나 위로 끌어 책장에 꽂기' : '$title, 위로 끌어 책장에 꽂기',
      excludeSemantics: true,
      onTap: place == null ? null : tap,
      child: GestureDetector(
        onTap: place == null ? null : tap,
        onVerticalDragStart: (d) => _start(it.id, d.globalPosition),
        onVerticalDragUpdate: (d) => _move(d.globalPosition),
        onVerticalDragEnd: (_) => _end(),
        onVerticalDragCancel: _cancel,
        onLongPressStart: (d) => _start(it.id, d.globalPosition),
        onLongPressMoveUpdate: (d) => _move(d.globalPosition),
        onLongPressEnd: (_) => _end(),
        onLongPressCancel: _cancel,
        child: body,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.paddingOf(context);
    final items = widget.items;
    return IgnorePointer(
      ignoring: widget.hidden,
      child: AnimatedOpacity(
        opacity: widget.hidden ? 0 : 1,
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 150),
        child: Container(
          decoration: const BoxDecoration(
            color: AppColors.bg,
            borderRadius: BorderRadius.vertical(top: Radius.circular(Shape.sheet)),
            boxShadow: [BoxShadow(color: Color(0x1A6F5843), blurRadius: 16, offset: Offset(0, -2))],
          ),
          padding: EdgeInsets.only(bottom: pad.bottom + Space.l),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            // 손잡이: 누르거나 아래로 밀면 닫는다
            Semantics(
              button: true,
              label: '책장에 꽂기 닫기',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onClose,
                onVerticalDragEnd: (d) {
                  if ((d.primaryVelocity ?? 0) > 0) widget.onClose();
                },
                // 손잡이 칸 16: 시트 위 끝에서 8에 막대, 바로 아래 제목 줄(공용 시트 appSheet와 같은 자리).
                // 2026-11-25 사용자 '책장에 꽂기 위에 간격이 너무 긴데 하단 팝업창 높이 좀만 내려': 칸 24(막대가 가운데)였다. 시트가 8 낮아지고 막대 ~ 제목 글자 틈이 약 18 → 12
                child: SizedBox(
                  height: Space.l,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(top: Space.s),
                      child: Container(width: 38, height: 4.5, decoration: BoxDecoration(color: AppColors.line, borderRadius: BorderRadius.circular(3))),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.page),
              child: Row(children: [
                Expanded(child: Semantics(header: true, child: Text('책장에 꽂기', style: AppType.heading))),
                if (widget.onList case final list?) TextLink(label: '새 책 찾기', soft: true, onPress: list),
              ]),
            ),
            // 제목 줄(누르는 높이 48이라 글 아래 약 8이 이미 빈다) ~ 표지 8: 2026-11-25 사용자 '하단 팝업창 높이 좀만 내려'(16이었다).
            // 표지 밑 선반 판 몫이 아래에 더 붙어 시트가 다시 높아지지 않게 여기서 줄인다
            const SizedBox(height: Space.s),
            if (items.isEmpty)
              Padding(padding: const EdgeInsets.symmetric(horizontal: Space.page), child: EmptyLine(SyncService.instance.firstPull ? '내 책장을 가져오는 중이에요' : '아직 내 책이 없어요'))
            else
              // 보이는 표지만 만든다(책이 많으면 시트를 열 때와 끄는 동안 프레임마다 전부 다시 만들었다, 2026-12-17 QA)
              Stack(children: [
                _rowProbe(),
                Positioned.fill(
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: Space.page),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(width: Space.l),
                    itemBuilder: (_, i) => Align(alignment: Alignment.bottomCenter, child: _item(items[i])),
                  ),
                ),
              ]),
          ]),
        ),
      ),
    );
  }
}
