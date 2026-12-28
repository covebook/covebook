# 결제 세팅과 출시 점검

- 결제를 켜기까지 할 일을 한 문서에 모음: 먼저 정할 것, 콘솔에서 만들 것, 서버·앱 설정, 시험, 켜는 날. 정환이 직접 하거나 Claude Code에 넘길 때 쓴다
- 처음 보는 말은 [`iap-glossary.md`](iap-glossary.md). 결정의 이유는 ADR-0001~0003
- 화면 번호(결제 1~26)는 `docs/screenshots/2026-11-19-iap/`(앱 PR #45 브랜치)의 그림 번호
- **값은 여기에도, 저장소·이슈·PR에도 적지 않는다**(공개 저장소). 키·가격·사업자 정보는 콘솔과 KoDeploy 환경 변수에만 둔다
- 표시
  - [사람]: 계정 주인이 콘솔에 로그인해 직접 한다. 계약·은행·세금·키 발급은 대신할 수 없다
  - [Claude]: Claude Code가 저장소에서 할 수 있다
- 확인 날짜 2026-11-23. 콘솔 메뉴 이름은 자주 바뀐다. 이름이 다르면 비슷한 메뉴를 찾는다

## 0. 한눈에

| 순서 | 할 일 | 누가 | 걸리는 시간 |
|---|---|---|---|
| 1 | 사업자등록, 통신판매업 신고, 세무사 상담 | 사람 | 며칠~몇 주 |
| 2 | 애플 유료 앱 계약·은행·세금, 구글 결제 프로필 | 사람 | 계약 승인에 며칠 |
| 3 | 수수료 15% 신청(애플 소규모 사업자, 구글 계정 그룹) | 사람 | 몇 분 |
| 4 | 구글 서버용 서비스 계정 만들고 Play Console에 초대 | 사람 | 권한 반영에 하루 이상 걸릴 수 있어 **일찍** |
| 5 | 앱 PR #45 머지(결제는 플래그로 꺼진 채) → Play 비공개 테스트에 올라감 | Claude | 구글 상품을 만들려면 결제 라이브러리가 든 빌드가 먼저 있어야 함 |
| 6 | 상품 4개씩 만들기(구독 월·연, 선반 1칸·3칸) | 사람 | |
| 7 | 서버 알림 주소, 키 발급 | 사람 | |
| 8 | 서버 PR 머지 → KoDeploy 환경 변수 → 재배포 → DB 상품 줄 | 사람(KoDeploy) + Claude | |
| 9 | 샌드박스 시험 | 사람 + Claude | 6장 |
| 10 | 켜는 날: 심사 제출, 첫 주 점검 | 사람 + Claude | 9장 |
| 0 | KoDeploy 확인: 서버가 잠드는지, 한 대인지, 백업, Cloudflare | 사람 | 8장. 결과에 따라 다른 일이 바뀌니 먼저 |

- 정환이 Claude Code에 넘길 값: 7장 표
- 양쪽에 같은 이름을 쓴다: 상품 ID, 요금제 ID

## 0-1. 사이트별로 등록할 것

| 사이트 | 결제 때문에 등록할 것 | 장 |
|---|---|---|
| 애플 개발자 사이트 `developer.apple.com/account` | 새 약관이 뜨면 동의(안 하면 App Store Connect가 막힘). 앱 ID `app.covebook`에 In-App Purchase가 켜져 있는지 확인(기본으로 켜져 있음). **그 밖에는 없음** | 2-8 |
| App Store Connect `appstoreconnect.apple.com` | 유료 앱 계약·은행·세금, 구독 그룹과 상품 4개, 서버 알림 주소, 인앱결제 키, 샌드박스 테스터, 앱 개인정보, 심사 메모 | 2-1~2-8 |
| 애플 소규모 사업자 프로그램 페이지 | 수수료 15% 신청 | 2-2 |
| Play Console `play.google.com/console` | 결제 프로필, 계정 그룹(15%), 상품, 서비스 계정 초대, 실시간 알림 주제 이름, 라이선스 테스터, 데이터 보안 | 3-1~3-7 |
| Google Cloud 콘솔 `console.cloud.google.com` | API 2개 사용 설정, 서버용 서비스 계정과 JSON 키, Pub/Sub 주제·푸시 구독 | 3-5, 3-6 |
| KoDeploy | 환경 변수, 재배포, 서버 상태 확인 | 4, 7, 8 |

- 휴대폰 푸시 알림 등록은 결제에 **꼭 필요하지는 않다**. 결제 실패·환불을 앱 밖으로 알리려면 13장대로 켠다(2026-12-25)
  - 연 구독 갱신 전 알림은 앱이 기기 안에 예약하는 로컬 알림이라 등록이 필요 없다(`flutter_local_notifications`). 대략적 예약(`inexactAllowWhileIdle`)이라 Play에 신고할 정확한 알람 권한도 없다
- 이 문서의 "서버 알림·실시간 알림"은 **스토어가 우리 서버로 보내는 웹훅**이다. 휴대폰 푸시와 다르다(2-5, 3-6)

## 0-2. 먼저 정할 것

- [x] 추가 선반 범위: 연도 책장마다, 책장 6칸 중 3칸 무료, 1칸·3칸 묶음 (2026-11-19 정환, ADR-0002 D1)
- [x] 로그인 필수, 오프라인 계정 없음 (2026-11-19 정환, ADR-0002 D9)
- [x] 상품 종류: 구독 월·연은 자동 갱신 구독, 선반 1칸·3칸은 소모성 (2026-11-23 정환)
- [ ] 구독이 여는 것: 유료 벽지·선반 색 목록 (정환)
- [x] 정책 이슈: 샌드박스 #31, 월↔연 #33, 유예 #34 등 (2026-11-26 범수, ADR-0002 3장 끝 표). 아래 설정값에 반영
- [ ] 앱 시작 로그인, 기존 기기 계정 사용자 옮기기 (정환)
- [x] 책장 5칸 → 6칸 (main d161e16)
- [ ] 청약철회 제한을 적용할지, 적용하면 구매 화면(T1·T2) 문구 (약관 초안의 확인 필요 항목)
- [ ] 문의 처리 기한(약관 초안은 3영업일)
- [ ] 개인정보 국외 이전 해당 여부 (처리방침 초안의 확인 필요 항목)

## 1. 사업·세무·약관 [사람]

- 사업자등록
  - 개인사업자로 시작할 수 있다. 일반과세·간이과세 중 무엇으로 할지는 세무사에게 묻는다
  - 업종코드도 세무사와 정한다
- 통신판매업 신고
  - 스토어 결제에서 개발사가 신고 대상인지 자료가 엇갈린다. 우리는 대상으로 보고 준비한다(ADR-0003)
  - 구매안전서비스 이용확인증이 필요한지, 간이과세자 면제가 되는지 확인한다
- 세무사에게 물을 것 12개: `docs/reports/2026-11-19-iap-pitfalls.md` 7-4장
  - 특히 한국 소비자 결제의 부가세, 스토어 수수료 증빙, 연 구독 매출 시기
- 앱에 보일 사업자 정보(상호, 대표자, 주소, 전화, 전자우편, 사업자등록번호, 통신판매업 신고번호, 호스팅서비스 제공자의 상호)
  - 호스팅서비스 제공자: 서버를 올린 곳(지금은 KoDeploy)을 운영하는 회사의 상호. 그 회사에 확인해 넣는다
  - 법으로 앱에 보여야 한다(ADR-0003 L14, 결제 10 화면)
  - 저장소에 적지 않고 KoDeploy의 `IAP_SELLER_JSON`에 넣는다(7장)
- 약관과 처리방침: 결제를 켜기 30일 전
  - [ ] 약관 유료 조항 확정 (`docs/legal/terms-draft-2026-11-18.md`의 "유료 서비스 조항")
  - [ ] 바뀐 약관을 앱에 공지. 회원에게 불리할 수 있는 변경이라 시행 30일 전 (약관 제3조)
  - [ ] 처리방침 결제 부분 확정 (`docs/legal/privacy-draft-2026-11-16.md`의 "결제 부분"). 웹 전문 반영은 결제를 켜는 날
  - [ ] 통신판매업 신고, 사업자 정보 확정 (앱에 보일 값은 서버 환경 변수로)

## 2. 애플 (App Store Connect)

- 계정 역할
  - **Account Holder**만 할 수 있는 것: 계약 동의, 소규모 사업자 프로그램 신청
  - Admin 이상: 인앱결제 키 발급
- 번들 ID: `app.covebook`. Team ID와 앱은 `docs/release/ios-release.md`에 있다

### 2-1. 계약·은행·세금 [사람]

- App Store Connect → 비즈니스(Business) → **유료 앱 계약(Paid Apps Agreement)** 동의
  - 계약이 "활성"이 아니면 샌드박스에서도 상품이 안 불러와진다. 가장 먼저 한다
- 은행 계좌: 원화 계좌 가능. 은행의 SWIFT 코드가 필요하다
- 세금 양식: 미국 세금 양식(개인은 W-8BEN, 사업자는 W-8BEN-E)
- 한국 사업자등록번호 입력
  - 검증되면 애플 수수료 전자세금계산서가 매달 나온다
  - 세금 정보가 없으면 지급이 늦어진다

### 2-2. 수수료 15% [사람]

- [App Store Small Business Program](https://developer.apple.com/app-store/small-business-program/) 신청
  - Account Holder가 신청한다
  - 수수료 대상이 연 100만 달러 이하이면 30% 대신 15%
  - 신청하지 않으면 구독 첫해와 선반 구매가 30%다

### 2-3. 판매 나라 [사람]

- 한국 먼저 간다. 앱의 판매 나라(Pricing and Availability)를 정한다
- EU에 팔려면 디지털서비스법 **판매자(trader) 신고**가 필요하다. 신고하면 주소·전화가 EU 스토어에 공개된다
  - 신고 전까지는 판매 나라에서 EU를 뺀다

### 2-4. 상품 만들기 [사람]

- 상품 ID 제안. **한 번 만들면 바꿀 수 없고, 지운 ID는 다시 못 쓴다**. 구글과 같은 ID를 쓴다
- 상품 종류(구독 월·연 = 자동 갱신 구독, 선반 1칸·3칸 = 소모성)는 2026-11-23 정환 확인

| 상품 | 종류 | 상품 ID(제안) |
|---|---|---|
| plus 월간 | 자동 갱신 구독 | `app.covebook.plus.monthly` |
| plus 연간 | 자동 갱신 구독 | `app.covebook.plus.yearly` |
| 추가 선반 1칸 | 소모성(Consumable) | `app.covebook.shelf.1` |
| 추가 선반 3칸 묶음 | 소모성(Consumable) | `app.covebook.shelf.3` |

- 구독
  - 구독(Subscriptions) → 구독 그룹 하나(예: plus) → 그 안에 월간·연간
    - 월간과 연간은 **같은 등급(level)**으로 둔다. 기간이 다른 같은 등급끼리 바꾸면 다음 갱신일부터 바뀌어, 구글 설정과 같아진다(#33). 그룹과 등급은 나중에 바꾸기 어렵다
  - 결제 실패 유예(Billing Grace Period): 켠다. **28일**, 대상은 모든 구독자(#34). 서버는 유예를 이미 처리한다(`grace_until`)
  - 가족 공유(Family Sharing): **켜지 않는다**. 켜면 다시 끌 수 없다. 가족 구성원의 구매에는 계정 연결 값이 없어 누구 것인지 가리기 어렵다
  - 무료 체험·할인 제안: 만들지 않는다(ADR-0002 D14)
- 선반: 앱 내 구입(In-App Purchases) → 소모성 2개
- 상품마다 넣을 것
  - 표시 이름과 설명(한국어)
  - 가격: 한국 가격을 정하면 다른 나라는 애플이 자동으로 맞춘다. 가격은 저장소에 적지 않는다
  - 심사용 스크린샷: 결제 화면 그림. `docs/screenshots/2026-11-19-iap/`의 5·6번을 쓸 수 있다
  - 심사 메모: 결제 화면 가는 길
- 첫 인앱 상품은 **앱 새 버전과 함께 심사에 제출**한다. 상품만 따로 낼 수 없다

### 2-5. 서버 알림 [사람]

- 앱 정보(App Information) → App Store Server Notifications
  - 운영(Production) 주소: `https://covebook.kodeploy.com/iap/notifications/apple`
  - 샌드박스(Sandbox) 주소: 같은 주소
  - 버전: **Version 2**
- 저장한 다음 "테스트 알림 보내기"는 서버를 켠 뒤(8장) 한다

### 2-6. 키 [사람]

- 사용자 및 액세스(Users and Access) → 통합(Integrations) → **인앱 구입(In-App Purchase)** 키 → 만들기
- 받는 것 세 개 → 7장 표
  - `.p8` 파일: **한 번만 내려받을 수 있다**. 잃어버리면 새로 만든다
  - 키 ID
  - 발급자(Issuer) ID
- 로그인 키(Sign in with Apple), 앱 업로드 키(App Store Connect API)와 다른 키다. 섞지 않는다
- 앱 전용 공유 암호(App-Specific Shared Secret)는 필요 없다. 옛 영수증 검증 방식용이다
- 출시 전에는 서버 로그에 애플 알림 이력 조회가 HTTP 401로 남는다(2026-11-29 확인)
  - 앱이 App Store에 한 번도 출시되지 않으면 운영 API가 401을 준다. 같은 키로 샌드박스는 된다. 애플 개발자 포럼 사례 기준이고 공식 문서에는 없다
  - 키를 다시 만들 일이 아니다. 키가 맞는지는 샌드박스 이력이 되는지로 본다(PR #61 머지 뒤 로그 `production answered 401`이 나오면 맞음, `샌드박스도 실패`면 키·번들 ID 확인)

### 2-7. 샌드박스 테스터 [사람]

- 사용자 및 액세스 → 샌드박스(Sandbox) → 테스트 계정 만들기
  - 실제 Apple ID로 쓰지 않은 이메일을 쓴다
- 아이폰: 설정 → App Store → 샌드박스 계정에 로그인
- 샌드박스는 갱신이 빠르다(연 구독이 1시간마다). 6장 참고

### 2-8. 앱 정보와 심사 [사람 + Claude]

- 앱 개인정보(App Privacy): "구매 항목 › 구매 내역" 추가 [사람]
- 이용약관 링크 (심사 지침 3.1.2: 구독 앱은 앱 안과 스토어 설명 둘 다에 약관·처리방침 링크가 있어야 함)
  - 앱 안: 요금제 화면(결제 6)에 둘 다 있음
  - 스토어 설명 [사람]: 처리방침 `https://covebook.kodeploy.com/privacy`, 이용약관 `https://covebook.kodeploy.com/terms`를 앱 설명에 적는다. App Store Connect의 사용권 계약(EULA) 칸에 약관 주소를 넣어도 된다
  - `/terms`는 서버가 그린다(`server/internal/server/terms.go`, 2026-11-26). 유료 조는 `IAP_ENABLED`가 켜진 서버에서만 보인다. 재배포 뒤 결제를 켠 서버에서 제7조 (유료 서비스)가 보이는지 확인 [Claude]
- 심사 메모 [사람]: 로그인이 필수다(D9). 앱에 '로그인 없이 들어가기'는 없다
  - 심사자는 "Apple로 계속하기"로 자기 Apple ID로 들어온다. 심사용 계정을 따로 만들지 않는다(2026-11-30)
  - 메모에 적을 것: 로그인이 필요한 이유(기록·구매 동기화), Apple 로그인으로 들어오는 방법, 구독 화면·선반 구매·구매 복원까지 가는 길
  - 로그인 강제는 반려 사례가 있다(ADR-0002 부록 A). 심사 메모에 "기록 동기화 때문에 계정이 필요하다"는 이유를 적는다
- 결제 반려 사유 점검 (2026-12-10, 애플 심사 지침·개발자 포럼 조사)

  | 위험 | 지침 | 우리 상태 | 할 일 |
  |---|---|---|---|
  | 선반을 소모성으로 등록 | 3.1.1 | 결정됨(ADR-0002 D1). 서버 계정 기록으로 복원 | 심사 메모에 "연도 책장마다 같은 상품을 여러 번 산다, 계정 로그인으로 되찾는다"를 적는다. 상품 설명에 "선택한 해의 책장에만 열린다"를 넣는다. 반려되면 D1의 대안 A |
  | 심사 중 결제가 안 됨 | 2.1(b) | 운영 서버가 샌드박스 거래를 받는다(`IAP_ALLOW_SANDBOX=1`, TestFlight 결제로 확인) | 첫 구독·첫 소모성 상품을 앱 버전과 함께 제출. 상품마다 심사용 스크린샷, 상태 "Ready to Submit", 유료 앱 계약 유효 |
  | 구매 전 로그인 강제 | 5.1.1(v) | 앱 시작 때 로그인 필수(D9, 비로그인 모드 없음). 로그아웃 상태로는 결제 화면에 오지 못한다 | 심사 메모에 계정이 필요한 이유(기록 동기화, 구매를 계정의 책장에 반영)와 Apple로 계속하기로 들어오는 법 |
  | 심사용 계정 칸 | 2.1 | App Store Connect "로그인 필요"가 체크돼 있는데 사용자 이름·암호가 비어 있음(소셜 로그인뿐이라 넣을 값이 없음) | 했음(2026-12-10): 체크를 풀고 메모에 Apple로 계속하기 로그인, 선반이 소모품인 이유와 계정 복원, 구매 복원 위치를 더함. 지원 URL·저작권 칸은 비어 있음 [사람] |
  | 제3자 로그인만 있음 | 4.8 | Apple 로그인 버튼 있음(카카오·Apple·Google) | 서버에 Apple 로그인 설정이 켜져 있어 버튼이 보이는지 심사 빌드에서 확인 |
  | 결제 화면 정보 | 3.1.2(c) | 이름·기간·가격(가장 크게)·조건·약관·처리방침 있음. 구매 복원은 2026-12-10 요금제 화면에 추가 | 스토어 설명에 약관 주소, 처리방침 칸 채움 [사람] |
  | 계정 삭제 | 5.1.1(v) | 앱 안 탈퇴, 구독 중이면 구독은 따로 해지해야 한다는 안내(T12), Apple 로그인 토큰 철회 있음 | 없음 |
  | 메타데이터 | 2.3.2 | | 앱 설명에 "벽지·선반 색, 추가 선반은 인앱결제" 한 줄. 이름·부제에 가격 문구 넣지 않음 [사람] |
  | 결제 대기(Ask to Buy) | 2.1 | 대기 중에는 지급하지 않고, 승인되면 구매 스트림으로 받아 지급(키트) | 없음 |

- 제출할 때 지킬 것(2026-12-10 App Store Connect에서 확인)
  - 1.0 버전에 아직 빌드가 없다. 심사용 빌드는 **결제를 켠 빌드(`IAP=true`)**를 고른다. 결제가 꺼진 빌드를 내면 심사관이 구독·선반을 찾지 못해 반려된다(지침 2.1)
  - 첫 구독 그룹은 새 앱 버전과 함께 내야 한다. 빌드를 고르면 버전 페이지에 "앱 내 구입 및 구독" 칸이 생기니, 구독 2개(Plus 월간·연간)와 선반 상품 2개를 거기서 붙인다. 넷 다 "제출 준비 중"
  - 지원 URL(서비스 첫 페이지, 자주 묻는 질문과 문의 메일 있음)과 저작권(`2026 책장한켠 (Covebook)`, 사이트 바닥글과 같음) 채움, "로그인 필요" 해제와 심사 메모 보강은 저장만 했다. "심사에 추가"는 누르지 않았다 [사람]
  - 구글 프로덕션도 결제를 켠 빌드여야 한다. 워크플로는 결제 켠 빌드를 internal에서만 올리게 막아 두었다(2026-12-10). 출시 때는 앱의 `IAP` 기본값을 켜는 커밋으로 main 빌드 전체를 결제 켠 빌드로 바꾸거나, internal의 결제 켠 빌드를 프로덕션으로 승격한다
- 애플 개발자 사이트 [사람]
  - Certificates, Identifiers & Profiles → Identifiers → `app.covebook` → In-App Purchase가 켜져 있는지 본다. 기본으로 켜져 있어 프로파일을 새로 받을 필요는 보통 없다
  - 첫 TestFlight 빌드에서 상품이 불러와지는지 보고 최종 확인
  - Push Notifications는 켜지 않아도 된다(0-1)

## 3. 구글 (Play Console + Google Cloud)

- 패키지 이름: `app.covebook`. Play Console의 앱과 지금 배포용 서비스 계정은 `docs/release/android-release.md`에 있다

### 3-1. 결제 프로필 [사람]

- Play Console → 설정 → **결제 프로필(Payments profile)**: 판매자 정보, 은행 계좌, 세금 정보
- 한국 사업자등록번호 입력
  - 넣지 않으면 수수료에 부가세 10%가 따로 붙는다는 보고가 있다(커뮤니티)

### 3-2. 수수료 15% [사람]

- Play Console → 설정 → 계정 그룹 만들기 → [15% 수수료 등급](https://support.google.com/googleplay/android-developer/answer/10632485) 신청
  - 결제 프로필이 먼저 있어야 한다
  - 7월 1일 뒤에 신청하면 신청한 날부터 15%다
- 자동 갱신 구독은 처음부터 15%다

### 3-3. 빌드 먼저 [Claude]

- 구글은 결제 라이브러리가 든 빌드가 테스트 트랙에 있어야 상품을 만들 수 있다
  - 지금 main 빌드에는 결제 라이브러리가 없다. 앱 PR #45에 있다
- 순서
  1. PR #45를 main에 머지한다. 결제 화면은 `--dart-define=IAP=true`가 없으면 꺼져 있어 사용자에게 보이지 않는다
  2. main push로 Play 비공개 테스트(alpha)에 자동으로 올라간다(`.github/workflows/android-flutter-play.yml`). 결과를 확인한다
  3. 그 뒤 3-4를 한다

### 3-4. 상품 만들기 [사람]

- 상품 ID는 애플과 같게(2-4 표)
- 구독: 수익 창출(Monetize with Play) → 제품 → 구독
  - 구독 상품 **하나**(`app.covebook.plus`)에 기본 요금제(base plan) 둘
    - 월간: 요금제 ID `monthly`, 자동 갱신, 1개월
    - 연간: 요금제 ID `yearly`, 자동 갱신, 1년
  - 요금제 ID는 서버 `iap_plans` 테이블에 그대로 넣는다(4장)
  - 유예 기간 **30일**, 계정 보류 **30일**(둘을 합쳐 60일). 일시중지(pause)는 끈다(#34)
  - 요금제 변경 청구: 앱에 변경 화면이 없어 앱이 고르는 교체 방식은 없다. 콘솔에 기본값 설정이 보이면 **다음 결제일에 청구**로 둔다(#33)
  - 제안(무료 체험, 할인): 만들지 않는다
- 선반: 수익 창출 → 제품 → **일회성 상품**
  - `app.covebook.shelf.1`, `app.covebook.shelf.3`
  - 여러 번 사는 상품이다. 서버가 구매 뒤 소비(consume)한다(`iap_products.consume`)
  - **수량 구매(multi-quantity)는 켜지 않는다**(기본 꺼짐). 서버는 1개 값만 칸으로 바꾸므로 2개 이상 산 구매는 받지 않고 소비하지 않는다(구글이 3일 뒤 환불)
- 가격은 저장소에 적지 않는다

### 3-5. 서버용 서비스 계정 [사람]

- **배포용(`covebook-play-deploy`)과 따로 만든다**. 배포용은 테스트 출시 권한만 있고 서버용은 주문 권한만 갖게 나눈다
- Google Cloud 콘솔
  1. 프로젝트에서 **Google Play Android Developer API** 사용 설정
  2. IAM → 서비스 계정 만들기(예: `covebook-iap-server`)
  3. 키 → JSON 키 만들기 → 내려받음 → 7장 표
- Play Console → 사용자 및 권한 → 위 서비스 계정 이메일 초대
  - 앱 `app.covebook`에만
  - 권한: **재무 데이터 보기**, **주문 및 구독 관리**
    - 재무 데이터 보기: 구매 내역 금액(`orders.get`). 빠지면 구글 거래의 금액이 비고 서버 로그에 `google order price unavailable`이 남음
    - 주문 및 구독 관리: 구매 확인·소비, 환불(`orders.refund`)
- 권한이 서버에 반영되는 데 하루 이상 걸릴 수 있다. 그동안 서버는 권한 오류를 낸다. **가장 먼저 만들어 둔다**

### 3-6. 실시간 알림(RTDN) [사람]

- Google Cloud 콘솔
  1. **Cloud Pub/Sub API** 사용 설정
  2. Pub/Sub → 주제 만들기(예: `play-rtdn`)
  3. 그 주제 → 권한 → 주 구성원 추가: `google-play-developer-notifications@system.gserviceaccount.com`, 역할 **Pub/Sub 게시자**
     - 구글 Play가 이 계정으로 알림을 넣는다([공식](https://developer.android.com/google/play/billing/getting-ready))
  4. 그 주제에 구독 만들기
     - 전송 유형: **푸시**
     - 엔드포인트: `https://covebook.kodeploy.com/iap/notifications/google`
     - **인증 사용**: 서비스 계정 하나를 고른다(3-5의 계정이어도 됨). 이 이메일이 `IAP_GOOGLE_PUSH_EMAIL`
     - 대상(audience): 엔드포인트 주소를 그대로 적는다. 이 값이 `IAP_GOOGLE_PUSH_AUDIENCE`
     - 오래된 프로젝트는 Pub/Sub 서비스 에이전트에 "서비스 계정 토큰 생성자" 역할이 필요할 수 있다. 저장할 때 화면이 알려 준다
- 위 1~4는 명령으로도 된다. 정환이 `gcloud auth login`으로 로그인하면 Claude Code가 돌릴 수 있다 [Claude]
  - 3-5의 서비스 계정 만들기도 함께 한다. **JSON 키 만들기는 빼 두었다.** 키 파일이 Claude 작업 폴더에 남지 않게 정환이 콘솔에서 만들어 KoDeploy에 바로 넣는다
  - Play Console 초대(3-5)와 아래 Play Console 칸은 명령으로 못 한다

```sh
PROJECT=<프로젝트 ID>           # Google Cloud 프로젝트 ID
URL=https://covebook.kodeploy.com/iap/notifications/google
SA=covebook-iap-server@$PROJECT.iam.gserviceaccount.com
gcloud config set project "$PROJECT"
gcloud services enable pubsub.googleapis.com androidpublisher.googleapis.com
gcloud iam service-accounts create covebook-iap-server --display-name="covebook IAP server"
gcloud pubsub topics create play-rtdn
gcloud pubsub topics add-iam-policy-binding play-rtdn \
  --member=serviceAccount:google-play-developer-notifications@system.gserviceaccount.com \
  --role=roles/pubsub.publisher
gcloud pubsub subscriptions create play-rtdn-push --topic=play-rtdn \
  --push-endpoint="$URL" --push-auth-service-account="$SA" --push-auth-token-audience="$URL" \
  --ack-deadline=30 --min-retry-delay=10s --max-retry-delay=600s --expiration-period=never
# 확인: 구독의 엔드포인트·인증 값
gcloud pubsub subscriptions describe play-rtdn-push --format='value(pushConfig)'
```

- 뒤 네 옵션(이슈 #12)
  - `--expiration-period=never`: 기본값이면 31일 동안 활동이 없을 때 구독이 지워지고 구글 알림이 조용히 끊긴다. 출시 전이나 결제가 드문 동안 그럴 수 있다
  - `--min-retry-delay`·`--max-retry-delay`: 기본은 실패하면 바로 다시 보낸다. 서버가 잠깐 500을 내면 같은 메시지가 몰리니 10초에서 10분까지 늘려 가며 보내게 한다
  - `--ack-deadline=30`: 푸시는 응답할 때까지 기다리는 시간. 서버는 저장만 하고 바로 답하지만, DB가 느린 순간에 재전송이 겹치지 않게 기본 10초보다 여유를 둔다
  - 메시지 보관은 기본 7일이다. 서버의 결제 의도 보관(8일)은 이보다 길게 잡았다(ADR-0002 D7 개정)
- 이미 만든 구독은 `gcloud pubsub subscriptions update play-rtdn-push`에 같은 옵션을 붙여 바꾼다

  - 이렇게 하면 `IAP_GOOGLE_PUSH_AUDIENCE`는 `$URL`, `IAP_GOOGLE_PUSH_EMAIL`은 `$SA`다
- Play Console → 수익 창출 설정 → **실시간 개발자 알림**
  - 주제 이름: `projects/<프로젝트 ID>/topics/play-rtdn`
  - 알림 종류를 고르는 칸이 있으면 구독, 일회성 상품, 무효 구매를 모두 고른다
  - "테스트 알림 보내기"는 서버를 켠 뒤(8장). 서버 로그에서 받은 것을 확인한다
- 서버는 두 값(`AUDIENCE`, `EMAIL`)이 없으면 구글 알림 주소를 열지 않는다

### 3-7. 테스터와 앱 정보 [사람]

- Play Console → 설정 → **라이선스 테스트**: 시험할 구글 계정 이메일
  - 그 계정을 비공개 테스트 트랙 테스터에도 넣고 Play 스토어에서 설치해야 한다
- 앱 콘텐츠 → 데이터 보안: "금융 정보 › 구매 기록" 추가

### 3-8. 구글 반려 사유 점검 (2026-12-10, Play Console 읽기와 공식 도움말 조사)

| 위험 | 정책 | 우리 상태(2026-12-10 콘솔에서 읽음) | 할 일 |
|---|---|---|---|
| 심사관이 로그인 못 함 | 로그인 세부정보(옛 이름 "앱 액세스") | **"제한된 부분 없음(아니요)"으로 신고돼 있음.** 앱은 로그인 필수(D9)이고 구독을 판다. 콘솔 문구: "Google은 앱 검토를 위해 새 계정을 만들거나, 개인 계정으로 구매하거나, 무료 체험판을 쓸 수 없다" | "예"로 바꾸고 심사용 계정과 영어 안내를 넣는다 [사람]. 소셜 로그인만 있어 넣을 값이 없으므로 아래 "심사용 계정" 중 하나를 고른다 |
| 포그라운드 서비스 선언 기한 지남 | 포그라운드 서비스 권한(Android 14+) | **"주의 필요", 기한(2024-01-31) 지남.** `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `audio_service`의 `mediaPlayback`(ASMR 소리). 콘솔: "앱 업데이트를 계속 출시하려면" 선언하거나 권한을 빼야 함 | 선언 작성: 쓰임새(독서 타이머 중 ASMR·백색소음을 화면을 꺼도 이어 재생), 사용자가 직접 켜는 기능, 시연 영상 링크 [사람] |
| 데이터 보안 불일치 | 데이터 보안 | 수집 "예", 전송 암호화 "예", 계정 생성 OAuth, 계정 삭제 URL `/delete-account`, 금융 정보 "구매 내역" 신고됨 | 맞음. 결제 기록 보관(5년)은 처리방침·삭제 안내에 있음 |
| 계정 삭제 | 계정 삭제 요건 | 앱 안 회원탈퇴 + 웹 `/delete-account`(로그인 없이 열림, 남는 결제 기록과 기간, "구독 먼저 해지" 안내) | 맞음 |
| 결제 라이브러리 버전 | PBL 지원 중단 일정 | `in_app_purchase_android` 0.5.5 → `billing:9.1.0`. PBL 7은 연장까지 2026-11-01에 끝남 | 맞음. 플러그인을 올릴 때 PBL 판을 다시 본다 |
| 대상 API | 대상 API 요건 | targetSdk 36(2026-08-31부터 36 이상 필요) | 맞음 |
| 개인 계정 테스트 조건 | 신규 개인 계정 12명·14일 | 대시보드의 세 조건(비공개 테스트 게시, 12명 참여, 14일) 모두 체크, "프로덕션 신청" 가능 | 신청서에 시험에서 찾아 고친 것(결제 대기, 확인 경쟁, 문구)을 구체적으로 적는다 [사람] |
| 구독 투명성 | 구독 정책 | 요금제 화면이 스토어 가격 문자열 그대로, 월 환산·할인율 계산 안 함, 갱신·해지 안내가 버튼 위 본문 크기, 구독 관리로 가는 길 있음 | 맞음. 무료 체험이 없으니 "무료" 문구 없음(유료 전환 동의 화면 T6은 체험 도입 때만) |
| 외부 결제 유도 | 결제 정책 | 앱 코드에서 "웹에서 결제" 같은 문구 없음. 대체 결제(한국 User Choice Billing) 안 씀 | 맞음 |
| 스토어 그래픽의 책 표지 | 지식재산권·메타데이터 | 확인 안 함 | 스토어 사진에 실제 서점 표지가 보이면 직접 만든 예시로 바꿀지 정환 님과 정한다 [사람] |

- 심사용 계정 고르기(구글은 소셜 로그인만으로 면제된다는 문구가 없음)
  - A. 심사 전용 구글 계정을 새로 만들고 2단계 인증을 끈 채, 그 계정으로 "Google로 계속하기"를 하라고 적는다. 코드 변경 없음. 새 기기 로그인에서 구글이 추가 확인을 요구하면 막힐 수 있다
  - B. 서버가 인정하는 심사용 로그인(이메일+암호)을 숨은 경로로 둔다. 가장 확실하지만 로그인 코드와 서버를 바꾼다(로그인 필수 원칙은 그대로)
  - 어느 쪽이든 그 계정을 라이선스 테스터에 넣으면 심사관이 구독·선반 결제창을 실제 돈 없이 끝까지 볼 수 있다
- 붙여 넣을 글(2026-12-10 준비, 계정 값은 넣지 않음)
  - 포그라운드 서비스 선언: **저장함(2026-12-11)**. 작업 "미디어 재생" 체크 + 동영상 링크(시연 영상 50초: 타이머에서 빗소리 → 홈 → 알림창 재생 컨트롤, YouTube 일부 공개). 칸은 동영상 링크 하나뿐이고 설명 글 칸은 없었다. 앱 콘텐츠 "주의 필요" 목록이 비었다. 게시 개요의 "검토를 위해 전송"은 누르지 않았다(로그인 세부정보를 고친 뒤 함께) [사람]
    > Covebook is a reading log app. While the reading timer runs, the user can pick an ambient sound (rain, fireplace) to listen to while reading. Playback starts only when the user turns it on in the timer screen. It keeps playing when the user locks the screen or switches apps, and the user controls it from the media notification (pause, stop). It stops when the user pauses or ends the timer. The foreground service runs only while this user-started audio is playing.
  - 로그인 세부정보: "예" → 사용자 이름·암호 칸에 심사용 계정, 기타 안내에 아래 글 [사람]
    > Login is required to use the app (social login only). On the first screen tap "Google로 계속하기" (Continue with Google) and sign in with the Google account above; 2-step verification is turned off for this account. Subscription: tap the profile icon (top right) > 내 정보 > 구독 관리 > 요금제 보기 to see the monthly and yearly plans. Extra shelves (consumable): on the 책장 (Shelf) tab, scroll down to the shelf with a lock icon and tap it to buy 1 or 3 more shelves for that year's bookshelf. Purchases are recorded on the account and restored by logging in again. This account is a license tester, so purchases are test purchases and are not charged.
- 출처: [로그인 세부정보](https://support.google.com/googleplay/android-developer/answer/15748846), [계정 삭제](https://support.google.com/googleplay/android-developer/answer/13327111), [데이터 보안](https://support.google.com/googleplay/android-developer/answer/10787469), [구독](https://support.google.com/googleplay/android-developer/answer/9900533), [결제](https://support.google.com/googleplay/android-developer/answer/9858738), [개인 계정 테스트](https://support.google.com/googleplay/android-developer/answer/14151465), [PBL 일정](https://developer.android.com/google/play/billing/deprecation-faq), [대상 API](https://developer.android.com/google/play/requirements/target-sdk)

## 4. 서버 [Claude + 사람]

- PR 머지: 끝남(2026-11-27)
  - 서버 스택(#44·#46·#47·#48·#53·#55)을 위에서부터 접어 #43으로 main에 한 번 넣음(`3e0d80c`), 앱은 #54·#56을 접어 #45로(`ab3f27b`)
  - 결제 테이블은 결제 키트가 따로 만든다(iapkit 저장소 `migrations/001~004`, 이력 `iapkit_schema_history`). 운영에 들어갔던 옛 V21 테이블은 기동 때 지워졌다(줄이 있었다면 서버가 기동을 거부한다. 떴으니 비어 있었다)
  - 자동 배포(`kodeploy-server.yml`) 성공, `/healthz`의 `iap`는 false(아직 꺼짐)
- KoDeploy 환경 변수 [사람]: 7장 표의 값을 넣는다
- KoDeploy 재배포 [사람]: 코드는 main push로 자동 배포되지만, 환경 변수를 바꾼 뒤에는 KoDeploy에서 다시 띄워야 반영된다
- 확인 [Claude]: `/healthz`의 `iap`가 true
- [ ] 보관 기간이 지난 결제 기록 삭제 작업 (아직 없음. 처리방침 초안의 5년·3년). 탈퇴한 계정의 결제 고지도 `user_id`가 NULL인 채 남는다(#47)
- [ ] `GET /admin/iap/stats`로 숫자가 나오는지
- [ ] 선반 숫자(키트 이름): `overCap`(3칸을 넘은 거래), `overCapRefunded`(구글 자동 환불 요청), `overCapApple`(애플, 사용자 환불 요청 안내), `noTarget`(연도를 모르거나 주인이 없어 주지 않은 거래), `noPlan`(요금제 주기를 모르는 구독). 0이 아니면 거래를 확인
- [ ] 확인·샌드박스 숫자: `oldestUnconfirmedSeconds`(확인 못 한 구글 구매 중 가장 오래된 것, 86400을 넘으면 거래를 확인. 3일이면 구글이 환불), `sandboxPurchases30Days`(최근 30일 샌드박스 거래, 갑자기 늘면 확인)
- DB 상품 줄: 서버가 켤 때 없는 줄만 스스로 넣는다(`server/internal/server/iap.go`의 `covebookIAPProducts`·`covebookIAPPlans`). 손으로 넣지 않는다. 아래 SQL은 그 목록과 같은 내용이다(참고용). 상품을 바꾸면 그 목록을 PR로 고친다

```sql
-- 상품이 주는 것. 가격은 넣지 않는다
INSERT INTO iap_products(route, product_id, kind, entitlement, units, consume) VALUES
  ('apple',  'app.covebook.plus.monthly', 'subscription', 'plus', NULL, false),
  ('apple',  'app.covebook.plus.yearly',  'subscription', 'plus', NULL, false),
  ('apple',  'app.covebook.shelf.1', 'product', NULL, 1, true),
  ('apple',  'app.covebook.shelf.3', 'product', NULL, 3, true),
  ('google', 'app.covebook.plus',    'subscription', 'plus', NULL, false),
  ('google', 'app.covebook.shelf.1', 'product', NULL, 1, true),
  ('google', 'app.covebook.shelf.3', 'product', NULL, 3, true);
-- 구독 주기(#48). 애플은 상품 ID가 곧 요금제라 plan_id가 빈 값
INSERT INTO iap_plans(route, product_id, plan_id, period) VALUES
  ('apple',  'app.covebook.plus.monthly', '', 'month'),
  ('apple',  'app.covebook.plus.yearly',  '', 'year'),
  ('google', 'app.covebook.plus', 'monthly', 'month'),
  ('google', 'app.covebook.plus', 'yearly',  'year');
```

- 칸 이름은 머지된 키트 마이그레이션(iapkit 저장소 `migrations/001_iap.sql`, `003_plans.sql`) 기준이다. 선반 칸 수는 `units`
- 상품 ID를 제안과 다르게 만들었으면 실제 ID로 바꿔 넣는다
- `iap_plans` 줄이 없으면 서버가 주기를 몰라 연 구독 갱신 예정 고지와 앱의 갱신 전 알림이 나가지 않는다
- 웹 약관 `/terms`: 만듦(2-8). 재배포해야 열린다

## 5. 앱 [Claude]

- PR #45 머지는 3-3에서 이미 함
- 상품 ID는 앱에 적혀 있지 않다. 앱이 서버(`/iap/me`)에서 받으므로 4장 DB 줄만 맞으면 앱은 고칠 것이 없다
- 심사 제출 빌드와 TestFlight·Play 워크플로에는 켜는 날 `--dart-define=IAP=true`를 넣는다(9장)
- 2026-12-11부터 두 워크플로가 결제를 켠 채로 만든다(사업자 준비가 끝나 정식 출시를 준비). main push 빌드도 켜진다
  - 결제를 끈 빌드가 필요하면 손으로 돌리면서 끈다(`gh workflow run android-flutter-play.yml -f enable_iap=false`, iOS도 같다)
  - 안드로이드 main push 빌드는 비공개 테스트(alpha)에 올라간다. 라이선스 테스터가 아닌 사람이 사면 실제 결제가 된다
  - 그 전(2026-12-10~11)에는 main push 빌드가 늘 꺼져 있었고, 결제 켠 빌드는 `internal` 트랙에만 올릴 수 있게 막아 두었다
  - 안드로이드 `android-flutter-play.yml`: 있음(2026-11-28)
  - iOS `ios-testflight.yml`: PR #60에 있음(머지 뒤 쓸 수 있음)

## 6. 시험

- 먼저 볼 것
  - 애플: 상품이 불러와지는지(안 되면 유료 앱 계약, 상품 상태, 번들 ID를 의심)
  - 구글: 서비스 계정 권한 오류가 사라졌는지, 테스트 알림이 서버에 오는지
- 앱: `--dart-define=IAP=true` 빌드, 서버: `IAP_ALLOW_SANDBOX=1`
- 각 줄에서 화면과 서버 둘 다 확인. 서버는 `iap sweep:` 로그와 `/admin/iap/stats`

| 할 일 | 떠야 하는 화면 | 서버에서 볼 것 |
|---|---|---|
| 요금제 화면 열기 | 결제 6 (미리 고른 것 없음) | |
| 월간 고르고 구독 | 결제 7 → 결제 12 결제 완료 | 거래 줄, 구독 줄, `purchase_done` 고지 |
| (첫 구매 직후) 계정 연결 값 확인 | | 거래 줄의 `account_token`이 **비어 있지 않은지**. 애플은 UUID 모양이 아닌 값을 오류 없이 버린다. Flutter에서 비어 오는 사례가 보고됨(2026-11-26 조사). 같은 계정의 구독·선반 거래는 모두 같은 값이어야 한다(계정마다 하나, ADR-0002 D7 개정) |
| 결제 대기(구글 느린 카드) | 결제 17 | 대기 뒤 지급 |
| 구독 관리 | 결제 1 | |
| 스토어에서 해지 | 결제 2, 알림함에 해지 접수 | `auto_renew=false`, `cancel_scheduled` 고지 |
| 결제 실패(샌드박스 갱신 실패) | 결제 3, 앱 열 때 결제 13 창 | `grace_until`, `payment_failed` 고지 |
| 만료 | 앱 열 때 결제 14 창 | `state=inactive`, `expired` 고지 |
| 연간 구독 결제 직후 | 결제 12 뒤 알림 권한을 한 번 묻는다(거절해도 알림함에 남음) | `/iap/me`의 `subscription.period=year` |
| 연간 구독, 갱신 14일 전 | 기기 예약 알림(오전 10시), 알림함 갱신 예정 | `renewal_upcoming` 고지. 애플 샌드박스는 연 구독이 1시간마다 갱신돼 고지가 하루 최대 4줄 쌓일 수 있다 |
| 구독 환불 | 앱 열 때 결제 15 창 | `state=revoked`, `subscription_refunded` 고지 |
| 추가 선반 1칸 구매 | 결제 5 → 그 해 책장만 칸이 늘고 시트 닫힘 | 거래 줄의 `target`(연도), `confirmed_at`(구글 소비 시각), 결제 의도 줄(`iap_reservations`) |
| 2026년 1칸을 산 뒤 바로 2027년 책장에서 1칸 | 2027년 책장에 열림 | 두 거래의 `target`이 2026, 2027. 계정 연결 값은 둘이 같고, 연도는 결제 의도에서 찾는다(번호가 먼저, 없으면 결제 전 72시간 안의 의도가 한 연도로 모일 때) |
| 다른 해 책장 둘에서 같은 칸 수를 몇 분 사이에 사고, 한쪽은 결제 직후 앱을 강제 종료 | 앱을 다시 켜면 그 해 책장에 열림 | 앱이 내기 전 스토어 알림이 오면 연도가 갈려 처리하지 않고 기다림(소비도 안 함). 앱을 끝내 안 켜면 2일 뒤 환불, `noTarget` |
| 추가 선반 3칸 묶음 | 산 칸이 없는 해에만 보임, 결제 18 | 칸 수 3, 다른 해 책장은 그대로 |
| 지난해 책장으로 넘겨 보기 | 지난해 책장의 칸 수는 그 해에 산 만큼 | |
| 한 기기에서 선반 결제창을 띄운 채 다른 기기에서 같은 해 선반 구매 | 뒤 기기는 "이 책장의 선반 결제가 이미 진행 중이에요" | 예약 줄, 409 `iap_target_busy` |
| 결제창을 취소 | 다른 기기에서 바로 살 수 있음 | 예약이 풀림 |
| 예약이 끝난 뒤 늦게 결제돼 3칸 초과 | 3칸까지만 열림, 결제 26 창 | `over_cap`, 구글은 `refund_requested_at`, 애플은 `product_over_cap` 고지(autoRefund=false) |
| 선반 결제 직후 앱을 강제 종료하고 다시 켬(안드로이드) | 칸이 열림 | 앱이 켜질 때 다시 낸 제출과 확인 시각. 안 열리면 3일 뒤 구글이 환불하니 꼭 볼 것 |
| 계정 A로 선반 결제 직후 앱을 끄고 계정 B로 로그인해 켬 | B에는 "결제한 다른 계정에 선반을 넣었어요", A로 돌아가면 칸이 있음 | 거래 줄의 `user_id`가 A, 로그 `iap product for other account` |
| 추가 선반 환불 | 앱 열 때 결제 16 창, 그 칸의 책이 내 책으로, 칸이 잠긴 모양 | `product_refunded` 고지 |
| 구매 복원(다른 회원 계정) | 구독이 새 계정으로 옮겨짐 | 구독 줄 `user_id` 변경 |
| 다른 기기 같은 계정 | 같은 상태, 알림 창은 한 기기에서만 한 번 | |
| 구매 내역 | 결제 9 | `GET /iap/purchases` |
| 사업자 정보 | 결제 10 | `IAP_SELLER_JSON` |
| 구독 중 회원탈퇴 | 결제 11 안내 → 탈퇴 | 결제 기록 줄이 남고 `user_id`가 NULL |
| 알림함 | 결제 23 점 → 결제 24 → 결제 21 | 읽음 처리 뒤 `unreadNotices=0` |
| 서버를 잠시 끄고 구매 | 앱이 나중에 다시 보내 지급 | 끝내지 않은 거래가 다음 실행에 다시 옴 |
| (아이폰) 선반 결제 직후 강제 종료, 다시 켜서 같은 선반 결제 | 화면 349 "끝나지 않은 지난 결제를 먼저 확인했어요" | 앞 거래가 먼저 제출되고 새 결제가 시작됨 |
| 구독 중 비행기 모드로 만료일을 넘김 | 유료 꾸미기가 꺼짐(서버에 닿으면 다시 맞춤) | |
| 스토어 알림을 놓친 경우(알림 주소를 잠시 막고 환불) | 메우기 뒤 환불 반영 | 6시간마다 메우기(실패하면 15분 뒤 다시), 로그 `iap catch`. 출시 전 한 번은 일부러 해 본다(#15 알람·대조 훈련) |
| 애플 테스트 알림(App Store Connect에서 요청) | | 서버 로그에 그 알림 처리. 실제 서명 샘플 확보 |

## 7. Claude Code에 넘길 값 (저장소에 적지 말 것)

- 정환이 콘솔에서 받아 **KoDeploy 환경 변수에 직접** 넣는다. 채팅·저장소·이슈에 붙여 넣지 않는다

| 환경 변수 | 어디서 | 2·3장 |
|---|---|---|
| `IAP_APPLE_KEY_P8` | 인앱 구입 키 `.p8` 파일 내용 (여러 줄이 안 되면 base64) | 2-6 |
| `IAP_APPLE_KEY_ID` | 같은 키의 키 ID | 2-6 |
| `IAP_APPLE_ISSUER_ID` | 같은 화면의 발급자 ID | 2-6 |
| `IAP_APPLE_BUNDLE_ID` | `app.covebook` | |
| `IAP_GOOGLE_KEY_JSON` | 서버용 서비스 계정 JSON 키 내용 | 3-5 |
| `IAP_GOOGLE_PACKAGE` | `app.covebook` | |
| `IAP_GOOGLE_PUSH_AUDIENCE` | 푸시 구독의 대상 값 | 3-6 |
| `IAP_GOOGLE_PUSH_EMAIL` | 푸시 구독 인증에 고른 서비스 계정 이메일 | 3-6 |
| `IAP_SELLER_JSON` | 사업자 정보 JSON(`name`, `owner`, `address`, `phone`, `email`, `bizNo`, `saleNo`, `host`) | 1 |
| `IAP_ENABLED` | `1` | |
| `IAP_ALLOW_SANDBOX` | `1` (계속 켜 둔다. 앱을 고칠 때마다 심사·TestFlight 결제가 샌드박스로 온다. #31 결정) | |
| `IAP_RENEWAL_NOTICE_DAYS` | 연 구독 갱신 예정 고지를 며칠 전에. 비우면 14 | |
| `IAP_VAT_RATES` | 회계 장부의 부가세율. `나라:%` 쉼표로(0~30, 소수 둘째 자리까지). 비우면 부가세 줄 없음. 세무사 확인 뒤 | |
| `IAP_VAT_ROUNDING` | 추정 부가세의 통화 최소 단위 처리. `down`(기본, 내림) 또는 `half_up`(사사오입). 이미 기장한 분개는 다시 쓰지 않음 | |
| `IAP_FEE_RATES` | 회계 장부의 스토어 수수료율 추정. `apple:%,google:%`(0보다 크고 50까지, 넣으면 둘 다). 비우면 수수료 분개 없음. 아래 두 값이 없으면 소비자가 전체에 매긴다. 확정은 관리자 화면 정산 대사에서 | |
| `IAP_FEE_ON_NET` | 수수료를 부가세 뺀 금액에 매길 스토어. `apple,google` 중 쉼표로. 없는 스토어는 소비자가 전체에. `IAP_FEE_RATES` 없이 넣으면 서버가 켜지지 않는다. 정산 보고서 · 세무사 확인 뒤 | |
| `IAP_FEE_VAT` | 수수료에 얹는 부가세율. `스토어:%` 쉼표로(0~30, 소수 둘째 자리까지). 부가세대급금(`input_vat`)으로 따로 적는다. 공제받는 매입세액만 넣는다. `IAP_FEE_RATES` 없이 넣으면 서버가 켜지지 않는다. 세무사 확인 뒤 | |
| `IAP_JOURNAL_KEEP_YEARS` | 분개와 정산 보고서를 남기는 해 수(5~100). 비우면 10 | |
| `ADMIN_TOKEN` | 관리자 페이지(`/admin`)와 운영 숫자 조회용(`GET /admin/iap/stats`). 운영에 아직 없다(2026-11-23 확인). 긴 무작위 값을 새로 만들어 넣는다(`openssl rand -hex 32`) | |

- 애플 키 넷은 다 넣거나 다 비운다. 구글은 `AUDIENCE`·`EMAIL`이 없으면 구글 알림 주소가 닫힌다
- `IAP_ALLOW_SANDBOX`를 끄면 전에 준 샌드박스 권한도 사라진다
- 회계 장부 값(`IAP_VAT_*`, `IAP_FEE_*`, `IAP_JOURNAL_KEEP_YEARS`)은 틀리면 서버가 켜지지 않는다(어느 값이 왜 틀렸는지 로그에 나온다). 한 번 적힌 분개는 값을 바꿔도 다시 적히지 않는다

- Claude Code에 알려 줄 것은 값이 아니라 "넣었다"와 실제로 만든 상품 ID·요금제 ID뿐이다

## 8. 서버 호스팅(KoDeploy) 확인

- 우리 서버는 KoDeploy에 있고(`https://covebook.kodeploy.com`) 앞에 Cloudflare가 있다. 애플·구글 알림은 이 주소로 오는 웹훅이다
- 2026-11-23에 밖에서 확인한 것

| 확인할 것 | 결과 | 왜 중요한가 |
|---|---|---|
| HTTPS, TLS 1.2 이상 | 통과. TLS 1.2·1.3 되고 1.1은 거절. Let's Encrypt 인증서(2027-01-20까지, 자동 갱신으로 보임) | 애플 알림 주소의 조건 |
| 응답 속도 | `/healthz` 0.36초 | 알림에 몇 초 안에 답해야 함 |
| 브라우저가 아닌 POST | **일부 막힘.** 프로그램 이름(User-Agent)이 `Java/1.7`·`Java/1.8`이면 Cloudflare가 403(오류 1010)으로 막음. `Java/17`, `Go-http-client`, `curl`, 구글 이름 등은 서버까지 닿음 | 애플·구글이 어떤 이름으로 보내는지는 확인 안 됨. 막히면 알림이 하나도 안 옴 |
| 서버가 잠드는가 | 밖에서 알 수 없음. **KoDeploy에서 확인** [사람] | 정기 대조(1분마다)가 서버 안에서 돈다. 잠들면 알림 처리, 구글 3일 확인 기한, 갱신 고지가 멈춤 |
| 서버가 한 대인가 | 밖에서 알 수 없음. KoDeploy에서 확인 [사람] | 제출 횟수 제한(1분 30번)이 서버 메모리 기준. 여러 대면 느슨해짐. 정기 대조는 DB 잠금으로 한 곳만 돌아 괜찮음 |
| DB 백업 | KoDeploy에서 확인 [사람] | 결제 기록 5년 보관 |
| Cloudflare 설정을 누가 바꿀 수 있나 | `kodeploy.com`은 KoDeploy 쪽 도메인으로 보임. 우리가 못 바꿀 수 있음 [사람] | 아래 "막히면" |

- 알림이 막히는지 보는 법 (서버 PR 머지와 키 설정 뒤)
  - 애플: App Store Connect의 테스트 알림, 또는 App Store Server API의 "테스트 알림 요청"
  - 구글: Play Console의 "테스트 알림 보내기"
  - 서버 로그에 받은 기록이 없고 스토어 쪽에 실패가 남으면 Cloudflare를 의심한다
- 막히면
  - Cloudflare에서 `/iap/notifications/*` 경로를 보안 검사(브라우저 무결성 검사, 봇 차단)에서 빼는 규칙을 만든다. Cloudflare를 가진 쪽(KoDeploy 운영자)에게 부탁해야 할 수 있다
  - 그게 안 되면 우리가 가진 도메인을 KoDeploy 서버에 연결해 알림 주소로 쓴다. 알림 주소는 콘솔에서 언제든 바꿀 수 있다

## 9. 켜는 날

### 9-1. 단계 (#49)

| 단계 | 서버 | 앱 | 다음으로 넘어가는 기준 |
|---|---|---|---|
| 1. 지금 | `IAP_ENABLED=1`, 애플만 켜짐. `IAP_ALLOW_SANDBOX=1` | 결제 플래그 꺼짐 | 운영 DB에 상품·요금제 줄, 로그에 `iap alert:` 없음 |
| 2. 내부 시험 | 그대로 | `IAP=true` 빌드를 내부 테스터에게만(TestFlight 내부, Play 내부 테스트) | 6장 시험을 애플 샌드박스로 통과 |
| 3. 구글 켜기 | 구글 키와 알림 인증 값을 넣고 재배포. `POST /iap/notifications/google`이 404에서 401로 바뀐다 | 그대로 | 6장 시험을 구글 테스트 계정으로 통과, 환불 알림이 원장에 반영됨 |
| 4. 심사 | 그대로. 심사 결제는 샌드박스로 온다 | 상품과 `IAP=true` 빌드를 같이 제출 | 두 스토어 승인 |
| 5. 공개 | 그대로 | 공개 | 첫 주는 아래 목록을 매일 본다 |

- 서버 스위치는 앱보다 먼저 켠다. 반대면 결제 화면은 뜨는데 제출이 404다
- 자동 환불은 처음에 세기만 하는 모드로 둘 수 있다(`IAP_REFUND_DAILY_CAP=0`, PR #62 뒤). 구글을 켠 뒤 `overCap`·`noTarget` 숫자가 예상과 맞으면 값을 지워 기본 상한으로 돌린다. 세기만 하는 동안에도 구글의 3일 자동 환불은 돈다
- 문제가 생기면 10-2의 표에서 끌 것을 고른다. 앱은 이미 깔린 빌드를 되돌릴 수 없으니 서버 쪽에서 끈다

### 9-2. 공개하는 날


- [ ] 처리방침 웹 전문 반영 (서버 재배포)
- [ ] 앱 `IAP=true`로 빌드하는 설정을 CI에 반영 (TestFlight·Play 워크플로)
- [ ] 심사 제출. `IAP_ALLOW_SANDBOX=1`은 심사가 끝나도 그대로 둔다(#31)
- [ ] 첫 주는 매일 `/admin/iap/stats`: 대기·실패 알림, 확인 못 한 구매(`oldestUnconfirmedSeconds`가 86400을 넘으면 본다. 구글은 3일에 환불), 샌드박스 거래 수

## 10. 운영 절차 (#49, #42, #36)

### 10-1. 서버 결제 PR을 머지하기 전후

- main에 `server/**`가 들어가면 시험 뒤 운영에 자동 배포된다. 머지가 곧 배포다
- 머지 전
  1. PR의 CI(`kodeploy-server`의 `test`)가 통과했는지
  2. 마이그레이션이 있으면 번호를 main과 맞춘다. 결제 테이블은 iapkit 저장소 `migrations/`, 그 밖은 `server/internal/server/migrations/`
  3. 마이그레이션이 있으면 운영 DB 백업 시각을 먼저 확인한다 [사람]. 마이그레이션은 앞으로만 간다
  4. `git diff --stat`으로 엉뚱한 파일이나 큰 삭제가 없는지
  5. PR이 다른 PR 브랜치 위에 쌓여 있으면 base를 main으로 바꾼 뒤 머지한다
- 머지 뒤
  1. 그 커밋의 `kodeploy-server` 실행에서 `test`와 `deploy`가 모두 성공인지
  2. `GET /healthz`의 `iap`가 전과 같은지
  3. 알림 주소 응답: 애플은 빈 본문에 400, 구글은 인증 없는 요청에 401(구글 스토어가 꺼져 있으면 404)
  4. KoDeploy 로그에 `iap alert:`가 새로 생기지 않았는지 [사람]. `ALERT_DISCORD_WEBHOOK`을 넣어 두면 같은 글이 디스코드로 온다(관리자 화면 `결제 현황`의 '경보 시험 보내기'로 연결 확인). 디스코드 연결은 보류 중이라(#72, 2026-12-07) 지금은 로그와 관리자 화면에서만 본다
- 한 번에 한 PR만 머지하고 배포가 끝난 뒤 다음으로 간다. 문제가 생기면 최신 PR부터 거꾸로 되돌린다(`git revert -m 1 <머지 커밋>`)

### 10-2. 결제를 끌 때 무슨 일이 생기나

| 끄는 것 | 사용자 | 스토어 알림 | 정기 대조 |
|---|---|---|---|
| 서버 `IAP_ENABLED`를 비움 | 결제 API가 없어진다(404). 앱은 제출이 404면 거래를 끝내지 않고 남겨 둔다. 다시 켜면 다음 실행에서 제출된다 | 알림 주소도 없어진다(404). 스토어는 한동안 다시 보낸다 | 멈춘다. 구글 구매 확인(3일 기한), 갱신 고지도 멈춘다 |
| 서버 `IAP_SALES_PAUSED=1` (새 판매만 막기, 키트 v0.5.1) | 앱에서 새로 살 수 없다. 사려고 누르면 "지금은 구매할 수 없어요. 이미 구매한 것은 그대로 쓸 수 있어요"가 뜨고 결제창은 뜨지 않는다. 이미 산 것, 구매 복원, 갱신은 그대로다 | 그대로 받는다 | 그대로 돈다(구매 확인, 환불, 고지 포함) |
| 서버 `IAP_ALLOW_SANDBOX`를 비움 | 샌드박스(TestFlight·심사) 거래로 받은 권한이 사라진다. 운영 거래는 그대로다 | 그대로 받는다 | 그대로 돈다 |
| 앱을 `IAP` 없이 빌드 | 그 빌드에는 결제 화면이 없다. 이미 산 사람의 권한이 그 빌드에서 어떻게 보이는지는 실기기에서 확인한다(#15) | 영향 없음 | 영향 없음 |
| 한 스토어의 키만 비움 | 그 스토어의 제출이 404다. 다른 스토어는 그대로다 | 그 스토어 알림만 닫힌다 | 남은 스토어만 돈다 |

- 무엇을 쓸지: 지급에 문제가 있어 더 팔면 안 되지만 이미 산 사람은 지켜야 할 때는 `IAP_SALES_PAUSED`를 쓴다. `IAP_ENABLED`를 비우는 것은 결제 처리 자체를 멈춰야 할 때뿐이다
- `IAP_SALES_PAUSED`의 한계: 구독은 앱이 이 상태를 받은 뒤(앱을 켜거나 결제 화면을 열 때)부터 막힌다. 그 사이 결제한 구독은 정상 지급된다. 한 건도 팔리면 안 되면 스토어 콘솔에서 상품 판매도 멈춘다. 관리자 화면 '결제 현황' 맨 위에 '새 판매: 막아 둠'이 뜬다
- 서버 스위치를 3일 넘게 끄면 그 전에 확인하지 못한 구글 구매는 구글이 자동 환불한다. 길게 끌 일이 아니다
- 스위치를 바꾼 뒤에는 KoDeploy에서 다시 띄워야 반영된다
- 설정이 일부만 들어가면 `iap alert:` 로그와 `/admin/iap/stats`의 `configProblems`에 남는다

### 10-3. 되돌리기와 복구

- 코드: 머지 커밋을 되돌려 push하면 자동 배포된다. 마이그레이션이 들어간 PR은 코드만 되돌려도 테이블은 남는다. 되돌린 코드가 새 칸을 모르고도 도는지 먼저 본다
- DB를 백업으로 복원했을 때: 백업 시각 뒤의 거래·알림이 원장에서 사라진다. 스토어가 가진 기록으로 다시 맞춘다
  - 애플: 정기 대조가 알림 이력을 다시 받아 메운다(6시간에 한 번, 마지막으로 받은 알림 시각부터, 길어도 30일)
  - 구글: 무효 구매 목록(환불·취소)을 30일치까지 다시 본다. 새 구매는 앱이 다시 제출해야 원장에 들어온다
  - 한계: 30일보다 오래된 구멍은 자동으로 메워지지 않는다. 구글 일회성 구매는 사용자가 앱을 열어야 다시 들어온다
- 복구 뒤 볼 것: `/admin/iap/stats`의 대기·실패 알림 수, `oldestUnconfirmedSeconds`

### 10-4. 키 교체와 유출 대응

- 유출이 의심되면 먼저 스토어 콘솔에서 옛 키를 폐기한다. 폐기하는 순간 서버의 스토어 조회가 실패하므로 새 키를 바로 넣는다
- 애플 인앱 구입 키
  1. App Store Connect → 사용자 및 액세스 → 통합 → 인앱 구입에서 새 키를 만든다(2-6)
  2. KoDeploy의 `IAP_APPLE_KEY_P8`, `IAP_APPLE_KEY_ID`를 바꾸고 다시 띄운다. 발급자 ID는 그대로다
  3. `/healthz`의 `iap`가 true인지, 로그에 `iap alert:`가 없는지 본다
  4. 옛 키를 폐기한다
- 구글 서버용 서비스 계정 키
  1. Google Cloud → 서비스 계정 → 키에서 새 JSON 키를 만든다. 같은 서비스 계정이면 Play Console 권한은 그대로라 바로 쓸 수 있다
  2. KoDeploy의 `IAP_GOOGLE_KEY_JSON`을 바꾸고 다시 띄운다
  3. 옛 키를 지운다
  4. 서비스 계정 자체를 새로 만들면 Play Console 초대와 권한 반영(하루 이상)을 다시 기다려야 한다. 키만 바꾼다
- Pub/Sub 푸시 인증: 서비스 계정을 바꾸면 `IAP_GOOGLE_PUSH_EMAIL`도 같이 바꾼다. 어긋나 있는 동안 구글 알림은 401로 거절되고 Pub/Sub이 다시 보낸다(보관 7일)
- 키가 틀린 동안: 제출은 앱이 끝내지 않고 남겨 둔다. 알림은 받아 두고 처리에 실패하면 30일까지 다시 시도한다. 8일이 넘으면 경보가 난다
- `ADMIN_TOKEN`: 새 값을 만들어 넣고 다시 띄운다. 옛 값은 바로 못 쓴다

### 10-5. 날짜로 챙길 것 [사람]

- 한 해에 한 번 달력에 넣는다. 끊기면 결제가 통째로 멈춘다
  - 애플 개발자 프로그램 연회비, 유료 앱 계약 상태(연회비를 갱신해도 계약이 따로 만료될 수 있다)
  - 구글 결제 프로필, Google Cloud 청구 계정
  - 애플 인앱 구입 키와 구글 서비스 계정 키를 만든 날짜
- 스토어 쪽 종료 일정(#42). 1년에 한 번 공식 문서에서 다시 확인하고 이 표를 고친다

| 대상 | 날짜 | 우리 쪽 상태 |
|---|---|---|
| 구글 결제 라이브러리 7 | 2026-11-01 연장까지 종료 | 앱의 `in_app_purchase`가 넣는 버전이 8 이상인지 플러그인을 올릴 때 본다 |
| 구글 결제 라이브러리 8 | 2027-08-31 | 그 전에 9로 올린다 |
| 구글 결제 라이브러리 9 | 2028-08-31 | 지금 앱이 쓰는 버전. `in_app_purchase_android` 0.5.5가 `billing:9.1.0`을 넣는다(2026-12-07 확인). 확인하는 곳: `~/.pub-cache/hosted/pub.dev/in_app_purchase_android-<버전>/android/build.gradle.kts`의 `com.android.billingclient:billing` |
| 구글 서버 API 일부(`subscriptions.get` 등) | 2027-08-31 | 서버는 v2(`subscriptionsv2`)만 쓴다. 할 일 없음 |
| 구글 `latestOrderId` | 2027-08-31 | 서버는 `latestSuccessfulOrderId`를 쓴다. 할 일 없음 |
| `go-iap` 라이브러리 | 6개월 넘게 릴리스가 없으면 다시 검토(ADR-0001) | |

- 스토어가 새로 만든 값(애플의 새 구독 유형, 모르는 상태·소유 유형)은 서버가 지급하지 않고 기록한다. 로그의 `unknown`을 가끔 찾아본다(애플 소유 유형 검사는 PR #63)
- `in_app_purchase` 플러그인을 올릴 때는 안에 든 결제 라이브러리(StoreKit, Play Billing) 버전과 스토어의 최소 버전 요구를 같이 본다

### 10-6. 상품을 바꾸거나 내릴 때

- 스토어 콘솔에서 상품을 지우지 않는다. 판매만 중단한다. 이미 산 사람의 갱신·환불 알림이 계속 온다
- 서버의 `iap_products` 줄도 지우지 않는다. `active`만 끈다. 줄이 없으면 옛 거래를 알아보지 못한다
- 상품 ID는 다시 쓸 수 없다. 새 상품은 새 ID로 만들고 4장의 SQL에 줄을 더한다
- 무료 체험, 할인 제안, 프로모션 코드는 만들지 않는다. 만들면 금액이 정가와 달라지고 계정 연결 값이 빈 거래가 온다(#36, #37)

### 10-7. 시간 제한 값과 이유 (#23)

- 원칙: 스토어를 부르는 동안에는 DB 트랜잭션을 열지 않는다. 트랜잭션은 "주인 확인 → 원장에 넣기 → 커밋"만 한다. 스토어가 느려도 DB 잠금과 연결을 쥐고 있지 않게 하려는 것이다
- 값은 측정 전에 정한 초기값이다. 실기기 시험(#15)과 운영 로그를 보고 고친다

| 값 | 지금 | 어디 | 이유 |
|---|---|---|---|
| 스토어 조회·확인·환불 한 번 | 15초 | `iapStoreTimeout` | 애플 공식 라이브러리 기본(30초)의 절반. 앱이 기다리는 요청이라 더 길면 사용자가 떠난다. 실패하면 503이고 스토어가 거래를 다시 전달한다 |
| 구글 주문 조회(금액) | 3초 | `googleOrderTimeout` | 금액은 없어도 지급에 지장이 없다. 구매 조회보다 짧게 두고, 실패하면 나중에 채운다 |
| 잠금 대기 | 5초 | `iapLockTimeout` | 같은 사용자의 요청이 겹칠 때만 기다린다. 넘으면 503(`iap_busy`)이고 앱이 다시 낸다. 길면 연결 풀을 기다리는 요청이 채운다 |
| 문장 하나 | 10초 | `iapStatementTimeout` | 결제 쿼리는 밀리초다. 10초면 무언가 잘못된 것이라 끊는다 |
| 트랜잭션을 연 채 쉬기 | 30초 | `iapIdleInTxTimeout` | 코드 실수나 요청 취소로 열린 채 남은 트랜잭션의 잠금을 PostgreSQL이 끊게 하는 안전망 |
| 연결 풀 | 10개 | `defaultMaxConns` | 배포 중에는 새·옛 서버가 겹쳐 20개다. DB의 `max_connections`보다 작아야 한다. `DATABASE_URL`의 `pool_max_conns`로 바꾼다 |
| 정기 대조 한 바퀴 | 2분, 단계 마감 30·60·80·95·115초 | `iapSweepStages` | 느린 스토어가 앞 단계를 붙잡아도 뒤 단계가 돌게. 기한이 있는 일(구글 확인 3일)이 맨 앞이다 |
| 스토어 한도(429) 뒤 쉬기 | 기본 1분, 최대 1시간 | `limitDefaultRest`, `limitMaxRest` | 스토어가 다시 부를 시각을 주면 그것을 따른다. 쉬는 동안의 일은 시도 횟수를 쓰지 않는다 |
| 구매 제출 | 사용자당 1분 30번 | `iapSubmitLimit` | 정상 사용은 몇 번이다. 증거를 추측해 넣는 것을 늦춘다 |
| 환불 재시도 | 2분부터 2배씩, 최대 6시간, 20번 | `iapRefundDueSQL` | 간격이 없으면 구글 장애 20분에 20번을 다 쓴다. 20번이면 약 3일이다 |

- 결제 트랜잭션에만 거는 제한(잠금 대기, 문장, 쉬기)은 `set_config(..., true)`로 그 트랜잭션에만 건다. 독서 기록 같은 다른 API의 쿼리에는 걸리지 않는다

## 11. 숫자 보기와 월별 대조 (#39, #37)

### 11-1. 숫자를 보는 곳

- 먼저 `GET /admin/iap/stats`(운영자 토큰)를 본다. 밀린 일과 경보의 근거 숫자가 다 나온다. 칸의 뜻은 iapkit 저장소 `docs/server.md`의 경보 표
- 그 밖의 숫자는 아래 SQL로 본다. 운영 DB는 범수만 연다. 읽기만 한다
- 구매 토큰과 거래 ID는 화면에 길게 띄우지 않는다. 아래 SQL은 줄 번호(`id`)로 가리킨다

```sql
-- 알림 처리 결과(최근 30일). failed가 늘면 키·권한을 본다
SELECT route, result, count(*) FROM iap_notifications
WHERE received_at > now() - interval '30 days' GROUP BY 1, 2 ORDER BY 1, 2;

-- 확인을 못 마친 구글 구매와 나이. 3일이 지나면 구글이 환불한다
SELECT id, product_id, purchased_at, now() - purchased_at AS age FROM iap_purchases
WHERE route = 'google' AND confirmed_at IS NULL AND state = 'paid' ORDER BY purchased_at;

-- 운영 서버가 받은 샌드박스 거래(날짜별). 심사·TestFlight 말고 늘면 무료 누출을 의심한다
SELECT purchased_at::date AS day, count(*) FROM iap_purchases
WHERE env = 'sandbox' AND purchased_at > now() - interval '30 days' GROUP BY 1 ORDER BY 1;

-- 환불이 두 번 이상인 계정(운영 환경)
SELECT user_id, count(*) AS refunds, max(revoked_at) AS last FROM iap_purchases
WHERE state = 'revoked' AND env = 'production' AND user_id IS NOT NULL GROUP BY 1 HAVING count(*) >= 2 ORDER BY 2 DESC;

-- 주지 않았고 돈도 아직 안 돌아간 거래. 애플은 사용자가 요청해야 한다
SELECT id, route, product_id, over_cap, target IS NULL AS no_target, user_id IS NULL AS no_owner, refund_attempts, purchased_at
FROM iap_purchases WHERE kind = 'product' AND state = 'paid' AND env = 'production' AND refund_requested_at IS NULL
  AND (over_cap OR target IS NULL OR user_id IS NULL) ORDER BY purchased_at;
```

- SQL로 안 나오는 것
  - 계정 연결 값이 없거나 달라서 거절한 제출: 원장에 줄이 없다. 서버 로그에서 찾는다
  - 받지 않은 알림 요청: `/admin/iap/stats`의 `rejectedNotificationsSinceStart`(서버를 다시 켜면 0부터. PR #62가 들어간 뒤부터 나온다)

### 11-2. 월별 대조 [사람, 월 1회]

- 기준
  - 서버의 `iap_purchases`는 "소비자가 결제한 기록"이다. 매출과 세금의 기준은 스토어의 정산 보고서다
  - 서버의 금액(`price_milli`)은 부가세가 든 소비자 가격이고 수수료를 빼기 전이다. 정산 금액과 같을 수 없다. 건수를 맞춘다
- 받는 보고서
  - 애플: App Store Connect › 결제 및 재무 보고서(정산), 판매 및 추세(건수)
  - 구글: Play Console › 재무 보고서 › 수익 보고서, 예상 판매 보고서
- 서버 쪽 숫자
  - 관리자로 로그인한 브라우저에서 `GET /admin/iap/monthly?month=2027-01`을 연다. 아래 SQL 두 개와 같은 숫자가 `bought`(그 달에 산 것)와 `refunded`(그 달에 환불된 것)로 나온다. 운영 DB를 열지 않아도 된다(2026-12-09)
  - 시험 거래를 볼 때는 `&env=sandbox`를 붙인다
  - SQL은 날짜를 좁혀 거래를 하나씩 찾을 때 쓴다

```sql
-- 한 달의 운영 거래: 상품·통화별 건수, 그중 환불, 소비자 가격 합계. 날짜는 UTC다
SELECT route, product_id, currency, count(*) AS bought,
       count(*) FILTER (WHERE state = 'revoked') AS refunded, sum(price_milli) / 1000.0 AS consumer_total
FROM iap_purchases
WHERE env = 'production' AND purchased_at >= '2027-01-01' AND purchased_at < '2027-02-01'
GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

-- 그 달에 환불된 거래(산 달과 다를 수 있다)
SELECT route, product_id, count(*) FROM iap_purchases
WHERE env = 'production' AND revoked_at >= '2027-01-01' AND revoked_at < '2027-02-01' GROUP BY 1, 2 ORDER BY 1, 2;
```

- 맞춰 보는 순서
  1. 상품별 구매 건수를 보고서와 견준다
  2. 환불 건수를 견준다
  3. 어긋난 상품은 날짜를 좁혀 거래를 하나씩 찾는다
- 어긋나는 흔한 이유(문제가 아닌 것)
  - 달의 경계: 보고서는 스토어의 시간대와 회계 달력을 쓰고 서버는 UTC다. 월말·월초 며칠은 옆 달로 넘어간다
  - 환불·조정은 보고서에서 다음 달에 잡힌다
  - 구글 금액이 빈 거래: 주문 조회가 실패했던 거래다. 건수에는 들어 있다
- 문제인 것과 할 일

| 어긋남 | 뜻 | 할 일 |
|---|---|---|
| 보고서에 있는데 서버에 없음 | 앱이 제출하지 못했고 알림도 못 받았다 | 그 사용자에게 구매 복원을 안내한다. 여러 건이면 알림 설정을 본다(`/admin/iap/stats`의 `silentRoutes`, PR #62 뒤) |
| 서버에 있는데 보고서에 없음 | 샌드박스 거래가 운영으로 적혔거나 환불됐다 | `env`와 `state`를 본다 |
| 보고서는 환불인데 서버는 `paid` | 환불 알림을 놓쳤다 | 실패한 알림을 본다. 6시간마다 도는 메우기가 반영하는지 하루 뒤 다시 본다 |

- 대조한 달, 건수, 어긋난 건과 처리를 시트에 남긴다. 연 구독을 기간에 나눠 잡는 방법은 세무사 확인 사항이다(#38)

## 12. 문의 응대 (#51)

### 12-1. 원칙

- 권한은 스토어의 답으로만 바뀐다. DB를 손으로 고쳐 권한을 주거나 뺏지 않는다. 구독은 다음 재조회가 스토어의 답으로 덮어쓴다
- 손으로 지급·회수하는 기능은 서버에 없다. 필요해지면 사유·담당자·시각이 남는 기능을 PR로 만든다. 그 전에는 스토어 쪽 조치(환불, 사용자의 복원)로 푼다
- 사용자를 찾는 값은 계정 번호다. 앱의 '내 정보 › 문의하기'로 온 문의에는 계정 번호가 붙어 있다. 이메일 문의는 로그인 방법과 결제 시각을 받아 찾는다
- 주문 번호만으로는 다 찾지 못한다
  - 구글 구독: 주문 번호(`GPA.`으로 시작)가 `iap_purchases.transaction_id`다
  - 구글 한 번 사는 상품: 원장의 키는 구매 토큰이지만 주문 번호를 `iap_purchases.order_id`에 따로 둔다. 관리자 화면의 주문 번호 칸에서 찾는다. 이 칸이 생기기 전(2026-12-05 이전)에 들어온 거래는 계정 번호와 시각으로 찾는다
  - 애플: 영수증의 주문 번호는 거래 ID와 다른 값이다. 계정 번호와 시각으로 찾는다

### 12-2. 사용자 한 명 조회

```sql
-- :uid 자리에 계정 번호를 넣는다
-- 거래
SELECT id, route, product_id, kind, env, state, target, over_cap, purchased_at, revoked_at, confirmed_at, refund_requested_at, refund_attempts
FROM iap_purchases WHERE user_id = :uid ORDER BY purchased_at DESC;

-- 구독
SELECT id, route, product_id, plan_id, env, state, expires_at, grace_until, auto_renew, updated_at
FROM iap_subscriptions WHERE user_id = :uid;

-- 이 사용자의 거래·구독에 온 알림
SELECT n.id, n.route, n.kind, n.result, n.error, n.attempts, n.received_at, n.processed_at
FROM iap_notifications n
WHERE (n.route, n.original_id) IN (SELECT route, original_id FROM iap_subscriptions WHERE user_id = :uid)
   OR (n.route, n.target_id) IN (SELECT route, transaction_id FROM iap_purchases WHERE user_id = :uid)
ORDER BY n.received_at DESC LIMIT 50;

-- 이 사용자에게 보낸 결제 고지
SELECT kind, template, created_at, read_at FROM iap_notices WHERE user_id = :uid ORDER BY created_at DESC;

-- 환불 횟수
SELECT count(*) FILTER (WHERE state = 'revoked') AS refunds, count(*) AS purchases FROM iap_purchases WHERE user_id = :uid AND env = 'production';

-- 구글 구독의 주문 번호로 찾기
SELECT id, user_id, product_id, state, purchased_at FROM iap_purchases WHERE route = 'google' AND transaction_id = :order_id;
```

### 12-3. 유형별 순서

| 문의 | 먼저 볼 것 | 할 일 |
|---|---|---|
| 돈을 냈는데 권한이 없다 | 거래 줄이 있는지 | 없으면 '내 정보 › 구독 관리 › 구매 복원'을 안내한다(앱이 스토어의 구매를 다시 낸다). 있고 `over_cap`이거나 `target`이 비었으면 주지 않은 거래다. 구글은 서버가 환불하고, 애플은 사용자가 애플에 환불을 요청한다 |
| 두 번 결제됐다 | 같은 상품의 줄이 둘인지, `over_cap` | 상한을 넘긴 줄은 환불 대상이다. 구글은 `refund_requested_at`을 보고, 비어 있으면 콘솔에서 환불한다. 애플은 사용자에게 환불 요청 방법을 안내한다 |
| 환불받았는데 권한이 남아 있다 | 그 거래의 `state` | `paid`면 환불 알림을 놓친 것이다. 알림의 `result`를 본다. 메우기(6시간)와 매일 재조회가 반영한다. 하루가 지나도 그대로면 원인을 찾는다 |
| 구독 상태가 스토어와 다르다 | 구독 줄의 `state`, `expires_at`, `updated_at` | 스토어가 기준이다. 구매 복원을 안내한다. `updated_at`이 하루 넘게 옛날이면 재조회가 실패하는 것이다 |
| 탈퇴하는 중에 결제됐다 | `user_id`가 빈 거래 | 주인 없는 거래는 주지 않는다. 구글은 서버가 환불한다. 애플은 사용자가 애플에 요청한다 |
| 환불해 달라 | 스토어 | 환불은 스토어가 정한다. 아래 답변 틀로 안내한다. 구독 해지는 별개라는 점을 같이 알린다 |

### 12-4. 답변 틀

- 권한이 안 들어왔을 때
  > 결제 내역을 확인하고 있습니다. 앱의 '내 정보 › 구독 관리'에서 '구매 복원'을 눌러 주세요. 스토어에 남은 구매를 다시 확인해 반영합니다. 그래도 반영되지 않으면 결제한 날짜와 시각을 알려 주세요.
- 환불을 요청할 때
  > 환불은 결제한 스토어(App Store, Google Play)가 심사합니다. 스토어의 환불 요청 화면에서 신청해 주세요. 환불 요청과 구독 해지는 별개입니다. 구독을 그만두려면 스토어의 구독 관리에서 따로 해지해야 다음 결제가 되지 않습니다.
- 스토어가 환불을 거절했을 때
  > 스토어가 거절한 환불을 개발사가 대신 처리할 수는 없습니다. 결과에 동의하지 않으시면 한국소비자원의 분쟁조정을 신청할 수 있습니다.
- 넘게 결제된 구글 거래를 환불했을 때
  > 이미 한도까지 가지고 계셔서 이번 결제는 적용하지 않고 환불을 요청했습니다. 환불이 보이기까지는 결제 수단에 따라 며칠이 걸릴 수 있습니다.
- 문구를 바꿀 때는 `docs/legal/notice-templates.md`와 어긋나지 않게 한다

### 12-5. 문의 기록 [사람]

- 시트 한 장에 남기고 3년 보관한다(소비자 불만·분쟁 처리 기록)
- 칸: 받은 날, 경로(앱 문의, 이메일), 계정 번호, 유형(12-3), 본 것(거래 줄 번호), 한 일, 답한 날, 담당자
- 구매 토큰, 거래 ID 전체, 이메일 주소는 시트에 적지 않는다. 줄 번호와 계정 번호로 가리킨다

### 12-6. 장애 때

- 알리는 곳: 앱의 알림함과 문의 답변. 스토어 장애면 스토어의 상태 페이지 주소를 같이 준다
- 상용구
  > 지금 결제 확인이 늦어지고 있습니다. 결제하신 내용은 스토어에 남아 있어 사라지지 않습니다. 복구되면 자동으로 반영되고, 반영되지 않으면 '구매 복원'으로 다시 확인할 수 있습니다.
- 결제를 꺼야 할 때의 순서는 10-2를 따른다

### 12-7. 장애 보상: 구독 기간 늘리기 (키트 v0.5.0)

- 근거: 약관 '(서비스 중지와 장애 보상)'. 쓰지 못한 시간에 맞춰 구독 기간을 무료로 늘린다
- 날수 정하기 [사람]
  - 미리 알리지 않은 장애: 쓰지 못한 시간의 3배(막을 수 없는 이유였으면 1배)
  - 미리 알린 중지: 한 달 10시간까지는 그 시간만큼, 넘으면 10시간 + 넘은 시간의 2배
  - 스토어는 하루 단위로만 늘린다. 계산한 시간을 날로 올림한다(회원에게 유리한 쪽)
- 실행: 관리자 권한으로 `POST /admin/iap/extend`
  1. 대상 수 보기: `?request=outage-2027-01-15&days=1&dry=1`
  2. 실행: `?request=outage-2027-01-15&days=1`. 응답의 `remaining`이 0이 될 때까지 같은 주소를 다시 부른다(한 번에 50건)
  3. 한 사람만: `&user=계정번호`를 붙인다(문의로 들어온 개별 보상)
- 알아 둘 것
  - **되돌릴 수 없다.** `request` 이름과 `days`를 `dry=1`로 먼저 확인한다
  - 같은 `request` 이름은 구독마다 한 번만 늘린다. 중간에 끊겨도 같은 이름으로 다시 부르면 된다. 날수를 바꾸려면 이름도 바꾼다
  - 대상은 부르는 시점에 유효한 구독이다. 장애가 끝난 직후에 실행한다
  - 애플은 한 사람에게 365일 동안 2번, 한 번에 90일까지다. 무료 체험 중이거나 결제 재시도 중인 구독은 애플이 거절한다(`failed`). 이 사람들은 문의로 따로 처리한다
  - 애플은 늘어난 사실을 고객에게 메일로 알린다. 구글은 알리지 않는다. 앱 공지나 알림함으로 따로 알린다
  - 실패한 구독과 사유: `SELECT route, error, attempts FROM iap_extensions WHERE request_id = '이름' AND done_at IS NULL;`
  - 실제 스토어에서 시험해 보지 않았다(2026-12-11 기준). 첫 실행은 `user=`로 한 사람에게 먼저 해 본다

## 출처

- 애플: [Small Business Program](https://developer.apple.com/app-store/small-business-program/), [App Store Server Notifications](https://developer.apple.com/documentation/appstoreservernotifications), [In-App Purchase 키](https://developer.apple.com/documentation/appstoreserverapi/creating-api-keys-to-authorize-api-requests)
- 구글: [결제 준비(Getting ready)](https://developer.android.com/google/play/billing/getting-ready), [15% 수수료와 계정 그룹](https://support.google.com/googleplay/android-developer/answer/10632485), [일회성 상품 만들기](https://support.google.com/googleplay/android-developer/answer/1153481), [실시간 개발자 알림](https://developer.android.com/google/play/billing/realtime_developer_notifications)
- 세무·사업자: `docs/reports/2026-11-19-iap-pitfalls.md` 7장, ADR-0003

## 13. 푸시 켜기 (#122)

값이 하나라도 비면 앱에 '푸시 알림' 줄이 없고 서버는 아무것도 보내지 않는다. 앱과 서버를 따로 켜도 된다.

- [ ] Firebase 콘솔에서 프로젝트를 만든다. Google 애널리틱스는 끈다(처리방침에 분석 SDK가 없다고 적었다)
- [ ] 앱 두 개를 더한다: 안드로이드 `app.covebook`, 애플 `app.covebook`. 설정 파일은 내려받지 않아도 된다
- [ ] 애플 개발자 사이트 → Keys에서 APNs 키(.p8)를 만들어 Firebase → 프로젝트 설정 → 클라우드 메시징에 올린다. 결제용 키와 다른 키다
- [ ] 애플 개발자 사이트 → Identifiers → `app.covebook`에서 Push Notifications를 켜고, App Store 프로비저닝 프로필을 다시 만들어 GitHub 비밀값 `IOS_PROVISION_PROFILE`을 바꾼다. 위젯 프로필은 그대로 둔다
- [ ] GitHub 저장소 변수(비밀 아님): `FIREBASE_PROJECT_ID`, `FIREBASE_SENDER_ID`, `FIREBASE_ANDROID_APP_ID`, `FIREBASE_ANDROID_API_KEY`, `FIREBASE_IOS_APP_ID`, `FIREBASE_IOS_API_KEY`
- [ ] Google Cloud에서 서비스 계정을 만들고 역할은 'Firebase Cloud Messaging API 관리자'만 준다. JSON 키를 KoDeploy `FCM_SERVICE_ACCOUNT`에 넣는다(개발·운영 각각). 결제용 서비스 계정과 나눈다
- [ ] 운영 서버에도 `FCM_SERVICE_ACCOUNT`를 넣고 아래 스토어 개인정보까지 고친 다음, GitHub 저장소 변수 `PROD_PUSH`를 `true`로 둔다. 그 전에는 `main`에서 만든 앱에 '푸시 알림' 줄이 없다(2026-12-28: 운영 서버에 열쇠가 없어 켜도 오지 않는 스위치가 스토어 앱에 보이지 않게)
- [ ] 스토어 개인정보: App Store Connect는 '기기 ID'(앱 기능, 사용자와 연결됨, 추적 아님), Play 데이터 보안은 '기기 또는 기타 ID'(앱 기능)
- [ ] 확인: 앱에서 내 정보 › 푸시 알림을 켜고 관리자 화면 › 응대 › 푸시 알림에서 '나에게 보내 보기'
- 정기 푸시(매일 · 매주 · 매달)는 같은 화면에서 만든다. 아침 8시부터 밤 9시 전까지만 고를 수 있고, 서버가 꺼져 있어 두 시간 넘게 늦은 회차는 보내지 않는다
- 실패 까닭은 같은 화면 아래에 보인다. `APNs 키 설정 오류`면 셋째 줄, `서비스 계정 키 거절`이면 여섯째 줄을 다시 본다
