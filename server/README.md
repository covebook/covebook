# Go 서버

기존 HTTP API와 PostgreSQL 스키마를 유지하는 Go 서버다. KoDeploy의 기존 빌드 경로 `server/`와 Dockerfile을 사용하며, 기본 포트는 8080이고 `PORT` 환경변수로 변경할 수 있다. `server/**`가 바뀐 push는 시험을 통과하면 KoDeploy에 자동 배포(`dev`는 개발 서버, `main`은 운영 서버: [`docs/release/dev-and-main.md`](../docs/release/dev-and-main.md))된다(`.github/workflows/kodeploy-server.yml`). PR에서는 시험만 돈다.

## 실행

Go 1.27 이상과 PostgreSQL이 필요하다. `DATABASE_URL`과 기타 환경변수는 `.env.example`을 참고한다.
KoDeploy에서 제공하는 `postgresql+psycopg2://` 접두사는 서버 시작 시 `postgresql://`로 변환한다. 접속 정보와 SSL 설정은 그대로 유지한다.

```sh
cd server
DATABASE_URL='postgres://user:pass@localhost:5432/chaekjang?sslmode=disable' go run ./cmd/server
```

Docker 이미지: `docker build -t chaekjang-go server`. 운영에서는 사진을 영구 보존할 수 있도록 S3 호환 저장소의 `S3_BUCKET`, `S3_ENDPOINT`, `S3_REGION`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`를 설정한다. 로컬 파일 저장은 `FILE_DIR`을 사용한다. 헬스 체크는 `GET /healthz`다.

## 데이터베이스

- 기존 Flyway 데이터베이스는 V1~V7의 성공 이력이 있어야 실행되며, Go 서버는 해당 마이그레이션을 다시 실행하지 않는다. V5인 DB는 `internal/server/migrations`의 V6·V7을 Flyway 도구로 먼저 적용해야 한다.
- V8부터는 Go 서버의 마이그레이션이다. Flyway V7 DB와 Go가 만든 DB 모두에 시작할 때 트랜잭션으로 적용하고 `go_schema_history`에 기록한다. 기존 Flyway의 이력 테이블을 위조하지 않는다.
- 되돌리기: 서버는 DB에 코드보다 새 마이그레이션이 있으면 시작하지 않는다(`internal/server/migrate.go`, `iapkit/migrate.go`). 그래서 마이그레이션이 들어간 커밋 뒤에는 옛 커밋을 다시 배포해 되돌릴 수 없다(서버 전체가 뜨지 않는다). 되돌릴 때는 코드만 되돌리는 커밋을 새로 push하고, 스키마는 그대로 두거나 앞으로 가는 마이그레이션으로 고친다
- 새 데이터베이스에는 V1부터 모두 적용한다. 버전은 파일 이름의 `V<번호>__`로 정하며 1부터 빠짐없이 이어져야 한다.
- V8(`normalized_layout`): 책장 배치 JSON(`shelf_layouts.layout`)을 `shelves`·`shelf_placements` 표로 옮기고, `books`의 키·두께 분류와 기본 모티프 열을 지운다(판형·쪽수·ISBN으로 계산). 되돌릴 수 없으니 운영 DB는 백업한 뒤 재배포한다.
- 알 수 없는 이력을 가진 기존 스키마에는 적용하지 않는다. 실제 데이터 전환 전에 백업과 별도 환경에서의 검증이 필요하다.

## 관리자 페이지

- API 문서: `/docs`(Swagger UI, 요청 보내기는 꺼 둠)와 `/openapi.yaml`. 명세는 `internal/server/site/openapi.yaml`이고 `openapi_test.go`가 등록된 경로와 같은지 본다. 경로를 더하거나 빼면 명세도 같이 고친다
- 애플 로그인 서버 알림: `POST /auth/apple/notifications`(심사 지침 5.1.1(v), 이슈 #52). 애플이 Services ID에 등록한 주소로 보내는 서명된 JWT(`{"payload":"..."}`)를 서명 · iss · aud · 만료로 확인하고, 계정에 반영한다(2026-12-06 결정): `consent-revoked`는 모든 기기 로그아웃(기록과 애플 연결 유지), `account-deleted`는 다른 로그인 수단이 있으면 애플 연결만 지우고 없으면 앱 안 탈퇴와 같은 절차, 이메일 알림은 로그만. 로그에는 이벤트 종류와 한 일만 남긴다. 알림 주소는 애플 개발자 콘솔의 App ID(`app.covebook`) → Sign In with Apple → Edit의 Server-to-Server Notification Endpoint에 등록돼 있다(2026-12-06). 확인 실패 401, 애플 키 조회 실패 503, 애플 로그인 설정이 없으면 404
- 주소: `/admin`. 정적 페이지 한 장이고 비밀은 들어 있지 않다. 로그인하면 서버가 세션 값을 주고, 페이지는 그 탭을 닫을 때까지 기억해 요청마다 `X-Admin-Session` 헤더로 보낸다(쿠키를 쓰지 않는다). 세션은 12시간이고 서버가 다시 뜨면 다시 로그인한다
- 운영자는 사용자 등급으로 정한다(V26 `users.role`, `user` 또는 `admin`). 앱에서 쓰는 구글 계정으로 로그인하고(`GET /admin/login/google`, 구글에 등록한 돌아올 주소는 앱 로그인과 같은 `/auth/google/callback`), 그 계정의 등급이 `admin`이어야 들어간다. 2단계 인증은 구글 계정의 것을 쓰므로 운영자는 구글 계정에 2단계 인증을 켠다
  - 등급을 주고 빼는 길은 `POST /admin/users/{id}/role {"role":"admin"|"user"}` 하나다(운영자만, 조작 기록에 남는다). 목록은 `GET /admin/roles`. 구글이나 카카오 로그인이 연결된 계정만 올릴 수 있다. 카카오 로그인은 `GET /admin/login/kakao`(2026-12-09, 구글과 같은 방식이고 인증 앱 코드도 똑같이 거친다). 사용자가 보내는 요청은 이 칸을 바꾸지 못한다
  - 운영자가 한 명도 없을 때(처음, DB를 비운 뒤): DB에서 `UPDATE users SET role='admin' WHERE id=<사용자 번호>;`로 한 명을 올린다. 번호는 관리자 화면에서 구글 로그인을 한 번 해 보면 안내에 나온다. 그다음부터는 `운영자` 탭에서 올린다
  - 토큰 로그인은 없다(2026-12-16에 없앰). 환경 변수 `ADMIN_TOKEN`·`ADMIN_TOKENS`와 헤더 `X-Admin-Token`은 남아 있어도 읽지 않는다
  - 2단계 인증: 구글 로그인 뒤 인증 앱의 6자리 코드(TOTP)를 받아야 세션을 준다(V27 `admin_totp`). 구글은 2단계 인증을 했는지 알려 주지 않아 서버가 직접 받는다. 처음 로그인 때 한 번 등록하고, 기기를 잃으면 다른 운영자가 `운영자` 탭에서 초기화한다(`POST /admin/users/{id}/totp/reset`). 비밀 키는 `ADMIN_TOTP_KEY`(없으면 `APPLE_TOKEN_ENCRYPTION_KEY`에서 갈라 낸 키)로 암호화해 둔다. 그 키를 바꾸면 모두 다시 등록한다
- 비상용 로그인(구글 · 카카오 로그인을 둘 다 쓸 수 없을 때): 이름과 비밀번호. 이 길은 2단계 인증을 거치지 않으므로 평소에는 `ADMIN_USERS`를 비워 꺼 둔다. 비어 있으면 로그인 화면에 칸이 보이지 않고(`GET /admin/login/methods`) 경로도 404다
- 비상용 계정: 환경 변수 `ADMIN_USERS=이름:해시,이름:해시`. 비밀번호 자체는 어디에도 저장하지 않고 PBKDF2 해시만 둔다. 해시는 자기 터미널에서 만든다(비밀번호를 물어보고 해시를 클립보드에 넣는다):
  ```
  python3 -c 'import hashlib,os,getpass;p=getpass.getpass("비밀번호: ");s=os.urandom(16);print("pbkdf2.600000."+s.hex()+"."+hashlib.pbkdf2_hmac("sha256",p.encode(),s,600000).hex(),end="")' | pbcopy
  ```
  - 맞히기 방지는 접속한 곳마다 센다: 같은 곳에서 같은 이름으로 15분 안에 5번 틀리면 그곳만 15분 동안 받지 않는다(남이 일부러 틀려서 운영자를 잠글 수 없다). 주소를 바꿔 가며 맞히면 이름마다의 상한(15분에 20번)에 닿아 그 이름의 비밀번호 로그인이 잠시 멈춘다. 이때도 구글 · 카카오 로그인은 그대로 된다. 로그인 성공·실패는 로그에 남는다(`admin login: who="이름" ok=true`)
- 무언가를 바꾸는 운영자 요청(`/admin/` 아래의 GET이 아닌 요청)은 로그에 한 줄 남는다: `admin action: who="이름" method=POST path="..." status=200`. 본문은 남기지 않는다.
  - 같은 내용이 DB에도 남는다(V29 `admin_audit`: 누가(세션 이름, 등급 세션이면 사용자 번호) · 언제 · method · path · 상태 코드 · 짧은 설명). 로그인 성공·실패(비상용 · 구글 · 인증 앱 코드)는 method `LOGIN`, 로그아웃과 바꾸는 요청은 그대로 남고, 등급 변경은 path에 대상 번호, 설명에 `role=admin|user`, 2단계 초기화는 path에 대상 번호가 있다. 요청 본문 · 토큰 · 코드 · 비밀번호 · IP는 남기지 않는다(이름 칸에 아무 글이나 넣은 실패는 `(unknown)`으로 적고, 15분 5번 제한에 걸려 막힌 시도는 로그에만 남는다). 운영자 계정을 지워도 남도록 users를 가리키지 않고 번호만 둔다. 3년이 지난 줄은 계정 삭제 작업이 도는 김에 한 시간에 한 번 지운다. DB에 못 써도 요청은 그대로 처리되고 `admin audit: db write failed`가 로그에 남는다. `조작 기록` 탭: `GET /admin/audit?limit=100`(1~500, 최신순)
- 할 수 있는 일
  - 결제 문의 처리 기록(관리자 화면 결제 › 고객 조회 · 문의, #51, V30 `support_cases`): 청약철회 · 해지 · 환불 문의를 언제 받고, 언제 받았다고 회신했고, 무엇을 했는지 적는 장부. 앱 문의(분류 `payment` 결제 · 구독)는 문의 화면의 '결제 처리 기록에 남기기'로 칸을 채워 옮긴다(운영자가 보고 저장한다. 자동으로 남기지 않는다). `GET /admin/support?status=open|closed`, `POST /admin/support`, `POST /admin/support/{id}`. 적기만 하고 권한은 바꾸지 않는다. 이메일 · 전화 · 주문 번호를 적는 칸이 없고 사용자 번호와 앱 문의 번호로 잇는다. 회원탈퇴로 계정이 지워지면 그 번호는 비워지고 줄은 남는다. 회신 시각은 처음 표시한 때로 남고 지울 수 없다. 적은 사람과 고친 사람이 줄에 남는다. 닫은 뒤 3년이 지난 줄은 한 시간에 한 번 지운다(전자상거래법 시행령 제6조의 3년 보존) 사용자 번호나 종류로 찾을 수 있다(`status=all&userId=&kind=`, 처리 중과 끝낸 것을 함께)
  - 이용 현황: `GET /admin/overview`. 가입자·활성 사용자(로그인 토큰을 마지막으로 쓴 시각 기준)·책·독서 기록·갈피·감상 수와 최근 14일 날짜별 수. 이미 있는 테이블을 센 숫자뿐이고 새로 모으는 것은 없다
- 화면별 이용(V28 `events`): 앱이 연 화면 이름을 모아 `POST /events`로 보낸다(화면 이름 · 시각 · 사용자 번호만, 정해진 모양의 이름만 저장, 한 사람 하루 2000줄, 90일 보관). 운영자는 `GET /admin/events?days=14`로 화면별 연 횟수와 사람 수를 본다.
  - `사용자 행동` 탭: `GET /admin/usage?days=14`(1~90, 한국 날짜). 날마다 활성 사용자(DAU) · 화면 열람 수 · 신규 가입, 화면별 열람 수 · 사람 수 · 사람당 평균, 가입 1일차 · 7일차 재방문 비율(가입한 날 화면 기록이 있는 신규 가입자 기준, 대상이 0명이면 rate는 null), 결제 화면(`/me/plans` · `/me/subscription` · `/me/consent`)을 연 사람 수와 같은 기간 실결제 구매자 수(`iap_purchases` 읽기만). 집계뿐이고 한 사람씩의 목록은 없다. 새로 모으는 값은 없다(events · users 읽기)
  - 받는 것을 늘리면 처리방침(`site/privacy.html` '이용 기록')도 같이 고친다
  - 문의 보기·답하기: `GET /admin/inquiries?status=open|answered`, `POST /admin/inquiries/{id}/reply`. 답은 앱의 내 정보 › 문의하기에 '새 답변'으로 뜬다
  - 신고 처리: `/admin/reports`(커뮤니티가 켜져 있을 때)
  - 회원 관리(V35 `users.suspended_at` · `suspended_reason`, `admin_moderation.go`): `회원` 탭에서 한 사람을 열어 이용을 정지하거나 풀고 계정을 지운다. 운영자 등급인 계정은 등급을 먼저 빼야 한다
    - 정지: `POST /admin/users/{id}/suspension {"suspended":true,"reason":"까닭"}`, 풀기는 `{"suspended":false}`. 정지한 계정의 앱 요청은 `403 account_suspended`이고 앱은 그 문구를 그대로 보여 준다(앱 새 판이 필요 없다). 내 정보 · 문의 · 회원탈퇴 · 결제 경로는 정지 중에도 된다(`userAny`). 기록은 지우지 않는다. 까닭은 운영자만 보고 조작 기록에는 적지 않는다
    - 삭제: `DELETE /admin/users/{id}`. 앱의 회원탈퇴와 같은 길로 지운다(되돌릴 수 없음). 이탈 통계에는 넣지 않는다
    - 보이는 것: 가입 · 마지막 이용 · 로그인 수단(이메일. 화면에서는 가려 두고 눈 표시를 누르면 그 열이 모두 보인다. 목록과 상세를 연 사람은 조작 기록에 남고, CSV에서는 가린다) · 구독 · 기록의 수와 사진 크기. 남긴 글 · 사진 · 읽은 책 제목은 보이지 않는다
    - 스토어 심사 계정(V48): 구글이 앱을 낼 때마다 새 계정으로 들어온다. 주소가 `영문이름.숫자다섯자리@gmail.com`이거나 구글 시험실 주소이고 가입한 지 하루가 지나서는 쓰지 않은 계정을 심사 계정으로 보고, 회원 수와 통계(이용 현황 · 활성 · 이탈 · 재방문 · 화면 기록)에서 뺀다. 자동으로 못 가린 것(애플 심사)은 `POST /admin/users/{id}/reviewer`로 정한다. 오류와 결제 기록에서는 빼지 않는다
  - 결제 현황과 한 사용자의 결제 기록, 주문 번호로 사용자 찾기(`lookup`), 거래를 스토어에 다시 묻기: `/admin/iap/...`(결제가 켜져 있을 때)
- 페이지를 고칠 때: `<script>`와 `<style>`은 하나씩만 둔다(서버가 그 둘의 해시만 허용한다). `style="..."` 속성, `onclick` 같은 속성, 밖에서 불러오는 스크립트는 브라우저가 막는다. 서버에서 받은 값은 `textContent`로만 넣는다

## 커뮤니티 스위치

커뮤니티 API는 `COMMUNITY_ENABLED=1`일 때만 등록된다(운영자 `/admin/reports` 포함). 비우면 `/healthz`의 `community`가 false이고 앱은 커뮤니티 화면을 숨긴다. 표의 글은 지우지 않으므로 값을 켜고 재배포하면 앱 업데이트 없이 그대로 열린다. 계정 삭제는 스위치와 상관없이 커뮤니티 데이터까지 지운다.

## 결제 스위치

결제는 서버 키트 [`github.com/dj258255/iapkit`](https://github.com/dj258255/iapkit)(`go.mod`에 판 고정)이 맡고, 이 서버는 `internal/server/iap.go`에서 키트를 붙인다. API, 환경 변수, 오류 코드, 정기 대조, 경보는 [iapkit의 `docs/server.md`](https://github.com/dj258255/iapkit/blob/main/docs/server.md)에 있다. 여기에는 이 앱에만 해당하는 것만 적는다.

- 스위치: `IAP_ENABLED=1`이고 스토어 키(`IAP_APPLE_*`, `IAP_GOOGLE_*`)가 있을 때만 결제 경로가 붙는다. 꺼져 있으면 `/healthz`의 `iap`가 false다
- 스토어 설정은 스토어마다 따로 본다. 한쪽이 틀리면 그쪽만 꺼지고 나머지는 켜진다. 틀린 설정과 구글 알림 인증 누락은 `iap alert:` 로그와 `/admin/iap/stats`의 `configProblems`로 나온다
- 경보를 디스코드로 받기(#39): `ALERT_DISCORD_WEBHOOK`에 디스코드 채널의 웹훅 주소(`https://discord.com/api/webhooks/<id>/<token>`)를 넣으면 `iap alert:` 로그와 같은 글이 그 채널로도 간다(`internal/server/alert.go`). 주소는 비밀이라 로그에 남기지 않고, 디스코드 주소 모양이 아니면 켜지지 않는다(`alert webhook off` 로그). 같은 글은 6시간에 한 번만 보낸다. 실패하면 `alert webhook failed` 로그만 남고 다시 보내지 않는다. 연결 시험은 관리자 화면 `결제 현황` 탭의 '경보 시험 보내기'(`POST /admin/alert/test`, 설정이 없으면 409)
- 마케팅 콘텐츠 검수(관리자 화면 `마케팅 > 콘텐츠 검수`): 인스타그램 게시물 · 스레드 글 · 쇼츠 초안을 보고 승인 · 수정요청 · 반려한다. 초안과 결정 기록은 이 서버에 없고 따로 도는 검수 데몬(contentdesk)에 있다. 서버는 운영자 세션을 확인한 뒤 `GET /admin/marketing/drafts`, `GET /admin/marketing/drafts/{id}/files/{n}`, `POST /admin/marketing/drafts/{id}/decision` · `schedule`(예약 시각) · `done`(게시 완료) · `metrics`(성과)를 데몬으로 넘겨 주기만 한다(`internal/server/admin_marketing.go`). `MARKETING_URL`(데몬 주소)과 `MARKETING_TOKEN`(데몬의 검수 토큰)을 둘 다 넣은 서버에서만 켜지고, 비어 있으면 화면에 '이어져 있지 않아요'가 보인다(`503 marketing_off`). 토큰은 서버만 알고 브라우저로 가지 않는다. 결정한 사람은 로그인한 운영자(`user:번호`, 개발 서버는 `dev:user:번호`)로 넘어가고, 데몬 설정의 승인자 목록이 이 값으로 디스코드의 같은 사람과 잇는다. 승인자가 정해져 있으면 모두 승인해야 예약된다. 디스코드와 이 화면은 같은 기록을 쓰므로 어느 쪽에서 해도 된다(소재 후보 고르기만 디스코드에 있다). 승인은 공개 게시로 이어지므로 조작 기록에 남는다. `쇼츠 요청` 단추는 `POST /admin/marketing/clips/requests`로 만들 소재를 데몬에 넘기고, 진행 상태는 `GET /admin/marketing/clips`로 본다. 배경 영상은 AI 비서가 데몬에 직접 올린다(이 서버를 거치지 않는다). 초안의 그림과 영상을 보이려고 관리자 페이지의 CSP에 `img-src blob:`과 `media-src blob:`을 더했다(주소에는 세션을 실을 수 없어 헤더로 받아 와 넣는다)
- 다운로드 수(관리자 화면 `살펴보기 > 다운로드`): 두 스토어의 보고서를 6시간마다 받아 `store_downloads`(V47)에 날마다의 수로 쌓는다(`internal/server/store_downloads.go`, `GET /admin/downloads`). 값을 넣은 스토어만 켜지고, 아니면 화면에 '연결 전'과 빠진 이름이 보인다. 운영 서버에만 넣는다
  - App Store: `STORE_APPLE_KEY_P8`(App Store Connect API **팀 키**의 `.p8` 내용이나 그 base64, 역할은 판매), `STORE_APPLE_KEY_ID`(그 키의 ID), `STORE_APPLE_VENDOR`(판매자 번호, App Store Connect의 지불 및 재무 보고서 화면에 있다). 발급자 ID는 결제의 `IAP_APPLE_ISSUER_ID`를 같이 쓴다. 결제에 쓰는 인앱 구입 키로는 받을 수 없다
  - Google Play: `STORE_GOOGLE_BUCKET`(Play Console '보고서 다운로드 > 통계'의 Cloud Storage 주소). 키는 결제의 `IAP_GOOGLE_KEY_JSON`을 같이 쓰고, Play Console에서 그 서비스 계정에 계정 권한 '앱 정보 보기'를 줘야 한다
  - 애플은 앱을 처음 받은 계정(태평양 시간의 하루, 다음 날 나옴), 구글은 새로 깐 기기(비공개 테스트 포함, 며칠 늦음)를 센다. 받지 못하면 화면에 까닭이 보이고 `store_downloads … failed` 로그가 한 번 남는다
