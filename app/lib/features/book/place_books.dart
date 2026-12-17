// 책을 책장에 놓기(지금 앱 features/book/place-books.ts + NoRoomSheet): 전체 책·책 정보·책 추가가 같이 쓴다. 책 정보는 그대로, 배치만 바꾼다.
// - 이미 책장에 있는 책은 건너뛴다. 다른 책을 옮기거나 눕혀 끼워 넣지 않는다(빈 자리에만).
// - 자리가 모자라면 묻는다: 선반 한 칸 더 열기(무료 세 칸까지) 또는 '보관만 하기'(책장에 없는 책으로). 무료 칸을 다 열었으면 보관하고
//   '책장이 꽉 찼다'고 사실대로 알린다(2026-11-15 QA: '무료로'는 곧 돈 받겠다는 뜻으로 읽혔고, 꽉 찬 뒤 '언제든 진열'은 틀린 말이었다).
//   바깥을 누르거나 닫으면 보관한다(책이 사라지지 않게)
library;

import 'package:flutter/material.dart';

import '../../domain/layout.dart' show placementOf;
import '../../scene_config/skin.dart' show skinPlank;
import '../../store/bookcase_store.dart';
import '../../store/library_model.dart';
import '../../store/placement_store.dart';
import '../../ui/book_visual.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../home/locked_rows.dart' show allowedShelfSlots, openableShelfCount;
import '../../services/iap.dart' show IapKit, IapService;
import '../../store/entitlement_store.dart';

/// 놓을 수 있는 만큼 놓는다(놓은 책, 자리가 없어 남은 책, 빈 자리를 찾고도 확정에서 거절된 책이 있었는지)
Future<({List<String> placed, List<String> left, bool blocked})> placeBooks(Iterable<String> ids) async {
  final s = PlacementStore.instance;
  await s.ensure();
  final placed = <String>[], left = <String>[];
  var blocked = false;
  for (final id in ids) {
    if (placementOf(s.layout!, id) != null) continue;
    final ok = await s.placeOnShelf(id);
    (ok ? placed : left).add(id);
    if (!ok && s.lastBlocked) blocked = true;
  }
  return (placed: placed, left: left, blocked: blocked);
}

/// 놓아 보고, 남은 책이 있으면 선반 한 칸 더 열기 / 보관만 하기를 고르게 한다.
/// 끝나면 (놓은 수, 보관만 한 수, 무료 칸이 다 차서 보관했는지, 빈 자리가 있는데 놓지 못했는지: 결과 문구는 keptTitle·keptNote)
Future<({int placed, int kept, bool full, bool blocked})> placeWithChoice(BuildContext context, List<String> ids) async {
  final s = PlacementStore.instance;
  var total = 0;
  var rest = ids;
  var afterNewShelf = false;
  while (true) {
    final r = await placeBooks(rest);
    total += r.placed.length;
    if (r.left.isEmpty) return (placed: total, kept: 0, full: false, blocked: false);
    Future<({int placed, int kept, bool full, bool blocked})> keep(bool full, {bool blocked = false}) async {
      for (final id in r.left) {
        await s.addToDrawer(id);
      }
      return (placed: total, kept: r.left.length, full: full, blocked: blocked);
    }

    // 빈 자리가 있는데 확정에서 거절됐다(저장된 배치가 어긋났을 때): 꽉 찬 것이 아니니 '꽉 차서'라고 하지 않고, 선반을 더 열어도 소용없어 묻지 않는다
    // (2026-12-16 QA: 칸 셋이 거의 빈 채 '책장이 꽉 차서 4권은 내 책에 보관했어요')
    if (r.blocked) return keep(false, blocked: true);
    // 새 빈 선반에도 한 권도 못 놓았으면(선반보다 큰 책) 더 묻지 않는다(선반이 끝없이 늘지 않게). 무료 칸을 다 열었으면 보관
    if (afterNewShelf && r.placed.isEmpty) return keep(false);
    final free = openableShelfCount(s.layout!.shelves.length, iapOn ? EntitlementStore.instance.shelves : 0);
    if (free == 0 || !context.mounted) return keep(free == 0);
    final open = await _askNoRoom(context, r.left, free);
    if (open != true || !await s.addShelf()) return keep(false);
    rest = r.left;
    afterNewShelf = true;
  }
}

/// 지난해 책장을 고치는 동안 한 권 꽂기(2026-12-17). 자리가 없으면 올해 책장처럼 선반을 열지 묻는다: 그해에 산 칸까지다
/// (세 칸을 사고 한 칸만 연 채 해가 바뀌면 남은 칸을 열 길이 없었다). 꽂았으면 true, 자리가 없으면 false, 열지 않기로 했으면 null
Future<bool?> placeInYear(BuildContext context, PlacementStore s, int year, String id) async {
  if (await s.placeOnShelf(id)) return true;
  final free = s.lastBlocked ? 0 : openableShelfCount(s.layout!.shelves.length, iapOn ? EntitlementStore.instance.shelvesFor(year) : 0);
  if (free == 0 || !context.mounted) return false;
  if (await _askNoRoom(context, [id], free) != true) return null;
  return await s.addShelf() && await s.placeOnShelf(id);
}

