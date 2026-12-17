// 환경음(ASMR) 재생(지금 앱 services/ambient.ts). 언제 무엇을 켤지는 타이머 배경이 정하고(store/timer_scene.dart), 여기는 켜고 끄기만 한다.
// 켤 때는 서서히 커지고 끌 때는 서서히 작아진다. 크기는 휴대폰 음량으로 맞춘다(앱 안 소리 막대는 2026-12-16 시안에서 없앴다).
// 음원은 반복용 WAV(assets/sounds/provenance.json): 빗소리는 사용자가 준 반복 음원(2026-12-08, George Papargyris CC BY 4.0, 처음과 끝을 4초 겹친 112.25초.
// 출처는 [SceneInfo.credit] → 내 정보 › 앱 정보), 벽난로는 사용자가 준 반복 음원(2026-11-23)을 빗소리 크기에 맞춘 것. 실제 재생 여부는 플레이어 상태로만 표시한다.
// 화면을 꺼도 이어 듣고, 그동안 휴대폰 알림 · 잠금 화면에 재생 카드가 뜬다(audio_service). 카드 글은 앱 틀이 읽는 책 · 시간으로 채운다([Ambient.setCard]).
// - 안드로이드: 앱이 직접 그린 알림(android nowreading/NowReadingCard.kt, 2026-12-16 사용자): 흐르는 시간 · 책 제목 · 시작/정지
// - iOS: 휴대폰이 그리는 재생 카드(모양을 바꿀 수 없다): 책 제목 · '23분째 읽는 중 · 창가의 빗소리'
library;

import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import '../domain/library.dart' show formatDuration;
import 'error_text.dart';

const _app = MethodChannel('app.covebook/app');

/// 배경 재생(잠금 화면·알림 조작) 준비: 앱을 켤 때 바로 시작해 두고(플레이어를 만들기 전에 끝나야 한다, 패키지 안내대로) 재생 때 기다린다.
/// 2026-11-15 QA: 앱을 뒤로 보내고 화면을 끄면 1분쯤 뒤 소리가 멈췄고 알림이 없었다(화면 앞 서비스 0번, 알림 권한 없음).
/// 첫 재생 때에야 준비하던 것을 켤 때로 옮기고 Android 13+ 알림 권한을 묻는다(실기기 확인 필요).
/// 2026-12-11 just_audio_background(소리 이름만 보냈다) 대신 audio_service를 바로 써서 카드에 책 · 읽은 시간 · 끝내기를 넣는다
Future<void>? _bg;
Future<void> initAmbientBackground() => _bg ??= _initBackground().catchError((Object e) {
      _bg = null; // 다음 재생 때 다시 해 본다
      throw e;
    });

_CardHandler? _handler;

Future<void> _initBackground() => () async {
      _handler = await AudioService.init(
        builder: _CardHandler.new,
        config: const AudioServiceConfig(
          // 이름은 휴대폰 설정 › 알림에 보이는 글. 등급은 앱이 나중에 올릴 수 없어 새 채널로 옮겼다(2026-12-16, 옛 app.covebook.ambient는 MainActivity가 지운다)
          androidNotificationChannelId: 'app.covebook.reading',
          androidNotificationChannelName: '읽는 중 · 환경음',
          androidNotificationChannelDescription: '읽는 동안 읽는 책 · 읽은 시간 · 멈춤 단추를 보여 줘요',
          // 멈춰도 10분은 앞 서비스로 둔다(그 뒤에는 사본이 내려놓고 알림만 남긴다): 바로 내려오면 멈춘 알림이 시안 색(어두운 바탕)을 잃는다.
          // 밀어 지우기는 알림을 그리는 쪽(NowReadingCard)이 정한다: 재는 동안은 못 지우고 멈추면 지울 수 있다
          androidStopForegroundOnPause: false,
          // 알림 작은 아이콘: 책장 탭 모양 한 색(기본 앱 아이콘은 흰 동그라미로만 보였다)
          androidNotificationIcon: 'drawable/ic_stat_shelf',
        ),
      );
      // 통화·다른 앱 소리에 멈췄다 이어지게(음악 재생 세션)
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
    }();