- 지금 버전(관리자 화면 `홈 > 지금 버전`, `서버 상태`): 서버 · 아이폰 · 안드로이드에 지금 나가 있는 판을 보인다(`internal/server/live_versions.go`, `GET /admin/versions`). 새로 넣을 값은 없다. 서버는 GitHub의 배포 기록(공개 저장소라 열쇠 없음), 아이폰은 App Store 공개 조회, 안드로이드는 결제의 `IAP_GOOGLE_KEY_JSON`으로 Play 출시 목록을 읽어 10분 동안 들고 있는다. 저장소를 비공개로 바꾸면 서버 줄은 켠 때만 보인다
- 규칙(`covebookIAPRules`): 대상은 연도 책장(`"2026"`), 대상마다 돈을 내고 여는 칸은 최대 3칸이다(ADR-0002 D1)
- 샌드박스(TestFlight, 심사) 구매는 `IAP_ALLOW_SANDBOX=1`일 때만 지급한다(ADR-0002 D15)
- 사업자 정보는 `IAP_SELLER_JSON`으로 넣고 `/iap/me`의 `seller`로 나간다. 값은 저장소에 적지 않는다
- 결정 기록: `../docs/adr/0002-iap-design.md`(설계), `../docs/adr/0003-iap-compliance.md`(법규)