/// 책장에 못 놓고 보관했을 때 결과 제목·설명(책 추가 결과·전체 책 진열이 같이 쓴다)
String keptTitle({required bool full}) => full ? '책장이 꽉 차서 내 책에 보관했어요' : '내 책에만 보관했어요';
/// 꽉 찼을 때 칸 수는 지금 쓸 수 있는 칸(무료 칸 + 산 칸, '꽉 참' 판단과 같은 값). 2026-12-16 전에는 무료 세 칸으로 고정이었다
String keptNote({required bool full}) => full
    ? '선반 ${allowedShelfSlots(iapOn ? EntitlementStore.instance.shelves : 0)}칸이 다 찼어요. 책장에서 책을 빼면 그 자리에 진열할 수 있어요.'
    : '책장에는 아직 없어요. 내 책에서 진열할 수 있어요.';

/// 자리가 없을 때 전용 시트: 진열하려던 책이 선반 판 위에 서 있고, 아래에서 선반을 열거나 보관한다. true = 선반 열기. free: 더 열 수 있는 칸 수
Future<bool?> _askNoRoom(BuildContext context, List<String> ids, int free) {
  final lib = LibraryModel.instance.lib;
  final shown = [for (final id in ids) if (lib.books[id] != null) id].take(3).toList();
  final rest = ids.length - shown.length;
  return showSheet<bool>(
    context,
    title: '책장에 빈 자리가 없어요',
    description: '${ids.length}권을 진열할 자리가 없어요. 선반을 한 칸 더 열까요? 지금 열 수 있는 선반은 $free칸이에요.',
    builder: (ctx) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Semantics(
        label: '진열하려던 책 ${ids.length}권',
        excludeSemantics: true,
        child: Padding(
          padding: const EdgeInsets.only(top: Space.s, bottom: Space.xl),
          child: Column(children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 100),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                for (final (i, id) in shown.indexed) ...[
                  if (i > 0) const SizedBox(width: Space.m),
                  SizedBox(width: CoverSize.place, child: BookVisual(lib: lib, id: id, width: CoverSize.place)),
                ],
                if (rest > 0) Padding(padding: const EdgeInsets.only(left: Space.m, bottom: Space.xs), child: Text('외 $rest권', style: AppType.sub)),
              ]),
            ),
            // 선반 판(지금 책장 판 색), 좌우로 조금 넓게
            LayoutBuilder(
              builder: (_, box) => SizedBox(
                height: 8,
                child: OverflowBox(
                  maxWidth: box.maxWidth + Space.xs * 2,
                  child: Container(height: 8, decoration: BoxDecoration(color: Color(0xFF000000 | skinPlank.color), borderRadius: BorderRadius.circular(2))),
                ),
              ),
            ),
          ]),
        ),
      ),
      Btn(label: '선반 열고 진열하기', size: 'xlarge', onPress: () => Navigator.pop(ctx, true)),
      SubAction(label: '보관만 하기', onPress: () => Navigator.pop(ctx, false)),
    ]),
  );
}

/// 환불로 구매한 선반 칸이 줄었으면 그 칸을 닫는다(ADR-0002 D13, 2026-11-19 정환: 무료 세 칸은 건드리지 않고,
/// 잠기는 칸은 책을 다 빼고 아직 안 연 선반처럼 잠근다). 뺀 책은 내 책에 보관된다. 옮긴 책 수를 돌려준다.
/// 서버에서 이번 실행에 받은 상태로만 한다: 기기에 남긴 지난번 값이나 받기 전의 0으로 선반을 닫지 않는다
Future<int> enforceShelfLimit() async {
  final e = EntitlementStore.instance;
  if (!iapOn || !IapService.instance.synced) return 0;
  final s = PlacementStore.instance;
  await s.ensure();
  int allowed() => allowedShelfSlots(e.shelves);
  if (s.layout!.shelves.length <= allowed()) return 0;
  // 새해: 지난해 책장을 남기기 전에 닫으면 산 선반과 그 책이 빠진 모습이 지난해로 남는다. 남긴 뒤 홈이 다시 부른다(2026-12-17 QA)
  if (await BookcaseStore.instance.dueYear() != null) return 0;
  // 이번 실행에 받은 값도 몇 시간 전 것일 수 있다: 다른 기기에서 방금 산 선반을 낡은 값으로 닫지 않게, 닫기 바로 앞에서 새로 받아 견준다.
  // 서버에 닿지 못하면 닫지 않는다(다음에 상태를 받을 때 다시 부른다). 받은 값을 넣으면 알림이 이 함수를 또 부르므로 한 번에 하나만(2026-12-17 QA)
  if (_checkingLimit) return 0;
  _checkingLimit = true;
  try {
    final account = e.accountToken;
    final Object? me;
    try {
      me = await IapKit.call('GET', '/iap/me');
    } catch (_) {
      return 0;
    }
    // 기다리는 사이 로그아웃했거나 계정이 바뀌었으면 앞 계정의 답이다
    if (me is! Map<String, dynamic> || !IapService.instance.synced || e.accountToken != account) return 0;
    e.apply(me);
    if (s.layout!.shelves.length <= allowed()) return 0;
    return await s.closeShelvesBeyondLimit(allowed());
  } finally {
    _checkingLimit = false;
  }
}

bool _checkingLimit = false;