/// 알림 · 잠금 화면 · 이어폰 단추가 부르는 곳. 멈춤은 플레이어에 바로 걸어 앱이 부르지 않은 재생 바뀜([Ambient.onExternal])으로 앱 틀이 타이머를 맞춘다
class _CardHandler extends BaseAudioHandler {
  /// 알림 · 잠금 화면의 ▶: 멈춘 독서면 시간과 소리를 함께 잇는다(2026-12-17 사용자 '저 화살표는 시간을 얘기하는 거야'. 앱 안에서 멈춘 독서는 소리만 났다)
  @override
  Future<void> play() => _play(pressed: true);

  /// 이어폰 · 차 단추. 블루투스를 연결하면 사람이 누르지 않아도 '재생'이 이 길로 온다: 앱 안에서 멈춘 독서는 그대로 둔다
  /// (2026-11-26 사용자 '읽은 적도 없는데 1:37이 떠 있어')
  @override
  Future<void> click([MediaButton button = MediaButton.media]) async {
    if (button != MediaButton.media) return super.click(button);
    if (Ambient.instance._player?.playing ?? false) return pause();
    await _play(pressed: false);
  }

  Future<void> _play({required bool pressed}) async {
    switch (Ambient.instance.onPlayAsked?.call(pressed) ?? OutsidePlay.sound) {
      case OutsidePlay.sound:
        await Ambient.instance._player?.play();
      case OutsidePlay.resume || OutsidePlay.ignore:
        return;
    }
  }

  @override
  Future<void> pause() async => Ambient.instance._player?.pause();

  /// 알림을 밀어 지웠다: 멈춰 있으면 소리를 놓고, 나는 중이면(안드로이드 14부터 밀린다) 읽던 것을 끊지 않는다(알림은 멈추거나 바뀔 때 다시 뜬다)
  @override
  Future<void> onNotificationDeleted() async {
    if (!(Ambient.instance._player?.playing ?? false)) await stop();
  }

  /// 카드 ■ '독서 끝내기'
  @override
  Future<void> customAction(String name, [Map<String, dynamic>? extras]) async {
    if (name == _endAction) Ambient.instance.onEnd?.call();
  }

  /// 멈춘 카드를 밀어 지우면(Android 13+는 이것이 stop으로 온다) 소리만 놓는다: 독서는 멈춘 그대로, 이어 읽으면 소리도 다시 난다
  @override
  Future<void> stop() => Ambient.instance.stop();
}

/// 휴대폰 쪽에서 '재생'이 왔을 때 할 일: 소리만 · 앱 틀이 멈춘 독서를 이었다(소리도 따라 난다) · 아무것도 안 함
enum OutsidePlay { sound, resume, ignore }

/// pressed: 사람이 알림 · 잠금 화면의 ▶를 눌렀다. paused: 멈춘 독서가 있다. pausedOutside: 그 독서가 알림 · 이어폰 단추로 멈춘 것이다
OutsidePlay outsidePlay({required bool pressed, required bool paused, required bool pausedOutside}) => !paused
    ? OutsidePlay.sound
    : pressed || pausedOutside
        ? OutsidePlay.resume
        : OutsidePlay.ignore;

const _endAction = 'end';
const _pauseControl = MediaControl(androidIcon: 'drawable/audio_service_pause', label: '일시정지', action: MediaAction.pause);
const _playControl = MediaControl(androidIcon: 'drawable/audio_service_play_arrow', label: '재생', action: MediaAction.play);
final _endControl = MediaControl.custom(androidIcon: 'drawable/ic_card_end', label: '독서 끝내기', name: _endAction);

/// 카드 그림: 장면 영상 한 프레임을 1:1로 자른 것(assets/scenes/posters.provenance.json). 카드 바탕에도 깔려 장면 빛이 번진다
const _cardArt = {'rain': 'assets/scenes/rain-window-card.jpg', 'fire': 'assets/scenes/fireplace-card.jpg'};

