// 내 정보(지금 앱 app/settings.tsx, 책장 머리 프로필에서 연다): 독서 환경(진동·움직임 줄이기·글씨체·독서 알림) / 내 기록(계정 및 동기화·책 목록 가져오기·커뮤니티 공개 프로필) /
// 앱 안내(문의·이용약관·개인정보·앱 정보). 흰 바탕, 줄 사이 선 없음, 묶음 사이 내용 폭 안 옅은 선.
// 다른 화면이나 시트로 넘어가는 줄에만 꺾쇠(2026-11-19 공통 규칙). 서버 주소가 없는 빌드는 '이 기기에만 저장' 쪽 문구를 쓴다(지금 앱도 서버를 못 쓰면 같은 문구)
library;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../app/app_env.dart' show versionLabel;
import '../../services/ambient.dart' show scenes;
import '../../services/app_update.dart' show AppUpdate, storeUrl;
import '../../services/sync.dart';
import '../../store/settings_store.dart';
import '../../ui/kit.dart';
import '../book/import_list_screen.dart' show openImportList;
import '../community/community_screens.dart' show communityOpen, openCommunityProfile;
import 'backup_screen.dart' show openBackup;
import 'font_sheet.dart' show fontRowValue, showFontSheet;
import 'inquiry_screen.dart' show mailToUs, openInquiry;
import '../../services/push.dart' show Push;
import 'push_sheet.dart' show pushRowValue, showPushSheet;
import 'reminder_sheet.dart' show reminderRowValue, showReminderSheet;
import 'transparent_widget_screen.dart' show openTransparentWidget;
import '../../services/inquiry.dart' show fetchMyInquiries;
import '../../store/entitlement_store.dart' show iapOn;
import '../iap/notices_screen.dart' show openNotices, unreadAlerts, unreadAlertsChanged;
import '../iap/purchase_history_screen.dart' show openPurchaseHistory;
import '../iap/seller_sheet.dart' show hasSellerInfo, showSellerSheet;
import '../iap/subscription_screen.dart' show openSubscription;
import 'terms.dart' show legalParagraph, openTermsPage;
import '../../ui/feedback.dart';

/// 개인정보 처리방침 전문: 우리 서버(server/internal/server/site/privacy.html). 2026-11-18 Notion에서 옮겼다(Google 브랜딩 인증은 우리 도메인이어야 한다)
const privacyUrl = 'https://covebook.kodeploy.com/privacy';
const _motion = [
  (id: 'system', label: '기기 설정 따르기', short: '기기 설정'),
  (id: 'on', label: '켜기', short: '켬'),
  (id: 'off', label: '끄기', short: '끔'),
];

/// 서버 동기화를 쓸 수 있는지(서버 주소가 있는 빌드)
bool get _syncAvailable => SyncService.instance.available;

