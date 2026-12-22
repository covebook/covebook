// 첫 안내(온보딩, 2026-11-27 사용자, 2026-12-18 사용자 '책 추가(및 꾸미기) → 갈피 추가 → 책 빼기(드래그)까지'): 직접 해 보는 것은 네 가지다.
// 1) 첫 책 꽂기: 가입하자마자(빈 책장이 보이자마자) 화면이 어두워지고 '첫 책 꽂기'만 밝다(2026-12-22 사용자 '첫 책 누르기도 회색으로 시작해야지').
//    누르면 책 한 권을 골라 책장에 꽂는다. '다음에 할게요'면 밝은 책장에 '첫 책 꽂기' 단추만 남는다.
// 2) 꾸미기: 꽂은 선반을 잠깐 그대로 보여 준 뒤 '꾸며 보기'를 누르면 그 책을 고른 채 꾸미기가 열린다.
// 3) 첫 갈피: 그 책에 꽂을 예시 한 줄을 누르면 책 위로 갈피가 나온다(직접 쓰기 가능).
// 4) 책 빼기: 그 책을 꾹 눌러 아래로 끌어 빼 본다. 연습이라 빠진 책은 잠시 뒤 제자리로 돌아온다. 여기서 끝.
// 2 ~ 4는 저마다 '다음에 할게요'로 건너뛰고, 차례마다 선반을 잠깐 그대로 보여 준다.
// 읽기 기록 · 달력은 안내하지 않는다(첫 독서를 마치면 '오늘 N분 읽었어요 · 달력에서 보기'로 이어진다, reading_screen).
// 끝나면 기기에 적어 두고 다시 띄우지 않는다(책을 전부 빼거나 앱을 다시 켜도). 이미 책이 있는 서재(기존 사용자 · 동기화로 받은 서재)는 처음부터 끝낸 것으로 친다.
// 2 ~ 4 차례에서 앱을 껐으면 다음에 책장을 열 때 그 차례부터 이어 보인다(닫거나 건너뛰면 다음 차례로)
library;

import 'package:flutter/foundation.dart';

import '../db/kv_store.dart';

class Onboarding extends ChangeNotifier {
  Onboarding._();
  static final instance = Onboarding._();

  /// 'active'(첫 책 꽂기) · 'deco'(꾸미기) · 'mark'(첫 갈피) · 'take'(책 빼기) · 'done'(끝). 없으면 아직 정하지 않았다(처음 켬 · 이 안내가 생기기 전 사용자)
  static const _key = 'onboarding:first-book';
  static const _bookKey = 'onboarding:first-book-id';

  /// 시작 겹(어두운 화면)에서 '다음에 할게요'를 눌렀다: 다시 어둡게 하지 않는다
  static const _laterKey = 'onboarding:start-later';

  bool loaded = false;
  String _stage = 'done';

  /// 안내로 꽂은 첫 책(꾸미고 · 갈피를 꽂고 · 빼 볼 책)
  String? firstBookId;

  /// 빈 책장 첫 책 안내 중('첫 책 꽂기' 단추 · 표지 강조)
  bool get active => loaded && _stage == 'active';

  /// 그중 어두운 시작 겹으로 보일 때('다음에 할게요'를 누르기 전)
  bool get start => active && !_later;
  bool _later = false;

  /// 시작 겹에서 '다음에 할게요': 밝은 책장에 '첫 책 꽂기' 단추만 남긴다
  void startLater() {
    if (!start) return;
    _later = true;
    KvStore.set(_laterKey, '1').ignore();
    notifyListeners();
  }

  /// 첫 책 다음 차례들(차례대로)
  static const _steps = ['deco', 'mark', 'take'];

  /// 그 차례면 그 책: 꾸미기 · 첫 갈피 · 책 빼기
  String? get decoBook => _bookAt('deco');
  String? get markBook => _bookAt('mark');
  String? get takeBook => _bookAt('take');
  String? _bookAt(String step) => loaded && _stage == step ? firstBookId : null;

  /// 첫 책을 꽂은 뒤 차례가 남았으면 그 책
  String? get nextBook => loaded && _steps.contains(_stage) ? firstBookId : null;

  Future<void>? _loading;

  /// 서재를 다 읽은 뒤 한 번: 끝낸 적이 있으면 끝, 정하지 않았으면 책이 있는 서재는 끝 · 빈 서재는 시작
  Future<void> load({required bool anyBooks}) => _loading ??= () async {
        final v = await KvStore.get(_key);
        firstBookId = await KvStore.get(_bookKey);
        _later = await KvStore.get(_laterKey) != null;
        if (v == null) {
          _stage = anyBooks ? 'done' : 'active';
          await KvStore.set(_key, _stage);
        } else {
          _stage = _steps.contains(v) && firstBookId == null ? 'done' : v;
        }
        loaded = true;
        notifyListeners();
      }();

  /// 로그아웃 · 탈퇴로 폰을 비웠다: 다음 계정의 서재를 읽으면 처음부터 정한다
  void forget() {
    _loading = null;
    loaded = false;
    _stage = 'done';
    _later = false;
    firstBookId = null;
    notifyListeners();
  }

  /// 책장에 첫 책이 놓였다: 첫 책 차례를 끝낸다. [bookId]는 안내로 꽂은 책(꾸미기 차례로 넘어간다, 없으면 다른 길로 책이 생긴 것이라 안내를 끝낸다)
  void finish([String? bookId]) {
    if (!active) return;
    _stage = bookId == null ? 'done' : 'deco';
    firstBookId = bookId;
    KvStore.set(_key, _stage).ignore();
    if (bookId != null) KvStore.set(_bookKey, bookId).ignore();
    notifyListeners();
  }

  /// 차례가 끝났다(해 봤거나 · 건너뛰었다): 다음 차례로
  void finishDeco() => _go('deco', 'mark');
  void finishMark() => _go('mark', 'take');
  void finishTake() => _go('take', 'done');

  /// 그 책이 없어졌다(지웠거나 · 책장에서 뺐다): 남은 차례는 없다
  void stop() {
    if (_steps.contains(_stage)) _go(_stage, 'done');
  }

  void _go(String from, String to) {
    if (_stage != from) return;
    _stage = to;
    KvStore.set(_key, to).ignore();
    notifyListeners();
  }

  /// 시험: 정해 둔 상태에서 시작한다(기기에는 쓰지 않는다)
  @visibleForTesting
  void reset({bool loaded = true, bool active = false, bool later = false, String? firstBookId, bool deco = false, bool mark = false, bool take = false}) {
    this.loaded = loaded;
    _stage = active ? 'active' : deco ? 'deco' : mark ? 'mark' : take ? 'take' : 'done';
    this.firstBookId = firstBookId;
    _later = later;
    _loading = loaded ? Future.value() : null;
    notifyListeners();
  }
}