/// iOS 재생 카드(제어 센터 · 잠금 화면) 글(2026-12-11 사용자 시안 '시간이랑 책 제목이랑 시작정지'):
/// 큰 글자는 읽는 책 제목, 작은 글자는 읽은 시간 · 장면('23분째 읽는 중 · 창가의 빗소리'). 책 없이 읽으면 큰 글자가 장면 이름, 읽지 않고 소리만 나면 장면 이름 · '책장한켠'.
/// 시간은 분까지: 카드는 1분마다 고친다(초까지 매초 고치면 휴대폰이 알림을 계속 다시 그린다). 1분이 안 되면 '방금 읽기 시작'
({String title, String line}) nowPlayingText({String? book, required String scene, required bool reading, required bool running, required num elapsedMs}) {
  if (!reading) return (title: scene, line: '책장한켠');
  final t = elapsedMs < 60000 ? null : formatDuration(elapsedMs);
  final state = running ? (t == null ? '방금 읽기 시작' : '$t째 읽는 중') : (t == null ? '읽기 멈춤' : '$t 읽고 멈춤');
  return book == null ? (title: scene, line: state) : (title: book, line: '$state · $scene');
}

/// 안드로이드 알림에 넘기는 값. 둘째 줄은 책 제목(책 없이 읽으면 '책 없이 읽기', 읽지 않고 소리만 나면 '책장한켠').
/// since: 지금까지 읽은 시간만큼 앞선 시각. 알림의 시계가 여기서부터 스스로 센다(앱이 매초 고치지 않는다). elapsed: 멈췄을 때 보일 시간
Map<String, Object> nowReadingExtras({String? book, required bool reading, required bool running, required num elapsedMs, required int now}) => {
      'sub': !reading ? '책장한켠' : book ?? '책 없이 읽기',
      'reading': reading,
      'running': running,
      'since': now - elapsedMs.round(),
      'elapsed': elapsedMs.round(),
    };

/// 알림을 다시 보내야 하는지: 글 · 재기 · 멈춤이 바뀌었거나, 재는 동안 알림 시계와 앱 시계가 1.5초 넘게 벌어졌거나(통화로 끊긴 시간 등), 멈춘 시간이 바뀌었을 때
bool nowReadingChanged(Map<String, Object> a, Map<String, Object> b) {
  if (a['sub'] != b['sub'] || a['reading'] != b['reading'] || a['running'] != b['running']) return true;
  if (b['reading'] != true) return false;
  if (b['running'] == true) return ((a['since']! as int) - (b['since']! as int)).abs() > 1500;
  return (a['elapsed']! as int) ~/ 1000 != (b['elapsed']! as int) ~/ 1000;
}

class SceneInfo {
  const SceneInfo(this.id, this.name, this.sound, this.asset, {this.credit});
  final String id, name, sound, asset;

  /// 음원 출처 한 줄(저작자 표시가 필요한 음원만). 내 정보 › 앱 정보에 그대로 보인다
  final String? credit;
}

const scenes = [
  // 2026-12-08 사용자: 기존 빗소리(Freesound CC0)를 지우고 이 반복 음원으로. 크레딧 문구는 사용자가 준 그대로
  SceneInfo('rain', '밤의 창가', '빗소리', 'assets/sounds/rain.wav',
      credit: '창가의 빗소리 · George Papargyris · 원본 음원 · CC BY 4.0 · 반복 재생을 위해 구간 편집 및 크로스페이드 적용'),
  SceneInfo('fire', '벽난로', '장작 타는 소리', 'assets/sounds/fire.wav'),
];

/// 장면 이름(밤의 창가는 소리 쪽 이름으로 부른다: 머리줄·분위기 줄·시트가 같은 이름)
String sceneName(String id) => id == 'rain' ? '창가의 빗소리' : scenes.where((s) => s.id == id).firstOrNull?.name ?? '';

/// 위젯처럼 좁은 자리에 쓰는 소리 이름
String sceneShortName(String id) => id == 'rain' ? '빗소리' : sceneName(id);