/// 내 정보(설정·백업 및 복원·계정·진동·움직임 줄이기·문의·개인정보): 책장 머리 프로필에서 연다(2026-11-16 메뉴 구조 개편, 하단 '내 정보' 탭을 뺐다)
Future<void> openProfile(BuildContext context) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/me'), builder: (_) => const SettingsScreen()));

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _s = SettingsStore.instance;
  String _version = '';

  /// 문의 답 중 아직 안 읽은 수(문의하기 줄 '새 답변 N', 2026-11-30 사용자 '앱 내에서 받게')
  int _newReplies = 0;

  @override
  void initState() {
    super.initState();
    _s.addListener(_changed);
    communityOpen.addListener(_changed);
    SyncService.instance.addListener(_changed);
    if (iapOn) unreadAlertsChanged.addListener(_changed);
    _s.load();
    PackageInfo.fromPlatform().then((p) {
      if (mounted) setState(() => _version = versionLabel(p.version));
    }, onError: (_) {});
    AppUpdate.instance.addListener(_changed);
    AppUpdate.instance.check();
    _checkReplies();
  }

  void _checkReplies() {
    if (!_syncAvailable) return;
    fetchMyInquiries().then((r) {
      if (mounted) setState(() => _newReplies = r.unread);
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _s.removeListener(_changed);
    AppUpdate.instance.removeListener(_changed);
    communityOpen.removeListener(_changed);
    SyncService.instance.removeListener(_changed);
    if (iapOn) unreadAlertsChanged.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  // 하나 고르기 시트: 통계 '기간'과 같은 줄(FilterOption: 고르면 굵게, 모든 줄에 고르는 원), 설명은 시트 공통 설명 자리(2026-11-19 공통 규칙)
  void _motionSheet() => showSheet<void>(
        context,
        title: '움직임 줄이기',
        description: '켜면 책이 움직이는 연출과 독서 장면의 움직임을 줄여요.',
        builder: (ctx) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          for (final m in _motion)
            FilterOption(
              label: m.label,
              selected: _s.reduceMotion == m.id,
              onPress: () {
                _s.set({'reduceMotion': m.id});
                Navigator.pop(ctx);
              },
            ),
        ]),
      );

  // 실제 동작과 맞춘 안내(2026-11-16 QA 현우 F3): 글자 인식·바코드는 기기 안, 검색은 책장한켠 서버 → Google Books → Open Library,
  // 백업은 다운로드/책장한켠에 바로 저장하거나 공유로 보낸다, 계정 삭제는 서버를 쓰는 빌드에서만, 공개되는 것이 있는지.
  // 웹 전문(노션)에 맞출 문구 초안은 docs/legal/privacy-draft-2026-11-16.md
  @override
  Widget build(BuildContext context) {
    return Screen(
      title: '내 정보',
      children: [
        ListGroup(title: '독서 환경', children: [
          ListItem(label: '진동', right: Toggle(label: '진동', value: _s.haptics, onChange: (v) => _s.set({'haptics': v}))),
          ListItem(label: '움직임 줄이기', value: _motion.where((m) => m.id == _s.reduceMotion).firstOrNull?.short, chevron: true, onPress: _motionSheet),
          // 글씨체(2026-11-30): 책장한켠 · 휴대폰 기본 · 휴대폰에 있는 한글 글꼴 · 넣은 글꼴 파일(font_sheet.dart)
          ListItem(label: '글씨체', value: fontRowValue(_s), chevron: true, onPress: () => showFontSheet(context)),
          // 독서 알림(2026-12-25): 매일 고른 시각. 기본 꺼짐
          ListItem(label: '독서 알림', value: reminderRowValue(_s), chevron: true, onPress: () => showReminderSheet(context)),
          // 투명형 책장 위젯의 배경 맞추기(2026-12-23). 안드로이드 위젯은 원래 비친다
          if (defaultTargetPlatform == TargetPlatform.iOS) ListItem(label: '투명 위젯', chevron: true, onPress: () => openTransparentWidget(context)),
        ]),
        // 줄 아래 설명 없이 이름만, 묶음 사이는 내용 폭 안 옅은 선, 바닥은 가운데 '책장한켠'(2026-11-17 사용자 시안)
        const SectionBand(inset: true),
        ListGroup(title: '내 기록', children: [
          // 백업·복원은 뺐다(2026-11-17 사용자: 기록은 계정에 보관, 다른 앱에서 갈아타는 가져오기만)
          ListItem(label: '계정 및 동기화', chevron: true, onPress: () => openBackup(context)),
          // 구독 관리: 내 정보 첫 화면에서 한 번에 닿는다(해지 경로를 숨기지 않는다, ADR-0003). 결제를 켠 빌드에만 있다
          if (iapOn && _syncAvailable) ListItem(label: '구독 관리', chevron: true, onPress: () => openSubscription(context)),
          // 알림: 결제 고지(ADR-0003 L8)와 운영자 안내가 쌓이는 알림함. 안 읽은 것이 있으면 개수를 보인다
          if (iapOn && _syncAvailable)
            ListItem(label: '알림', value: unreadAlerts > 0 ? '새 알림 $unreadAlerts개' : null, chevron: true, onPress: () => openNotices(context)),
          // 푸시 알림(2026-12-25): 결제 · 문의 답변과 소식. 기본 꺼짐. 받을 수 있는 빌드에만 있다
          if (Push.instance.configured)
            ListenableBuilder(
              listenable: Push.instance,
              builder: (context, _) => ListItem(label: '푸시 알림', value: pushRowValue(Push.instance), chevron: true, onPress: () => showPushSheet(context)),
            ),
          // 구매 내역: 자기 결제 기록을 앱에서 본다(ADR-0003 L17)
          if (iapOn && _syncAvailable) ListItem(label: '구매 내역', chevron: true, onPress: () => openPurchaseHistory(context)),
          // 다른 앱·엑셀에 정리해 둔 책을 한 번에(2026-11-15 사용자 'CSV·엑셀 가져오기 다 넣어')
          ListItem(label: '책 목록 가져오기', chevron: true, onPress: () => openImportList(context)),
          // 커뮤니티가 열렸고 서버를 쓰는 빌드일 때만
          if (communityOpen.value && _syncAvailable) ListItem(label: '커뮤니티 공개 프로필', chevron: true, onPress: () => openCommunityProfile(context)),
          // 회원탈퇴는 첫 화면에 두지 않고 '계정 및 동기화' 맨 아래에만 둔다(2026-12-06 사용자, ADR-0003 L4: 첫 화면에서 한 번에 닿는 화면)
        ]),
        const SectionBand(inset: true),
        ListGroup(title: '앱 안내', children: [
          // 서버가 있는 빌드는 앱 안에서 보낸다(2026-11-30 사용자 '문의 내용을 db에', 하루 3개). 서버 없는 빌드는 전처럼 메일
          ListItem(
            label: '문의하기',
            value: _newReplies > 0 ? '새 답변 $_newReplies' : null,
            chevron: true,
            onPress: () async {
              if (!_syncAvailable) return mailToUs(context);
              await openInquiry(context);
              // 문의하기에서 답을 읽었으면 표시를 지운다
              _checkReplies();
            },
          ),
          // 이용약관(2026-11-18: 외부 표지 제공 중단 안내 포함)
          ListItem(label: '이용약관', chevron: true, onPress: () => openTermsPage(context)),
          ListItem(label: '개인정보 처리방침', chevron: true, onPress: () => openPrivacyPage(context)),
          // 사업자 정보: 설정에서 한 번에 닿는다(ADR-0003 L14). 서버가 값을 준 빌드에만 있다
          if (iapOn && hasSellerInfo) ListItem(label: '사업자 정보', chevron: true, onPress: () => showSellerSheet(context)),
          // 버전을 못 읽으면 값 없이(빈 값을 읽지 않게). 누르면 버전 · 음원 출처(2026-12-08 빗소리 CC BY 4.0 저작자 표시)
          ListItem(label: '앱 정보', value: AppUpdate.instance.version != null ? '새 버전 있음' : _version.isEmpty ? null : _version, chevron: true, onPress: () => openAppInfoPage(context, _version)),
        ]),
        const BrandFooter(center: true),
      ],
    );
  }
}

