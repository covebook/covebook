// 쓰던 글 자동 저장(2026-12-17 사용자 '자동 저장하게 해', docs/design/DESIGN.md 12장): 글을 쓰는 화면의 State에 섞어 쓴다.
// setState를 부를 때마다 잠깐 뒤 기기에 남기고(store/draft_store), 앱이 뒤로 가거나 화면을 나가면 바로 남긴다. 다시 열면 이어서 보이고
// 맨 위에 [draftNotice](지우고 처음부터)가 뜬다. 저장에 성공했거나 버렸으면 [endDraft]
import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';

import '../store/draft_store.dart';
import 'alert.dart';
import 'feedback.dart' show showToast;
import 'kit.dart';
import 'theme.dart';

mixin AutoDraft<W extends StatefulWidget> on State<W> {
  /// 임시 저장 열쇠(store/draft_store DraftKeys)
  String get draftKey;

  /// 지금 남길 것. 적거나 고친 것이 없으면 null
  Draft? get draft;

  /// 남겨 둔 것을 칸에 채운다(setState 안에서 부른다)
  void applyDraft(Draft d);

  /// 처음 연 모습으로(setState 안에서 부른다)
  void resetDraft();

  bool _restored = false, _ready = false, _ended = false;
  Timer? _timer;
  AppLifecycleListener? _life;
  Draft? _saved;

  /// 저장했거나 버려서 더 남길 것이 없는지(나갈 때 알리지 않는다)
  bool get draftEnded => _ended;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onInactive: _flush, onHide: _flush, onPause: _flush);
    _load().ignore();
  }

  Future<void> _load() async {
    try {
      final d = await DraftStore.instance.read(draftKey);
      if (!mounted || _ended) return;
      _ready = true;
      // 읽는 사이 이미 적기 시작했거나 채워서 연 화면이면 그것을 둔다
      if (d == null || draft != null) return;
      super.setState(() {
        applyDraft(d);
        _restored = draft != null;
      });
      _saved = draft;
    } catch (_) {
      _ready = true; // 읽지 못해도 쓰는 데는 지장이 없다
    }
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    if (_ended) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 500), _flush);
  }

  void _flush() {
    _timer?.cancel();
    _timer = null;
    if (_ended || !_ready) return;
    final d = draft;
    if (_same(d, _saved)) return;
    _saved = d;
    (d == null ? DraftStore.instance.remove(draftKey) : DraftStore.instance.write(draftKey, d)).ignore();
  }

  static bool _same(Draft? a, Draft? b) {
    if (a == null || b == null) return a == null && b == null;
    final pa = a['photos'], pb = b['photos'];
    if ((pa == null) != (pb == null) || '$pa' != '$pb') return false;
    return mapEquals({...a}..remove('photos'), {...b}..remove('photos'));
  }

  /// 저장했거나 버렸다: 남긴 것을 지우고 더 남기지 않는다
  void endDraft() {
    if (_ended) return;
    _ended = true;
    _timer?.cancel();
    DraftStore.instance.remove(draftKey).ignore();
  }

  /// 새로 쓰던 화면을 나갔다: 남겨 둔 것을 알린다. '지우기'를 누르면 버린다
  void draftLeft(BuildContext context) {
    _flush();
    final key = draftKey;
    showToast(context, '쓰던 글을 임시 저장했어요.', action: '지우기', onAction: () => DraftStore.instance.remove(key).ignore());
  }

  /// 이어서 연 화면 맨 위 한 줄: '쓰던 글을 이어서 열었어요.' · 오른쪽 글자 단추(새로 쓰기 / 고치기 전으로)
  List<Widget> draftNotice({bool editing = false}) => [
        if (_restored)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.s),
            child: Row(children: [
              Expanded(child: Semantics(liveRegion: true, child: WordText(editing ? '고치던 글을 이어서 열었어요.' : '쓰던 글을 이어서 열었어요.', style: AppType.sub))),
              const SizedBox(width: Space.s),
              TextLink(label: editing ? '고치기 전으로' : '새로 쓰기', soft: true, end: true, onPress: () => _confirmReset(editing)),
            ]),
          ),
      ];

  void _confirmReset(bool editing) => appAlert(context, editing ? '고치던 글을 지울까요?' : '쓰던 글을 지울까요?', editing ? '저장해 둔 처음 글로 돌아가요. 고치던 내용은 되돌릴 수 없어요.' : '처음부터 새로 써요. 쓰던 글은 되돌릴 수 없어요.', [
        const AlertButton('취소', style: AlertStyle.cancel),
        AlertButton('지우기', style: AlertStyle.destructive, onPress: () {
          if (!mounted) return;
          setState(() {
            resetDraft();
            _restored = false;
          });
          _flush();
        }),
      ]);

  @override
  void dispose() {
    _flush();
    _life?.dispose();
    super.dispose();
  }
}