/// 소리 크기(소리 막대가 있을 때의 처음 값 그대로). 더 크고 작게는 휴대폰 음량으로
const _volume = 0.6;

/// 켤 때 커지는 시간 · 끌 때 작아지는 시간
const _fadeIn = Duration(milliseconds: 600), _fadeOut = Duration(milliseconds: 240);
const _fadeStep = Duration(milliseconds: 40);

/// 알림 권한을 막 허락받았을 때(앱 틀이 '읽는 중' 알림을 다시 띄운다)
void Function()? onNotificationsAllowed;

/// Android 13+: 읽는 중 알림(잠금 화면 조작)을 보이려면 권한이 필요하다. 앱을 켠 뒤 처음 읽기 시작할 때 한 번 묻는다
bool _askedNotify = false;
void askNotificationsOnce() {
  if (_askedNotify || kIsWeb || !Platform.isAndroid) return;
  _askedNotify = true;
  _app.invokeMethod<bool>('requestNotifications').then((ok) {
    if (ok == true) onNotificationsAllowed?.call();
  }, onError: (Object _) {});
}

class Ambient extends ChangeNotifier {
  Ambient._();
  static final instance = Ambient._();

  String? scene;
  bool playing = false;

  /// 앱이 스스로 켜거나 멈추지 않은 재생 바뀜(알림 · 잠금 화면 · 이어폰 단추): true 켬, false 멈춤. 앱 틀이 독서 타이머를 같이 맞춘다
  /// (2026-11-21 사용자 '읽기 멈췄는데 왜 다른 화면에서 타이머는 돌아가?': 알림에서 멈추면 소리만 멈췄다)
  void Function(bool playing)? onExternal;

  /// 알림 · 잠금 화면(pressed) · 이어폰에서 '재생'이 왔다. 앱 틀이 멈춘 독서를 이을지 정한다([outsidePlay])
  OutsidePlay Function(bool pressed)? onPlayAsked;

  /// 재생 카드의 ■ '독서 끝내기'(앱 틀이 그 자리에서 독서를 끝내 기록한다)
  VoidCallback? onEnd;

  /// 재생 카드를 눌러 앱이 열리면 true(앱 틀이 읽기 장면을 연다)
  static Stream<bool> get cardTapped => AudioService.notificationClicked;

  /// 재생 카드 글([nowPlayingText])과 안드로이드 알림 값([nowReadingExtras]), ■ 단추를 둘지(진행 중 독서가 있을 때만)
  String _title = '', _line = '';
  Map<String, Object> _extras = const {};
  bool _canEnd = false;

  /// 카드를 지금 독서에 맞춘다: 앱 틀이 읽는 책 · 재기 · 멈춤 · 장면이 바뀔 때와 1분마다 부른다. 같으면 휴대폰에 다시 보내지 않는다
  void setCard({String? book, required bool reading, required bool running, required num elapsedMs}) {
    final id = scene;
    if (id == null) return;
    final sound = scenes.firstWhere((s) => s.id == id).sound;
    final t = nowPlayingText(book: book, scene: sceneName(id), reading: reading, running: running, elapsedMs: elapsedMs);
    final extras = nowReadingExtras(book: book, reading: reading, running: running, elapsedMs: elapsedMs, now: DateTime.now().millisecondsSinceEpoch);
    // 안드로이드는 알림 시계가 스스로 세므로 분이 바뀌어도 보내지 않는다(차 · 이어폰 화면에 가는 글도 소리 이름만)
    final android = defaultTargetPlatform == TargetPlatform.android;
    final line = android ? sound : t.line;
    if (t.title == _title && line == _line && reading == _canEnd && (!android || (_extras.isNotEmpty && !nowReadingChanged(_extras, extras)))) return;
    final controls = reading != _canEnd;
    _title = t.title;
    _line = line;
    _extras = extras;
    _canEnd = reading;
    _publishItem();
    if (controls) _publishState();
  }

