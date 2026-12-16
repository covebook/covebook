package app.covebook.chaekjang

import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.korean.KoreanTextRecognizerOptions
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// 환경음 재생 카드(audio_service, 알림 · 잠금 화면)가 이 활동의 Flutter 엔진을 함께 쓴다
class MainActivity : AudioServiceActivity() {
  private val recognizer by lazy { TextRecognition.getClient(KoreanTextRecognizerOptions.Builder().build()) }

  private var authChannel: MethodChannel? = null

  // 소셜 로그인에서 돌아온 주소(chaekjang://auth/...)를 Dart로 넘긴다
  private fun forwardAuth(intent: Intent?) {
    val d = intent?.data ?: return
    if (d.scheme == "chaekjang" && d.host == "auth") authChannel?.invokeMethod("redirect", d.toString())
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    forwardAuth(intent)
    app.covebook.readingwidget.ReadingWidgetChannel.opened(intent)
  }

  // 읽는 책 위젯의 '앱으로 이동'으로 처음 열렸을 때(다시 만들어진 화면은 같은 인텐트라 건너뛴다)
  override fun onCreate(savedInstanceState: android.os.Bundle?) {
    if (savedInstanceState == null) app.covebook.readingwidget.ReadingWidgetChannel.opened(intent)
    super.onCreate(savedInstanceState)
    // Android 12+: 시스템 시작 화면(작은 아이콘)을 Flutter 첫 그림까지 붙잡지 않고, 창 바탕(로딩 화면과 같은 큰 책장 그림)을 바로 보인다
    // (2026-12-03 사용자 '이렇게 작은 거 말고'). 창 바탕은 values-v31 NormalTheme, 첫 그림 뒤에는 흰색으로 바꾼다(onFlutterUiDisplayed)
    if (Build.VERSION.SDK_INT >= 31) io.flutter.embedding.android.FirstDrawNow.release(this)
  }

  override fun onFlutterUiDisplayed() {
    super.onFlutterUiDisplayed()
    // 창 크기가 바뀔 때(키보드 등) 비치지 않게 시작 그림을 치운다
    if (Build.VERSION.SDK_INT >= 31) window.setBackgroundDrawableResource(R.color.splashscreen_background)
  }

  private var askNotify: MethodChannel.Result? = null

