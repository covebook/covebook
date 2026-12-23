package app.covebook.readingwidget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

import app.covebook.chaekjang.R

// 책장 위젯에서 책을 누르면 그 위젯이 바뀌는 '읽기 화면'(2026-12-03 사용자 '읽는 책 위젯은 기존 위젯에서 책 클릭하면 그게 뜨는 거야',
// 처음 시안은 2026-12-02 따로 놓는 '읽는 책' 위젯이었고 안드로이드에서는 없앴다. iOS는 책장 위젯이 없어 따로 놓는 위젯 그대로).
// 앱이 넘긴 값(ReadingWidgetChannel update, JSON: 위젯 칸에 있는 책마다 제목 · 지은이 · 표지 · 갈피와 진행 중 독서 하나)을 그린다:
// - 책: '‹ 책장'(책장 그림으로) · 표지 · 제목 · 지은이 · 갈피 단추 · 재생 단추 · 앱으로 이동 아이콘
// - 재는 중(그 책을 재고 있을 때): 작은 제목 · 흐르는 시계(Chronometer, 위젯이 스스로 센다) · 스피커와 소리 이름 · 갈피 · 멈춤(멈춰 있으면 재생)
// - 갈피: '‹ 제목'(책으로) · 최근 남긴 문장 · 읽는 중 시간 · ‹ 1/3 ›
// 다른 책을 재는 중이거나 완독한 책이면 재생은 앱을 연다(바꿔 읽기 · 다시 읽기를 앱이 묻는다).
// 화면 바꾸기와 갈피 넘기기는 위젯 안에서만(위젯마다 따로 기억: ShelfWidgetProvider 'mode · book · idx'), 재생 · 멈춤은 앱의 타이머를 움직인다
object ReadingCard {
  private const val TAG = "ReadingWidget"
  private const val PREFS = "reading_widget"

  private val main = Handler(Looper.getMainLooper())

  private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

  fun save(ctx: Context, text: String?) {
    prefs(ctx).edit().putString("data", text).commit()
  }

  fun data(ctx: Context): JSONObject? = try {
    prefs(ctx).getString("data", null)?.let { JSONObject(it) }
  } catch (e: Exception) {
    null
  }

  /** 앱이 넘긴 책 id들(차례 무관). 바뀌면 책장 그림의 누르는 자리도 다시 그린다 */
  fun bookKeys(d: JSONObject?): String = d?.optJSONObject("books")?.keys()?.asSequence()?.sorted()?.joinToString(",") ?: ""

  /** 앱이 넘긴 책(위젯 칸에 있는 책만). 없으면 null */
  fun book(d: JSONObject?, bookId: String?): JSONObject? = if (bookId == null) null else d?.optJSONObject("books")?.optJSONObject(bookId)

  fun marksCount(ctx: Context, bookId: String?): Int = book(data(ctx), bookId)?.optJSONArray("marks")?.length() ?: 0

  /** 그 책을 재는 중인 진행 중 독서(다른 책이면 null) */
  private fun timerOf(d: JSONObject?, bookId: String): JSONObject? = d?.optJSONObject("timer")?.takeIf { it.optStringOrNull("book") == bookId }

  /** 다른 책(또는 책 없이)을 재는 중인지 */
  private fun busyElsewhere(d: JSONObject?, bookId: String): Boolean {
    val t = d?.optJSONObject("timer") ?: return false
    return t.optStringOrNull("book") != bookId
  }

