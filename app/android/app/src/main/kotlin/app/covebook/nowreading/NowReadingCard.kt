package app.covebook.nowreading

import android.app.Notification
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.os.Build
import android.os.SystemClock
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaControllerCompat
import android.support.v4.media.session.MediaSessionCompat
import android.text.format.DateUtils
import android.util.Log
import android.view.View
import android.widget.RemoteViews
import androidx.core.app.NotificationCompat
import app.covebook.chaekjang.R
import com.ryanheise.audioservice.AudioService

// 읽는 중 알림(2026-12-16 사용자 시안 '이렇게 바꿔 알림쪽'): 장면 그림 · 흐르는 시간 · '코스모스 · 빗소리' · 멈추기 · 끝내기.
// 전에는 휴대폰이 그리는 미디어 카드였다(배치를 바꿀 수 없어 직접 그린다). 소리 서비스(audio_service 사본)가 알림을 만들 때마다 부른다.
// 값은 앱(services/ambient.dart)이 곡 정보 덧붙임(extras)으로 넘긴다:
// - reading: 진행 중 독서가 있는지(없으면 소리만: 시간 대신 소리 이름, 끝내기 없음)
// - running: 재는 중인지, since: 재기를 시작한 셈이 되는 시각(ms), elapsed: 멈췄을 때 읽은 시간(ms)
// - sub: 둘째 줄
// 시간은 시계(Chronometer)가 스스로 센다: 앱이 매초 깨어나 알림을 고치지 않는다
// 소리를 켜지 않고 읽을 때는 소리 서비스가 없다: 같은 모양의 알림을 NowReadingQuiet가 직접 띄운다(2026-12-16, 타이머 기본이 무음)
/** 알림에 보일 값 */
class NowReading(val reading: Boolean, val running: Boolean, val playing: Boolean, val sub: String, val title: CharSequence?, val since: Long, val elapsed: Long, val art: Bitmap?)

object NowReadingCard : AudioService.NotificationMaker {
  private const val TAG = "NowReading"

  /** 단추가 부를 재생 세션(알림을 만들 때마다 지금 서비스 것으로) */
  @Volatile private var token: MediaSessionCompat.Token? = null

  private var artSource: Bitmap? = null
  private var artRound: Bitmap? = null

  override fun make(service: AudioService, builder: NotificationCompat.Builder, metadata: MediaMetadataCompat, art: Bitmap?, playing: Boolean, foreground: Boolean): Notification? = try {
    token = service.sessionToken
    val r = NowReading(
      reading = metadata.getLong("reading") == 1L, running = metadata.getLong("running") == 1L, playing = playing,
      sub = metadata.getString("sub").orEmpty(), title = metadata.description.title,
      since = metadata.getLong("since"), elapsed = metadata.getLong("elapsed"), art = art,
    )
    builder
      .setCustomContentView(views(service, r, foreground, "", 0))
      .setCustomBigContentView(views(service, r, foreground, "", 0))
      .setLargeIcon(null as Bitmap?)
      .setColor(service.getColor(R.color.now_card))
      .setColorized(true)
      .setCategory(NotificationCompat.CATEGORY_STOPWATCH)
      .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
      .setOnlyAlertOnce(true)
      // 재는 동안은 밀어 지우지 못하고(안드로이드 14부터는 휴대폰이 허용한다), 멈추면 지울 수 있다
      .setOngoing(playing)
      .build()
  } catch (e: Exception) {
    // 그리지 못해도 소리 서비스는 떠야 한다: 원래 미디어 알림으로
    Log.e(TAG, "card", e)
    null
  }

  /**
   * 안쪽 바탕. 안드로이드 12부터는 휴대폰이 알림 전체를 우리 색으로 칠하므로 두지 않는다(안드로이드 16은 색을 비치게 칠해 네모로 보였다).
   * 색을 칠해 주지 않을 수 있을 때만 밝은 테마에서 깐다(흰 글자가 묻히지 않게): 앞 서비스에서 내려온 알림(오래 멈춤), 확인하지 못한 삼성
   */
  private fun backdrop(foreground: Boolean): Int = when {
    Build.VERSION.SDK_INT < 31 -> R.drawable.now_card_bg
    !foreground || Build.MANUFACTURER.equals("samsung", ignoreCase = true) -> R.drawable.now_card_light_bg
    else -> 0
  }

