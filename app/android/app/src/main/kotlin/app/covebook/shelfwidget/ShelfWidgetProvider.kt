package app.covebook.shelfwidget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.RectF
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.util.TypedValue
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import app.covebook.readingwidget.ReadingCard
import org.json.JSONArray
import java.io.File

import app.covebook.chaekjang.R

// 홈 화면 위젯 세 가지(기본형 · 벽 없이 · 투명형, 2026-12-17 사용자 시안). 그림은 앱이 그려 넘긴 칸(ShelfWidgetChannel.updateRows)이고,
// 위젯 크기가 바뀌면 그 크기에 맞춰 다시 그린다. 책을 누르면 그 위젯이 그 책의 읽기 화면(ReadingCard)으로 바뀌고 '‹ 책장'으로 돌아온다
// (2026-12-03 사용자 '읽는 책 위젯은 기존 위젯에서 책 클릭하면 그게 뜨는 거야, 해당 책이 바로 앱으로 가는 게 아니고', 돌아오기는 ‹ 누를 때만).
// 두 단 이상 위젯은 그 책이 꽂힌 칸 자리에만 읽기 화면을 얹고 다른 칸은 책장 그대로(2026-12-13 사용자 '2열이여도 책 클릭하면 해당 선반 라인에서만
// 기존처럼 뜨게 해줘, 밑에 열까지 늘려서 애매하게 중간 비게 하지 말고'. 전에는 위젯 전체가 읽기 화면이라 가운데가 비었다).
// 책 말고 다른 곳을 누르면 앱이 열린다. 책 누르는 자리는 Android 12+만(위젯 안 뷰 자리를 정하는 기능이 12부터), 그 아래는 어디를 눌러도 앱.
// - ShelfWidgetProvider '기본형': 흰 카드 안에 책장 한 칸(2026-11-11 '벽 있게'로 시작해 12-16에 숨겼다가 12-17 시안으로 다시 보인다)
// - ShelfNicheWidgetProvider '벽 없이': 책장 한 칸이 곧 카드
// - ShelfCutWidgetProvider '투명형': 선반 판과 책만, 나머지는 투명. 구독하지 않았으면 잠금 모양이고 누르면 스토어가 열린다
enum class ShelfWidgetKind { FRAME, NICHE, CUT }

open class ShelfWidgetBase(private val kind: ShelfWidgetKind) : AppWidgetProvider() {
  override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
    for (id in ids) ShelfWidgetProvider.draw(context, manager, id, javaClass, kind)
  }

  override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
    ShelfWidgetProvider.draw(context, manager, id, javaClass, kind)
  }

  override fun onDeleted(context: Context, ids: IntArray) {
    val edit = ShelfWidgetProvider.prefs(context).edit()
    for (id in ids) edit.remove("mode$id").remove("book$id").remove("idx$id")
    edit.apply()
  }

  // 책 · 읽기 화면 단추(ReadingCard.action이 이 제공자로 보낸다)
  override fun onReceive(context: Context, intent: Intent) {
    super.onReceive(context, intent)
    val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
    if (id == AppWidgetManager.INVALID_APPWIDGET_ID) return
    val p = ShelfWidgetProvider.prefs(context)
    val book = p.getString("book$id", null)
    when (intent.action) {
      ReadingCard.ACT_BOOK -> {
        val b = intent.getStringExtra(ReadingCard.EXTRA_BOOK) ?: return
        p.edit().putString("mode$id", ShelfWidgetProvider.MODE_BOOK).putString("book$id", b).putInt("idx$id", 0).commit()
      }
      ReadingCard.ACT_SHELF -> p.edit().putString("mode$id", ShelfWidgetProvider.MODE_SHELF).commit()
      ReadingCard.ACT_MARKS -> p.edit().putString("mode$id", ShelfWidgetProvider.MODE_MARKS).putInt("idx$id", 0).commit()
      ReadingCard.ACT_BACK -> p.edit().putString("mode$id", ShelfWidgetProvider.MODE_BOOK).commit()
      ReadingCard.ACT_PREV, ReadingCard.ACT_NEXT -> {
        val n = ReadingCard.marksCount(context, book)
        if (n > 0) {
          val step = if (intent.action == ReadingCard.ACT_NEXT) 1 else -1
          p.edit().putInt("idx$id", ((p.getInt("idx$id", 0) + step) % n + n) % n).commit()
        }
      }
      ReadingCard.ACT_TOGGLE -> {
        if (book != null) ReadingCard.toggle(context, book, goAsync()) { ShelfWidgetProvider.updateReading(context) }
        return
      }
      else -> return
    }
    ShelfWidgetProvider.draw(context, AppWidgetManager.getInstance(context), id, javaClass, kind)
  }
}