  /**
   * 위젯에 보일 읽기 화면. marks: 갈피 화면, idx: 갈피 번호. act(이름, 요청 번호): 그 위젯의 단추가 보낼 방송.
   * widthDp: 위젯 폭(좁으면 소리 자리를 두지 않는다), heightDp: 읽기 화면 높이(표지를 이 높이에 맞춘다).
   * 앱이 그 책을 아직 넘기지 않았으면 null(책장 그림을 그린다)
   */
  fun views(ctx: Context, id: Int, bookId: String, marksMode: Boolean, idx: Int, widthDp: Int, heightDp: Float, act: (String, Int) -> PendingIntent): RemoteViews? {
    val d = data(ctx)
    val book = book(d, bookId) ?: return null
    val v = RemoteViews(ctx.packageName, R.layout.reading_widget)
    val title = book.optString("title")
    val timer = timerOf(d, bookId)
    for ((view, code) in listOf(R.id.rw_open to 0, R.id.rw_open2 to 1, R.id.rw_cover to 3)) {
      open(ctx, id, bookId, code)?.let { v.setOnClickPendingIntent(view, it) }
    }
    val now = System.currentTimeMillis()
    val running = timer?.optBoolean("running") == true
    val base = SystemClock.elapsedRealtime() - (timer?.let { elapsed(it, now) } ?: 0L)
    if (marksMode) {
      v.setViewVisibility(R.id.rw_book, View.GONE)
      v.setViewVisibility(R.id.rw_marks, View.VISIBLE)
      v.setTextViewText(R.id.rw_back, title)
      v.setContentDescription(R.id.rw_back, "$title, 책으로 돌아가기")
      v.setOnClickPendingIntent(R.id.rw_back, act(ACT_BACK, 4))
      val marks = book.optJSONArray("marks")
      val n = marks?.length() ?: 0
      if (n == 0) {
        v.setTextViewText(R.id.rw_mark_text, keepAll("이 책에 남긴 문장이 아직 없어요."))
        v.setTextColor(R.id.rw_mark_text, 0xFF8B95A1.toInt())
        v.setViewVisibility(R.id.rw_pager, View.GONE)
      } else {
        val i = idx.coerceIn(0, n - 1)
        v.setTextViewText(R.id.rw_mark_text, keepAll(marks!!.getJSONObject(i).optString("text")))
        v.setTextColor(R.id.rw_mark_text, 0xFF191F28.toInt())
        v.setViewVisibility(R.id.rw_pager, View.VISIBLE)
        v.setTextViewText(R.id.rw_count, "${i + 1}/$n")
        v.setContentDescription(R.id.rw_count, "갈피 ${n}개 중 ${i + 1}번째")
        // 화살표는 늘 둔다(2026-12-03 사용자 '1/1 이거 안 맞는데 < 1/3 > 이런 식으로'): 하나뿐이면 옅게(grey300) 두고 누르지 않는다
        val more = n > 1
        val tint = if (more) 0xFF6B7684.toInt() else 0xFFD1D6DB.toInt()
        v.setInt(R.id.rw_prev, "setColorFilter", tint)
        v.setInt(R.id.rw_next, "setColorFilter", tint)
        if (more) {
          v.setOnClickPendingIntent(R.id.rw_prev, act(ACT_PREV, 5))
          v.setOnClickPendingIntent(R.id.rw_next, act(ACT_NEXT, 6))
        }
      }
      open(ctx, id, "marks:$bookId", 7)?.let { v.setOnClickPendingIntent(R.id.rw_mark_text, it) }
      if (timer != null) {
        v.setViewVisibility(R.id.rw_mark_time, View.VISIBLE)
        v.setChronometer(R.id.rw_mark_time, base, if (running) "읽는 중 %s" else "멈춤 %s", running)
        // 멈춘 시계는 다시 그리지 않아 앞글자가 붙지 않을 수 있다: 글을 직접 둔다
        if (!running) v.setTextViewText(R.id.rw_mark_time, "멈춤 ${clock(elapsed(timer, now))}")
      } else {
        v.setViewVisibility(R.id.rw_mark_time, View.GONE)
        v.setChronometer(R.id.rw_mark_time, base, null, false)
      }
      return v
    }
    v.setViewVisibility(R.id.rw_book, View.VISIBLE)
    v.setViewVisibility(R.id.rw_marks, View.GONE)
    v.setOnClickPendingIntent(R.id.rw_shelf, act(ACT_SHELF, 11))
    // 표지는 위아래 여백(14씩)만 두고 꽉 채운다: 아래 끝이 오른쪽 단추 아래 끝과 한 줄이 된다(2026-12-23 사용자 '책썸네일 하단 라인이 안 맞는데')
    val image = cover(ctx, book.optStringOrNull("cover"), maxOf(60f, heightDp - 28))
    v.setImageViewBitmap(R.id.rw_cover, image)
    v.setContentDescription(R.id.rw_cover, "$title, 앱에서 보기")
    if (timer != null) {
      v.setViewVisibility(R.id.rw_title, View.GONE)
      v.setViewVisibility(R.id.rw_author, View.GONE)
      v.setViewVisibility(R.id.rw_title_small, View.VISIBLE)
      v.setViewVisibility(R.id.rw_timer, View.VISIBLE)
      v.setTextViewText(R.id.rw_title_small, title)
      v.setChronometer(R.id.rw_timer, base, null, running)
      // 소리: 재는 동안만. 표지 · 여백 · 단추 둘을 뺀 자리에 아이콘과 이름이 들어갈 때만 보인다
      val wide = widthDp - 28 - image.width / ctx.resources.displayMetrics.density - 14 - 96 >= 60
      v.setViewVisibility(R.id.rw_sound, if (wide) View.VISIBLE else View.GONE)
      if (wide) {
        val sound = timer.optJSONObject("sound")
        val now = soundNow(sound)?.optString("name")
        val next = nextSound(sound)?.optString("name")
        v.setImageViewResource(R.id.rw_sound_icon, if (now != null) R.drawable.rw_ic_volume else R.drawable.rw_ic_volume_off)
        v.setTextViewText(R.id.rw_sound_name, now ?: "소리 꺼짐")
        val tap = if (next != null) "눌러서 $next 켜기" else if (now != null) "눌러서 소리 끄기" else "눌러서 켜기"
        v.setContentDescription(R.id.rw_sound, if (now != null) "$now 켜짐, $tap" else "소리 꺼짐, $tap")
        v.setOnClickPendingIntent(R.id.rw_sound, soundTap(ctx, id, bookId, 12))
      }
    } else {
      v.setViewVisibility(R.id.rw_sound, View.GONE)
      v.setViewVisibility(R.id.rw_title, View.VISIBLE)
      v.setViewVisibility(R.id.rw_author, View.VISIBLE)
      v.setViewVisibility(R.id.rw_title_small, View.GONE)
      v.setViewVisibility(R.id.rw_timer, View.GONE)
      v.setChronometer(R.id.rw_timer, base, null, false)
      v.setTextViewText(R.id.rw_title, keepAll(title))
      v.setTextViewText(R.id.rw_author, book.optString("author"))
    }
    v.setImageViewResource(R.id.rw_play, if (running) R.drawable.rw_ic_pause else R.drawable.rw_ic_play)
    v.setContentDescription(R.id.rw_play, if (running) "멈추기" else if (timer != null) "이어 읽기" else "읽기 시작")
    // 다른 책을 재는 중이거나 완독한 책은 앱을 열어 시작한다(책 바꾸기는 나눠 저장하고, 다시 읽기는 앱이 묻는다)
    val canStart = timer != null || (!busyElsewhere(d, bookId) && book.optBoolean("canStart", true))
    val play = if (canStart) act(ACT_TOGGLE, 8) else open(ctx, id, "play:$bookId", 9)
    play?.let { v.setOnClickPendingIntent(R.id.rw_play, it) }
    v.setOnClickPendingIntent(R.id.rw_marks_btn, act(ACT_MARKS, 10))
    return v
  }

