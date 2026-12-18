package app.covebook.readingwidget

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import app.covebook.shelfwidget.ShelfWidgetProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

// 앱(Dart, lib/services/reading_widget.dart)과 책장 위젯의 읽기 화면(ReadingCard) 사이.
// - update: 앱이 위젯 칸에 있는 책들(제목 · 지은이 · 표지 · 갈피)과 진행 중 독서를 넘긴다 → 읽기 화면을 띄운 위젯만 다시 그린다
// - count: 놓인 책장 위젯 수(앱이 켤 때 타이머를 실제 시계로 셀지 정한다)
// - takeOpen: 위젯의 앱으로 이동 아이콘 · 표지 등으로 열렸으면 그 대상(책 id, 'marks:책 id', 'play:책 id', 'sound:책 id', 빈 글자)을 한 번 돌려준다
// 위젯의 재생 · 멈춤은 앱 엔진이 떠 있으면 'action'으로 앱에 보내고(앱 타이머 한 곳에서만 쓴다), 엔진이 없을 때만 네이티브가 저장을 고친다.
// 엔진은 소리(audio_service) 때문에 화면보다 오래 살 수 있어서, 화면이 닫힐 때가 아니라 엔진이 없어질 때 연결을 끊는다
object ReadingWidgetChannel {
  const val EXTRA_OPEN = "app.covebook.reading_widget.open"

  private val worker = Executors.newSingleThreadExecutor()
  private val main = Handler(Looper.getMainLooper())

  @Volatile private var channel: MethodChannel? = null
  @Volatile private var pendingOpen: String? = null

  fun register(context: Context, engine: FlutterEngine) {
    val app = context.applicationContext
    val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "app.covebook/reading_widget")
    ch.setMethodCallHandler { call, result ->
      when (call.method) {
        "update" -> {
          val text = call.arguments as? String
          worker.execute {
            val before = ReadingCard.bookKeys(ReadingCard.data(app))
            ReadingCard.save(app, text)
            // 책 목록이 바뀌면(처음 넘김 · 칸의 책이 바뀜) 책장 그림의 누르는 자리도 다시 단다: 책 값이 있어야 누르면 읽기 화면이 된다
            val n = if (ReadingCard.bookKeys(ReadingCard.data(app)) != before) ShelfWidgetProvider.updateAll(app) else ShelfWidgetProvider.updateReading(app)
            main.post { result.success(n) }
          }
        }
        "count" -> result.success(ShelfWidgetProvider.count(app))
        "bookIds" -> result.success(ShelfWidgetProvider.bookIds(app))
        "takeOpen" -> {
          result.success(pendingOpen)
          pendingOpen = null
        }
        else -> result.notImplemented()
      }
    }
    channel = ch
    engine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
      override fun onPreEngineRestart() {}
      override fun onEngineWillDestroy() {
        if (channel === ch) channel = null
      }
    })
  }

  /** 앱이 열린 인텐트에 위젯의 '앱으로 이동' 표시가 있으면 받아 둔다(앱이 takeOpen으로 꺼낸다) */
  fun opened(intent: Intent?) {
    val v = intent?.getStringExtra(EXTRA_OPEN) ?: return
    // 최근 앱 목록에서 다시 열면 예전 인텐트가 그대로 온다: 그때 누른 것이 아니다(▶였다면 독서가 저절로 시작된다)
    if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
    pendingOpen = v
    intent.removeExtra(EXTRA_OPEN)
  }

  val engineAlive: Boolean get() = channel != null

  /**
   * 앱 엔진이 떠 있으면 앱의 타이머(toggle) · 소리(sound, scene: 켤 소리 id · 끄면 null)로 보낸다. done(true): 앱이 했다, done(false): 앱이 받지 못했다(아무것도 하지 않는다),
   * done(null): 엔진이 없다 → 부른 쪽이 저장을 직접 고친다. 앱이 막 켜지는 중이라 아직 받을 준비가 안 됐으면 잠깐 뒤 다시 보낸다
   */
  fun send(action: String, bookId: String?, done: (Boolean?) -> Unit, scene: String? = null, attempt: Int = 0) {
    val ch = channel ?: return done(null)
    ch.invokeMethod("action", mapOf("action" to action, "book" to bookId, "scene" to scene), object : MethodChannel.Result {
      override fun success(r: Any?) = done(true)
      override fun error(code: String, msg: String?, details: Any?) = done(false)
      override fun notImplemented() {
        if (attempt < 4) main.postDelayed({ send(action, bookId, done, scene, attempt + 1) }, 500) else done(false)
      }
    })
  }
}