## 공격을 막는 문턱

2026-12-18 보안 점검에서 정리했다. 값은 코드에 있다(`guard.go`, `device_limit.go`, `limits.go`). 시험은 `security_test.go`.

- 로그인: 브라우저 로그인의 `callback`은 계정을 바꾸지 않는다. 확인한 신원을 한 번 쓰는 표에 적어 두고, 로그인을 시작한 앱이 자기 토큰으로 표를 낼 때(`claim`) 붙인다(`login.go`). 새 로그인 수단을 더할 때도 이 순서를 지킨다.
- 로그아웃: `POST /auth/logout`이 그 토큰을 못 쓰게 한다. 한 해 동안 쓰지 않은 토큰도 받지 않는다.
- 요청 폭주: 계정마다 1분 요청 수, 동시에 도는 동기화 · 사진 수, 하루에 올리는 양을 센다. 로그인을 마치지 않은 기기 계정은 하루 양이 훨씬 작다.
- 큰 응답: 받기(`/sync/pull`)는 개수와 크기 둘 다로 나눠 준다. 앱은 `more`가 참이면 이어서 받는다.
- 접속 주소: 앞단이 Cloudflare 주소일 때만 `CF-Connecting-IP`를 믿는다(`adminClient`).
- 본문은 보통 1MB까지, 서재 올리기만 16MB까지다. 밖에서 부르는 웹훅은 보낸 쪽을 확인한 뒤에 본문을 읽는다.