  const val ACT_SHELF = "app.covebook.reading_widget.SHELF"
  const val ACT_BOOK = "app.covebook.reading_widget.BOOK"
  const val ACT_MARKS = "app.covebook.reading_widget.MARKS"
  const val ACT_BACK = "app.covebook.reading_widget.BACK"
  const val ACT_PREV = "app.covebook.reading_widget.PREV"
  const val ACT_NEXT = "app.covebook.reading_widget.NEXT"
  const val ACT_TOGGLE = "app.covebook.reading_widget.TOGGLE"
  const val EXTRA_BOOK = "app.covebook.reading_widget.book"

  /** 앱이 꺼진 채 저장에서 고친 진행 중 독서를 위젯 값에 옮긴다 */
  private fun putTimer(ctx: Context, a: JSONObject) {
    val d = data(ctx) ?: return
    val since = if (a.isNull("runningSince")) null else a.getDouble("runningSince").toLong()
    d.put("timer", JSONObject().apply {
      put("id", a.optString("id"))
      put("book", a.optStringOrNull("myBookId") ?: JSONObject.NULL)
      put("running", since != null)
      put("since", since ?: JSONObject.NULL)
      put("acc", a.optDouble("accumulatedMs", 0.0).toLong())
    })
    save(ctx, d.toString())
  }

