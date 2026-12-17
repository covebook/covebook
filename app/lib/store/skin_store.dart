// 고른 스킨 저장(지금 앱 boot-store 'shelf-skin': 기기 키·값 저장소, 같은 키·같은 글자 '선반,틀,벽지'). 고른 값은 계정에도 저장한다(store/account_prefs)
// 저장하는 것은 사용자가 고른 조합이다. 구독(플러스)으로 쓰는 모양을 골라 둔 채 구독이 끝나면 고른 값은 그대로 두고
// 화면에는 그 부분만 기본 모양으로 보인다. 다시 구독하면 고른 모양으로 돌아온다(ADR-0002 D12)
library;

import '../db/kv_store.dart';
import '../scene_config/skin.dart';
import 'account_prefs.dart';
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

/// from: 고르기 전에 화면에 보이던 조합. 주면 바뀐 부분(선반 · 틀 · 벽지)만 고른 값에 합친다
/// (2026-12-17 QA: 구독이 끝나 기본 모양으로 보이는 동안 무료 벽지를 바꾸면, 저장해 둔 구독 선반이 기본값으로 덮여 다시 구독해도 돌아오지 않았다)
Future<void> saveSkin(SkinChoice c, {SkinChoice? from}) {
  _wanted = from == null
      ? c
      : SkinChoice(
          plank: c.plank == from.plank ? _wanted.plank : c.plank,
          frame: c.frame == from.frame ? _wanted.frame : c.frame,
          wall: c.wall == from.wall ? _wanted.wall : c.wall,
        );
  AccountPrefs.instance.mark(skinPref, _wanted.key).ignore();
  return KvStore.set(_key, _wanted.key);
}

/// 계정에서 받은 조합(store/adopt_prefs). 화면에 보이는 모양은 홈이 바꾼다(syncSkinEntitlement). 이 앱이 모르는 조합이면 false
Future<bool> adoptSkin(String raw) async {
  final c = SkinChoice.parse(raw);
  if (c == null || c == _wanted) return false;
  _wanted = c;
  await KvStore.set(_key, c.key);
  return true;
}

/// 로그아웃: 다음 계정이 앞 계정의 모양을 이어받지 않게 기본 모양으로(저장본은 local_reset이 지웠다)
void resetSkin() {
  _wanted = defaultSkin;
  setSkin(defaultSkin);
}

/// 잠긴 모양을 미리 보는 중(shown)에 next를 골랐을 때, 미리 보기를 끝내도 남길 조합: 이번에 바꾼 부분이 무료면 saved에 합친다
SkinChoice keepFree(SkinChoice saved, SkinChoice shown, SkinChoice next) => SkinChoice(
      plank: next.plank != shown.plank && !paidPlanks.contains(next.plank) ? next.plank : saved.plank,
      frame: next.frame != shown.frame && !paidFrames.contains(next.frame) ? next.frame : saved.frame,
      wall: next.wall != shown.wall && !paidWalls.contains(next.wall) ? next.wall : saved.wall,
    );

/// 구독 상태나 고른 값이 바뀌었을 때 보이는 모양을 다시 맞춘다. 모양이 바뀌었으면 true(부른 쪽이 책장을 다시 굽는다)
bool syncSkinEntitlement() {
  final next = shownSkin(_wanted);
  if (next == skinChoice) return false;
  return setSkin(next);
}
