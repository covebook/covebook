// 타이머 화면의 세 배경과 소리(2026-12-16 사용자 시안): 책 표지 + 무음 / 비 오는 창가 + 빗소리 / 벽난로 + 장작 타는 소리.
// 배경이 곧 소리다: 배경을 넘기면 소리도 바뀌고, 소리 고르는 창이 따로 없다.
// - 새 독서는 늘 책 표지 · 무음으로 시작한다('기본 타이머는 무음으로 두는 게 좋을 것 같아'). 같은 독서 동안은 화면을 나갔다 와도 고른 배경 그대로.
// - 스피커: 책 표지에서 누르면 마지막으로 쓴 소리 배경으로(처음이면 빗소리), 소리 배경에서 누르면 배경은 두고 소리만 끄고 켠다.
// - 위젯의 스피커: 누를 때마다 꺼짐 → 빗소리 → 벽난로 → 꺼짐([setTimerSound], 2026-12-18 사용자). 배경도 그 소리로 바뀐다
// - 소리를 끈 채 다른 소리 배경으로 넘기면 끈 채로 둔다(갑자기 소리가 나지 않게). 책 표지에서 스피커를 누르면 다시 켜진다.
// 배경은 그 독서 id와 함께 설정에 남긴다: 위젯처럼 이 파일을 지나지 않고 시작한 독서도 저절로 책 표지 · 무음이 된다
library;

import 'dart:async';

import '../services/ambient.dart';
import 'reading_store.dart';
import 'settings_store.dart';

/// 첫 배경(책 표지, 소리 없음)
const coverPage = 'cover';

/// 왼쪽부터 넘기는 차례
final timerPages = <String>[coverPage, for (final s in scenes) s.id];

/// 배경 이름(화면 읽기)
String timerPageName(String page) => page == coverPage ? '책 표지, 소리 없음' : sceneName(page);

typedef TimerScene = ({String page, bool muted});

TimerScene _sceneOf(String? readingId) {
  final m = SettingsStore.instance.timerScene;
  final page = m?['page'];
  if (readingId == null || m?['reading'] != readingId || page is! String || !timerPages.contains(page)) return (page: coverPage, muted: false);
  return (page: page, muted: m?['muted'] == true);
}

bool _wants(TimerScene s) => s.page != coverPage && !s.muted;

/// 지금 독서의 배경
TimerScene get timerScene => _sceneOf(ReadingStore.instance.active?.id);

/// 소리가 나는 것으로 보이나: 소리 배경이고 끄지 않았고, 재는 중이면 실제로 나고 있을 때(앱이 꺼졌다 켜졌거나 재생하지 못했으면 꺼짐).
/// 멈춘 독서는 이어 읽으면 날 소리라 켜짐으로 보인다. 타이머 화면의 스피커와 위젯이 같이 쓴다
bool get timerSoundOn => _wants(timerScene) && (Ambient.instance.on || !ReadingStore.instance.running);

/// 지금 나는 것으로 보이는 소리(꺼져 있으면 null)
String? get timerSoundNow => timerSoundOn ? timerScene.page : null;

/// 그 독서가 소리를 켠 채인지(설정을 읽은 뒤에 부른다)
bool soundWantedFor(String readingId) => _wants(_sceneOf(readingId));

/// 지나가기만 한 소리 배경은 '마지막으로 쓴' 것으로 치지 않는다: 벽난로에서 책 표지로 돌아오려면 비 오는 창가를 지난다.
/// 이보다 짧게 있다 책 표지로 가면 그 앞에 쓰던 것으로 되돌린다
const _passing = Duration(seconds: 3);
String? _before;
DateTime _since = DateTime(0);

void _put(String readingId, String page, {required bool muted}) {
  final s = SettingsStore.instance;
  final cur = _sceneOf(readingId).page;
  String? scene;
  if (page != coverPage) {
    scene = page;
    if (page != cur) {
      _before = s.scene;
      _since = DateTime.now();
    }
  } else if (cur != coverPage && _before != null && DateTime.now().difference(_since) < _passing) {
    scene = _before;
  }
  s.set({
    'timerScene': {'reading': readingId, 'page': page, 'muted': muted},
    'scene': ?scene,
  });
}

/// 소리를 고른 배경에 맞춘다. 멈춘 독서면 켜지 않고 골라만 둔다(이어 읽을 때 켠다, [resumeTimerSound])
void _follow() {
  final s = timerScene;
  if (!_wants(s)) {
    unawaited(Ambient.instance.stop());
  } else if (ReadingStore.instance.running) {
    unawaited(Ambient.instance.play(s.page));
  }
}

/// 배경을 넘겼다(소리도 같이)
void showTimerPage(String page) {
  final id = ReadingStore.instance.active?.id;
  final cur = timerScene;
  if (id == null || cur.page == page) return;
  _put(id, page, muted: cur.muted);
  _follow();
}

/// 스피커를 눌렀다. on: 지금 소리가 나는 것으로 보이는지(켜 두었지만 재생하지 못했으면 false라 다시 켠다). 보일 배경을 돌려준다
String tapSpeaker({required bool on}) {
  final id = ReadingStore.instance.active?.id;
  final cur = timerScene;
  if (id == null) return cur.page;
  if (cur.page == coverPage) {
    _put(id, SettingsStore.instance.scene, muted: false);
  } else {
    _put(id, cur.page, muted: on);
  }
  _follow();
  return timerScene.page;
}

/// 소리를 바로 고른다(위젯의 스피커). null이면 끈다(배경은 그대로). 이미 그 상태면 아무것도 하지 않는다
void setTimerSound(String? scene) {
  final id = ReadingStore.instance.active?.id;
  if (id == null || scene == timerSoundNow || (scene != null && !scenes.any((s) => s.id == scene))) return;
  final cur = timerScene;
  // 켜 두었지만 재생하지 못한 소리를 끄는 것도 여기(책 표지는 끌 소리가 없다)
  if (scene == null && cur.page == coverPage) return;
  _put(id, scene ?? cur.page, muted: scene == null);
  _follow();
}

/// 읽던 책을 바꿔 새 기록으로 이어 잴 때: 보던 배경과 소리를 새 기록으로 옮긴다
void carryTimerScene(String fromReading) {
  final id = ReadingStore.instance.active?.id;
  final old = _sceneOf(fromReading);
  if (id != null && id != fromReading && old.page != coverPage) _put(id, old.page, muted: old.muted);
}

/// 멈춘 독서를 이어 읽을 때: 켜 둔 소리도 다시
Future<void> resumeTimerSound() async {
  await SettingsStore.instance.load();
  final s = timerScene;
  if (_wants(s) && !Ambient.instance.playing) await Ambient.instance.play(s.page);
}
