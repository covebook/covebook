# dev(개발)와 main(운영)

2026-12-18부터 둘로 나눈다.

| | dev | main |
|---|---|---|
| 쓰는 사람 | 개발자, 시험하는 사람 | 스토어에서 받은 사용자 |
| 코드 | 개발자가 바로 push | dev에서 온 PR만. 직접 push, 강제 push, 삭제는 막혀 있다 |
| 서버 | KoDeploy `covebook-dev`, `https://covebook-dev.kodeploy.com`. 개발 DB와 사진 저장소 | KoDeploy `covebook`, `https://covebook.kodeploy.com` |
| 안드로이드 | push마다 비공개 테스트(alpha) | 손으로 실행하면 내부 테스트(internal). 거기서 프로덕션으로 승급 |
| 아이폰 | push마다 TestFlight | 손으로 실행하면 App Store Connect. 그 빌드를 골라 심사에 낸다 |
| 폰에 보이는 이름 | 책장한켠 dev | 책장한켠 |

## 평소 흐름

1. `dev`에서 일하고 `dev`에 push한다.
2. `server/**`가 바뀌었으면 시험 뒤 개발 서버에 배포된다. `app/**`가 바뀌었으면 개발용 앱이 비공개 테스트와 TestFlight에 올라간다.
3. 운영에 낼 때 `dev` → `main` PR을 연다. `from-dev` · `server-test` · `app-test`가 통과해야 머지할 수 있다. 머지는 merge commit으로만 한다(스쿼시하면 다음 PR이 충돌한다).
4. 머지하면 서버는 운영에 바로 배포되고 마이그레이션도 그때 적용된다. 앱은 만들어지지 않는다.

급한 고침도 같은 길로 간다(`dev`에서 고치고 PR).

## 다음 운영 배포에 든 결제 변경 (2026-12-24, 내고 나면 이 절을 지운다)

- 결제 키트 v0.12.0 → v0.15.1. 결제 DB에 017(테이블 하나)과 023(칸 둘)이 더해진다. 있던 결제 기록과 장부는 바뀌지 않는다
- 연습한 것: 운영판 서버로 만든 DB(결제 12건)를 `dev`판으로 올림, 두 판을 함께 켬, 아래 SQL로 되돌림, 다시 올림
- 실기기에서 본 것(2026-12-24, 개발 서버, TestFlight 샌드박스): 선반 1칸 구매와 지급, 결제 완료 알림, 구매 내역, 구독 구매 복원과 플러스 켜짐, 연간에서 월간으로 바꾼 예약 표시
- 보지 못한 것: 구독한 적 없는 Apple 계정의 첫 구독. 시험 계정에 운영 앱에서 산 샌드박스 구독이 살아 있어, 새로 사면 요금제 변경이 되고 '구매 복원'으로 옮겨야 했다
- 낸 뒤 볼 것: `https://covebook.kodeploy.com/healthz`의 `iap`가 `true`, 관리자 결제 화면의 실패한 알림 수
- 배포 뒤에는 옛 서버가 새로 켜지지 않는다. 문제가 생기면 고쳐서 다시 내는 것이 먼저다. 꼭 되돌려야 하면 운영 DB에서 아래를 돌리고 옛 버전을 배포한다. 일부 환불의 비율은 사라지고, 다시 올린 뒤 관리자 '스토어에 다시 묻기'로 채운다

```sql
BEGIN;
ALTER TABLE iap_purchases DROP COLUMN refund_milli_percent;
ALTER TABLE iap_withdrawn_purchases DROP COLUMN refund_milli_percent;
DROP TABLE iap_rate;
DELETE FROM iapkit_schema_history WHERE version IN (17, 23);
COMMIT;
```

## 스토어에 앱 내기