## 검증과 남은 작업

`go test ./...`로 일반 시험을 실행하고, **전용 테스트 DB**를 준비한 뒤 `TEST_DATABASE_URL=postgres://... go test ./...`로 PostgreSQL 통합 시험을 실행한다. Flyway V7 DB를 V8로 올리는 시험은 빈 DB를 하나 더 만들어 `TEST_EMPTY_DATABASE_URL`로 넘긴다. 이 시험은 계정과 데이터를 생성하므로 실제 데이터베이스를 지정하지 않는다.

기기 계정, Google·카카오 로그인, 계정 삭제, 도서 검색·상세, 파일, 동기화 API를 구현했다. 도서 검색·ISBN 조회는 YES24 기준이다: `YES24_API_KEY`로 YES24를 부르고(쪽수·판형 mm·분류·시리즈·책 소개, 2026-10-31 실제 키로 확인), 키가 없으면 개발용 가짜 목록을 쓴다(`internal/server/yes24.go`). 종이책만 쓰되 외국 도서(외서·직수입양서·직수입일서, 관리 분류 '외국도서')도 넣고, 한글이 없는 검색어는 외국 도서 칸(`category=FOREIGN`) 100건을 함께 받아 전체 검색 앞 3건 뒤를 제목·저자가 맞는 순으로 다시 줄 세운다(한글 검색어는 국내 도서 먼저). `/healthz`의 `books`가 `yes24`인지로 확인한다. `KAKAO_REST_KEY`는 이제 카카오 로그인(`KAKAO_LOGIN_REST_KEY`가 없을 때)에만 쓴다. 계정 삭제 저널은 R2에 남으며 서버 시작 전 재적용한다. Google·카카오와 객체 저장소의 실서비스 자격 증명은 시험하지 않았다. LLM 키 순환 게이트웨이는 이전했지만 기존 서버처럼 외부 API 엔드포인트에는 연결되어 있지 않다. 실제 서비스 교체 전 외부 연동과 양 서버의 응답 및 부하를 추가 검증해야 한다. 로그인 설정과 삭제·복원 주의사항은 `../docs/release/social-login.md`를 참고한다.

## 앱 안 문의 답하기

앱 '내 정보 › 문의하기'로 온 문의는 `inquiries` 표에 쌓인다(누가 `user_id` · 언제 `created_at` · 종류 `category` · 내용 `body` · 앱 버전 · 기기, 한 사람이 한국 시간 하루 3개까지).
새 문의 보기: `SELECT id, user_id, category, body, app_version, os_version, created_at FROM inquiries WHERE status='open' ORDER BY created_at;`
답하기: `UPDATE inquiries SET reply='답 내용', replied_at=now(), status='answered' WHERE id=…;` — 앱의 내 정보 › 문의하기 줄에 '새 답변'이 뜨고, 문의하기 화면 '내 문의'에서 답을 읽는다(읽으면 `reply_read_at`).
