import 'package:flutter/material.dart';

import '../../store/entitlement_store.dart';
import '../../store/placement_store.dart';
import '../../ui/alert.dart' show appAlert;
import '../../ui/feedback.dart' show errorText, showToast;
import '../../ui/kit.dart' show Btn, Space, showSheet;
import '../iap/shelf_purchase_sheet.dart' show showShelfPurchase;
import 'locked_rows.dart';

/// 잠긴 선반과 스토어에서 올해 책장에 선반을 더 여는 공통 경로.
Future<void> showShelfAccess(BuildContext context, {int? fallbackShelfCount}) async {
  final placement = PlacementStore.instance;
  if (placement.layout == null && fallbackShelfCount == null) {
    try {
      await placement.ensure();
    } catch (e) {
      if (context.mounted && ModalRoute.of(context)?.isCurrent != false) {
        appAlert(context, '책장을 불러오지 못했어요', errorText(e));
      }
      return;
    }
    if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) return;
  }
  final shelves = placement.layout?.shelves.length ?? fallbackShelfCount;
  if (shelves == null) return;
  final year = liveShelfYear();
  final paid = iapOn ? EntitlementStore.instance.shelvesFor(year) : 0;
  final openable = openableShelfCount(shelves, paid);
  if (openable == 0 && iapOn && lockedShelfCount(shelves) > 0 && purchasableShelfCount(paid) > 0) {
    final bought = await showShelfPurchase(context, year: year);
    if (bought && context.mounted && liveShelfYear() == year) {
      await showShelfAccess(context, fallbackShelfCount: fallbackShelfCount);
    }
    return;
  }
  if (openable == 0) {
    appAlert(
      context,
      '선반 더 열기',
      iapOn
          ? '선반 $shelfSlots칸을 모두 열었어요.\n책장에 없는 책은 내 책에 그대로 보관돼요.'
          : '선반은 $freeShelfSlots칸까지 쓸 수 있어요. 더 여는 기능은 준비하고 있어요.\n책장에 없는 책은 내 책에 그대로 보관돼요.',
    );
    return;
  }
  await showSheet<void>(
    context,
    title: '선반 한 칸 더 열기',
    description: '책을 더 진열할 수 있는 선반이 한 칸 늘어나요. 지금 열 수 있는 선반은 $openable칸이에요.',
    builder: (ctx) => Padding(
      padding: const EdgeInsets.only(top: Space.s),
      child: Btn(
        label: '선반 열기',
        size: 'xlarge',
        onPress: () async {
          Navigator.pop(ctx);
          Object? err;
          var ok = false;
          try {
            ok = await placement.addShelf();
          } catch (e) {
            err = e;
          }
          if (!context.mounted) return;
          if (ok) {
            showToast(context, '선반을 열었어요.');
          } else {
            appAlert(context, '선반을 열지 못했어요', err == null ? '잠시 뒤 다시 시도해 주세요.' : errorText(err));
          }
        },
      ),
    ),
  );
}
