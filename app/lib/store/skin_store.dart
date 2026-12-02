// 고른 스킨 저장(지금 앱 boot-store 'shelf-skin': 기기 키·값 저장소, 같은 키·같은 글자 '선반,틀,벽지')
// 저장하는 것은 사용자가 고른 조합이다. 구독(플러스)으로 쓰는 모양을 골라 둔 채 구독이 끝나면 고른 값은 그대로 두고
// 화면에는 그 부분만 기본 모양으로 보인다. 다시 구독하면 고른 모양으로 돌아온다(ADR-0002 D12)
library;

import '../db/kv_store.dart';
import '../scene_config/skin.dart';
import 'entitlement_store.dart';

const _key = 'shelf-skin';

/// 사용자가 고른 조합(저장된 값). 화면에 보이는 조합(skinChoice)과 다를 수 있다
SkinChoice _wanted = defaultSkin;
SkinChoice get wantedSkin => _wanted;

/// 지금 이 조합을 쓸 수 없는지: 결제를 켠 빌드에서 구독하지 않은 사람이 구독 모양을 고른 경우
bool skinLocked(SkinChoice c, {bool on = iapOn, bool? plus}) => on && skinPaid(c) && !(plus ?? EntitlementStore.instance.plus);

/// 고른 조합이 화면에 보일 모양
SkinChoice shownSkin(SkinChoice wanted, {bool on = iapOn, bool? plus}) => skinLocked(wanted, on: on, plus: plus) ? freeSkin(wanted) : wanted;

/// 시작할 때 저장된 스킨을 읽어 쓴다(책장을 굽기 전에)
Future<void> loadSkin() async {
  final c = SkinChoice.parse(await KvStore.get(_key));
  if (c == null) return;
  _wanted = c;
  setSkin(shownSkin(c));
}

Future<void> saveSkin(SkinChoice c) {
  _wanted = c;
  return KvStore.set(_key, c.key);
}

/// 구독 상태가 바뀌었을 때 보이는 모양을 다시 맞춘다. 모양이 바뀌었으면 true(부른 쪽이 책장을 다시 굽는다)
bool syncSkinEntitlement() {
  final next = shownSkin(_wanted);
  if (next == skinChoice) return false;
  return setSkin(next);
}