  /** 앱이 꺼진 채 알림에서 멈추거나 이어 했다: 읽기 화면을 띄운 위젯을 다시 그린다 */
  fun timerChanged(ctx: Context, a: JSONObject) {
    putTimer(ctx, a)
    app.covebook.shelfwidget.ShelfWidgetProvider.updateReading(ctx)
  }

  /**
   * 재생 · 멈춤: 먼저 위젯의 시계를 바꿔 바로 보이게 하고(redraw), 앱이 떠 있으면 앱 타이머로(앱이 곧 진짜 값을 넘긴다), 없으면 저장을 직접 고친다.
   * 그 책을 재는 중이 아니고 다른 책도 재지 않을 때만 새로 시작한다(다른 책을 재는 중이면 단추가 앱을 연다)
   */
  fun toggle(ctx: Context, bookId: String, pending: BroadcastReceiver.PendingResult, redraw: () -> Unit) {
    val finished = AtomicBoolean(false)
    fun finish() {
      if (finished.compareAndSet(false, true)) pending.finish()
    }
    main.postDelayed({ finish() }, 8000)
    val d = data(ctx) ?: return finish()
    val book = book(d, bookId) ?: return finish()
    val timer = d.optJSONObject("timer")
    if (timer != null && timer.optStringOrNull("book") != bookId) return finish()
    val page = book.takeIf { it.has("page") && !it.isNull("page") }?.optDouble("page")
    val now = System.currentTimeMillis()
    d.put("timer", flipped(timer, bookId, now))
    save(ctx, d.toString())
    redraw()
    ReadingWidgetChannel.send("toggle", bookId, { handled ->
      if (handled == null) {
        // 앱이 꺼져 있다: 앱의 진행 중 독서를 직접 고친다(다음에 앱을 켜면 이어서 보인다)
        Thread {
          val a = ReadingWidgetStore.toggle(ctx, bookId, page)
          if (a != null) {
            putTimer(ctx, a)
            app.covebook.nowreading.NowReadingQuiet.timerChanged(ctx, a) // 소리 없는 '읽는 중' 알림도 같이
          } else {
            // 고치지 못했으면 바꿔 그린 시계를 되돌린다
            data(ctx)?.put("timer", timer ?: JSONObject.NULL)?.let { save(ctx, it.toString()) }
          }
          main.post {
            redraw()
            finish()
          }
        }.start()
      } else {
        if (handled == false) Log.w(TAG, "app did not take the timer action")
        finish()
      }
    })
  }

