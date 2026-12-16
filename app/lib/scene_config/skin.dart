// 책장 겉모습(스킨)과 손으로 정한 모양 값. 옛 RN 앱(커밋 4f9e1d9) app/src/scene-config/skin.ts를 옮긴 것(값은 커밋된 것 그대로).
// 스킨은 실행 중에 바꾼다(스토어): 색·재질과 그 스킨의 빛 맞추기 값(gen/skin_lights.g.dart 표)을 함께.
// Flutter는 벽 있는 책장(틀 있음)만 둔다: 옆 벽이 있어 책이 선반 밖으로 떨어지지 않는다(떨어짐 물리를 뺐다)
library;

import '../gen/skin_lights.g.dart';

/// 재질: 나무 · 칠 · 벽지
enum SkinMat { wood, paint, wallpaper }

class SkinPart {
  const SkinPart(this.name, this.color, this.mat);
  final String name;
  final int color; // 0xRRGGBB
  final SkinMat mat;
}

// 고르기 칸은 적은 차례대로 보인다. 무료를 앞에, 구독 모양(paidPlanks 등)을 뒤에 적는다(2026-12-16 사용자 '무료분들이 다 앞으로 오게')
const plankSkins = <String, SkinPart>{
  'pine': SkinPart('밝은 나무', 0xF2DCC1, SkinMat.wood),
  'oak': SkinPart('오크', 0xD6B48C, SkinMat.wood),
  'walnut': SkinPart('호두나무', 0x8F6E55, SkinMat.wood),
  'white': SkinPart('흰색', 0xF5F3EE, SkinMat.paint),
};

const frameSkins = <String, SkinPart?>{
  // 책장 옆면과 천장. 이 칸은 벽지를 따라간다(frameSkinsOn): 구멍은 같은 벽을 판 것이라 고른 벽지와 같은 색 · 같은 재질이다
  // (2026-12-16 사용자 '선반 측면 벽이나 천장쪽이 적용이 안 되는데 거기도 적용해'. 전에는 벽지와 상관없이 흰색). 저장 글자는 예전 그대로 'white'
  // 이름에 '벽'을 붙이지 않는다: 묶음 이름이 이미 '벽'(2026-11-20 사용자 '호두나무 벽 말고 호두나무')
  'white': SkinPart('벽지 색', wallColor, SkinMat.paint),
  'pine': SkinPart('밝은 나무', 0xF2D7BC, SkinMat.wood),
  'walnut': SkinPart('호두나무', 0x8F6950, SkinMat.wood),
  'none': null,
};

// 벽 기본 색은 일반 화면 바탕과 같은 흰색(2026-11-05 사용자가 후보 중 고름)
const wallColor = 0xFFFFFF;
const wallSkins = <String, SkinPart>{
  // 벽지도 묶음 이름('벽지')을 이름에 다시 쓰지 않는다
  'white': SkinPart('흰색', wallColor, SkinMat.paint),
  'paper': SkinPart('종이', 0xF6F4EE, SkinMat.wallpaper),
  'cream': SkinPart('크림', 0xF5EEE1, SkinMat.paint),
  'sage': SkinPart('세이지', 0xE3E8DD, SkinMat.paint),
};

/// 벽지 [wall]을 골랐을 때의 벽(옆면 · 천장) 고르기 표: 'white' 칸은 그 벽지의 색과 재질이다
Map<String, SkinPart?> frameSkinsOn(String wall) {
  final w = wallSkins[wall]!;
  return {...frameSkins, 'white': SkinPart(frameSkins['white']!.name, w.color, w.mat)};
}

class SkinChoice {
  const SkinChoice({required this.plank, required this.frame, required this.wall});
  final String plank;
  final String frame;
  final String wall;

  /// 저장·표 열쇠 '선반,틀,벽지'(지금 앱 skinToString)
  String get key => '$plank,$frame,$wall';

  SkinChoice copyWith({String? plank, String? frame, String? wall}) => SkinChoice(plank: plank ?? this.plank, frame: frame ?? this.frame, wall: wall ?? this.wall);

  @override
  bool operator ==(Object other) => other is SkinChoice && other.key == key;

  @override
  int get hashCode => key.hashCode;

