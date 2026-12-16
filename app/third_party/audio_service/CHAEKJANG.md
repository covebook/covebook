# 책장한켠이 고친 사본

pub.dev `audio_service` 0.18.19(MIT, LICENSE 그대로)에서 예제와 시험만 빼고 옮긴 것이다(2026-12-16).
패키지에는 안드로이드 알림 모양을 바꾸는 길이 없어서 `AudioService.java` 다섯 곳만 고쳤다(주석 `책장한켠`으로 찾는다).

- `NotificationMaker`: 앱이 알림을 직접 그린다(`app/android/.../nowreading/NowReadingCard.kt`)
- `buildNotification`: 위 그리기가 있으면 그것을 쓴다
- `exitPlayingState`: 멈춰도 앞 서비스를 유지하는 설정에서 wakelock을 바로 놓고, 10분 뒤에는 앞 서비스도 내려놓는다(알림은 남는다)
- `createChannel`: 보통 등급에 소리 · 진동 없음(조용한 등급은 잠금 화면에서 숨는다)
- `stop`: 끝낼 때 앞 서비스를 바로 내려놓아 알림을 거둔다

새 판으로 올릴 때는 새 판을 다시 옮기고 이 다섯 곳을 다시 넣는다.