1. `dev` → `main` PR을 머지하고 운영 서버 배포가 끝났는지 본다.
2. Actions에서 브랜치를 `main`으로 고르고 `CD: Android Flutter AAB`와 `iOS: private TestFlight`를 손으로 실행한다.
3. 안드로이드: Play Console 내부 테스트에 올라온 버전을 프로덕션으로 승급한다. 출시 이름에 `운영`이라고 적혀 있다. 비공개 테스트 버전(`개발 서버용 · 승급 금지`)은 승급하지 않는다.
4. 아이폰: App Store Connect에서 이 실행이 올린 빌드를 고른다. TestFlight의 '테스트할 내용'에 `운영 서버용`이라고 적혀 있다.
5. 끝나면 `dev`에서 두 워크플로를 한 번씩 돌린다. 테스터 폰에는 가장 새 빌드가 깔려서, 그러지 않으면 시험하던 폰이 운영 앱으로 바뀌어 있다.

## 한 폰에서 두 앱을 오갈 때

두 앱은 앱 id(`app.covebook`)가 같아 나란히 깔 수 없고 서로 덮어 깔린다.

- 개발용 앱은 기록을 폰의 다른 폴더(`dev`)에 둔다(`app/lib/app/app_env.dart`). 처음 열면 책장이 비어 있고 다시 로그인해야 한다.
- 운영 기록은 폰과 운영 서버에 그대로 있다. 운영 앱으로 돌아오면 다시 보인다.
- 개발용 앱에 남긴 기록은 운영으로 옮겨지지 않는다.
- 안드로이드는 낮은 버전으로 내려갈 수 없다. 스토어 버전이 폰의 개발용 앱보다 낮으면 테스트 참여를 끝내고 앱을 지운 뒤 다시 깔아야 한다. 이때 폰의 기록도 지워지고, 로그인하면 운영 서버에서 다시 받는다. 올리지 못한 기록이 있었다면 사라진다.

## 개발 서버 만들기 (한 번만)

2026-12-18에 `covebook-dev`로 만들었다. 다시 만들 때를 위해 남겨 둔다.

KoDeploy에서 앱을 하나 더 만든다.

| 칸 | 값 |
|---|---|
| 저장소, 브랜치 | 이 저장소, `dev` |
| 빌드 방식 | Dockerfile 사용, 경로 `server/Dockerfile` |
| 포트 | 8080 |
| DB | PostgreSQL (새로 만든다. 운영 DB를 쓰지 않는다) |
| 스토리지 | 켠다 (앱마다 버킷이 따로 생긴다) |
| GitHub Actions 배포 허용 | 첫 배포 뒤 켠다. 워크플로 파일은 `.github/workflows/kodeploy-server.yml` |

환경 변수는 운영 앱 것에서 필요한 것만 옮기고 아래는 다르게 넣는다. 값은 저장소에 적지 않는다.

| 이름 | 개발 서버 값 |
|---|---|
| `APP_ENV` | `dev` (꼭 넣는다) |
| `PUBLIC_BASE_URL` | 개발 서버 주소 |
| `DATABASE_URL`, `S3_*` | 운영 값을 옮기지 않는다. KoDeploy가 넣어 준 것을 쓴다 |
| `ALERT_DISCORD_WEBHOOK` | 비우거나 다른 채널 |
| `KAKAO_ADMIN_KEY` | 비운다 |
| `IAP_*` | 애플 것만 넣는다. 아래 '개발 서버에서 결제 시험하기' |

운영 앱에서 그대로 옮길 것은 로그인과 책 검색 값이다: `KAKAO_APP_ID` · `KAKAO_REST_KEY` · `KAKAO_LOGIN_REST_KEY` · `KAKAO_CLIENT_SECRET` · `GOOGLE_CLIENT_ID` · `GOOGLE_CLIENT_SECRET` · `APPLE_CLIENT_ID` · `APPLE_TEAM_ID` · `APPLE_KEY_ID` · `APPLE_PRIVATE_KEY` · `APPLE_TOKEN_ENCRYPTION_KEY` · `YES24_API_KEY`. 로그인 값이 없으면 개발용 앱을 쓸 수 없으니(로그인해야 들어간다) `DEV_SERVER_URL`은 이 값들을 넣은 뒤에 켠다.

마지막으로 GitHub 저장소 변수 두 개를 넣는다. 비어 있으면 dev push에서 개발 서버 배포와 앱 빌드를 건너뛴다.

| 변수 | 값 |
|---|---|
| `KODEPLOY_DEV_APP_ID` | 개발 앱 id (KoDeploy 앱 설정 › GitHub Actions) |
| `DEV_SERVER_URL` | 개발 서버 주소. `https://`로 시작하고 끝에 `/`가 없어야 한다 |