  /// 카드 그림 파일(애셋을 앱 자리에 한 번 풀어 둔다: 휴대폰은 파일 주소로 그림을 읽는다)
  final _artFiles = <String, Uri>{};
  Future<void> _loadArt(String id) async {
    final asset = _cardArt[id];
    if (_artFiles.containsKey(id) || asset == null || kIsWeb) return;
    try {
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/now_playing');
      await dir.create(recursive: true);
      final f = File('${dir.path}/$id.jpg');
      final data = await rootBundle.load(asset);
      await f.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      _artFiles[id] = f.uri;
    } catch (_) {
      // 그림이 없어도 카드는 뜬다
    }
  }

  void _publishItem() {
    final h = _handler, id = scene;
    if (h == null || id == null || _player == null) return;
    h.mediaItem.add(MediaItem(
      id: id,
      title: _title.isEmpty ? sceneName(id) : _title,
      artist: _line.isEmpty ? '책장한켠' : _line,
      artUri: _artFiles[id],
      extras: _extras,
    ));
  }

  /// 카드 단추와 재생 상태. 재생 중이면 ❚❚, 멈췄으면 ▶, 진행 중 독서가 있으면 ■(Android 13+). 플레이어가 없으면 빈 상태 → 휴대폰이 카드를 거둔다.
  /// 위치 · 길이는 보내지 않는다(반복 음원의 112초 막대가 독서 시간처럼 보였다). 끌어 옮기기도 없다
  /// 재생 카드를 다시 띄운다(알림 권한을 막 허락받았을 때)
  void republish() {
    if (scene != null && _player != null) _publishState();
  }

  void _publishState() {
    final h = _handler;
    if (h == null) return;
    final p = _player;
    final on = p != null && p.playing;
    h.playbackState.add(PlaybackState(
      controls: [on ? _pauseControl : _playControl, if (_canEnd) _endControl],
      androidCompactActionIndices: const [0],
      processingState: p == null
          ? AudioProcessingState.idle
          : switch (p.processingState) {
              // 새 플레이어가 막 만들어진 때도 '준비 중'(빈 상태를 보내면 장면을 넘길 때 카드가 사라졌다 다시 뜬다)
              ProcessingState.idle || ProcessingState.loading => AudioProcessingState.loading,
              ProcessingState.buffering => AudioProcessingState.buffering,
              ProcessingState.ready => AudioProcessingState.ready,
              ProcessingState.completed => AudioProcessingState.completed,
            },
      playing: on,
    ));
  }

  /// 이 시각까지 오는 재생 바뀜은 앱이 부른 것(play · pause · hold)
  DateTime _selfUntil = DateTime(0);
  void _self() => _selfUntil = DateTime.now().add(const Duration(seconds: 1));
  String? error;
  AudioPlayer? _player;

  /// 켜거나 끌 때마다 하나 올린다: 준비하는 사이 다른 소리로 바꾸거나 껐으면 늦게 끝난 쪽은 아무것도 하지 않는다
  int _turn = 0;
  bool _starting = false;

  /// 소리를 켜 두었다(준비하는 동안도). 재생하지 못했으면 false: 화면의 스피커가 꺼짐으로 보인다
  bool get on => playing || _starting;

