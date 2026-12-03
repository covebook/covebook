// 갈피 보드 시간대별 하늘(2026-12-02 사용자 시안 '갈피 시간에 맞게 배경 … 누르면 시간대별로 배경이 바뀌게, 안 누르면 그냥 흰 배경'):
// 지금 시각의 하늘 그림 하나를 보드 뒤에 깐다. 켜고 끄기는 기기마다 기억한다(보드 머리 오른쪽 해 · 달 아이콘)
library;

enum BoardSky {
  dawn('새벽', 5),
  morning('아침', 7),
  midday('한낮', 11),
  sunset('노을', 16),
  twilight('초저녁', 19),
  night('깊은 밤', 22);

  const BoardSky(this.label, this.from);

  /// 화면 읽기 이름(시안 이름 그대로)
  final String label;

  /// 이 하늘이 시작하는 시(새벽 05–07 · 아침 07–11 · 한낮 11–16 · 노을 16–19 · 초저녁 19–22 · 깊은 밤 22–05)
  final int from;

  /// 하늘 그림(assets/board_sky/, 사용자 그림 880×1787을 webp 95로 다시 저장. 2026-12-03 사용자 '갈피보드 이미지 이걸로 바꿔': 더 옅은 새 그림)
  String get asset => 'assets/board_sky/$name.webp';

  /// 어두운 하늘: 머리 · 책 줄 · 단추 글자를 흰색으로
  bool get dark => this == twilight || this == night;
}

/// 그 시각의 하늘
BoardSky boardSkyAt(DateTime t) {
  final h = t.hour;
  if (h < BoardSky.dawn.from || h >= BoardSky.night.from) return BoardSky.night;
  return BoardSky.values.lastWhere((s) => h >= s.from);
}

/// 다음에 하늘이 바뀌는 때(보는 동안 시간대가 넘어가면 그때 바꾼다)
DateTime boardSkyNextChange(DateTime t) {
  for (final s in BoardSky.values) {
    final at = DateTime(t.year, t.month, t.day, s.from);
    if (at.isAfter(t)) return at;
  }
  return DateTime(t.year, t.month, t.day + 1, BoardSky.dawn.from);
}

/// 켜 둔 기록(기기 저장소 열쇠)
const boardSkyKey = 'board-sky:v1';