class ShelfWidgetProvider : ShelfWidgetBase(ShelfWidgetKind.FRAME) {
  companion object {
    private const val TAG = "ShelfWidget"
    internal const val PREFS = "shelf_widget"

    const val MAX_ROWS = 4

    // 위젯마다 보이는 화면(책장 그림 · 책 읽기 화면 · 그 책 갈피)
    internal const val MODE_SHELF = "shelf"
    internal const val MODE_BOOK = "book"
    internal const val MODE_MARKS = "marks"

    internal fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    // 칸 하나(벽까지 그림 · 판과 책만 그림 · 열쇠 · 이어 붙인 그림에서 위 끝 px · 높이 px · 책 자리 JSON [[책 id, 왼, 위, 오른, 아래], …] 칸 그림 기준 px)
    data class Row(val path: String, val cut: String, val key: String, val top: Int, val height: Int, val hits: String)

    fun saveRow(context: Context, index: Int, path: String, cutPath: String, key: String, height: Int, hits: String) {
      prefs(context).edit()
        .putString("row$index", listOf(path, cutPath, key, height).joinToString("|"))
        .putString("hits$index", hits)
        .putLong("at", System.currentTimeMillis())
        .apply()
    }

    // 지금 책장 칸의 열쇠(keys)와 다른 칸, 칸 수보다 아래 칸은 버린다. 남은 칸이 쓰지 않는 파일도 지운다
    fun keepRows(context: Context, keys: List<String>) {
      val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
      val edit = prefs.edit()
      // 예전 판(두 칸 한 장) 값은 버린다
      edit.remove("path").remove("cut").remove("bottoms").remove("year")
      val used = mutableSetOf<String>()
      for (i in 0 until MAX_ROWS) {
        val r = rowOf(prefs.getString("row$i", null))
        if (r == null || i >= keys.size || keys[i] != r.key) edit.remove("row$i").remove("hits$i")
        else { used += File(r.path).name; used += File(r.cut).name }
      }
      edit.commit()
      // 앱(Dart)이 쓰는 폴더(getApplicationSupportDirectory = filesDir)
      File(context.filesDir, "shelf-widget").listFiles()?.forEach { f -> if (f.name !in used) f.delete() }
    }

    // 위 칸부터 이어진 칸들(파일이 있는 것만)
    fun rows(context: Context): List<Row> {
      val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
      val out = mutableListOf<Row>()
      var top = 0
      for (i in 0 until MAX_ROWS) {
        val r = rowOf(prefs.getString("row$i", null), prefs.getString("hits$i", null), top) ?: break
        if (!File(r.path).exists() || !File(r.cut).exists()) break
        out += r
        top += r.height
      }
      return out
    }

    // 12-16까지의 판은 높이 앞에 위 끝이 하나 더 있다(앱을 한 번 열면 새 칸으로 바뀐다. 그때까지 옛 그림이라도 보이게 읽는다)
    private fun rowOf(v: String?, hits: String? = null, top: Int = 0): Row? {
      val p = v?.split("|") ?: return null
      if (p.size < 4) return null
      return Row(p[0], p[1], p[2], top, p.last().toIntOrNull() ?: return null, hits ?: "[]")
    }

    // 투명 위젯은 구독(플러스) 혜택이다(2026-12-02). 앱이 '구독하지 않음'을 알려 두면 투명 위젯을 잠금 모양으로 그리고 누르면 스토어를 연다
    // (2026-12-16 사용자 '결제 안 했으면 잠금 디자인으로'. 전에는 '벽 없이' 모양). 지우지 않고, 구독하면 투명 모양으로 돌아온다(ADR-0002 D12).
    // 결제를 끈 빌드는 알리지 않으므로 늘 투명이다
    private const val CUT_LOCKED = "cut_locked"

    // 잠긴 위젯을 눌러 앱을 열 때 넘기는 값(Dart services/reading_widget.dart takeOpen이 스토어를 연다)
    private const val OPEN_STORE = "store:"

    fun setCutLocked(context: Context, locked: Boolean): Boolean {
      val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
      if (prefs.getBoolean(CUT_LOCKED, false) == locked) return false
      prefs.edit().putBoolean(CUT_LOCKED, locked).commit()
      return true
    }

    private fun locked(context: Context, kind: ShelfWidgetKind): Boolean = kind == ShelfWidgetKind.CUT && prefs(context).getBoolean(CUT_LOCKED, false)

    private val kinds = listOf(ShelfWidgetProvider::class.java to ShelfWidgetKind.FRAME, ShelfNicheWidgetProvider::class.java to ShelfWidgetKind.NICHE, ShelfCutWidgetProvider::class.java to ShelfWidgetKind.CUT)

    /** 12-16 판은 안 쓰던 '기본형' 제공자를 꺼 두었다: 다시 켜야 고르는 목록에 보인다 */
    fun enableAll(context: Context) {
      val cls = ComponentName(context, ShelfWidgetProvider::class.java)
      val pm = context.packageManager
      val on = android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
      if (pm.getComponentEnabledSetting(cls) != on) pm.setComponentEnabledSetting(cls, on, android.content.pm.PackageManager.DONT_KILL_APP)
    }

    // 놓인 위젯을 모두 다시 그린다(놓인 수)
    fun updateAll(context: Context): Int {
      val manager = AppWidgetManager.getInstance(context)
      var n = 0
      for ((cls, kind) in kinds) {
        val ids = manager.getAppWidgetIds(ComponentName(context, cls))
        for (id in ids) draw(context, manager, id, cls, kind)
        n += ids.size
      }
      return n
    }

    /** 위젯 칸에 든 책 id(위 칸부터). 앱이 막 켜져 칸을 다시 넘기기 전에도 읽기 화면 값을 같은 책들로 넘기게 한다 */
    fun bookIds(context: Context): List<String> {
      val out = mutableListOf<String>()
      for (row in rows(context)) {
        val hits = try { JSONArray(row.hits) } catch (e: Exception) { continue }
        for (i in 0 until hits.length()) hits.optJSONArray(i)?.optString(0)?.takeIf { it.isNotEmpty() }?.let { out += it }
      }
      return out
    }

    /** 놓인 책장 위젯 수(앱이 켤 때 독서 시간을 실제 시계로 셀지 정한다) */
    fun count(context: Context): Int {
      val manager = AppWidgetManager.getInstance(context)
      return kinds.sumOf { manager.getAppWidgetIds(ComponentName(context, it.first)).size }
    }

    /** 읽기 화면을 띄운 위젯만 다시 그린다(앱이 책 · 독서 값을 새로 넘겼을 때, 위젯에서 재생 · 멈춤했을 때). 다시 그린 수 */
    fun updateReading(context: Context): Int {
      val manager = AppWidgetManager.getInstance(context)
      val p = prefs(context)
      var n = 0
      for ((cls, kind) in kinds) {
        for (id in manager.getAppWidgetIds(ComponentName(context, cls))) {
          if ((p.getString("mode$id", MODE_SHELF) ?: MODE_SHELF) == MODE_SHELF) continue
          draw(context, manager, id, cls, kind)
          n++
        }
      }
      return n
    }

    internal fun draw(context: Context, manager: AppWidgetManager, id: Int, cls: Class<*>, kind: ShelfWidgetKind) {
      try {
        val p = prefs(context)
        val locked = locked(context, kind)
        // 잠긴 위젯은 읽기 화면으로 바뀌지 않는다(읽기 화면이 떠 있던 중에 구독이 끝났어도)
        val mode = if (locked) MODE_SHELF else p.getString("mode$id", MODE_SHELF) ?: MODE_SHELF
        val book = p.getString("book$id", null)
        // 세로 화면 기준 크기: 폭은 가장 좁을 때, 높이는 가장 높을 때(런처가 알려 준 dp)
        val o = manager.getAppWidgetOptions(id)
        val wDp = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).takeIf { it > 0 } ?: 250
        val hDp = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT).takeIf { it > 0 } ?: 110
        val rendered = when {
          locked -> ShelfWidgetRenderer.renderLocked(context, wDp, hDp)
          kind == ShelfWidgetKind.CUT -> ShelfWidgetRenderer.renderCut(context, wDp, hDp)
          else -> ShelfWidgetRenderer.renderCard(context, wDp, hDp, frame = kind == ShelfWidgetKind.FRAME)
        }
        val rows = rows(context)
        // 읽기 화면을 얹을 칸(두 단 이상). 칸 자리에 얹는 기능(뷰 자리 정하기)은 12부터
        val band = if (mode != MODE_SHELF && Build.VERSION.SDK_INT >= 31) bandOf(rows, rendered, book) else null
        val dp = wDp.toFloat() / rendered.bitmap.width
        var card: RemoteViews? = null
        if (mode != MODE_SHELF) {
          val cardH = if (band != null) (band.bottom - band.top) * dp else hDp.toFloat()
          // 책 읽기 화면. 앱이 그 책을 넘기지 않았으면(칸에서 빠졌으면) 책장으로 돌아간다
          card = book?.let { b -> ReadingCard.views(context, id, b, mode == MODE_MARKS, p.getInt("idx$id", 0), wDp, cardH) { act, code -> ReadingCard.action(context, cls, id, act, code) } }
          if (card == null) p.edit().putString("mode$id", MODE_SHELF).apply()
          else if (Build.VERSION.SDK_INT < 31) {
            // 12 아래는 위젯 전체가 읽기 화면(책 누르는 자리도 12부터라 보통 오지 않는다)
            manager.updateAppWidget(id, card)
            return
          }
        }
        val views = RemoteViews(context.packageName, R.layout.shelf_widget_cut)
        val year = java.util.Calendar.getInstance().get(java.util.Calendar.YEAR)
        views.setContentDescription(R.id.shelf_widget_image, if (locked) context.getString(R.string.shelf_widget_locked) else "${context.getString(R.string.shelf_widget_shelf)}, $year")
        if (locked) {
          // 잠긴 위젯은 어디를 눌러도 스토어(책마다 누르는 자리는 두지 않는다)
          views.removeAllViews(R.id.shelf_widget_hits)
          ReadingCard.open(context, id, OPEN_STORE, 14)?.let { views.setOnClickPendingIntent(R.id.shelf_widget_image, it) }
          views.setImageViewBitmap(R.id.shelf_widget_image, rendered.bitmap)
          manager.updateAppWidget(id, views)
          return
        }
        context.packageManager.getLaunchIntentForPackage(context.packageName)?.let { launch ->
          launch.flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
          val pending = PendingIntent.getActivity(context, 0, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
          views.setOnClickPendingIntent(R.id.shelf_widget_image, pending)
        }
        // 같은 틀이면 런처가 새 RemoteViews를 있던 화면에 덧붙여(reapply) addView가 쌓이므로 먼저 비운다
        views.removeAllViews(R.id.shelf_widget_hits)
        if (Build.VERSION.SDK_INT >= 31) {
          if (card != null && band == null) {
            // 한 단 위젯, 또는 그 책 칸이 위젯에 보이지 않으면(크기를 줄였다) 전처럼 위젯 전체가 읽기 화면
            manager.updateAppWidget(id, card)
            return
          }
          addBookHits(context, views, id, cls, rendered, wDp, rows, if (card != null) band?.row else null)
          if (card != null && band != null) {
            // 얹은 칸의 책장 그림은 지운다(그대로 두면 읽기 화면 둥근 모서리 밖으로 선반 판 끝이 삐져나왔다)
            Canvas(rendered.bitmap).drawRect(0f, band.top, rendered.bitmap.width.toFloat(), band.bottom, Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.CLEAR) })
            card.setViewLayoutMargin(R.id.rw_root, RemoteViews.MARGIN_TOP, band.top * dp, TypedValue.COMPLEX_UNIT_DIP)
            card.setViewLayoutHeight(R.id.rw_root, (band.bottom - band.top) * dp, TypedValue.COMPLEX_UNIT_DIP)
            views.addView(R.id.shelf_widget_hits, card)
          }
        }
        views.setImageViewBitmap(R.id.shelf_widget_image, rendered.bitmap)
        manager.updateAppWidget(id, views)
      } catch (e: Exception) {
        Log.w(TAG, "draw failed", e)
      }
    }

    /** 위젯 그림 안 한 칸의 세로 자리(위젯 그림 px). row: rows 번호 */
    internal data class Band(val row: Int, val top: Float, val bottom: Float)

    /**
     * 위젯에 보이는 칸들의 세로 자리(반 넘게 보이는 칸만, 위 칸부터): 칸 위 끝 · 아래 끝을 위젯 그림으로 옮기고,
     * 첫 칸은 위젯 위 끝부터 · 마지막 칸은 아래 끝까지 넓힌다(남는 투명 자리도 그 칸 몫)
     */
    internal fun bands(rows: List<Row>, src: RectF, dst: RectF, height: Float): List<Band> {
      if (rows.isEmpty() || src.height() <= 0f) return emptyList()
      val top0 = rows[0].top
      val sy = dst.height() / src.height()
      val shown = rows.indices.mapNotNull { i ->
        val t = dst.top + (rows[i].top - top0 - src.top) * sy
        val b = dst.top + (rows[i].top + rows[i].height - top0 - src.top) * sy
        if (minOf(b, dst.bottom) - maxOf(t, dst.top) > (b - t) * 0.5f) Band(i, t, b) else null
      }
      return shown.mapIndexed { k, s -> Band(s.row, if (k == 0) 0f else s.top, if (k == shown.lastIndex) height else s.bottom) }
    }

    /** 그 책이 꽂힌 칸의 세로 자리. 보이는 칸이 하나뿐이거나 그 책 칸이 보이지 않으면 null(위젯 전체가 읽기 화면) */
    private fun bandOf(rows: List<Row>, r: Rendered, bookId: String?): Band? {
      val src = r.src ?: return null
      val dst = r.dst ?: return null
      if (bookId == null) return null
      val bands = bands(rows, src, dst, r.bitmap.height.toFloat())
      if (bands.size < 2) return null
      val row = rows.indexOfFirst { row ->
        val hits = try { JSONArray(row.hits) } catch (e: Exception) { return@indexOfFirst false }
        (0 until hits.length()).any { hits.optJSONArray(it)?.optString(0) == bookId }
      }
      return bands.firstOrNull { it.row == row }
    }

    // 책마다 누르는 자리(투명 칸)를 그림 위에 얹는다: 칸 그림 기준 책 네모 → 이어 붙인 그림(칸 위 끝만큼 내림) → 위젯 그림(src → dst) → dp.
    // 앱이 그 책을 넘겨 두었으면 이 위젯을 읽기 화면으로 바꾸고, 아니면(앱을 아직 안 열었음) 앱의 그 책으로 연다. skip: 읽기 화면을 얹은 칸(그 칸 책은 가려져 있다)
    @RequiresApi(31)
    private fun addBookHits(context: Context, views: RemoteViews, id: Int, cls: Class<*>, r: Rendered, wDp: Int, rows: List<Row>, skip: Int?) {
      val src = r.src ?: return
      val dst = r.dst ?: return
      if (rows.isEmpty() || src.width() <= 0f || src.height() <= 0f) return
      val top0 = rows[0].top
      val sx = dst.width() / src.width()
      val sy = dst.height() / src.height()
      val dp = wDp.toFloat() / r.bitmap.width
      val data = ReadingCard.data(context)
      for ((k, row) in rows.withIndex()) {
        if (k == skip) continue
        val hits = try { JSONArray(row.hits) } catch (e: Exception) { continue }
        val dy = (row.top - top0).toFloat()
        for (i in 0 until hits.length()) {
          val h = hits.optJSONArray(i) ?: continue
          val bookId = h.optString(0).takeIf { it.isNotEmpty() } ?: continue
          val l = maxOf(dst.left, dst.left + (h.optDouble(1).toFloat() - src.left) * sx)
          val t = maxOf(dst.top, dst.top + (h.optDouble(2).toFloat() + dy - src.top) * sy)
          val rr = minOf(dst.right, dst.left + (h.optDouble(3).toFloat() - src.left) * sx)
          val b = minOf(dst.bottom, dst.top + (h.optDouble(4).toFloat() + dy - src.top) * sy)
          if (rr - l < 2f || b - t < 2f) continue
          val info = ReadingCard.book(data, bookId)
          val pending = if (info != null) ReadingCard.action(context, cls, id, ReadingCard.ACT_BOOK, 12, bookId) else ReadingCard.open(context, id, bookId, 13)
          val hit = RemoteViews(context.packageName, R.layout.shelf_widget_hit)
          hit.setViewLayoutMargin(R.id.shelf_widget_hit, RemoteViews.MARGIN_LEFT, l * dp, TypedValue.COMPLEX_UNIT_DIP)
          hit.setViewLayoutMargin(R.id.shelf_widget_hit, RemoteViews.MARGIN_TOP, t * dp, TypedValue.COMPLEX_UNIT_DIP)
          hit.setViewLayoutWidth(R.id.shelf_widget_hit, (rr - l) * dp, TypedValue.COMPLEX_UNIT_DIP)
          hit.setViewLayoutHeight(R.id.shelf_widget_hit, (b - t) * dp, TypedValue.COMPLEX_UNIT_DIP)
          if (pending != null) hit.setOnClickPendingIntent(R.id.shelf_widget_hit, pending)
          hit.setContentDescription(R.id.shelf_widget_hit, info?.optString("title")?.takeIf { it.isNotEmpty() } ?: "책")
          views.addView(R.id.shelf_widget_hits, hit)
        }
      }
    }
  }
}

class ShelfNicheWidgetProvider : ShelfWidgetBase(ShelfWidgetKind.NICHE)

class ShelfCutWidgetProvider : ShelfWidgetBase(ShelfWidgetKind.CUT)
