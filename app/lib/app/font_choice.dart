// 글씨체(내 정보 › 글씨체, 2026-11-30 사용자 '휴대폰 설정 폰트로 변경 기능'): 책장 한켠 글꼴(Pretendard) | 휴대폰 글꼴(기기 기본).
// 값은 기기 설정(app-settings:v1 'font')에 두고, 바꾸면 앱 전체를 바로 다시 그린다(다시 켤 필요 없음)
library;

import 'package:flutter/widgets.dart';

import '../store/settings_store.dart';
import '../ui/theme.dart';

/// 휴대폰 글꼴을 쓰는지(앱 테마가 이것을 듣고 기본 글꼴을 바꾼다)
final fontChoice = ValueNotifier<bool>(false);

/// 시작할 때 한 번: 저장한 글씨체를 읽어 적용하고, 그 뒤 설정이 바뀌면 따라간다
Future<void> loadFontChoice() async {
  final s = SettingsStore.instance;
  await s.load();
  applyFontChoice(s.font == 'system');
  s.addListener(() => applyFontChoice(s.font == 'system'));
}

/// 글씨체를 바꾼다. 같은 값이면 아무것도 하지 않는다
void applyFontChoice(bool system) {
  if (AppFonts.system == system) return;
  AppFonts.system = system;
  fontChoice.value = system;
  // 글자 모양은 그릴 때 읽으므로 상수 위젯 아래까지 모두 다시 그리게 표시한다(상태는 그대로)
  void mark(Element e) {
    e.markNeedsBuild();
    e.visitChildren(mark);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(mark);
}
