# 작업 규칙 (사람·AI 에이전트 공통)

## Git: 일은 dev, main은 운영 (2026-12-18부터)
- `dev`는 개발자가 쓰는 브랜치다. 개발 서버와 비공개 테스트(Play alpha) · TestFlight가 여기에 연결돼 있다.
- `main`은 운영이다. 운영 서버와 앱스토어 · 구글플레이에 나가는 앱이 여기에 연결돼 있다. 직접 push할 수 없고 `dev`에서 온 PR만 받는다.
- 작업을 시작할 때 `dev`에서 `git pull --rebase origin dev`로 최신을 받고 시작한다.
- 브랜치를 따로 만들지 않는다. 실험·점검도 dev에서 한다(`git checkout -b`, `git worktree add`로 다른 브랜치 만들기 금지). 예외는 아래 결제 PR.
- 단계가 끝날 때마다(코드나 문서가 바뀐 단계) 그 단계에서 바꾼 파일만 골라 dev에 커밋하고 바로 push한다.
- 다른 사람이 먼저 push했으면 `git pull --rebase origin dev`로 받아 합친 뒤 push한다. 강제 push 금지.
- 운영에 내기(`dev` → `main` PR 머지)는 사용자가 내라고 했을 때만 한다. merge commit으로 머지한다. 순서와 스토어에 내는 법은 `docs/release/dev-and-main.md`.
- 같은 작업 폴더를 여러 세션이 함께 쓸 수 있다. `git add -A`·`git add .` 대신 내가 바꾼 파일만 add한다. 남의 미커밋 변경은 건드리지 않는다.
- 커밋 메시지는 짧은 한국어로 쓴다. `Co-Authored-By` 같은 AI 흔적은 넣지 않는다.
- 커밋하지 않는 것: `server/.env`, `server/.gradle`·`server/bin`·`server/build`·`server/data`.
- 앱은 Flutter(`app/`)다. dev push에 `app/**` 변경이 있으면 개발용 앱('책장한켠 dev', 개발 서버)이 TestFlight(`.github/workflows/ios-testflight.yml`)와 Play 비공개 테스트(`.github/workflows/android-flutter-play.yml`)에 올라간다. 결과를 확인한다. 버전 이름은 `app/pubspec.yaml`의 `version`.
- 스토어에 낼 앱은 같은 두 워크플로를 `main`에서 손으로 돌려 만든다. 개발용 빌드는 스토어에 내지 않는다.
- dev push에 서버(`server/**`) 변경이 있으면 시험 뒤 개발 서버로, main 머지에 있으면 운영 서버로 자동 배포된다(`.github/workflows/kodeploy-server.yml`). `dev` → `main` 머지는 곧 운영 배포이고 마이그레이션도 그때 적용된다. 결과를 확인한다.

## 화면 디자인
- Flutter 앱에서 사용자가 보는 화면, 문구, 상태 또는 조작 방식을 바꿀 때는 먼저 docs/design/DESIGN.md의 해당 절과 16장 예외를 확인하고, 기존 공용 위젯과 디자인 토큰을 사용한다.
- 화면, 상태, 시트, 창, 알림을 새로 만들거나 없애면 같은 작업에서 docs/design/SCREENS.md(화면 목록)도 고쳐 늘 최신으로 둔다. 번호는 바꾸지 않고, 새 항목은 다음 번호를 붙이며, 없앤 항목은 줄을 지우지 말고 삭제 날짜를 적는다.
- 화면을 고치거나 추가할 때 사용자의 구체적 지시 때문에 DESIGN.md나 공통 규칙을 지키지 못했으면, SCREENS.md의 그 항목 바로 아래에 `- 예외: 어긴 규칙 — 이유` 한 줄을 적는다.

## 결제(인앱결제) 작업: 돈과 DB가 걸린 변경만 PR
- 위 "일은 dev"의 예외다. 아래 변경은 dev에 바로 올리지 않고 브랜치와 dev로 가는 PR로 한다. 다른 사람이 확인한 뒤 머지하고, 머지 뒤 브랜치를 지운다.
  - DB 마이그레이션
  - 지급 판단(구매 검증, 권한 지급·회수)
  - 스토어 알림 수신
- 그 밖의 결제 작업은 dev에 바로 올린다: 문서, 학습 노트, 약관·고지 문구, 서버에서 아직 불리지 않는 코드.
- 작업 목록은 마일스톤 "인앱결제 1차"의 이슈로 관리한다.
- 결제 화면은 2026-12-11부터 빌드에서 켜져 있다(정식 출시 준비). dev push마다 결제를 켠 빌드가 TestFlight와 Play 비공개 테스트에 올라가므로, 결제 화면 변경은 올리기 전에 시험한다. 끈 빌드는 워크플로를 손으로 돌리면서 `enable_iap`을 끈다.
- 마이그레이션 번호는 머지 직전에 dev와 맞춘다. 개발 서버에 한 번 적용된 마이그레이션 파일은 고치지 않고 새 번호로 더한다.
- 가격, 사업자 정보, 스토어 키는 저장소·이슈·PR에 적지 않는다(공개 저장소).
- 결정 기록은 `docs/adr/`에 있다: `0001-iap-server-go.md`(서버·라이브러리), `0002-iap-design.md`(설계), `0003-iap-compliance.md`(법규 대응).
- 결제 화면과 알림 문구는 `docs/legal/notice-templates.md`를 따른다. 해지·탈퇴 경로를 숨기거나, 옵션을 미리 선택해 두거나, 거절한 사람에게 같은 팝업을 다시 띄우지 않는다(전자상거래법 다크패턴 규제).
