package app.covebook.readingwidget

import android.app.Activity
import android.os.Bundle

// 위젯의 스피커를 누르면 거치는, 보이지 않는 화면(2026-12-17 사용자 '위젯에 소리 아이콘도 넣는 거 어때'). 앱이 떠 있으면 앱의 소리만 바꾸고(빗소리 → 벽난로 → 꺼짐) 바로 닫힌다.
// 방송(BroadcastReceiver)으로 받지 않는 까닭: 앱이 꺼져 있으면 소리를 낼 엔진이 없어 앱을 열어야 하는데, 안드로이드는 방송을 받은 쪽에서 화면을 열지 못하게 막는다
class WidgetSoundActivity : Activity() {
  override fun onCreate(state: Bundle?) {
    super.onCreate(state)
    intent.getStringExtra(ReadingCard.EXTRA_BOOK)?.let { ReadingCard.sound(this, it) }
    finish()
  }
}