  /**
   * 스피커(WidgetSoundActivity): 누를 때마다 꺼짐 → 빗소리 → 벽난로 → 꺼짐(2026-12-18 사용자. 차례는 앱이 넘긴 all).
   * 앱이 떠 있으면 다음 소리를 정해 앱에 보낸다. 위젯은 먼저 바꿔 그리고, 앱이 곧 진짜 값을 넘긴다.
   * 앱이 꺼져 있으면 소리를 낼 곳이 없어 앱을 열고 켠다(앱이 takeOpen으로 'sound:책 id'를 꺼낸다). 꺼져 있는데 켜짐으로 남아 보이던 위젯은 꺼짐으로 고치기만 한다
   */
  fun sound(activity: Context, bookId: String) {
    val ctx = activity.applicationContext
    val d = data(ctx) ?: return
    val timer = timerOf(d, bookId) ?: return
    val sound = timer.optJSONObject("sound") ?: JSONObject()
    val next = if (ReadingWidgetChannel.engineAlive) nextSound(sound) else null
    if (next == null && soundNow(sound) == null) {
      openIntent(ctx, "sound:$bookId")?.let { activity.startActivity(it) }
      return
    }
    timer.put("sound", sound.put("now", next?.optString("id") ?: JSONObject.NULL))
    save(ctx, d.toString())
    app.covebook.shelfwidget.ShelfWidgetProvider.updateReading(ctx)
    ReadingWidgetChannel.send("sound", bookId, { ok -> if (ok == false) Log.w(TAG, "app did not take the sound action") }, scene = next?.optString("id"))
  }

  // 지금 나는 소리({id, name}). 꺼져 있거나 앱이 아직 넘기지 않았으면 null
  private fun soundNow(sound: JSONObject?): JSONObject? {
    val all = sound?.optJSONArray("all") ?: return null
    val now = sound.optStringOrNull("now") ?: return null
    return (0 until all.length()).map { all.getJSONObject(it) }.firstOrNull { it.optString("id") == now }
  }

  // 스피커를 누르면 갈 소리: 꺼짐 → 첫 소리 → 다음 소리 → … 마지막 소리 다음은 꺼짐(null)
  private fun nextSound(sound: JSONObject?): JSONObject? {
    val all = sound?.optJSONArray("all") ?: return null
    val now = soundNow(sound)?.optString("id")
    val at = (0 until all.length()).firstOrNull { all.getJSONObject(it).optString("id") == now } ?: -1
    return all.optJSONObject(at + 1)
  }

  // 바꾼 뒤의 시계(위젯에 바로 보일 값): 없으면 시작, 재는 중이면 멈춤, 멈춰 있으면 이어 하기
  private fun flipped(t: JSONObject?, bookId: String, now: Long): JSONObject = when {
    t == null -> JSONObject().put("id", "").put("book", bookId).put("running", true).put("since", now).put("acc", 0)
    t.optBoolean("running") -> JSONObject(t.toString()).put("running", false).put("since", JSONObject.NULL).put("acc", elapsed(t, now))
    else -> JSONObject(t.toString()).put("running", true).put("since", now)
  }

  private fun elapsed(t: JSONObject, now: Long): Long {
    val acc = t.optDouble("acc", 0.0).toLong()
    if (!t.optBoolean("running") || t.isNull("since")) return acc
    return acc + maxOf(0L, now - t.optDouble("since", now.toDouble()).toLong())
  }

  // 앱 clock(domain/reading.dart)과 같은 모양: 한 시간 안이면 '분:초', 넘으면 '시:분:초'
  private fun clock(ms: Long): String {
    val t = ms / 1000
    val h = t / 3600
    val m = (t % 3600) / 60
    val s = t % 60
    return if (h > 0) "%d:%02d:%02d".format(h, m, s) else "%02d:%02d".format(m, s)
  }

  // 한국어를 어절 단위로 줄바꿈(앱 keepAll과 같은 뜻): 붙어 있는 글자 사이에 줄을 바꾸지 않는 표시(U+2060)를 넣는다.
  // 위젯 글자 칸에는 앱 글자 규칙을 걸 수 없고, lineBreakWordStyle="phrase"는 한국어 띄어쓰기 단위가 아니어서 '있/어요'로 끊겼다
  private fun keepAll(s: String): String {
    val b = StringBuilder(s.length * 2)
    for ((i, c) in s.withIndex()) {
      if (i > 0 && !c.isWhitespace() && !s[i - 1].isWhitespace()) b.append('⁠')
      b.append(c)
    }
    return b.toString()
  }

