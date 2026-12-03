package io.flutter.embedding.android;

import android.view.ViewTreeObserver;

/**
 * Android 12+ 시작 화면(2026-12-03 사용자 '이렇게 작은 거 말고 로그인 화면 같은 거에서 맨 밑에 한 거'):
 * FlutterActivity(RenderMode.surface)는 Flutter 첫 그림이 나올 때까지 창 그리기를 막아 시스템 시작 화면(가운데 작은 아이콘)을 붙잡아 둔다.
 * 그 막기를 풀면 창이 바로 그려져 시스템 시작 화면이 곧 걷히고, 창 바탕(launch_background: Flutter 로딩 화면과 같은 자리 · 크기의
 * 책장 그림 · '책장 한켠' · 소개)이 Flutter 첫 그림까지 보인다. Flutter 첫 그림은 같은 모양이라 이어 보인다.
 * 막기 리스너와 FlutterView가 패키지 안에서만 보이는 필드라 같은 패키지에 둔다(R8이 이름을 바꿔도 함께 바뀐다).
 * Flutter를 올리며 필드가 바뀌면 컴파일이 깨져 알 수 있다
 */
public final class FirstDrawNow {
  private FirstDrawNow() {}

  /** FlutterActivity.onCreate 뒤에 부른다. 막기가 없거나 이미 풀렸으면 아무것도 하지 않는다 */
  public static void release(FlutterActivity activity) {
    FlutterActivityAndFragmentDelegate d = activity.delegate;
    if (d == null) return;
    FlutterView view = d.flutterView;
    ViewTreeObserver.OnPreDrawListener l = d.activePreDrawListener;
    if (view == null || l == null) return;
    view.getViewTreeObserver().removeOnPreDrawListener(l);
    d.activePreDrawListener = null;
  }
}
