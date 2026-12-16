package app.covebook.shelfwidget

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.os.Build
import java.io.File
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

// 위젯 그림 세 가지(2026-12-17 사용자 시안 '기본형 · 벽 없이 · 투명형'):
// - 기본형(renderCard frame = true): 흰 카드 안에 책장 한 칸. 카드 네 모서리만 둥글고 안쪽 칸은 네모다
// - 벽 없이(renderCard frame = false): 책장 한 칸이 곧 카드. 네 모서리가 똑같이 둥글고 판 끝도 그 곡선으로 깎인다
//   (전에는 위만 둥글고 아래 판은 네모였다. 사용자 '왜 위에는 곡선이고 밑에는 직각이야')
// - 투명형(renderCut): 선반 판과 책만. 구독하지 않았으면 잠금 모양(renderLocked): 앱의 잠긴 선반처럼 책을 흐리게, 판은 또렷하게, 가운데 자물쇠
// 칸 그림은 앱이 완성해서 넘긴다(Dart ui/widget_row_art.dart: 양옆 벽과 판을 넓혀 책이 그림 끝에 붙지 않는다). 여기서는 위에서부터 이어 붙여(최대 4칸)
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

  // 떠 둔 칸을 위에서부터 이어 붙인 그림과 칸마다 아래 끝(그림 px). cut이면 투명형 칸들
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

  // 아직 앱이 책장을 넘기지 않았다(막 깔았거나 막 업데이트했다): 흰 카드에 안내 글
  private fun hint(context: Context, wDp: Int, out: Bitmap): Rendered {
    val W = out.width.toFloat()
    val H = out.height.toFloat()
    val canvas = Canvas(out)
    val r = max(cornerOf(context, out.width, wDp), 16f * W / wDp)
    canvas.drawRoundRect(RectF(0f, 0f, W, H), r, r, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(250, 249, 247) })
    val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 0.045f * W; color = HINT; textAlign = Paint.Align.CENTER }
    canvas.drawText("앱을 열면 책장이 보여요.", W / 2, H / 2 - (p.ascent() + p.descent()) / 2, p)
    return Rendered(out)
  }

  // 런처가 위젯 칸을 깎는 둥근 모서리 반지름(그림 px). Android 12부터 있고, 깎지 말라고 해도(shelf_widget_cut.xml) 깎는 런처가 있다(갤럭시 One UI)
  private fun cornerOf(context: Context, outW: Int, wDp: Int): Float {
    if (Build.VERSION.SDK_INT < 31) return 0f
    val density = context.resources.displayMetrics.density
    val px = runCatching { context.resources.getDimension(android.R.dimen.system_app_widget_background_radius) }.getOrDefault(28f * density)
    return px * outW / (wDp * density)
  }

  // 투명형: place로 자리를 잡되, 네모난 아래 두 모서리(선반 판 끝)가 런처의 둥근 모서리 안에 들 때까지 아래를 조금씩 띄운다.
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

  private fun boxesOf(shelf: Bitmap, bottoms: List<Int>) = bottoms.map { b -> RectF(0f, 0f, shelf.width.toFloat(), b.toFloat()) }

  private const val CARD_RADIUS = 10f // 카드 모서리(dp). 아주 조금만 둥글게(2026-12-17 사용자 '직각에서 곡선 조금만', '모서리가 너무 둥글어')
  private const val FRAME = 0.035f // 기본형 흰 테 폭(카드 폭 대비, 시안 52/1480)

  /** 기본형(frame: 흰 테)과 벽 없이. 네 모서리가 똑같이 조금 둥글다 */
  fun renderCard(context: Context, wDp: Int, hDp: Int, frame: Boolean): Rendered {
    val out = bitmapFor(context, wDp, hDp)
    val canvas = Canvas(out)
    val W = out.width.toFloat()
    val H = out.height.toFloat()
    val (shelf, bottoms) = stitched(context, false) ?: return hint(context, wDp, out)
    val boxes = boxesOf(shelf, bottoms)
    val r = CARD_RADIUS * W / wDp
    val system = cornerOf(context, out.width, wDp)
    val edge = if (frame) W * FRAME else 0f
    // 런처가 위젯 칸을 더 둥글게 깎는다(갤럭시): 카드 모서리가 그 곡선 안에 들 때까지 카드를 조금씩 들인다. 그러지 않으면 네 모서리가 런처 곡선으로 다시 둥글어진다
    var inset = 0f
    var src: RectF
    var dst: RectF
    var card: RectF
    while (true) {
      val around = edge + inset
      val (s, d) = place(W - around * 2, H - around * 2, boxes) ?: return Rendered(out)
      src = s
      dst = RectF(d.left + around, d.top + around, d.right + around, d.bottom + around)
      card = RectF(dst.left - edge, dst.top - edge, dst.right + edge, dst.bottom + edge)
      if (inset >= system || inside(card, r, W, H, system)) break
      inset += 0.5f
    }
    if (frame) canvas.drawRect(card, Paint().apply { color = Color.WHITE })
    canvas.drawBitmap(shelf, Rect(src.left.toInt(), src.top.toInt(), src.right.toInt(), src.bottom.toInt()), dst, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
    shelf.recycle()
    // 카드 밖(둥근 모서리 바깥)을 지운다: 자르기(clipPath)보다 가장자리가 부드럽다
    val outside = Path().apply {
      fillType = Path.FillType.EVEN_ODD
      addRect(-1f, -1f, W + 1, H + 1, Path.Direction.CW)
      addRoundRect(card, r, r, Path.Direction.CW)
    }
    canvas.drawPath(outside, Paint(Paint.ANTI_ALIAS_FLAG).apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_OUT) })
    return Rendered(out, src, dst)
  }

  // 반지름 r인 카드의 네 모서리가 위젯 칸(W×H, 런처가 반지름 R로 깎는다) 안에 다 드는가. 카드는 가운데에 놓여 왼쪽 위 · 왼쪽 아래만 보면 된다
  private fun inside(card: RectF, r: Float, W: Float, H: Float, R: Float): Boolean {
    if (R <= r) return true
    fun ok(x: Float, y: Float): Boolean {
      val dx = R - (x + r)
      val dy = R - (y + r)
      return dx <= 0f || dy <= 0f || sqrt(dx * dx + dy * dy) + r <= R + 0.5f
    }
    val x = min(card.left, W - card.right)
    return ok(x, card.top) && ok(x, H - card.bottom)
  }

  fun renderCut(context: Context, wDp: Int, hDp: Int): Rendered {
    val out = bitmapFor(context, wDp, hDp)
    val canvas = Canvas(out)
    val (cut, bottoms) = stitched(context, true) ?: return hint(context, wDp, out)
    val (src, dst) = fit(out.width.toFloat(), out.height.toFloat(), boxesOf(cut, bottoms), cornerOf(context, out.width, wDp)) ?: return Rendered(out)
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
    cut.recycle()
    for (b in bottoms) {
      val y = dst.top + (b - src.top) * k
      if (y > dst.bottom + 1 || y - front < dst.top) continue
      val band = Rect(0, (y - front).roundToInt(), sharp.width, min(sharp.height, y.roundToInt() + 1))
      canvas.drawRect(band, Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.CLEAR) })
      canvas.drawBitmap(sharp, band, band, null)
    }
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
}