  Future<void> play(String id) async {
    final turn = ++_turn;
    // 장면을 바꾸는 동안(옛 소리 멈춤 → 새 플레이어 준비)의 '멈춤'도 앱이 부른 것: 새 플레이어가 처음 '안 나는 중'을 알려
    // 밖에서 멈춘 것으로 읽혀 독서 타이머가 멈췄다(2026-11-27 에뮬: 장면을 넘기면 일시정지). 다 켤 때까지 넉넉히 막고 켠 뒤 1초로 줄인다
    _selfUntil = DateTime.now().add(const Duration(seconds: 10));
    _starting = true;
    error = null;
    notifyListeners();
    try {
      await initAmbientBackground();
      if (turn != _turn) return;
      askNotificationsOnce();
      final fresh = scene != id || _player == null;
      if (fresh) {
        // 이전 장면 소리를 먼저 줄여 끈다(두 소리가 겹치지 않게). 그동안 새 소리를 준비한다
        final old = _player;
        _player = null;
        final faded = old == null ? null : _release(old);
        final info = scenes.firstWhere((s) => s.id == id);
        final p = AudioPlayer();
        _player = p;
        p.playingStream.listen((v) {
          if (!identical(_player, p) || v == playing) return;
          playing = v;
          notifyListeners();
          if (DateTime.now().isAfter(_selfUntil)) onExternal?.call(v);
        });
        p.playerStateStream.listen((_) {
          if (identical(_player, p)) _publishState();
        }, onError: (Object _) {});
        await p.setAudioSource(AudioSource.asset(info.asset));
        await p.setLoopMode(LoopMode.one);
        await _loadArt(id);
        await faded;
        if (turn != _turn) return; // 그 사이 끄거나 바꿨다(이 플레이어는 그쪽이 놓았다)
        scene = id;
        notifyListeners(); // 앱 틀이 이 장면 이름으로 카드 글을 고친다
        _publishItem(); // 글이 같아도 그림은 이 장면으로
      }
      final p = _player!;
      await p.setVolume(fresh ? 0 : _volume);
      if (turn != _turn) return;
      _self();
      unawaited(p.play());
      _starting = false;
      notifyListeners();
      if (fresh) unawaited(_fade(p, 0, _volume, _fadeIn));
    } catch (e) {
      if (turn != _turn) return;
      _self();
      _starting = false;
      error = '소리를 재생하지 못했어요. ${errorText(e)}';
      playing = false;
      notifyListeners();
    }
  }

  /// 소리 크기를 서서히. 켜는 쪽(to > 0)은 그 사이 플레이어가 바뀌면 그만둔다(끄는 쪽이 이어받는다)
  Future<void> _fade(AudioPlayer p, double from, double to, Duration over) async {
    final steps = over.inMilliseconds ~/ _fadeStep.inMilliseconds;
    for (var i = 1; i <= steps; i++) {
      await Future<void>.delayed(_fadeStep);
      if (to > 0 && !identical(_player, p)) return;
      await p.setVolume(from + (to - from) * i / steps);
    }
  }

  /// 플레이어를 놓는다(나던 소리면 서서히 작아진 뒤)
  Future<void> _release(AudioPlayer p) async {
    try {
      if (p.playing) await _fade(p, p.volume, 0, _fadeOut);
      await p.stop();
    } catch (_) {
      // 줄이지 못해도 놓는다
    }
    await p.dispose().catchError((_) {});
  }

  /// 독서 타이머를 멈출 때: 소리도 멈춘다. 배경은 그대로라 이어 읽으면 다시 난다(store/timer_scene resumeTimerSound)
  /// (2026-11-21 사용자 '타이머 멈출 때 소리도 같이 멈추게')
  void hold() {
    _self();
    if (_starting) {
      // 아직 준비하는 중이면 켜지 않고 둔다
      _turn++;
      _starting = false;
      notifyListeners();
    }
    _player?.pause();
  }

  /// 끈다: 플레이어를 놓아 재생 카드(알림 · 잠금 화면)도 거두고, 휴대폰에 소리 자리를 돌려준다(듣던 음악이 있으면 그쪽이 쓴다)
  Future<void> stop() async {
    final turn = ++_turn;
    final p = _player;
    final was = p != null || scene != null || playing || _starting;
    _player = null;
    scene = null;
    playing = false;
    _starting = false;
    if (!was) return;
    _publishState();
    notifyListeners();
    if (p == null) return;
    await _release(p);
    // 아이폰은 장면 영상과 소리 자리를 같이 써서 내려놓지 않는다(나던 영상이 멈출 수 있다)
    if (turn == _turn && !kIsWeb && Platform.isAndroid) {
      try {
        await (await AudioSession.instance).setActive(false);
      } catch (_) {
        // 돌려주지 못해도 소리는 꺼졌다
      }
    }
  }
}
