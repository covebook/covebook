package app.covebook.shelfwidget

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.os.Build
import java.io.File
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// 위젯 그림 세 가지(2026-11-11 사용자):
// - 꽉 찬 위젯: 글자 없이 책장 구멍(틀 포함)이 위젯을 채운다. 카드 바탕은 책장 벽 색이라 남는 자리는 벽처럼 보인다.
// - 벽 없는 위젯: 구멍 가장자리(벽이 시작하는 곳)가 곧 위젯 경계. 구멍 밖 평평한 벽은 그리지 않는다('저 벽이 그 경계선인 걸로').
// - 투명 위젯: 선반 판과 책만(벽·틀은 투명). 앱이 넘긴 모양(책·판 외곽, 갈피 띠)으로 홈 사진을 오려 낸 PNG를 쓴다.
// 칸 그림은 칸마다 따로 떠 둔 것(ShelfWidgetModule)을 위에서부터 이어 붙인다(최대 4칸).
// 위젯 가로를 늘 꽉 채우고, 보일 칸 수는 높이를 따른다(세로로 늘릴수록 한 단씩, place).
/**
 * 그린 위젯 그림과, 이어 붙인 칸 그림(src) → 위젯 그림(dst) 옮김(책 누르는 자리를 맞추려고). 그림이 없으면 옮김도 없다.
 * bg: 그림 바탕(꽉 찬 위젯은 벽 색 카드, 나머지는 투명). 읽기 화면을 얹은 칸을 이 색으로 지운다
 */
internal class Rendered(val bitmap: Bitmap, val src: RectF? = null, val dst: RectF? = null, val bg: Int = Color.TRANSPARENT)

internal object ShelfWidgetRenderer {
  private const val MAX_W = 1000 // 그림 폭 상한(px): 위젯 그림은 RemoteViews로 넘어가 메모리 한도가 있다
  private val HINT = Color.rgb(150, 140, 135)
  private val CARD = Color.rgb(246, 244, 242) // 그림이 없을 때 카드 바탕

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
  // 조금 넘치면 위쪽(구멍 위 벽·책 위 빈 곳)을 잘라 맞추고, 남으면 위아래 가운데(꽉 찬 위젯은 벽 색 카드, 나머지는 투명).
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

  fun renderFill(context: Context, wDp: Int, hDp: Int): Rendered {
    val out = bitmapFor(context, wDp, hDp)
    val canvas = Canvas(out)
    val W = out.width.toFloat()
    val H = out.height.toFloat()
    val (shelf, bottoms) = stitched(context, false) ?: (null to emptyList())
    // 카드: 책장 벽과 같은 색(그림 맨 위 가운데)이라 그림 가장자리가 보이지 않는다
    val card = shelf?.getPixel(shelf.width / 2, 1) ?: CARD
    val radius = if (Build.VERSION.SDK_INT >= 31) runCatching { context.resources.getDimension(android.R.dimen.system_app_widget_background_radius) }.getOrDefault(0.048f * W) else 0.048f * W
    canvas.drawRoundRect(RectF(0f, 0f, W, H), radius, radius, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = card })
    if (shelf == null || bottoms.isEmpty()) { hint(canvas, W, H); return Rendered(out) }
    // 구멍 위 끝(벽만 있는 줄을 걷어 낸 곳)과 옆 여백(구멍 밖 벽 폭): 위·아래에도 옆과 같은 벽 여백을 둬 시스템 둥근 모서리가 틀을 깎지 않게
    val top = wallRows(shelf, card, bottoms.first())
    val side = wallCols(shelf, card, top + (bottoms.first() - top) / 2).toFloat()
    val boxes = bottoms.map { b -> RectF(0f, top - side, shelf.width.toFloat(), min(b, shelf.height) + side) }
    val (src, dst) = place(W, H, boxes) ?: return Rendered(out)
    // 그림 밖(위·아래 벽 여백)은 카드 색 그대로: 그림 안쪽만 옮긴다(양옆을 조금 잘랐으면 그만큼)
    val sx = dst.width() / src.width()
    val sy = dst.height() / src.height()
    val inner = Rect(max(0, src.left.toInt()), max(0, src.top.toInt()), min(shelf.width, src.right.toInt()), min(shelf.height, src.bottom.toInt()))
    val innerDst = RectF(dst.left + (inner.left - src.left) * sx, dst.top + (inner.top - src.top) * sy, dst.left + (inner.right - src.left) * sx, dst.top + (inner.bottom - src.top) * sy)
    canvas.drawBitmap(shelf, inner, innerDst, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
    shelf.recycle()
    return Rendered(out, src, dst, card)
  }

  // 벽 없는 위젯: 구멍 위 끝·옆 끝(벽 색이 끝나는 곳에서 밝은 테를 지난 안쪽)부터 선반 한두 칸 아래 끝까지만 옮긴다. 남는 자리는 투명
  fun renderNiche(context: Context, wDp: Int, hDp: Int): Rendered {
    val out = bitmapFor(context, wDp, hDp)
    val canvas = Canvas(out)
    val W = out.width.toFloat()
    val H = out.height.toFloat()
    val (shelf, bottoms) = stitched(context, false) ?: (null to emptyList())
    if (shelf == null || bottoms.isEmpty()) { hint(canvas, W, H); return Rendered(out) }
    val wall = shelf.getPixel(shelf.width / 2, 1)
    // wallRows는 벽 2줄을 남기고 돌려준다: 구멍 첫 줄부터
    val top = min(wallRows(shelf, wall, bottoms.first()) + 2, bottoms.first() - 1)
    val mid = top + (bottoms.first() - top) / 2
    val left0 = wallCols(shelf, wall, mid)
    val right0 = shelf.width - wallColsRight(shelf, wall, mid)
    // 구멍 둘레 둥근 테와 둥근 모서리 밖 벽은 뺀다(2026-12-03 사용자 '테두리보면 흰색있어'): 테는 창빛을 받아 벽보다 밝아서
    // 벽 색으로 찾은 끝은 테 바깥이다. 런처가 위젯 모서리를 깎지 않게 한 뒤(shelf_widget_cut.xml) 흰 테와 모서리 벽이 그대로 보였다
    val inset = rimInset(shelf, left0, right0, top, bottoms.first())
    val left = left0 + inset
    val right = right0 - inset
    val boxes = bottoms.map { b -> RectF(left.toFloat(), (top + inset).toFloat(), right.toFloat(), min(b, shelf.height).toFloat()) }
    val (src, dst) = place(W, H, boxes) ?: return Rendered(out)
    canvas.drawBitmap(shelf, Rect(src.left.toInt(), src.top.toInt(), src.right.toInt(), src.bottom.toInt()), dst, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
    shelf.recycle()
    return Rendered(out, src, dst)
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
    val boxes = bottoms.map { b -> RectF(bounds.left.toFloat(), bounds.top.toFloat(), bounds.right.toFloat(), min(b, cut.height).toFloat()) }
    val (src, dst) = place(W, H, boxes) ?: return Rendered(out)
    canvas.drawBitmap(cut, Rect(src.left.toInt(), src.top.toInt(), src.right.toInt(), src.bottom.toInt()), dst, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
    cut.recycle()
    return Rendered(out, src, dst)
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
