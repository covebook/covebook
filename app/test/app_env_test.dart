import 'dart:io';

import 'package:chaekjang/app/app_env.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// 개발용 빌드(dev 브랜치)와 운영 빌드의 저장 자리(lib/app/app_env.dart)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('운영 빌드는 쓰던 폴더 그대로, 개발용 빌드는 그 안의 dev', () {
    expect(homePath('/data/files', dev: false), '/data/files');
    expect(homePath('/data/files', dev: true), '/data/files/dev');
  });

  test('버전 글: 개발용 빌드만 표시하고, 버전을 못 읽었으면 빈 값 그대로', () {
    expect(versionLabel('0.2.0', dev: false), '0.2.0');
    expect(versionLabel('0.2.0', dev: true), '0.2.0 · 개발용');
    expect(versionLabel('', dev: true), '');
  });

  test('이 빌드의 저장 자리는 APP_ENV를 따른다', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => '/data/files');
    expect((await appHome()).path, devBuild ? '/data/files/dev' : '/data/files');
  });

  // 저장 자리를 직접 만들면 개발용 빌드가 운영 기록을 건드린다. 기록을 두는 곳은 appHome만 쓴다
  test('기록을 두는 파일은 appHome을 거친다', () {
    final direct = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && RegExp(r'getApplication(Documents|Support)Directory\(').hasMatch(f.readAsStringSync()))
          f.path.split('/').last,
    ]..sort();
    // ambient: 재생 카드 그림, shelf_widget: 위젯 그림(둘 다 다시 만드는 캐시)
    expect(direct, ['ambient.dart', 'app_env.dart', 'shelf_widget.dart']);
  });

  test('안드로이드 위젯이 읽는 자리도 같은 이름이다', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('manifestPlaceholders["appHome"] = if (devBuild) "dev" else ""'));
    expect(File('android/app/src/main/AndroidManifest.xml').readAsStringSync(), contains(r'android:name="app.covebook.home" android:value="${appHome}"'));
    expect(homePath('', dev: true), '/dev');
  });
}
