// 글씨체(내 정보 › 글씨체, 2026-11-30 사용자 '휴대폰 설정 폰트로 변경 기능' → 같은 날 '휴대폰이 가진 글꼴 연결 · 글꼴 파일 넣기'):
// 책장 한켠 글꼴(Pretendard) | 휴대폰 기본 글꼴 | 휴대폰에 있는 한글 글꼴 파일 | 넣은 글꼴 파일(.ttf · .otf).
// 값은 기기 설정(app-settings:v1 'font' · 'fontPath' · 'fontName')에 두고, 바꾸면 앱 전체를 바로 다시 그린다(다시 켤 필요 없음).
// 글꼴 파일은 FontLoader로 불러 'UserFontN' 가족으로 쓴다(한 번 부른 파일은 다시 부르지 않는다: 불러 둔 글꼴은 지울 수 없다)
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../services/font_files.dart';
import '../store/settings_store.dart';
import '../ui/theme.dart';

/// 글씨체가 바뀔 때마다 1씩 오른다(앱 테마가 이것을 듣고 기본 글꼴을 바꾼다)
final fontChoice = ValueNotifier<int>(0);

/// 불러 둔 글꼴 파일 → 가족 이름
final _loaded = <String, String>{};
String _applied = '';

/// 시작할 때 한 번: 저장한 글씨체를 읽어 적용하고, 그 뒤 설정이 바뀌면 따라간다
Future<void> loadFontChoice() async {
  final s = SettingsStore.instance;
  await s.load();
  await _apply();
  s.addListener(() => _apply());
}

Future<void> _apply() async {
  final s = SettingsStore.instance;
  final key = '${s.font}|${s.fontPath}';
  if (key == _applied) return;
  _applied = key;
  String? custom;
  if ((s.font == 'device' || s.font == 'file') && s.fontPath != null) {
    custom = await loadFontFile(s.fontPath!);
  }
  _set(system: s.font == 'system', custom: custom);
}

/// 글꼴 파일을 불러 가족 이름을 돌려준다(못 읽으면 null: 앱 글꼴로 남는다)
Future<String?> loadFontFile(String path) async {
  final had = _loaded[path];
  if (had != null) return had;
  try {
    final bytes = await File(path).readAsBytes();
    final family = 'UserFont${_loaded.length + 1}';
    await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    _loaded[path] = family;
    return family;
  } catch (_) {
    return null;
  }
}

void _set({required bool system, String? custom}) {
  if (AppFonts.system == system && AppFonts.custom == custom) return;
  AppFonts.system = system;
  AppFonts.custom = custom;
  fontChoice.value++;
  // 글자 모양은 그릴 때 읽으므로 상수 위젯 아래까지 모두 다시 그리게 표시한다(상태는 그대로)
  void mark(Element e) {
    e.markNeedsBuild();
    e.visitChildren(mark);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(mark);
}

/// 넣은 글꼴 파일을 앱 안(fonts/)에 복사해 두고 그 정보를 돌려준다. 글꼴이 아니면 null
Future<FontFileInfo?> keepFontFile(Uint8List bytes, String name) async {
  final info = readFontInfo(name, bytes: bytes);
  if (info == null) return null;
  final base = Platform.isIOS ? await getApplicationDocumentsDirectory() : await getApplicationSupportDirectory();
  final dir = Directory('${base.path}/fonts');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final ext = RegExp(r'\.(ttf|otf|ttc|otc)$', caseSensitive: false).firstMatch(name)?.group(1)?.toLowerCase() ?? 'ttf';
  final dest = File('${dir.path}/user_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}.$ext');
  await dest.writeAsBytes(bytes, flush: true);
  return (path: dest.path, name: cleanFontName(info.name), hangul: info.hangul, weight: info.weight);
}
