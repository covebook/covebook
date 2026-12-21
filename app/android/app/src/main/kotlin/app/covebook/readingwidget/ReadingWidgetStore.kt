package app.covebook.readingwidget

import android.content.Context
import android.content.pm.PackageManager
import android.database.sqlite.SQLiteDatabase
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import kotlin.random.Random

// 앱이 꺼져 있을 때 위젯 단추가 앱의 진행 중 독서(lib/store/reading_store.dart, 키 reading-state:v2)를 직접 고친다.
// 앱 엔진이 떠 있으면 이 길을 쓰지 않는다(ReadingWidgetChannel이 앱으로 보내 한 곳에서만 쓴다). 앱은 다시 켤 때 이 값을 읽는다.
// 시간은 실제 시계로 센다(위젯이 놓여 있으면 앱도 그렇게 센다: domain/reading.dart recoverOnLoad wall)
object ReadingWidgetStore {
  private const val TAG = "ReadingWidget"
  private const val KEY = "reading-state:v2"

  // 앱 KvStore 파일(lib/db/local_db.dart libraryPath: getApplicationSupportDirectory = filesDir, SQLite/ExpoSQLiteStorage).
  // 개발용 빌드는 그 앞에 dev(lib/app/app_env.dart, 매니페스트 app.covebook.home)
  private fun dbFile(ctx: Context): File {
    val meta = ctx.packageManager.getApplicationInfo(ctx.packageName, PackageManager.GET_META_DATA).metaData
    val home = meta?.getString("app.covebook.home").orEmpty()
    return File(if (home.isEmpty()) ctx.filesDir else File(ctx.filesDir, home), "SQLite/ExpoSQLiteStorage")
  }

  /** 시작(없으면) · 멈춤(재는 중) · 이어 하기(멈춰 있으면). 바뀐 진행 중 독서(JSON)를 돌려준다. 못 했으면 null */
  fun toggle(ctx: Context, bookId: String?, page: Double?): JSONObject? = edit(ctx, bookId, page, null)

  /** 재는 중 · 멈춤을 그 상태로(소리 없는 알림의 단추). 이미 그 상태면 그대로, 진행 중 독서가 없으면 null */
  fun setRunning(ctx: Context, running: Boolean): JSONObject? = edit(ctx, null, null, running)

  private fun edit(ctx: Context, bookId: String?, page: Double?, want: Boolean?): JSONObject? {
    val file = dbFile(ctx)
    if (!file.exists()) return null
    return try {
      SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
        db.execSQL("CREATE TABLE IF NOT EXISTS storage (key TEXT PRIMARY KEY NOT NULL, value TEXT)")
        val raw = db.rawQuery("SELECT value FROM storage WHERE key = ?", arrayOf(KEY)).use { c -> if (c.moveToFirst()) c.getString(0) else null }
        val state = if (raw != null) JSONObject(raw) else JSONObject().put("version", 2).put("active", JSONObject.NULL).put("pending", JSONObject.NULL)
        if (state.optInt("version") != 2) return null
        val now = System.currentTimeMillis()
        val a = state.optJSONObject("active")
        if (want != null && (a == null || a.isNull("runningSince") != want)) return a
        val next = when {
          a == null -> JSONObject().apply {
            put("id", newId("ss"))
            if (bookId != null) put("myBookId", bookId)
            put("startedAt", iso(now))
            put("accumulatedMs", 0)
            put("runningSince", now)
            put("lastBeat", now)
            if (bookId != null && page != null) put("startPage", page)
          }
          !a.isNull("runningSince") -> a.apply {
            val since = getDouble("runningSince").toLong()
            put("accumulatedMs", getDouble("accumulatedMs").toLong() + maxOf(0L, now - since))
            put("runningSince", JSONObject.NULL)
            put("lastBeat", now)
          }
          // 어제 멈춘 독서를 오늘 이으면 지난 몫은 그날 기록으로 남기고(저장 전 초안 자리: 앱이 켜질 때 저장한다) 오늘 새로 시작한다(앱 resumeReading과 같다).
          // 초안 자리에 이미 적던 기록이 있으면 덮지 않고 그대로 잇는다
          state.isNull("pending") && day(since(a)) != day(now) -> {
            val acc = a.optDouble("accumulatedMs", 0.0).toLong()
            if (acc >= 1000) state.put("pending", draftOf(a, acc))
            JSONObject().apply {
              put("id", newId("ss"))
              if (!a.isNull("myBookId")) put("myBookId", a.getString("myBookId"))
              put("startedAt", iso(now))
              put("accumulatedMs", 0)
              put("runningSince", now)
              put("lastBeat", now)
            }
          }
          else -> a.apply {
            put("runningSince", now)
            put("lastBeat", now)
            remove("interruptedAt")
          }
        }
        state.put("active", next)
        if (!state.has("pending")) state.put("pending", JSONObject.NULL)
        db.execSQL("INSERT INTO storage (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", arrayOf(KEY, state.toString()))
        next
      }
    } catch (e: Exception) {
      Log.w(TAG, "toggle failed", e)
      null
    }
  }

  // 시작한 때(ms). 읽지 못하면 지금으로 본다(나누지 않는다)
  private fun since(a: JSONObject): Long = try {
    SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }.parse(a.getString("startedAt"))!!.time
  } catch (_: Exception) {
    System.currentTimeMillis()
  }

  private fun day(ms: Long): String = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(ms)

  // 앱 FinishDraft와 같은 모양: 멈춘 때(lastBeat)에 끝난 기록
  private fun draftOf(a: JSONObject, acc: Long) = JSONObject().apply {
    put("id", a.getString("id"))
    if (!a.isNull("myBookId")) put("myBookId", a.getString("myBookId"))
    put("startedAt", a.getString("startedAt"))
    put("endedAt", iso(maxOf(a.optDouble("lastBeat", 0.0).toLong(), since(a) + acc)))
    put("durationMs", acc / 1000 * 1000)
    if (!a.isNull("startPage")) put("startPage", a.getDouble("startPage"))
  }

  // 앱 newId와 같은 모양: 앞글자_지금(36진수)+무작위 6자
  private fun newId(prefix: String): String {
    val r = StringBuilder()
    while (r.length < 6) r.append(Random.nextInt(36).toString(36))
    return "${prefix}_${System.currentTimeMillis().toString(36)}$r"
  }

  // 앱 isoOf와 같은 모양(UTC, 밀리초까지)
  private fun iso(ms: Long): String =
    SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }.format(ms)
}