  override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
    super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    if (requestCode != 7032) return
    askNotify?.success(grantResults.firstOrNull() == android.content.pm.PackageManager.PERMISSION_GRANTED)
    askNotify = null
  }

  private var pickResult: MethodChannel.Result? = null
  private val pickDoc = 7031

  // 백업 파일 고르기 결과: 고른 파일을 앱 캐시로 복사해 그 경로를 넘긴다(취소면 null)
  @Deprecated("FlutterActivity가 결과를 이 방식으로 넘긴다")
  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
    super.onActivityResult(requestCode, resultCode, data)
    if (requestCode != pickDoc) return
    val r = pickResult ?: return
    pickResult = null
    val uri = data?.data
    if (resultCode != RESULT_OK || uri == null) return r.success(null)
    Thread {
      try {
        val f = File(cacheDir, "restore_pick.json")
        (contentResolver.openInputStream(uri) ?: throw IllegalStateException("No input")).use { i -> f.outputStream().use { i.copyTo(it) } }
        runOnUiThread { r.success(f.absolutePath) }
      } catch (e: Exception) {
        runOnUiThread { r.error("ERR_READ", e.message ?: "read failed", null) }
      }
    }.start()
  }

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    // 읽는 중 알림을 시안 모양으로 그린다(소리 서비스가 알림을 만들 때 부른다)
    com.ryanheise.audioservice.AudioService.notificationMaker = app.covebook.nowreading.NowReadingCard
    // 소리 없이 읽는 동안의 읽는 중 알림(services/quiet_card.dart)
    app.covebook.nowreading.NowReadingQuiet.register(this, flutterEngine)
    // 옛 조용한 알림 채널은 지운다(잠금 화면에 안 보여 app.covebook.reading으로 옮겼다, 2026-12-16)
    if (Build.VERSION.SDK_INT >= 26) getSystemService(android.app.NotificationManager::class.java)?.deleteNotificationChannel("app.covebook.ambient")
    // 홈 화면 위젯 칸 넘기기(services/shelf_widget.dart)
    app.covebook.shelfwidget.ShelfWidgetChannel.register(this, flutterEngine.dartExecutor.binaryMessenger)
    // 읽는 책 위젯(services/reading_widget.dart)
    app.covebook.readingwidget.ReadingWidgetChannel.register(this, flutterEngine)
    authChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.covebook/auth")
    // 앱 수명: 맨 아래 화면에서 뒤로 키 = 앱을 끝내지 않고 뒤로 보낸다(읽던 독서·소리가 그대로 이어진다).
    // 알림 권한(Android 13+): 환경음 잠금 화면·알림 조작을 보이려면 필요하다(처음 소리를 켤 때 한 번 묻는다)
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.covebook/app").setMethodCallHandler { call, result ->
      when (call.method) {
        "moveToBack" -> result.success(moveTaskToBack(true))
        // 전화를 받았는지(services/call_watch.dart): 0 보통 · 1 벨 · 2 전화 통화 · 3 앱 통화
        "audioMode" -> result.success((getSystemService(AUDIO_SERVICE) as android.media.AudioManager).mode)
        // 문의하기에 붙이는 기기 정보(2026-11-30): 'Android 16 (SDK 36) · Google Pixel 9'
        "deviceInfo" -> result.success("Android ${Build.VERSION.RELEASE} (SDK ${Build.VERSION.SDK_INT}) · ${Build.MANUFACTURER} ${Build.MODEL}")
        "requestNotifications" -> {
          if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            // 답을 기다렸다가 돌려준다: 막 허락받았으면 앱이 '읽는 중' 알림을 다시 띄운다
            askNotify?.success(false)
            askNotify = result
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 7032)
          } else {
            result.success(false)
          }
        }
        else -> result.notImplemented()
      }
    }
    // 백업 파일: 다운로드/책장한켠에 저장(Android 10+는 MediaStore로 권한 없이), 파일 고르기(문서 열기)
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.covebook/files").setMethodCallHandler { call, result ->
      when (call.method) {
        "canSaveDownload" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
        "saveDownload" -> {
          if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return@setMethodCallHandler result.error("ERR_UNSUPPORTED", "Needs Android 10", null)
          val path = call.argument<String>("path") ?: return@setMethodCallHandler result.error("ERR_SAVE", "No file", null)
          val name = call.argument<String>("name") ?: File(path).name
          val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, call.argument<String>("mime") ?: "application/json")
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/책장한켠")
            put(MediaStore.Downloads.IS_PENDING, 1)
          }
          val uri = contentResolver.insert(MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
            ?: return@setMethodCallHandler result.error("ERR_SAVE", "MediaStore insert failed", null)
          try {
            (contentResolver.openOutputStream(uri) ?: throw IllegalStateException("No output stream")).use { o -> File(path).inputStream().use { it.copyTo(o) } }
            contentResolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
            // 같은 이름 파일이 있으면 기기가 'name (1).csv'처럼 바꿔 저장한다: 실제로 저장된 이름을 돌려준다(못 읽으면 고른 이름)
            val saved = runCatching {
              contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
            }.getOrNull() ?: name
            result.success(saved)
          } catch (e: Exception) {
            contentResolver.delete(uri, null, null)
            result.error("ERR_SAVE", e.message ?: "save failed", null)
          }
        }
        "pick" -> {
          pickResult?.success(null)
          pickResult = result
          val i = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/json", "text/plain", "application/octet-stream"))
          }
          @Suppress("DEPRECATION")
          startActivityForResult(i, pickDoc)
        }
        else -> result.notImplemented()
      }
    }
    // 사진 한 장의 문장 인식(지금 앱 TextRecognitionModule과 같다): 블록 = 문단 후보, 줄 = 인쇄된 한 줄과 그 위치·신뢰도.
    // 인식하지 못한 부분을 지어내지 않는다: 빈 결과는 빈 블록 목록
    // 공유 그림을 사진첩(Pictures/책장한켠)에 저장한다(지금 앱 screen-capture saveImageToGallery와 같다). Android 10+는 MediaStore로 권한 없이 쓴다
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.covebook/gallery").setMethodCallHandler { call, result ->
      when (call.method) {
        "canSave" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
        "save" -> {
          if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return@setMethodCallHandler result.error("ERR_UNSUPPORTED", "Saving to gallery needs Android 10", null)
          val path = call.argument<String>("path") ?: return@setMethodCallHandler result.error("ERR_SAVE", "No file", null)
          val name = call.argument<String>("name") ?: File(path).name
          val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
            put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/책장한켠")
            put(MediaStore.Images.Media.IS_PENDING, 1)
          }
          val uri = contentResolver.insert(MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
            ?: return@setMethodCallHandler result.error("ERR_SAVE", "MediaStore insert failed", null)
          try {
            val out = contentResolver.openOutputStream(uri) ?: throw IllegalStateException("No output stream")
            out.use { o -> File(path).inputStream().use { it.copyTo(o) } }
            contentResolver.update(uri, ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }, null, null)
            result.success(uri.toString())
          } catch (e: Exception) {
            contentResolver.delete(uri, null, null)
            result.error("ERR_SAVE", e.message ?: "save failed", null)
          }
        }
        else -> result.notImplemented()
      }
    }
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.covebook/text_recognition").setMethodCallHandler { call, result ->
      if (call.method != "recognize") return@setMethodCallHandler result.notImplemented()
      val uri = call.arguments as? String ?: return@setMethodCallHandler result.error("ERR_IMAGE", "No image", null)
      val image = try {
        val u = if (uri.startsWith("/")) Uri.fromFile(File(uri)) else Uri.parse(uri)
        InputImage.fromFilePath(this, u)
      } catch (e: Exception) {
        android.util.Log.e("TextRecognition", "image $uri", e)
        return@setMethodCallHandler result.error("ERR_IMAGE", e.message ?: "Cannot read image", null)
      }
      recognizer.process(image)
        .addOnSuccessListener { text ->
          val blocks = text.textBlocks.map { b ->
            mapOf(
              "text" to b.text,
              "lines" to b.lines.map { l ->
                val r = l.boundingBox
                mapOf(
                  "text" to l.text,
                  "left" to (r?.left ?: 0), "top" to (r?.top ?: 0), "right" to (r?.right ?: 0), "bottom" to (r?.bottom ?: 0),
                  "confidence" to l.confidence.toDouble(),
                  // 문장 고르기(2026-12-01): 줄과 낱말의 네 꼭짓점(왼위 · 오른위 · 오른아래 · 왼아래, 기운 사진도 글자 자리를 맞춘다)
                  "corners" to corners(l.cornerPoints),
                  "words" to l.elements.map { e -> mapOf("text" to e.text, "corners" to corners(e.cornerPoints)) },
                )
              },
            )
          }
          result.success(mapOf("width" to image.width, "height" to image.height, "blocks" to blocks))
        }
        .addOnFailureListener { e ->
          android.util.Log.e("TextRecognition", "recognize", e)
          result.error("ERR_RECOGNIZE", e.message ?: "Recognition failed", null)
        }
    }
  }

  /// 꼭짓점 넷을 [x0, y0, x1, y1, …]로(없으면 빈 목록: 앱이 줄 상자로 나눈다)
  private fun corners(ps: Array<android.graphics.Point>?): List<Int> =
    if (ps == null || ps.size != 4) emptyList() else ps.flatMap { listOf(it.x, it.y) }
}