  /** kind: 단추가 갈 곳('' 소리 서비스, 'QUIET_' 소리 없는 알림), codes: 단추 번호가 겹치지 않게 더할 값 */
  fun views(ctx: Context, r: NowReading, foreground: Boolean, kind: String, codes: Int): RemoteViews {
    val v = RemoteViews(ctx.packageName, R.layout.now_reading_card)
    v.setInt(R.id.now_root, "setBackgroundResource", backdrop(foreground))
    if (r.reading && r.running) {
      val elapsed = (System.currentTimeMillis() - r.since).coerceAtLeast(0)
      v.setViewVisibility(R.id.now_clock, View.VISIBLE)
      v.setViewVisibility(R.id.now_still, View.GONE)
      v.setChronometer(R.id.now_clock, SystemClock.elapsedRealtime() - elapsed, null, true)
    } else {
      v.setChronometer(R.id.now_clock, SystemClock.elapsedRealtime(), null, false)
      v.setViewVisibility(R.id.now_clock, View.GONE)
      v.setViewVisibility(R.id.now_still, View.VISIBLE)
      v.setTextViewText(R.id.now_still, if (r.reading) DateUtils.formatElapsedTime(r.elapsed / 1000) else r.title)
    }
    v.setTextViewText(R.id.now_sub, r.sub)
    val round = rounded(ctx, r.art)
    if (round == null) {
      v.setViewVisibility(R.id.now_art, View.GONE)
      // 그림이 없으면 글자가 카드 왼쪽 끝에 붙는다(안드로이드 12부터 안쪽 여백 0): 그림 없는 카드만 왼쪽을 띄운다
      val res = ctx.resources
      v.setViewPadding(R.id.now_root, (14 * res.displayMetrics.density).toInt(), 0, res.getDimensionPixelSize(R.dimen.now_pad_end), 0)
    } else {
      v.setImageViewBitmap(R.id.now_art, round)
    }
    v.setImageViewResource(R.id.now_toggle_icon, if (r.playing) R.drawable.now_ic_pause else R.drawable.now_ic_play)
    v.setContentDescription(R.id.now_toggle, if (r.playing) "멈추기" else if (r.reading) "이어 읽기" else "재생")
    v.setOnClickPendingIntent(R.id.now_toggle, act(ctx, PRE + kind + if (r.playing) "PAUSE" else "PLAY", codes + if (r.playing) 1 else 2))
    if (r.reading) {
      v.setContentDescription(R.id.now_end, "독서 끝내기")
      v.setOnClickPendingIntent(R.id.now_end, act(ctx, PRE + kind + "END", codes + 3))
    } else {
      v.setViewVisibility(R.id.now_end, View.GONE)
    }
    return v
  }

  private fun act(ctx: Context, action: String, code: Int): PendingIntent = PendingIntent.getBroadcast(
    ctx, code, Intent(ctx, NowReadingReceiver::class.java).setAction(action),
    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
  )

  /** 장면 그림을 둥근 모서리로(알림은 그림을 잘라 주지 않는다). 같은 그림이면 다시 만들지 않는다 */
  private fun rounded(ctx: Context, src: Bitmap?): Bitmap? {
    if (src == null) return null
    if (src === artSource) return artRound
    val px = (56 * ctx.resources.displayMetrics.density).toInt().coerceAtLeast(1)
    val out = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888)
    val side = minOf(src.width, src.height).toFloat()
    val shader = BitmapShader(src, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
    shader.setLocalMatrix(Matrix().apply {
      setTranslate(-(src.width - side) / 2, -(src.height - side) / 2)
      postScale(px / side, px / side)
    })
    val r = px * 0.18f
    Canvas(out).drawRoundRect(RectF(0f, 0f, px.toFloat(), px.toFloat()), r, r, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply { this.shader = shader })
    artSource = src
    artRound = out
    return out
  }

  fun send(ctx: Context, action: String?) {
    val controls = MediaControllerCompat(ctx, token ?: return).transportControls
    when (action) {
      PRE + "PLAY" -> controls.play()
      PRE + "PAUSE" -> controls.pause()
      PRE + "END" -> controls.sendCustomAction("end", null)
    }
  }

  const val PRE = "app.covebook.now_reading."
}

/** 알림 단추 → 재생 세션. 앱(ambient.dart)은 이어폰 단추와 같은 길로 받아 타이머를 같이 움직인다. 소리 없는 알림의 단추는 NowReadingQuiet로 */
class NowReadingReceiver : BroadcastReceiver() {
  override fun onReceive(ctx: Context, intent: Intent) {
    val action = intent.action ?: return
    try {
      if (action.startsWith(NowReadingQuiet.PRE)) {
        NowReadingQuiet.act(ctx.applicationContext, action.removePrefix(NowReadingQuiet.PRE).lowercase(), goAsync())
      } else {
        NowReadingCard.send(ctx.applicationContext, action)
      }
    } catch (e: Exception) {
      Log.e("NowReading", "action $action", e)
    }
  }
}
