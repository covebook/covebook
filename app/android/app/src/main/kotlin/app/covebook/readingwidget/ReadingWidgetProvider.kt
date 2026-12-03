package app.covebook.readingwidget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.os.Bundle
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

// 홈 화면 '읽는 책' 위젯(2026-12-02 사용자 시안). 앱이 넘긴 값(ReadingWidgetChannel update, JSON)을 그린다:
// - 책: 표지 · 제목 · 지은이 · 갈피 단추 · 재생 단추 · '앱으로 이동'
// - 재는 중: 작은 제목 · 흐르는 시계(Chronometer, 위젯이 스스로 센다) · 갈피 · 멈춤(멈춰 있으면 재생)
// - 갈피: '‹ 제목'(책으로) · 최근 남긴 문장 · 읽는 중 시간 · ‹ 1/3 ›
// 갈피 넘기기와 화면 바꾸기는 위젯 안에서만(위젯마다 따로 기억), 재생 · 멈춤은 앱의 타이머를 움직인다(ReadingWidgetChannel.toggle)
class ReadingWidgetProvider : AppWidgetProvider() {
  override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
    for (id in ids) draw(context, manager, id)
  }

  override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
    draw(context, manager, id)
  }

  override fun onDeleted(context: Context, ids: IntArray) {
    val edit = prefs(context).edit()
    for (id in ids) edit.remove("mode$id").remove("idx$id")
    edit.apply()
  }

  override fun onReceive(context: Context, intent: Intent) {
    super.onReceive(context, intent)
    val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
    val p = prefs(context)
    when (intent.action) {
      ACT_MARKS -> p.edit().putString("mode$id", MODE_MARKS).putInt("idx$id", 0).commit()
      ACT_BACK -> p.edit().putString("mode$id", MODE_BOOK).commit()
      ACT_PREV, ACT_NEXT -> {
        val n = data(context)?.optJSONArray("marks")?.length() ?: 0
        if (n > 0) {
          val step = if (intent.action == ACT_NEXT) 1 else -1
          p.edit().putInt("idx$id", ((p.getInt("idx$id", 0) + step) % n + n) % n).commit()
        }
      }
      ACT_TOGGLE -> {
        toggle(context, goAsync())
        return
      }
      else -> return
    }
    if (id != AppWidgetManager.INVALID_APPWIDGET_ID) draw(context, AppWidgetManager.getInstance(context), id)
  }

  companion object {
    private const val TAG = "ReadingWidget"
    private const val PREFS = "reading_widget"
    private const val MODE_BOOK = "book"
    private const val MODE_MARKS = "marks"
    private const val ACT_MARKS = "app.covebook.reading_widget.MARKS"
    private const val ACT_BACK = "app.covebook.reading_widget.BACK"
    private const val ACT_PREV = "app.covebook.reading_widget.PREV"
    private const val ACT_NEXT = "app.covebook.reading_widget.NEXT"
    private const val ACT_TOGGLE = "app.covebook.reading_widget.TOGGLE"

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

    fun ids(ctx: Context): IntArray = AppWidgetManager.getInstance(ctx).getAppWidgetIds(ComponentName(ctx, ReadingWidgetProvider::class.java))

    fun updateAll(ctx: Context): Int {
      val manager = AppWidgetManager.getInstance(ctx)
      val ids = ids(ctx)
      for (id in ids) draw(ctx, manager, id)
      return ids.size
    }

    /** 홈 화면에 위젯 놓기 창(Android 8+, 런처가 지원할 때) */
    fun pin(ctx: Context): Boolean {
      if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
      val m = ctx.getSystemService(AppWidgetManager::class.java) ?: return false
      if (!m.isRequestPinAppWidgetSupported) return false
      return m.requestPinAppWidget(ComponentName(ctx, ReadingWidgetProvider::class.java), null, null)
    }

    // 재생 · 멈춤: 먼저 위젯의 시계를 바꿔 바로 보이게 하고, 앱이 떠 있으면 앱 타이머로(앱이 곧 진짜 값을 넘긴다), 없으면 저장을 직접 고친다
    private fun toggle(ctx: Context, pending: android.content.BroadcastReceiver.PendingResult) {
      val finished = AtomicBoolean(false)
      fun finish() {
        if (finished.compareAndSet(false, true)) pending.finish()
      }
      main.postDelayed({ finish() }, 8000)
      val d = data(ctx)
      if (d == null) return finish()
      val timer = d.optJSONObject("timer")
      val book = d.optJSONObject("book")
      val bookId = if (timer != null) timer.optStringOrNull("book") else book?.optStringOrNull("id")
      val page = book?.takeIf { it.has("page") && !it.isNull("page") }?.optDouble("page")
      val now = System.currentTimeMillis()
      d.put("timer", flipped(timer, bookId, now))
      save(ctx, d.toString())
      updateAll(ctx)
      ReadingWidgetChannel.toggle(bookId, { handled ->
        if (handled == null) {
          // 앱이 꺼져 있다: 앱의 진행 중 독서를 직접 고친다(다음에 앱을 켜면 이어서 보인다)
          Thread {
            val a = ReadingWidgetStore.toggle(ctx, bookId, page)
            val now2 = data(ctx)
            if (a != null && now2 != null) {
              val since = if (a.isNull("runningSince")) null else a.getDouble("runningSince").toLong()
              now2.put("timer", JSONObject().apply {
                put("id", a.optString("id"))
                put("book", a.optStringOrNull("myBookId") ?: JSONObject.NULL)
                put("running", since != null)
                put("since", since ?: JSONObject.NULL)
                put("acc", a.optDouble("accumulatedMs", 0.0).toLong())
              })
              save(ctx, now2.toString())
            } else if (a == null) {
              // 고치지 못했으면 바꿔 그린 시계를 되돌린다
              now2?.put("timer", timer ?: JSONObject.NULL)?.let { save(ctx, it.toString()) }
            }
            main.post {
              updateAll(ctx)
              finish()
            }
          }.start()
        } else {
          if (handled == false) Log.w(TAG, "app did not take the timer action")
          finish()
        }
      })
    }

    // 바꾼 뒤의 시계(위젯에 바로 보일 값): 없으면 시작, 재는 중이면 멈춤, 멈춰 있으면 이어 하기
    private fun flipped(t: JSONObject?, bookId: String?, now: Long): JSONObject = when {
      t == null -> JSONObject().put("id", "").put("book", bookId ?: JSONObject.NULL).put("running", true).put("since", now).put("acc", 0)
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
        if (i > 0 && !c.isWhitespace() && !s[i - 1].isWhitespace()) b.append('\u2060')
        b.append(c)
      }
      return b.toString()
    }

    private fun JSONObject.optStringOrNull(k: String): String? = if (has(k) && !isNull(k)) optString(k) else null

    private fun open(ctx: Context, id: Int, target: String, code: Int): PendingIntent? {
      val launch = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName) ?: return null
      launch.flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
      launch.putExtra(ReadingWidgetChannel.EXTRA_OPEN, target)
      launch.data = Uri.parse("covebook-widget://open/$id/$code")
      return PendingIntent.getActivity(ctx, id * 16 + code, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun action(ctx: Context, id: Int, act: String, code: Int): PendingIntent {
      val i = Intent(ctx, ReadingWidgetProvider::class.java)
        .setAction(act)
        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
        .setData(Uri.parse("covebook-widget://act/$id/$code"))
      return PendingIntent.getBroadcast(ctx, id * 16 + code, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    internal fun draw(ctx: Context, manager: AppWidgetManager, id: Int) {
      try {
        manager.updateAppWidget(id, views(ctx, id))
      } catch (e: Exception) {
        Log.w(TAG, "draw failed", e)
      }
    }

    private fun views(ctx: Context, id: Int): RemoteViews {
      val v = RemoteViews(ctx.packageName, R.layout.reading_widget)
      val d = data(ctx)
      val book = d?.optJSONObject("book")
      val timer = d?.optJSONObject("timer")
      val noBook = d?.optBoolean("noBook") == true
      val bookId = book?.optStringOrNull("id")
      for ((view, code) in listOf(R.id.rw_open to 0, R.id.rw_open2 to 1, R.id.rw_open3 to 2, R.id.rw_cover to 3)) {
        open(ctx, id, bookId ?: "", code)?.let { v.setOnClickPendingIntent(view, it) }
      }
      fun show(which: Int) {
        v.setViewVisibility(R.id.rw_book, if (which == R.id.rw_book) View.VISIBLE else View.GONE)
        v.setViewVisibility(R.id.rw_marks, if (which == R.id.rw_marks) View.VISIBLE else View.GONE)
        v.setViewVisibility(R.id.rw_empty, if (which == R.id.rw_empty) View.VISIBLE else View.GONE)
      }
      if (d == null || (book == null && !noBook)) {
        show(R.id.rw_empty)
        v.setTextViewText(R.id.rw_empty_text, keepAll(if (d == null) "책장 한켠을 열면 읽는 책이 여기에 보여요." else "읽기 목록에 책을 넣으면 여기서 바로 읽을 수 있어요."))
        open(ctx, id, "", 2)?.let { v.setOnClickPendingIntent(R.id.rw_empty_text, it) }
        return v
      }
      val now = System.currentTimeMillis()
      val running = timer?.optBoolean("running") == true
      val base = SystemClock.elapsedRealtime() - (timer?.let { elapsed(it, now) } ?: 0L)
      val title = book?.optString("title") ?: "책 없이 읽기"
      val p = prefs(ctx)
      if (book != null && p.getString("mode$id", MODE_BOOK) == MODE_MARKS) {
        show(R.id.rw_marks)
        v.setTextViewText(R.id.rw_back, title)
        v.setContentDescription(R.id.rw_back, "$title, 책으로 돌아가기")
        v.setOnClickPendingIntent(R.id.rw_back, action(ctx, id, ACT_BACK, 4))
        val marks = d.optJSONArray("marks")
        val n = marks?.length() ?: 0
        if (n == 0) {
          v.setTextViewText(R.id.rw_mark_text, keepAll("이 책에 남긴 문장이 아직 없어요."))
          v.setTextColor(R.id.rw_mark_text, 0xFF8B95A1.toInt())
          v.setViewVisibility(R.id.rw_pager, View.GONE)
        } else {
          val idx = p.getInt("idx$id", 0).coerceIn(0, n - 1)
          v.setTextViewText(R.id.rw_mark_text, keepAll(marks!!.getJSONObject(idx).optString("text")))
          v.setTextColor(R.id.rw_mark_text, 0xFF191F28.toInt())
          v.setViewVisibility(R.id.rw_pager, View.VISIBLE)
          v.setTextViewText(R.id.rw_count, "${idx + 1}/$n")
          v.setContentDescription(R.id.rw_count, "갈피 ${n}개 중 ${idx + 1}번째")
          // 화살표는 늘 둔다(2026-12-03 사용자 '1/1 이거 안 맞는데 < 1/3 > 이런 식으로'): 하나뿐이면 옅게(grey300) 두고 누르지 않는다
          val more = n > 1
          val tint = if (more) 0xFF6B7684.toInt() else 0xFFD1D6DB.toInt()
          v.setInt(R.id.rw_prev, "setColorFilter", tint)
          v.setInt(R.id.rw_next, "setColorFilter", tint)
          if (more) {
            v.setOnClickPendingIntent(R.id.rw_prev, action(ctx, id, ACT_PREV, 5))
            v.setOnClickPendingIntent(R.id.rw_next, action(ctx, id, ACT_NEXT, 6))
          }
        }
        open(ctx, id, "marks:${bookId ?: ""}", 7)?.let { v.setOnClickPendingIntent(R.id.rw_mark_text, it) }
        if (timer != null) {
          v.setViewVisibility(R.id.rw_mark_time, View.VISIBLE)
          v.setChronometer(R.id.rw_mark_time, base, if (running) "읽는 중 %s" else "멈춤 %s", running)
          // 멈춘 시계는 다시 그리지 않아 앞글자가 붙지 않을 수 있다: 글을 직접 둔다
          if (!running) v.setTextViewText(R.id.rw_mark_time, "멈춤 ${clock(timer.let { elapsed(it, now) })}")
        } else {
          v.setViewVisibility(R.id.rw_mark_time, View.GONE)
          v.setChronometer(R.id.rw_mark_time, base, null, false)
        }
        return v
      }
      show(R.id.rw_book)
      v.setImageViewBitmap(R.id.rw_cover, cover(ctx, d.optStringOrNull("cover")))
      if (timer != null) {
        v.setViewVisibility(R.id.rw_title, View.GONE)
        v.setViewVisibility(R.id.rw_author, View.GONE)
        v.setViewVisibility(R.id.rw_title_small, View.VISIBLE)
        v.setViewVisibility(R.id.rw_timer, View.VISIBLE)
        v.setTextViewText(R.id.rw_title_small, title)
        v.setChronometer(R.id.rw_timer, base, null, running)
      } else {
        v.setViewVisibility(R.id.rw_title, View.VISIBLE)
        v.setViewVisibility(R.id.rw_author, View.VISIBLE)
        v.setViewVisibility(R.id.rw_title_small, View.GONE)
        v.setViewVisibility(R.id.rw_timer, View.GONE)
        v.setChronometer(R.id.rw_timer, base, null, false)
        v.setTextViewText(R.id.rw_title, keepAll(title))
        v.setTextViewText(R.id.rw_author, book?.optString("author") ?: "")
      }
      v.setImageViewResource(R.id.rw_play, if (running) R.drawable.rw_ic_pause else R.drawable.rw_ic_play)
      v.setContentDescription(R.id.rw_play, if (running) "멈추기" else if (timer != null) "이어 읽기" else "읽기 시작")
      // 완독한 책은 다시 읽기를 물어야 해서 앱을 연다
      val canStart = timer != null || book?.optBoolean("canStart", true) != false
      val play = if (canStart) action(ctx, id, ACT_TOGGLE, 8) else open(ctx, id, bookId ?: "", 9)
      play?.let { v.setOnClickPendingIntent(R.id.rw_play, it) }
      v.setViewVisibility(R.id.rw_marks_btn, if (book != null) View.VISIBLE else View.GONE)
      v.setOnClickPendingIntent(R.id.rw_marks_btn, action(ctx, id, ACT_MARKS, 10))
      return v
    }

    // 표지: 받아 둔 파일을 줄여 읽고 모서리를 둥글게(4dp). 없으면 2:3 회색 자리
    private fun cover(ctx: Context, path: String?): Bitmap {
      val density = ctx.resources.displayMetrics.density
      val maxH = (124 * density).toInt().coerceAtLeast(120)
      var src: Bitmap? = null
      if (path != null && File(path).exists()) {
        try {
          val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
          BitmapFactory.decodeFile(path, o)
          var sample = 1
          while (o.outHeight / (sample * 2) >= maxH) sample *= 2
          src = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
        } catch (e: Exception) {
          Log.w(TAG, "cover failed", e)
        }
      }
      val h = maxH
      val w = if (src != null) (h.toFloat() * src.width / src.height).toInt().coerceIn(1, h) else (h * 2 / 3)
      val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
      val c = Canvas(out)
      val r = 4 * density
      val rect = RectF(0f, 0f, w.toFloat(), h.toFloat())
      val paint = Paint(Paint.ANTI_ALIAS_FLAG)
      if (src != null) {
        val scaled = Bitmap.createScaledBitmap(src, w, h, true)
        paint.shader = BitmapShader(scaled, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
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
}