브라우저를 거치는 로그인(아이폰의 Google, 안드로이드의 Apple, 관리자 페이지)은 Google · Apple · 카카오 콘솔에 개발 서버의 콜백 주소(`/auth/google/callback`, `/auth/apple/callback`, `/auth/kakao/callback`)를 더 등록해야 된다. 카카오, 안드로이드의 Google, 아이폰의 Apple은 등록 없이 된다.

첫 운영자는 개발용 앱에서 로그인한 뒤 개발 DB에서 한 명을 올린다([`server/README.md`](../../server/README.md) 관리자 페이지).

## 개발 서버에서 결제 시험하기

개발 서버에 결제 값이 없으면 개발용 앱의 스토어 화면은 "지금은 구독할 수 없어요"로 막힌다. TestFlight에서 구매까지 시험하려면 KoDeploy `covebook-dev`에 아래를 넣는다.

| 이름 | 값 |
|---|---|
| `IAP_ENABLED`, `IAP_ALLOW_SANDBOX` | `1` |
| `IAP_APPLE_KEY_P8`, `IAP_APPLE_KEY_ID`, `IAP_APPLE_ISSUER_ID`, `IAP_APPLE_BUNDLE_ID` | 운영 앱의 값 그대로. 넷을 모두 넣는다 |
| `IAP_GOOGLE_*` | **넣지 않는다.** 비공개 테스트에서 라이선스 테스터가 아닌 사람이 사면 실제로 결제된다. 비워 두면 안드로이드에서는 구매가 막힌다 |

- 켜졌는지: `https://covebook-dev.kodeploy.com/healthz`의 `iap`가 `true`이고, 서버 로그에 `iap probe ok: route=apple`이 있다(켜고 10분쯤 뒤). `iap`는 값이 다 있다는 뜻일 뿐이라, 키가 틀려도 `true`다
- TestFlight의 결제는 샌드박스라 돈이 나가지 않는다
- 운영과 개발은 서로의 구매를 지급하거나 환불하지 않는다. 계정 연결 값을 서버마다 따로 만들어, 모르는 값의 구매는 넘어간다
- 애플의 지난 알림을 받아 오므로 운영 앱에서 온 알림의 원문도 개발 DB에 남는다. 개발 DB를 밖에 내보내지 않는다
- 안드로이드 결제는 `main`에서 만든 내부 테스트 앱(운영 서버)에서 라이선스 테스터로 시험한다

운영과 같은 구성으로 시험하려면 TestFlight에서 '테스트할 내용'이 `운영 서버용`인 빌드를 고른다.

## 섞이지 않게 막아 둔 것

- `APP_ENV=dev`인 서버는 개발 표시가 없는 DB로 켜지지 않고, 운영 서버는 개발 DB로 켜지지 않는다. 마이그레이션 전에 확인한다.
- 개발 서버는 사진 저장소 열쇠 앞에 `dev/`를 붙인다. 같은 버킷을 보게 돼도 운영 사진과 삭제 기록에 닿지 않는다.
- 개발 서버에서 탈퇴해도 카카오 연결 끊기와 Apple 토큰 회수를 하지 않는다. 운영과 같은 카카오 · Apple 앱을 써서, 끊으면 같은 사람의 운영 계정이 막힌다.
- KoDeploy는 앱마다 정한 저장소와 브랜치에서 온 배포만 받는다.
- 앱을 만들기 전에 워크플로가 서버의 `/healthz`에서 `dev` 값을 확인한다. 짝이 다르면 멈춘다(`.github/scripts/check_app_server.py`).

## 알아 둘 것

- 스토어 알림(구글 실시간 알림, 애플 서버 알림)은 운영 서버로만 간다. 개발 서버에서 산 구매의 해지 · 환불은 개발 서버가 스스로 다시 확인할 때 반영된다.
- 라이선스 테스터가 아닌 사람이 비공개 테스트 앱에서 사면 실제로 결제된다.
- 운영 서버의 `IAP_ALLOW_SANDBOX`는 그대로 켜 둔다. 애플 심사가 운영 앱에서 샌드박스로 결제한다.
