package app.covebook.shelfwidget

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

// 앱(Dart, services/shelf_widget.dart)이 완성한 책장 칸 그림(벽까지 · 판과 책만)을 파일로 넘긴다. 칸마다 열쇠 · 자리 · 책 누르는 자리와 함께 적어 두고,
// 열쇠가 바뀐 칸은 버린 뒤 위젯을 다시 그린다. 그리기(그림 읽기)는 따로 한 줄에서 한다(앱 화면을 막지 않게)
object ShelfWidgetChannel {
  private val worker = Executors.newSingleThreadExecutor()
  private val main = Handler(Looper.getMainLooper())

  fun register(context: Context, messenger: BinaryMessenger) {
    val app = context.applicationContext
    worker.execute { ShelfWidgetProvider.enableAll(app) }
    MethodChannel(messenger, "app.covebook/shelf_widget").setMethodCallHandler { call, result ->
      when (call.method) {
        // 지금 가진 칸들의 열쇠(위에서부터): 앱을 켤 때 같은 칸을 다시 그리지 않게
        "keys" -> worker.execute {
          val keys = try { ShelfWidgetProvider.rows(app).map { it.key } } catch (e: Exception) { emptyList() }
          main.post { result.success(keys) }
        }
        "updateRows" -> {
          val rows = call.argument<List<Map<String, Any>>>("rows") ?: emptyList()
          val keys = call.argument<List<String>>("keys") ?: emptyList()
          worker.execute {
            val n = try { updateRows(app, rows, keys) } catch (e: Exception) { Log.w("ShelfWidget", "update failed", e); 0 }
            main.post { result.success(n) }
          }
        }
        "setCutLocked" -> {
          // 구독 상태가 바뀌었을 때만 다시 그린다
          val changed = ShelfWidgetProvider.setCutLocked(app, call.argument<Boolean>("locked") ?: false)
          if (changed) ShelfWidgetProvider.updateAll(app)
          result.success(changed)
        }
        else -> result.notImplemented()
      }
    }
  }

  // rows: 바뀐 칸마다 {index, path(벽까지), cut(판과 책만), key, height(px), hits(책 자리 JSON)}, keys: 지금 책장 칸들의 열쇠(위에서부터).
  // 놓인 위젯 수를 돌려준다
  private fun updateRows(ctx: Context, rows: List<Map<String, Any>>, keys: List<String>): Int {
    for (r in rows) {
      ShelfWidgetProvider.saveRow(ctx, (r["index"] as Number).toInt(), r["path"] as String, r["cut"] as String, r["key"] as String,
        (r["height"] as Number).toInt(), r["hits"] as String)
    }
    ShelfWidgetProvider.keepRows(ctx, keys)
    return ShelfWidgetProvider.updateAll(ctx)
  }
}