/// CC BY 4.0 이용 허락 요약(한국어)
const ccByUrl = 'https://creativecommons.org/licenses/by/4.0/deed.ko';

/// 앱 정보(내 정보 › 앱 정보, 2026-12-08 사용자 '앱 크레딧에는 이렇게 넣으면 돼'): 버전과 음원 출처. 출처 문구는 음원 곁([SceneInfo.credit])에 두고 그대로 보인다
Future<void> openAppInfoPage(BuildContext context, String version) => Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/me/about'),
        builder: (ctx) => Screen(
          title: '앱 정보',
          pinFooter: false,
          children: [
            if (version.isNotEmpty) ListItem(label: '버전', value: version),
            // 스토어에 새 버전이 있을 때만(2026-12-25)
            if (AppUpdate.instance.version case final v?) ListItem(label: '업데이트', value: v, chevron: true, onPress: () => openExternal(ctx, storeUrl, what: '스토어')),
            const SectionBand(inset: true),
            ListGroup(title: '음원 출처', children: [
              const SizedBox(height: Space.xs),
              for (final s in scenes)
                if (s.credit != null) legalParagraph(s.credit!),
              ListItem(label: 'CC BY 4.0 이용 허락 보기', chevron: true, onPress: () => openExternal(ctx, ccByUrl, what: '이용 허락')),
            ]),
          ],
        ),
      ),
    );

