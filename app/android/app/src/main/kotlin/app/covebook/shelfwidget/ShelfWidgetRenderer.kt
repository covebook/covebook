package app.covebook.shelfwidget

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.os.Build
import java.io.File
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// 위젯 그림 두 가지(2026-11-11 사용자 세 가지 → 2026-12-16 사용자 '벽 있게는 위젯에서 지우고'):
// - 기본 위젯(renderNiche): 구멍 가장자리(벽이 시작하는 곳)가 곧 위젯 경계. 구멍 밖 평평한 벽은 그리지 않는다('저 벽이 그 경계선인 걸로').
//   책과 선반 판은 오려 낸 그림을 위에 한 번 더 얹어, 구멍 끝에 붙은 책과 판 끝이 잘리지 않는다
// - 투명 위젯(renderCut): 선반 판과 책만(벽·틀은 투명). 앱이 넘긴 모양(책·판 외곽, 갈피 띠)으로 홈 사진을 오려 낸 PNG를 쓴다.
//   구독하지 않았으면 잠금 모양(renderLocked): 앱의 잠긴 선반처럼 책을 흐리게, 판은 또렷하게, 가운데 자물쇠
// 어느 위젯이든 런처가 네모 칸을 둥글게 깎아도 그림이 깎이지 않게 자리를 잡는다(fit, 2026-12-16 사용자 갤럭시 사진 '위젯이 많이 깨지는 거 같은데')
// 칸 그림은 칸마다 따로 떠 둔 것(ShelfWidgetModule)을 위에서부터 이어 붙인다(최대 4칸).
// 위젯 가로를 늘 꽉 채우고, 보일 칸 수는 높이를 따른다(세로로 늘릴수록 한 단씩, place).
/**
 * 그린 위젯 그림과, 이어 붙인 칸 그림(src) → 위젯 그림(dst) 옮김(책 누르는 자리를 맞추려고). 그림이 없으면 옮김도 없다.
 */
internal class Rendered(val bitmap: Bitmap, val src: RectF? = null, val dst: RectF? = null)

internal object ShelfWidgetRenderer {
  private const val MAX_W = 1000 // 그림 폭 상한(px): 위젯 그림은 RemoteViews로 넘어가 메모리 한도가 있다
  private val HINT = Color.rgb(150, 140, 135)

  private fun bitmapFor(context: Context, wDp: Int, hDp: Int): Bitmap {
    val density = context.resources.displayMetrics.density
    var w = (wDp * density).roundToInt().coerceAtLeast(1)
    var h = (hDp * density).roundToInt().coerceAtLeast(1)
    if (w > MAX_W) { h = (h * MAX_W.toFloat() / w).roundToInt(); w = MAX_W }
    return Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
  }

  private fun load(path: String?) = path?.let { p -> if (File(p).exists()) runCatching { BitmapFactory.decodeFile(p) }.getOrNull() else null }

  // 떠 둔 칸을 위에서부터 이어 붙인 그림과 칸마다 아래 끝(그림 px). cut이면 투명 위젯용으로 오려 낸 칸들
  private fun stitched(context: Context, cut: Boolean): Pair<Bitmap, List<Int>>? {
    val rows = ShelfWidgetProvider.rows(context)
    if (rows.isEmpty()) return null
    val top0 = rows[0].top
    val bottoms = rows.map { it.top + it.height - top0 }
    var out: Bitmap? = null
    var canvas: Canvas? = null
    for (r in rows) {
      val b = load(if (cut) r.cut else r.path)
      if (b == null) { out?.recycle(); return null }
      if (out == null) {
        out = Bitmap.createBitmap(b.width, bottoms.last(), Bitmap.Config.ARGB_8888)
        canvas = Canvas(out)
      }
      canvas!!.drawBitmap(b, 0f, (r.top - top0).toFloat(), null)
      b.recycle()
    }
    return out?.let { it to bottoms }
  }

