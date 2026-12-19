// 개발용 빌드(dev 브랜치가 만드는 비공개 테스트 · TestFlight 앱)와 운영 빌드(스토어)를 나눈다(2026-12-18 사용자 'dev 브랜치는 개발자들이 쓰고, 비공개 테스트와 TestFlight는 여기에 연결').
// 둘은 앱 id가 같아 한 폰에서 서로 덮어 깔린다. 그런데 보는 서버가 달라서 같은 저장 자리를 쓰면 운영 기록이 개발 서버로 올라가거나 동기화가 끊긴다.
// 그래서 개발용 빌드는 저장 자리를 따로 둔다: 운영 기록은 폰에 그대로 남아 있고, 스토어 앱으로 돌아오면 다시 보인다.
library;

import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 빌드할 때 --dart-define=APP_ENV=dev 면 개발용(.github/workflows의 dev 브랜치 빌드). 안드로이드 네이티브 쪽은 android/app/build.gradle.kts가 같은 값을 읽는다
const devBuild = String.fromEnvironment('APP_ENV') == 'dev';

/// 앱이 기록을 두는 폴더: 안드로이드 files, iOS Documents. 개발용 빌드는 그 안의 dev.
/// 여기 두는 것: 서재와 기기 값(SQLite), 사진(images), 넣은 글꼴(fonts), 책장 시작 사진. 다시 만들 수 있는 캐시와 위젯 그림은 나누지 않는다
Future<Directory> appHome() async {
  final base = Platform.isIOS ? await getApplicationDocumentsDirectory() : await getApplicationSupportDirectory();
  return Directory(homePath(base.path));
}

String homePath(String base, {bool dev = devBuild}) => dev ? '$base/dev' : base;

/// 내 정보 · 앱 정보의 버전 글
String versionLabel(String version, {bool dev = devBuild}) => dev && version.isNotEmpty ? '$version · 개발용' : version;