/// 개인정보 처리 안내 화면(내 정보 · 로그인 화면이 같은 화면을 연다, DESIGN 9장 같은 일 같은 동작). 전문은 아래 단추로 웹.
/// 글이 길어 시트가 아니라 밀어 넣은 화면(2026-11-20 사용자 '이것도 이정도면 페이지 하나 만들어').
/// 글은 출시 앱(로그인 필수 · 서버 동기화) 기준 하나: 서버 없는 개발 빌드용 '로그인 없이 써요' 글은 뺐다(2026-11-20 사용자 '로그인 강제인데')
Future<void> openPrivacyPage(BuildContext context) => Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/privacy'),
        builder: (ctx) {
          const para = legalParagraph;
          return Screen(
            title: '개인정보 처리 안내',
            pinFooter: false,
            // 전문 보기는 내용 끝 보조 단추(화면 아래 주요 단추가 아니다)
            footer: Btn(label: '처리방침 전문 보기(웹)', kind: 'secondary', size: 'xlarge', onPress: () => openExternal(ctx, privacyUrl, what: '처리방침')),
            children: [
              const SizedBox(height: Space.s),
              para('책장한켠은 카카오, Google, Apple 로그인으로 써요. 책, 독서 기록, 갈피, 감상, 사진은 이 기기와 책장한켠 서버의 내 계정에 저장돼, 폰을 바꿔도 이어 볼 수 있어요. 로그인한 서비스의 회원 식별자와 닉네임, 그 서비스가 확인한 이메일이 서버에 저장돼요. 이메일은 어느 계정으로 로그인했는지 보여 주고, 문의에 답하거나 본인인지 확인할 때만 써요.'),
              para('책을 찾으면 검색어가 책장한켠 서버를 거쳐 YES24로 전송돼요. 서버에 닿지 않거나 결과가 없으면 Google Books로, 그래도 없으면 Open Library로 바로 전송돼요. 인기 많은 책 목록도 책장한켠 서버에서 받아요. 검색과 표지 그림을 받을 때 IP 주소 같은 통신 정보가 함께 전달돼요.'),
              // AI로 읽기(2026-12-18 Gemini API 무료 이용 조건): 누를 때만 보내고, Google이 받은 글을 어떻게 쓰는지
              para('책 목록 파일을 AI로 읽기를 누르면 파일의 글이 책장한켠 서버를 거쳐 Google(미국)의 AI로 전송돼요. 이메일과 전화번호는 지우고 보내지만, Google은 받은 글을 AI 개선에 쓰고 사람이 읽을 수도 있어요. 누르지 않으면 보내지 않아요.'),
              para('사진은 표지를 넣거나 갈피 원문 · 감상에 붙여 보관하는 데만 쓰고, 읽었다는 인증에는 쓰지 않아요. 갈피 사진의 글자 인식과 바코드 읽기는 기기 안에서만 해요. 보관하는 사진은 동기화를 위해 책장한켠 서버에 올라가요.'),
              // 앱 안 문의(2026-11-30): 무엇이 서버에 남는지
              para('내 정보 › 문의하기로 보낸 문의는 보낸 시각, 종류와 내용, 앱 버전과 기기 정보(기종 · 운영체제 버전)와 함께 서버에 저장되고, 답하는 데만 써요. 답은 같은 화면에서 볼 수 있고, 문의는 하루 3개까지 보낼 수 있어요.'),
              para(communityOpen.value ? '내 기록은 공개되지 않아요. 커뮤니티에 직접 올린 글과 고른 항목만 공개돼요.' : '공개되는 기록은 없어요. 별점, 한줄평, 감상, 갈피는 나만 봐요.'),
              // 탈퇴하면 이 폰의 기록도 지운다(회원탈퇴 확인창 · 실제 동작과 같게, 2026-11-20)
              para('회원탈퇴를 요청하면 연결된 로그인과 서버 기록, 사진을 삭제 처리하고, 이 기기의 기록도 지워요.${iapOn ? ' 결제 기록은 법에 따라 5년 동안 계정과 분리해 보관해요. 결제할 때는 구매를 내 계정에 잇는 무작위 식별값이 App Store나 Google Play로 전달돼요.' : ''}'),
            ],
          );
        },
      ),
    );