  // 위젯 가로를 꽉 채우고 단 수는 높이를 따른다(2026-11-12 사용자 '위젯은 가로를 꽉 채우는 거야, 단 수에 맞게 세로를 늘리는 거고'):
  // 칸 k개 그림(box, 위 칸부터 k=1..)을 위젯 폭에 맞췄을 때 높이가 위젯 높이(+CROP)에 들어가는 것 중 칸이 가장 많은 것.
  // 조금 넘치면 위쪽(책 위 빈 곳)을 잘라 맞추고, 남으면 위아래 가운데(나머지는 투명).
  // 한 칸도 폭에 맞춰 들어가지 않는 낮은 위젯은 한 칸을 높이에 맞춘다(양옆이 조금 빈다).
  private const val CROP = 0.08f
  private fun place(W: Float, H: Float, boxes: List<RectF>): Pair<RectF, RectF>? {
    val ok = boxes.filter { it.width() > 0f && it.height() > 0f }
    if (ok.isEmpty()) return null
    val heightAt = { b: RectF -> b.height() * W / b.width() }
    val src = ok.lastOrNull { heightAt(it) <= H * (1 + CROP) }
    if (src == null) {
      val one = ok.first()
      val s = min(W / one.width(), H / one.height())
      val dw = one.width() * s
      val dh = one.height() * s
      return one to RectF((W - dw) / 2f, (H - dh) / 2f, (W + dw) / 2f, (H + dh) / 2f)
    }
    val dh = heightAt(src)
    if (dh <= H) return src to RectF(0f, (H - dh) / 2f, W, (H + dh) / 2f)
    // 조금 높다: 위쪽을 잘라 위젯 높이에 맞춘다(아래 판은 그대로)
    val keep = src.height() * H / dh
    return RectF(src.left, src.bottom - keep, src.right, src.bottom) to RectF(0f, 0f, W, H)
  }

