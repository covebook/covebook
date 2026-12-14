import 'package:flutter/material.dart';

import '../../services/cover_colors.dart' show shelfRefresh;
import '../../store/entitlement_store.dart';
import '../../store/placement_store.dart';
import '../../ui/kit.dart';
import '../home/locked_rows.dart' show lockedShelfCount, openableShelfCount;
import '../home/shelf_access.dart' show showShelfAccess;
import 'plan_screen.dart' show openPlans;

Future<void> openStore(BuildContext context) => Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(settings: const RouteSettings(name: '/store'), builder: (_) => const _StoreScreen()),
    );

class _StoreScreen extends StatelessWidget {
  const _StoreScreen();

  @override
  Widget build(BuildContext context) {
    final entitlements = EntitlementStore.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([entitlements, shelfRefresh]),
      builder: (context, _) {
        final year = liveShelfYear();
        final shelves = PlacementStore.instance.layout?.shelves.length;
        final full = shelves != null && lockedShelfCount(shelves) == 0;
        final openable = shelves == null ? 0 : openableShelfCount(shelves, entitlements.shelvesFor(year));
        return Screen(title: '스토어', children: [
          ListGroup(children: [
            ListItem(label: '책장한켠 플러스', sub: '유료 벽지와 선반 색을 쓸 수 있어요.', chevron: true, onPress: () => openPlans(context)),
            ListItem(
              label: '올해 추가 선반',
              sub: full
                  ? '$year년 책장의 선반을 모두 열었어요.'
                  : openable > 0
                      ? '$year년 책장에 지금 열 수 있는 선반이 $openable칸 있어요.'
                      : '$year년 책장에 추가할 선반을 확인해요.',
              chevron: !full,
              onPress: full ? null : () => showShelfAccess(context),
            ),
          ]),
        ]);
      },
    );
  }
}
