import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "app.covebook.chaekjang"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications(예약 알림)가 옛 안드로이드에서 java.time을 쓰려면 필요하다
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures { resValues = true }

    defaultConfig {
        // 지금 앱(Play 'app.covebook')과 같은 앱 id: 기존 설치 위에 업데이트로 깔려 같은 저장소(files/SQLite·files/images)를 그대로 읽는다.
        // 코드 패키지(namespace app.covebook.chaekjang)는 앱 id와 따로라 그대로 둔다
        applicationId = "app.covebook"
        // 시험 빌드를 실제 앱(같은 id, 다른 서명) 옆에 따로 깔 때: -PappIdSuffix=.chaekjang → app.covebook.chaekjang(지금 앱이 깔린 실기기에서 덮어쓰거나 지우지 않게)
        (project.findProperty("appIdSuffix") as String?)?.let { applicationIdSuffix = it }
        // 카카오 앱 안 로그인: 카카오계정 창에서 돌아오는 주소 kakao<네이티브 앱 키>://oauth. 카카오는 키마다 패키지가 하나라
        // 시험 빌드(app.covebook.flqa)는 'QA 시험 빌드' 키. lib/services/native_login.dart의 kakaoNativeKey·kakaoQaNativeKey와 같은 값
        val qaBuild = (project.findProperty("appIdSuffix") as String?)?.trimStart('.') == "flqa"
        manifestPlaceholders["kakaoScheme"] = "kakao" + if (qaBuild) "c4bb117637fe6f725f697b033b775ec9" else "86ba9f3ec4b64b2b00d66ddd1aaa2058"
        // 개발용 빌드(--dart-define=APP_ENV=dev, lib/app/app_env.dart)는 앱 이름에 dev를 붙이고 기록을 files/dev에 둔다.
        // Flutter는 --dart-define을 base64로 바꿔 쉼표로 이어 dart-defines 속성으로 넘긴다
        val defines = (project.findProperty("dart-defines") as String?).orEmpty().split(",").filter { it.isNotEmpty() }
            .map { String(Base64.getDecoder().decode(it)) }.associate { it.substringBefore("=") to it.substringAfter("=", "") }
        val devBuild = defines["APP_ENV"] == "dev"
        // 푸시(lib/services/push.dart): 앱이 꺼져 있을 때는 Dart가 돌지 않아 Firebase가 이 리소스를 읽는다. google-services.json을 저장소에 두지 않으려고 직접 넣는다
        mapOf("google_app_id" to "FIREBASE_ANDROID_APP_ID", "gcm_defaultSenderId" to "FIREBASE_SENDER_ID", "google_api_key" to "FIREBASE_ANDROID_API_KEY", "project_id" to "FIREBASE_PROJECT_ID")
            .forEach { (name, key) -> defines[key]?.takeIf { it.isNotEmpty() }?.let { resValue("string", name, it) } }
        manifestPlaceholders["appLabel"] = if (devBuild) "책장한켠 dev" else "책장한켠"
        manifestPlaceholders["appHome"] = if (devBuild) "dev" else ""
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // 출시 서명: 지금 앱 CI(scripts/configure-android-release.js)와 같은 환경 변수·같은 업로드 키. 없으면(로컬 시험 빌드) 디버그 키
    val releaseStore = System.getenv("STORE_FILE")
    signingConfigs {
        if (releaseStore != null) {
            create("release") {
                storeFile = file(releaseStore)
                storePassword = System.getenv("KEYSTORE_PASSWORD")
                keyAlias = System.getenv("KEY_ALIAS")
                keyPassword = System.getenv("KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (releaseStore != null) "release" else "debug")
            // ML Kit 리플렉션 클래스 지키기(proguard-rules.pro)
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// 기기 안 문장 인식(지금 앱 modules/text-recognition과 같은 모델): ML Kit 한국어(한글·라틴). 모델이 앱에 들어 있어 인터넷 없이 동작하고 사진은 밖으로 보내지 않는다
dependencies {
    implementation("com.google.mlkit:text-recognition-korean:16.0.1")
    // 읽는 중 알림(nowreading/NowReadingCard.kt): 재생 세션에 멈춤 · 끝내기를 보낸다(audio_service와 같은 판)
    implementation("androidx.media:media:1.7.0")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