  private fun hint(canvas: Canvas, W: Float, H: Float) {
    val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 0.045f * W; color = HINT; textAlign = Paint.Align.CENTER }
    canvas.drawText("앱을 열면 책장이 보여요.", W / 2, H / 2 - (p.ascent() + p.descent()) / 2, p)
  }

  // 런처가 위젯 칸을 깎는 둥근 모서리 반지름(그림 px). Android 12부터 있고, 깎지 말라고 해도(shelf_widget_cut.xml) 깎는 런처가 있다(갤럭시 One UI)
  private fun cornerOf(context: Context, outW: Int, wDp: Int): Float {
    if (Build.VERSION.SDK_INT < 31) return 0f
    val density = context.resources.displayMetrics.density
    val px = runCatching { context.resources.getDimension(android.R.dimen.system_app_widget_background_radius) }.getOrDefault(28f * density)
    return px * outW / (wDp * density)
  }

  // place로 자리를 잡되, 네모난 아래 두 모서리(선반 판 끝)가 런처의 둥근 모서리 안에 들 때까지 아래를 조금씩 띄운다.
  // 폭을 꽉 채우는 위젯은 양옆도 모서리 원에 닿지 않을 만큼(반지름 × 0.293)까지 함께 들인다
  private fun fit(W: Float, H: Float, boxes: List<RectF>, corner: Float): Pair<RectF, RectF>? {
    var pad = 0f
    while (true) {
      val side = min(pad, corner * 0.293f)
      val (src, d) = place(W - side * 2, H - pad, boxes) ?: return null
      val dst = RectF(d.left + side, d.top, d.right + side, d.bottom)
      val dx = corner - dst.left
      val dy = corner - (H - dst.bottom)
      if (dx <= 0f || dy <= 0f || dx * dx + dy * dy <= corner * corner || pad >= corner) return src to dst
      pad += 1f
    }
  }

  // 오려 낸 그림에서 칸마다 선반 판 아래 끝(판 밑 그늘 여유를 뺀 자리). 가운데 열에서 위로 훑는다
  private fun boardBottoms(cut: Bitmap, bottoms: List<Int>): List<Int> = bottoms.map { b ->
    var y = min(b, cut.height) - 1
    val stop = max(0, y - 24)
    while (y > stop && Color.alpha(cut.getPixel(cut.width / 2, y)) < 200) y--
    if (y > stop) y + 1 else min(b, cut.height)
  }

  // 기본 위젯: 구멍 안쪽(밝은 테를 지난 자리부터)을 위 두 모서리만 둥글게 그리고, 그 위에 책과 판을 잘리지 않은 모양으로 얹는다. 남는 자리는 투명
  fun renderNiche(context: Context, wDp: Int, hDp: Int): Rendered {
    val out = bitmapFor(context, wDp, hDp)
    val canvas = Canvas(out)
    val W = out.width.toFloat()
    val H = out.height.toFloat()
    val (shelf, bottoms) = stitched(context, false) ?: (null to emptyList())
    val cut = stitched(context, true)?.first
    if (shelf == null || cut == null || bottoms.isEmpty()) { hint(canvas, W, H); return Rendered(out) }
    val wall = shelf.getPixel(shelf.width / 2, 1)
    // wallRows는 벽 2줄을 남기고 돌려준다: 구멍 첫 줄부터
    val top = min(wallRows(shelf, wall, bottoms.first()) + 2, bottoms.first() - 1)
    val mid = top + (bottoms.first() - top) / 2
    val left0 = wallCols(shelf, wall, mid)
    val right0 = shelf.width - wallColsRight(shelf, wall, mid)
    // 구멍 둘레 둥근 테와 둥근 모서리 밖 벽은 뺀다(2026-12-03 사용자 '테두리보면 흰색있어'): 테는 창빛을 받아 벽보다 밝아서
    // 벽 색으로 찾은 끝은 테 바깥이다
    val inset = rimInset(shelf, left0, right0, top, bottoms.first())
    val left = (left0 + inset).toFloat()
    val right = (right0 - inset).toFloat()
    val feet = boardBottoms(cut, bottoms)
    // 판의 양 끝(칸마다): 벽도 여기까지 그려 판과 벽 끝이 앱의 책장처럼 맞는다(2026-12-16 사용자 '일부러 튀어나오게 연출한 건가')
    val ends = feet.map { b -> boardEnds(cut, b) ?: (left0 to right0) }
    val boxes = feet.mapIndexed { i, b -> RectF(ends[i].first.toFloat(), (top + inset).toFloat(), ends[i].second.toFloat(), b.toFloat()) }
    val corner = cornerOf(context, out.width, wDp)
    val (src, dst) = fit(W, H, boxes, corner) ?: return Rendered(out)
    val k = dst.width() / src.width()
    val m = Matrix().apply { setTranslate(-src.left, -src.top); postScale(k, k); postTranslate(dst.left, dst.top) }
    val inner = wallOf(shelf, left.toInt(), right.toInt(), feet)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    paint.shader = BitmapShader(inner, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
      setLocalMatrix(Matrix().apply { setTranslate(left - 1, 0f); postConcat(m) })
    }
    canvas.save()
    canvas.clipRect(dst)
    // 구멍 안쪽을 칸마다: 아래 끝은 그 칸 판 앞면 뒤에 숨긴다(판 앞면은 폭의 약 3.5%)
    var y0 = dst.top
    for ((i, b) in feet.withIndex()) {
      val y1 = dst.top + (b - src.top) * k
      if (y1 <= y0) continue
      val panel = RectF(dst.left + (ends[i].first - src.left) * k, y0, dst.left + (ends[i].second - src.left) * k, y1 - dst.width() * 0.018f)
      val r = if (y0 > dst.top) 0f else max(8f * out.width / wDp, corner - panel.left).coerceAtMost(panel.height() / 4)
      canvas.drawPath(Path().apply { addRoundRect(panel, floatArrayOf(r, r, r, r, 0f, 0f, 0f, 0f), Path.Direction.CW) }, paint)
      y0 = y1
      if (y1 >= dst.bottom) break
    }
    canvas.drawBitmap(cut, m, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
    canvas.restore()
    inner.recycle()
    shelf.recycle()
    cut.recycle()
    return Rendered(out, src, dst)
  }

  // 판 앞면의 양 끝(오려 낸 그림에서 완전히 불투명한 첫 열과 마지막 열 다음)
  private fun boardEnds(cut: Bitmap, bottom: Int): Pair<Int, Int>? {
    val y = (bottom - cut.width * 0.017f).roundToInt().coerceIn(0, cut.height - 1)
    val row = IntArray(cut.width)
    cut.getPixels(row, 0, cut.width, 0, y, cut.width, 1)
    val a = row.indexOfFirst { Color.alpha(it) > 200 }
    val b = row.indexOfLast { Color.alpha(it) > 200 }
    return if (a < 0 || b - a < cut.width / 2) null else a to b + 1
  }

  // 구멍 안쪽 그림(left..right)과 양옆에 한 줄씩: 구멍 둘레 테를 뺀 만큼 벽을 판 끝까지 이어 그릴 색(CLAMP로 늘인다).
  // 판이 있는 높이(폭의 약 6%)는 판 색이 벽 자리로 번지지 않게 바로 위 벽 색을 쓴다
  private fun wallOf(shelf: Bitmap, left: Int, right: Int, feet: List<Int>): Bitmap {
    val w = right - left
    val h = shelf.height
    val out = Bitmap.createBitmap(w + 2, h, Bitmap.Config.ARGB_8888)
    Canvas(out).drawBitmap(shelf, Rect(left, 0, right, h), Rect(1, 0, w + 1, h), null)
    val col = IntArray(h)
    for ((from, to) in listOf(left to 0, right - 1 to w + 1)) {
      shelf.getPixels(col, 0, 1, from, 0, 1, h)
      for (b in feet) {
        val a = (b - w * 0.065f).roundToInt().coerceIn(1, h - 1)
        for (y in a until min(b, h)) col[y] = col[a - 1]
      }
      out.setPixels(col, 0, 1, to, 0, 1, h)
    }
    return out
  }

  fun renderCut(context: Context, wDp: Int, hDp: Int): Rendered {
    val out = bitmapFor(context, wDp, hDp)
    val canvas = Canvas(out)
    val W = out.width.toFloat()
    val H = out.height.toFloat()
    val (cut, bottoms) = stitched(context, true) ?: (null to emptyList())
    if (cut == null || bottoms.isEmpty()) { hint(canvas, W, H); return Rendered(out) }
    // 내용(불투명 화소)이 있는 범위만: 위 끝·왼쪽·오른쪽은 오려 낸 그림에서 잰다
    val bounds = opaqueBounds(cut) ?: return Rendered(out)
    val boxes = boardBottoms(cut, bottoms).map { b -> RectF(bounds.left.toFloat(), bounds.top.toFloat(), bounds.right.toFloat(), b.toFloat()) }
    val (src, dst) = fit(W, H, boxes, cornerOf(context, out.width, wDp)) ?: return Rendered(out)
    canvas.drawBitmap(cut, Rect(src.left.toInt(), src.top.toInt(), src.right.toInt(), src.bottom.toInt()), dst, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
    cut.recycle()
    return Rendered(out, src, dst)
  }

  /**
   * 잠긴 투명 위젯(구독하지 않은 사람, 2026-12-16 사용자 '투명 위젯은 결제 안 했으면 잠금 디자인으로'): 앱의 잠긴 선반(home/locked_rows)과 같은 모양 —
   * 책은 흐리게, 판 앞면은 또렷하게, 가운데 자물쇠. 휴대폰 배경이 어두워도 보이게 자물쇠 뒤에 흰 원을 둔다
   */
  fun renderLocked(context: Context, wDp: Int, hDp: Int): Rendered {
    val plain = renderCut(context, wDp, hDp)
    val dst = plain.dst ?: return plain
    val src = plain.src ?: return plain
    val sharp = plain.bitmap
    val W = sharp.width.toFloat()
    val dp = W / wDp
    val out = Bitmap.createBitmap(sharp.width, sharp.height, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(out)
    val soft = blur(sharp, 5f * dp)
    canvas.drawBitmap(soft, null, RectF(0f, 0f, W, sharp.height.toFloat()), Paint(Paint.FILTER_BITMAP_FLAG))
    soft.recycle()
    // 흐림이 위젯 위 끝에서 잘린 줄처럼 보이지 않게 옅어지게 하고, 맨 아래 판 밑으로 번진 것은 지운다
    val fade = 10f * dp
    canvas.drawRect(0f, 0f, W, fade, Paint().apply {
      shader = LinearGradient(0f, 0f, 0f, fade, Color.TRANSPARENT, Color.BLACK, Shader.TileMode.CLAMP)
      xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_IN)
    })
    canvas.drawRect(0f, dst.bottom, W, sharp.height.toFloat(), Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.CLEAR) })
    // 판 앞면(폭의 약 3.5%)은 흐리지 않은 그림으로
    val front = dst.width() * 0.034f
    val k = dst.height() / src.height()
    val (cut, bottoms) = stitched(context, true) ?: return plain
    for (b in boardBottoms(cut, bottoms)) {
      val y = dst.top + (b - src.top) * k
      if (y > dst.bottom + 1 || y - front < dst.top) continue
      val band = Rect(0, (y - front).roundToInt(), sharp.width, min(sharp.height, y.roundToInt() + 1))
      canvas.drawRect(band, Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.CLEAR) })
      canvas.drawBitmap(sharp, band, band, null)
    }
    cut.recycle()
    sharp.recycle()
    lock(canvas, dst.centerX(), dst.centerY() - front / 2, dp)
    return Rendered(out, src, dst)
  }

  // 자물쇠(앱 home/lock_icon과 같은 모양 · 색, 32×40 기준)와 흰 원
  private fun lock(canvas: Canvas, cx: Float, cy: Float, dp: Float) {
    val ink = Color.rgb(0x3F, 0x43, 0x47)
    val hole = Color.rgb(0xF4, 0xF3, 0xF2)
    canvas.drawCircle(cx, cy, 26f * dp, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(235, 255, 255, 255) })
    val s = 0.72f * dp
    canvas.save()
    canvas.translate(cx - 16f * s, cy - 21f * s)
    canvas.scale(s, s)
    val bow = Path().apply { moveTo(8.5f, 19f); lineTo(8.5f, 11.5f); arcTo(RectF(8.5f, 4f, 23.5f, 19f), 180f, 180f); lineTo(23.5f, 19f) }
    canvas.drawPath(bow, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = ink; style = Paint.Style.STROKE; strokeWidth = 3.6f })
    val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = ink }
    canvas.drawRoundRect(RectF(2.5f, 16.5f, 29.5f, 38.5f), 5.5f, 5.5f, fill)
    fill.color = hole
    canvas.drawCircle(16f, 25.5f, 3.1f, fill)
    canvas.drawRoundRect(RectF(14.5f, 25.5f, 17.5f, 32f), 1.5f, 1.5f, fill)
    canvas.restore()
  }

  // 흐림: 1/4로 줄여 상자 평균을 가로 · 세로로 세 번(가우시안에 가깝다). 투명한 곳의 색이 번지지 않게 알파를 곱한 값으로 평균 낸다. 줄인 그림을 돌려준다
  private fun blur(src: Bitmap, radius: Float): Bitmap {
    val w = max(1, src.width / 4)
    val h = max(1, src.height / 4)
    val small = Bitmap.createScaledBitmap(src, w, h, true)
    val px = IntArray(w * h)
    small.getPixels(px, 0, w, 0, 0, w, h)
    if (small !== src) small.recycle()
    val ch = Array(4) { FloatArray(w * h) }
    for (i in px.indices) {
      val a = Color.alpha(px[i]) / 255f
      ch[0][i] = a; ch[1][i] = Color.red(px[i]) * a; ch[2][i] = Color.green(px[i]) * a; ch[3][i] = Color.blue(px[i]) * a
    }
    val n = max(1, (radius / 4f).roundToInt())
    for (c in ch) repeat(3) { boxPass(c, w, h, n, true); boxPass(c, w, h, n, false) }
    for (i in px.indices) {
      val a = ch[0][i]
      px[i] = if (a < 0.004f) 0 else Color.argb((a * 255).roundToInt().coerceIn(0, 255), (ch[1][i] / a).roundToInt().coerceIn(0, 255), (ch[2][i] / a).roundToInt().coerceIn(0, 255), (ch[3][i] / a).roundToInt().coerceIn(0, 255))
    }
    return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
  }

  // 한 방향 상자 평균(반지름 n, 그림 밖은 0)
  private fun boxPass(v: FloatArray, w: Int, h: Int, n: Int, across: Boolean) {
    val len = if (across) w else h
    val lines = if (across) h else w
    val step = if (across) 1 else w
    val tmp = FloatArray(len)
    val div = (2 * n + 1).toFloat()
    for (l in 0 until lines) {
      val base = if (across) l * w else l
      var sum = 0f
      for (i in 0..min(n, len - 1)) sum += v[base + i * step]
      for (i in 0 until len) {
        tmp[i] = sum / div
        if (i + n + 1 < len) sum += v[base + (i + n + 1) * step]
        if (i - n >= 0) sum -= v[base + (i - n) * step]
      }
      for (i in 0 until len) v[base + i * step] = tmp[i]
    }
  }

  // 홈 사진에서 책·갈피·선반 판만 남기고 나머지를 투명하게(PNG). 책과 판은 외곽 다각형 그대로(가장자리 부드럽게),
  // 갈피 띠 안에서는 색이 있는 화소(벽은 흰·회색)만 남긴다.
  // 판을 나무 색 화소로 고르면 윗면·앞면 사이 어두운 모서리 줄이 빠져 판이 갈라져 보였다(2026-11-11 사용자): 판도 앱이 그린 윤곽으로 오린다
  fun cutOf(src: Bitmap, books: List<List<Double>>, ribbons: List<List<Double>>, boards: List<List<Double>>): Bitmap {
    val w = src.width
    val h = src.height
    val mask = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    val mc = Canvas(mask)
    val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; style = Paint.Style.FILL }
    for (poly in books + boards) {
      if (poly.size < 6) continue
      val path = Path()
      path.moveTo(poly[0].toFloat(), poly[1].toFloat())
      var i = 2
      while (i + 1 < poly.size) { path.lineTo(poly[i].toFloat(), poly[i + 1].toFloat()); i += 2 }
      path.close()
      mc.drawPath(path, fill)
    }
    val px = IntArray(w * h)
    src.getPixels(px, 0, w, 0, 0, w, h)
    val alpha = IntArray(w * h)
    mask.getPixels(alpha, 0, w, 0, 0, w, h)
    mask.recycle()
    val keep = ByteArray(w * h) // 색으로 고른 화소(가장자리를 한 화소 흐리게 하려고 따로)
    for (r in ribbons) {
      if (r.size < 4) continue
      val x0 = r[0].toInt().coerceIn(0, w); val y0 = r[1].toInt().coerceIn(0, h)
      val x1 = (r[0] + r[2]).toInt().coerceIn(0, w); val y1 = (r[1] + r[3]).toInt().coerceIn(0, h)
      for (y in y0 until y1) for (x in x0 until x1) if (colorful(px[y * w + x])) keep[y * w + x] = 1
    }
    for (i in 0 until w * h) {
      var a = Color.alpha(alpha[i])
      if (keep[i].toInt() == 1) {
        // 이웃 넷 중 고른 화소 비율로 가장자리 부드럽게
        val x = i % w; val y = i / w
        var n = 1; var k = 1
        if (x > 0) { n++; k += keep[i - 1] }
        if (x < w - 1) { n++; k += keep[i + 1] }
        if (y > 0) { n++; k += keep[i - w] }
        if (y < h - 1) { n++; k += keep[i + w] }
        a = max(a, 255 * k / n)
      }
      px[i] = (a shl 24) or (px[i] and 0xFFFFFF)
    }
    return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
  }

  private fun hsv(c: Int): FloatArray { val v = FloatArray(3); Color.colorToHSV(c, v); return v }
  // 갈피: 벽(흰·회색, 책 색이 조금 번진 정도)보다 뚜렷한 색
  private fun colorful(c: Int): Boolean { val v = hsv(c); return v[1] > 0.16f && v[2] > 0.25f }

  // 그림 위쪽에서 벽 색만 있는 줄 수(책장 구멍 위 끝까지). 가운데 90%를 8px 간격으로 본다
  private fun wallRows(img: Bitmap, wall: Int, limit: Int): Int {
    val x0 = (img.width * 0.05f).toInt()
    val x1 = (img.width * 0.95f).toInt()
    for (y in 0 until min(limit, img.height)) {
      var x = x0
      while (x < x1) {
        if (differs(img.getPixel(x, y), wall)) return (y - 2).coerceAtLeast(0)
        x += 8
      }
    }
    return 0
  }
  // 왼쪽에서 벽 색만 있는 열 수(y 줄에서, 구멍 옆 벽 폭)
  private fun wallCols(img: Bitmap, wall: Int, y: Int): Int {
    val yy = y.coerceIn(0, img.height - 1)
    for (x in 0 until img.width / 4) if (differs(img.getPixel(x, yy), wall)) return x
    return 0
  }
  // 오른쪽에서 벽 색만 있는 열 수
  private fun wallColsRight(img: Bitmap, wall: Int, y: Int): Int {
    val yy = y.coerceIn(0, img.height - 1)
    for (i in 0 until img.width / 4) if (differs(img.getPixel(img.width - 1 - i, yy), wall)) return i
    return 0
  }
  // 구멍 끝(left·right·top)에서 안으로 밝은 테가 끝나는 데까지의 폭(그림 px, 없으면 0). 옆은 첫 칸 높이 1/4·1/2·3/4 줄,
  // 위는 폭 1/4·1/2·3/4 열에서 재 가운데 값을 쓰고, 위 두 모서리는 대각선으로 잰다(둥근 모서리 밖 벽까지 빠지게).
  // 가장 큰 값 + 1px을 네 변에 똑같이 들인다. 구멍 폭 3%를 넘기지 않는다(책이 테에 붙어 있어도 많이 깎지 않게)
  private fun rimInset(img: Bitmap, left: Int, right: Int, top: Int, bottom: Int): Int {
    val cap = ((right - left) * 0.03f).roundToInt().coerceAtLeast(4)
    val h = bottom - top
    val w = right - left
    fun med(a: List<Int>) = a.sorted()[a.size / 2]
    val fr = listOf(0.25f, 0.5f, 0.75f)
    val d = maxOf(
      med(fr.map { rimDepth(img, left, top + (h * it).toInt(), 1, 0, cap) }),
      med(fr.map { rimDepth(img, right - 1, top + (h * it).toInt(), -1, 0, cap) }),
      med(fr.map { rimDepth(img, left + (w * it).toInt(), top, 0, 1, cap) }),
      rimDepth(img, left, top, 1, 1, cap),
      rimDepth(img, right - 1, top, -1, 1, cap),
    )
    return if (d > 0) d + 1 else 0
  }

  // (x,y)에서 (dx,dy) 쪽으로 cap×2 화소의 밝기를 보고, 밝은 테에서 가장 어두운 곳까지 떨어지는 길의 85%를 지난 첫 자리(cap 이하).
  // 떨어짐이 24보다 작으면 테가 없다고 보고 0
  private fun rimDepth(img: Bitmap, x: Int, y: Int, dx: Int, dy: Int, cap: Int): Int {
    val p = ArrayList<Int>(cap * 2)
    for (i in 0 until cap * 2) {
      val xx = x + dx * i
      val yy = y + dy * i
      if (xx !in 0 until img.width || yy !in 0 until img.height) break
      val c = img.getPixel(xx, yy)
      p += (Color.red(c) * 299 + Color.green(c) * 587 + Color.blue(c) * 114) / 1000
    }
    if (p.size < 3) return 0
    var lo = 0
    for (i in p.indices) if (p[i] < p[lo]) lo = i
    var hi = p[0]
    for (i in 0..lo) hi = max(hi, p[i])
    if (hi - p[lo] < 24) return 0
    val thr = p[lo] + 0.15f * (hi - p[lo])
    for (i in p.indices) if (p[i] <= thr) return min(i, cap)
    return 0
  }

  private fun differs(c: Int, wall: Int) = abs(Color.red(c) - Color.red(wall)) + abs(Color.green(c) - Color.green(wall)) + abs(Color.blue(c) - Color.blue(wall)) > 24

  // 불투명 화소가 있는 범위(없으면 null). 4px 간격으로 훑는다
  private fun opaqueBounds(img: Bitmap): Rect? {
    var l = img.width; var t = img.height; var r = -1; var b = -1
    var y = 0
    while (y < img.height) {
      var x = 0
      while (x < img.width) {
        if (Color.alpha(img.getPixel(x, y)) > 16) { l = min(l, x); r = max(r, x); t = min(t, y); b = max(b, y) }
        x += 4
      }
      y += 4
    }
    if (r < 0) return null
    return Rect(max(0, l - 4), max(0, t - 4), min(img.width, r + 5), min(img.height, b + 5))
  }
}
