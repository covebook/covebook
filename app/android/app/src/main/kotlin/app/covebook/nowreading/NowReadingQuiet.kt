package app.covebook.nowreading

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.app.NotificationCompat
import app.covebook.chaekjang.MainActivity
import app.covebook.chaekjang.R
import app.covebook.readingwidget.ReadingCard
import app.covebook.readingwidget.ReadingWidgetStore
import com.ryanheise.audioservice.AudioService
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

// 소리 없이 읽는 동안의 '읽는 중' 알림(앱 쪽은 lib/services/quiet_card.dart). 소리 서비스가 없어 보통 알림으로 띄운다.
// - 앱이 떠 있으면 단추는 앱의 타이머로 보낸다(한 곳에서만 쓴다). 앱이 꺼져 있으면 저장(reading-state:v2)을 직접 고치고 알림과 위젯을 다시 그린다
// - 앱이 꺼져도 알림과 흐르는 시계는 남는다(앱도 무음 독서는 꺼져 있던 동안을 잰다, ReadingStore.wallClock)
object NowReadingQuiet {
  const val PRE = NowReadingCard.PRE + "QUIET_"
  private const val TAG = "NowReading"
  private const val ID = 1125 // 소리 서비스 알림은 1124
  private const val CHANNEL = "app.covebook.reading" // 소리 서비스와 같은 채널(휴대폰 설정에서 하나로 보인다)
  private const val PREFS = "now_reading_quiet"

  private val main = Handler(Looper.getMainLooper())

  @Volatile private var channel: MethodChannel? = null
  private var channelMade = false
  private var artPath: String? = null
  private var art: Bitmap? = null

  fun register(context: Context, engine: FlutterEngine) {
    val app = context.applicationContext
    val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "app.covebook/now_reading")
    ch.setMethodCallHandler { call, result ->
      when (call.method) {
        "show" -> {
          val d = JSONObject(call.arguments as Map<*, *>)
          save(app, d)
          show(app, d)
          result.success(null)
        }
        "hide" -> {
          hide(app)
          result.success(null)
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

  private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
  private fun save(ctx: Context, d: JSONObject?) = prefs(ctx).edit().apply { if (d == null) remove("card") else putString("card", d.toString()) }.apply()
  private fun saved(ctx: Context): JSONObject? = try {
    prefs(ctx).getString("card", null)?.let { JSONObject(it) }
  } catch (_: Exception) {
    null
  }

  private fun manager(ctx: Context) = ctx.getSystemService(NotificationManager::class.java)

  private fun hide(ctx: Context) {
    save(ctx, null)
    manager(ctx)?.cancel(ID)
  }

  private fun show(ctx: Context, d: JSONObject) {
    try {
      val nm = manager(ctx) ?: return
      // 소리 서비스(audio_service 사본)가 만드는 것과 같은 채널 · 같은 값. 이미 있으면 설명 글만 고쳐진다(등급 · 소리는 그대로)
      if (Build.VERSION.SDK_INT >= 26 && !channelMade) {
        channelMade = true
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "읽는 중 · 환경음", NotificationManager.IMPORTANCE_DEFAULT).apply {
          description = "읽는 동안 읽는 책 · 읽은 시간 · 멈춤 단추를 보여 줘요"
          setShowBadge(false)
          setSound(null, null)
          enableVibration(false)
          lockscreenVisibility = NotificationCompat.VISIBILITY_PUBLIC
        })
      }
      val running = d.optBoolean("running")
      val r = NowReading(
        reading = true, running = running, playing = running, sub = d.optString("sub"), title = null,
        since = d.optLong("since"), elapsed = d.optLong("elapsed"), art = artOf(if (d.isNull("cover")) null else d.optString("cover")),
      )
      val open = PendingIntent.getActivity(
        ctx, 1001, Intent(ctx, MainActivity::class.java).setAction(AudioService.NOTIFICATION_CLICK_ACTION).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
      )
      nm.notify(ID, NotificationCompat.Builder(ctx, CHANNEL)
        .setSmallIcon(R.drawable.ic_stat_shelf)
        .setContentTitle(r.sub)
        .setContentIntent(open)
        .setCustomContentView(NowReadingCard.views(ctx, r, false, "QUIET_", 10))
        .setCustomBigContentView(NowReadingCard.views(ctx, r, false, "QUIET_", 10))
        .setColor(ctx.getColor(R.color.now_card))
        .setCategory(NotificationCompat.CATEGORY_STOPWATCH)
        .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
        .setShowWhen(false)
        .setOnlyAlertOnce(true)
        .setSilent(true)
        .setOngoing(running)
        .build())
    } catch (e: Exception) {
      Log.e(TAG, "quiet card", e) // 권한이 없거나 그리지 못해도 타이머는 간다
    }
  }

  /** 표지 파일을 작게 읽는다(같은 파일이면 다시 읽지 않는다) */
  private fun artOf(path: String?): Bitmap? {
    if (path == null) return null
    if (path == artPath && art != null) return art
    val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, size)
    var sample = 1
    while (minOf(size.outWidth, size.outHeight) / (sample * 2) >= 200) sample *= 2
    art = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
    artPath = path
    return art
  }

  /** 단추: pause · play · end */
  fun act(ctx: Context, action: String, pending: BroadcastReceiver.PendingResult, attempt: Int = 0) {
    val done = AtomicBoolean(false)
    fun finish() {
      if (done.compareAndSet(false, true)) pending.finish()
    }
    val ch = channel
    if (ch == null) {
      Thread {
        try {
          offline(ctx, action)
        } finally {
          finish()
        }
      }.start()
      return
    }
    main.postDelayed({ finish() }, 8000)
    ch.invokeMethod("action", action, object : MethodChannel.Result {
      override fun success(r: Any?) = finish()
      override fun error(code: String, msg: String?, details: Any?) {
        Log.w(TAG, "quiet $action $code $msg")
        finish()
      }
      // 앱이 막 켜지는 중이라 아직 받을 준비가 안 됐으면 잠깐 뒤 다시
      override fun notImplemented() {
        if (attempt < 4 && done.compareAndSet(false, true)) main.postDelayed({ act(ctx, action, pending, attempt + 1) }, 500) else finish()
      }
    })
  }

  /** 앱이 꺼져 있다. 끝내기는 멈춰 두기만 한다: 다음에 앱을 켜면 멈춘 때까지 묻지 않고 기록한다(settleLeftoverReading) */
  private fun offline(ctx: Context, action: String) {
    val a = ReadingWidgetStore.setRunning(ctx, action == "play")
    if (a != null) ReadingCard.timerChanged(ctx, a)
    if (a == null || action == "end") return hide(ctx)
    val d = saved(ctx) ?: return hide(ctx)
    changed(ctx, d, a)
  }

  /** 앱이 꺼진 채 위젯에서 멈추거나 이어 했을 때도 이 알림을 맞춘다 */
  fun timerChanged(ctx: Context, active: JSONObject) {
    val d = saved(ctx) ?: return
    changed(ctx, d, active)
  }

  private fun changed(ctx: Context, d: JSONObject, a: JSONObject) {
    val acc = a.optDouble("accumulatedMs", 0.0).toLong()
    val running = !a.isNull("runningSince")
    d.put("running", running)
    d.put("elapsed", acc)
    d.put("since", (if (running) a.getDouble("runningSince").toLong() else System.currentTimeMillis()) - acc)
    save(ctx, d)
    show(ctx, d)
  }
}
