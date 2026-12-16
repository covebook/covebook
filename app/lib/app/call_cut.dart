// 읽는 중에 전화가 오거나 소리가 끊겼을 때 어떻게 할지(2026-12-17 사용자: 받지 않은 벨이나 잠깐 끊김에는 이어 간다).
// - 소리가 잠깐 끊김(벨 · 음성 비서): 타이머도 함께 멈춰 기다린다. 소리가 돌아오면 이어 읽는다
// - 전화를 실제로 받았거나 [CallCut.limit]이 지나도 돌아오지 않으면: 끊긴 때까지 기록하고 끝낸다(2026-11-26 사용자 '전화오면 없애고 그냥 해당 책에 끊긴거까지 기록해')
// - 소리 없이 읽는 중(기본): 벨에는 아무 일도 없고, 전화를 받으면 받은 때까지 기록하고 끝낸다(안드로이드만. 전에는 통화 시간도 읽은 시간에 들어갔다).
//   카카오톡 · 줌 같은 앱 통화는 끊지 않는다(화상으로 모여 함께 읽는 사람)
library;

import 'dart:async';

import '../services/call_watch.dart';

class CallCut {
  CallCut({required this.end, required this.resume, required this.state, num Function()? now}) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// 그때까지 기록하고 끝낸다
  final void Function(num at) end;

  /// 이어 읽는다
  final void Function(String id) resume;

  /// 지금 읽는 독서(없으면 null)와 재는 중인지
  final ({String? id, bool running}) Function() state;
  final num Function() _now;

  /// 이보다 오래 소리가 돌아오지 않으면 끝낸다. 받지 않은 벨은 길어도 1분 안팎에 그친다
  static const limit = Duration(seconds: 90);
  static const _step = Duration(seconds: 1), _silentStep = Duration(seconds: 5);

  ({num at, String id})? _cut;
  Timer? _timer, _silent;
  num? _free; // 소리 없이 읽는 동안 통화가 아니던 마지막 때
  bool _asking = false;

  /// 소리가 끊겼다. [brief]: 잠깐일 수 있다(아니면 바로 끝낸다: 다른 음악 앱이 소리를 가져갔다)
  void interrupted(String id, num at, {required bool brief}) {
    if (!brief) {
      _drop();
      return end(at);
    }
    if (_cut?.id == id) return;
    _cut = (at: at, id: id);
    _timer?.cancel();
    _timer = Timer.periodic(_step, (_) => _check());
  }

  /// 소리가 돌아왔다
  void returned() {
    final c = _cut;
    if (c == null) return;
    _drop();
    if (state().id != c.id) return;
    _now() - c.at > limit.inMilliseconds ? end(c.at) : resume(c.id);
  }

  Future<void> _check() async {
    final c = _cut;
    if (c == null || _asking) return;
    _asking = true;
    final call = await askCallState();
    _asking = false;
    if (_cut != c) return;
    final s = state();
    // 그사이 끝냈거나, 멈춘 것을 손으로 이어 읽는다
    if (s.id != c.id || (s.running && _now() - c.at > 2000)) return _drop();
    if (call == CallState.phone || call == CallState.voip || _now() - c.at > limit.inMilliseconds) {
      _drop();
      end(c.at);
    }
  }

  void _drop() {
    _cut = null;
    _timer?.cancel();
    _timer = null;
  }

  /// 소리 없이 재는 동안만 켠다
  void watchSilent(bool on) {
    if (on == (_silent != null)) return;
    _silent?.cancel();
    _silent = null;
    _free = null;
    if (!on) return;
    _silent = Timer.periodic(_silentStep, (_) => unawaited(_checkSilent()));
    unawaited(_checkSilent());
  }

  Future<void> _checkSilent() async {
    final t = _silent;
    final call = await askCallState();
    if (t == null || _silent != t) return;
    if (call == null) return watchSilent(false); // 알 길이 없는 기기
    final now = _now();
    if (call != CallState.phone) {
      _free = now;
      return;
    }
    // 통화하면서 읽기를 시작한 사람은 끊지 않는다
    final free = _free;
    if (free == null) return;
    watchSilent(false);
    // 앱이 얼어 있다 깨면 마지막으로 본 때가 한참 앞일 수 있다
    end(now - free > 3 * _silentStep.inMilliseconds ? now : free);
  }

  void dispose() {
    _drop();
    watchSilent(false);
  }
}