  private fun JSONObject.optStringOrNull(k: String): String? = if (has(k) && !isNull(k)) optString(k) else null

  /** 앱 열기(target: 책 id → 읽기 탭 그 책을 맨 앞에, 'marks:책 id' → 그 책 갈피 목록, 빈 글자 → 앱만) */
  fun open(ctx: Context, id: Int, target: String, code: Int): PendingIntent? {
    val launch = openIntent(ctx, target) ?: return null
    launch.data = Uri.parse("covebook-widget://open/$id/$code/${Uri.encode(target)}")
    return PendingIntent.getActivity(ctx, id * 16 + code, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
  }

  private fun openIntent(ctx: Context, target: String): Intent? = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
    ?.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
    ?.putExtra(ReadingWidgetChannel.EXTRA_OPEN, target)

  private fun soundTap(ctx: Context, id: Int, bookId: String, code: Int): PendingIntent {
    val i = Intent(ctx, WidgetSoundActivity::class.java)
      .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)
      .setData(Uri.parse("covebook-widget://sound/$id/${Uri.encode(bookId)}"))
      .putExtra(EXTRA_BOOK, bookId)
    return PendingIntent.getActivity(ctx, id * 16 + code, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
  }

  /** 위젯 단추가 보낼 방송(그 위젯을 그린 제공자 cls로) */
  fun action(ctx: Context, cls: Class<*>, id: Int, act: String, code: Int, bookId: String? = null): PendingIntent {
    val i = Intent(ctx, cls)
      .setAction(act)
      .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
      .setData(Uri.parse("covebook-widget://act/$id/$code/${Uri.encode(bookId ?: "")}"))
    if (bookId != null) i.putExtra(EXTRA_BOOK, bookId)
    return PendingIntent.getBroadcast(ctx, id * 16 + code, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
  }

  private const val COVER_MAX_W = 140 // dp, reading_widget.xml rw_cover의 maxWidth와 같다

  // 표지: 받아 둔 파일을 줄여 읽어 높이(heightDp)에 맞추고 모서리를 둥글게(4dp). 폭이 넘치는 넓은 표지는 양옆을 잘라 높이를 지킨다. 없으면 2:3 회색 자리
  private fun cover(ctx: Context, path: String?, heightDp: Float): Bitmap {
    val density = ctx.resources.displayMetrics.density
    val maxH = (heightDp * density).toInt()
    var src: Bitmap? = null
    if (path != null && File(path).exists()) {
      try {
        val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, o)
        var sample = 1
        while (o.outHeight / (sample * 2) >= maxH) sample *= 2
        val read = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
        // 표지에 딸려 온 가는 테두리(YES24 작은 표지의 1px, 앱 ui/cover_photo.dart frameLine)를 사방 2px 잘라 없앤다
        src = if (read != null && read.width > 40 && read.height > 40) Bitmap.createBitmap(read, 2, 2, read.width - 4, read.height - 4) else read
      } catch (e: Exception) {
        Log.w(TAG, "cover failed", e)
      }
    }
    val h = maxH
    val full = if (src != null) (h.toFloat() * src.width / src.height).toInt().coerceAtLeast(1) else h * 2 / 3
    val w = minOf(full, (COVER_MAX_W * density).toInt())
    val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    val c = Canvas(out)
    val r = 4 * density
    val rect = RectF(0f, 0f, w.toFloat(), h.toFloat())
    val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    if (src != null) {
      val scaled = Bitmap.createScaledBitmap(src, full, h, true)
      paint.shader = BitmapShader(scaled, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
        setLocalMatrix(Matrix().apply { setTranslate((w - full) / 2f, 0f) })
      }
      c.drawRoundRect(rect, r, r, paint)
      if (scaled !== src) scaled.recycle()
      src.recycle()
    } else {
      paint.color = 0xFFF2F4F6.toInt()
      c.drawRoundRect(rect, r, r, paint)
    }
    return out
  }
}