  /// '선반,틀,벽지' → 고를 수 있는 스킨(벽 있는 조합만), 아니면 null
  static SkinChoice? parse(String? s) {
    final p = s?.split(',');
    if (p == null || p.length != 3) return null;
    final c = SkinChoice(plank: p[0], frame: p[1], wall: p[2]);
    return skinLights.containsKey(c.key) ? c : null;
  }
}

const defaultSkin = SkinChoice(plank: 'pine', frame: 'white', wall: 'white');

// 구독(플러스)으로 쓰는 모양. 여기 적힌 것만 잠긴다(2026-12-02 결정 '보고 예쁜 것을 유료로',
// 2026-12-16 선반은 흰색을 유료로, 오크를 무료로). 기본 모양(defaultSkin)은 늘 무료다.
// 결제를 끈 빌드에서는 전부 무료다(잠금은 store/skin_store의 skinLocked가 정한다)
const paidPlanks = {'walnut', 'white'};
const paidFrames = {'walnut'};
const paidWalls = {'cream', 'sage'};

/// 이 조합에 구독으로 쓰는 모양이 하나라도 들어 있는지
bool skinPaid(SkinChoice c) => paidPlanks.contains(c.plank) || paidFrames.contains(c.frame) || paidWalls.contains(c.wall);

/// 구독으로 쓰는 부분만 기본 모양으로 바꾼 조합(구독이 끝났을 때 보이는 모양, ADR-0002 D12)
SkinChoice freeSkin(SkinChoice c) => SkinChoice(
  plank: paidPlanks.contains(c.plank) ? defaultSkin.plank : c.plank,
  frame: paidFrames.contains(c.frame) ? defaultSkin.frame : c.frame,
  wall: paidWalls.contains(c.wall) ? defaultSkin.wall : c.wall,
);

/// 지금 스킨(시작할 때 저장된 값, 스토어에서 바꾼다)
var skinChoice = defaultSkin;

/// 지금 스킨의 빛 맞추기 값
SkinLight get skinLight => skinLights[skinChoice.key]!;

/// 스킨 바꾸기(벽 있는 조합만). 바꿨으면 true
bool setSkin(SkinChoice c) {
  if (!skinLights.containsKey(c.key)) return false;
  skinChoice = c;
  return true;
}

SkinPart get skinPlank => plankSkins[skinChoice.plank]!;
SkinPart? get skinFrame => frameSkinsOn(skinChoice.wall)[skinChoice.frame];
SkinPart get skinWall => wallSkins[skinChoice.wall]!;

/// 움푹 파인 책장(틀이 있는 책장)인지. Flutter는 늘 그렇다(틀 없는 스킨은 고를 수 없다)
const frameOn = true;

/// 손으로 정한 모양 값(mm·DU). dist 눈 거리, eyeY 눈 높이, thickMm 판 두께,
/// jointMm·jointK 안쪽 모서리 그늘, rimMm 테 반지름, coveMm 곡면, cornerMm 꼭지점 둥글기,
/// sideMm·sideK 옆면 그늘, plankSpec 판 윤기, cornerK 꼭지점 그늘, softMm 번짐, rimCorner 테 모서리, lipMm 벽 앞 거리
// 2026-11-10 사용자 '책장 모서리 좀 더 둥글게', '안쪽은 좀 더 밝게': 테 반지름 4 → 8mm, 구멍 모서리 1.5 → 6DU, 안쪽 모서리·옆면·꼭지점 그늘 0.22·0.6·0.22 → 0.15·0.35·0.15
// 2026-11-15: 안쪽 모서리 곡면 7 → 12mm, 테는 8mm 그대로(14mm는 흐린 번짐처럼 보였다).
// 모서리에서 두 면 빛을 섞어 잇는 방법은 해 봤다가 뺐다: 천장 아래에 밝은 줄이 생기고(사용자 '윗부분이 이상') 옆벽 이음새는 거의 그대로였다
class Look {
  const Look();
  final double dist = 3300;
  final double eyeY = 150;
  final double thickMm = 19;
  final double jointMm = 8;
  final double jointK = 0.15;
  final double rimMm = 8;
  final double coveMm = 12;
  final double cornerMm = 9;
  final double sideMm = 26;
  final double sideK = 0.35;
  final double plankSpec = 2;
  final double cornerK = 0.15;
  final double softMm = 3;
  final double rimCorner = 6;
  final double lipMm = 4;
}

const look = Look();
