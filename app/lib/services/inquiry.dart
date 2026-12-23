// 앱 안 문의(내 정보 › 문의하기, 2026-11-30 사용자 '문의 내용을 db에 누가 언제 어떻게, 하루 최대 3개 00시 기준').
// 서버(V22 inquiries)가 보낸 사람 · 시각 · 종류 · 내용 · 앱 버전 · 기기를 남기고, 한국 시간 하루 3개를 센다
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'api_error.dart';
import 'sync.dart' show SyncService, api;

/// 문의 종류(서버와 같은 이름)
const inquiryKinds = [
  (id: 'bug', label: '앱 오류'),
  (id: 'idea', label: '기능 제안'),
  (id: 'account', label: '계정 · 동기화'),
  (id: 'payment', label: '결제 · 환불'), // 2026-12-23: 환불 안내가 문의하기로 보내는데 고를 종류가 없었다
  (id: 'other', label: '기타'),
];

/// 문의 본문 최대 글자 수(서버와 같다)
const inquiryBodyMax = 2000;

/// 오늘 보낸 수 · 하루 한도 · 다시 채워지는 때
typedef InquiryQuota = ({int used, int limit, DateTime? resetAt});

InquiryQuota _quotaOf(Object? r) {
  final m = (r as Map?) ?? const {};
  return (
    used: (m['used'] as num?)?.toInt() ?? 0,
    limit: (m['limit'] as num?)?.toInt() ?? 3,
    resetAt: DateTime.tryParse('${m['resetAt'] ?? ''}')?.toLocal(),
  );
}

/// 하루 한도에 걸렸는지(서버 429 inquiry_limit)
bool isInquiryLimit(Object e) => e is ApiError && e.code == 'inquiry_limit';

/// 답장 이메일 모양(서버도 다시 본다). 2026-11-30부터 앱은 이메일을 받지 않는다(답은 앱 안에서)
bool looksLikeEmail(String s) => RegExp(r'^[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+$').hasMatch(s.trim());

/// 내 문의 하나: 종류 · 내용 · 보낸 때 · 답(있으면) · 아직 안 읽은 답인지
typedef InquiryItem = ({int id, String kind, String body, DateTime at, String? reply, DateTime? repliedAt, bool unread});

/// 종류 이름
String inquiryKindLabel(String id) => inquiryKinds.where((k) => k.id == id).firstOrNull?.label ?? '기타';

/// 내 문의(최근 50개, 최신 먼저)와 안 읽은 답 수
Future<({List<InquiryItem> items, int unread})> fetchMyInquiries() async {
  final r = (await api('GET', '/inquiries', await SyncService.instance.serverToken()) as Map?) ?? const {};
  final items = <InquiryItem>[
    for (final x in (r['items'] as List?) ?? const [])
      if (x is Map)
        (
          id: (x['id'] as num?)?.toInt() ?? 0,
          kind: '${x['category'] ?? 'other'}',
          body: '${x['body'] ?? ''}',
          at: DateTime.tryParse('${x['createdAt'] ?? ''}')?.toLocal() ?? DateTime.now(),
          reply: x['reply'] as String?,
          repliedAt: DateTime.tryParse('${x['repliedAt'] ?? ''}')?.toLocal(),
          unread: x['unread'] == true,
        ),
  ];
  return (items: items, unread: (r['unread'] as num?)?.toInt() ?? 0);
}

/// 받은 답을 모두 읽음으로(문의하기 화면을 열 때)
Future<void> markInquiryRepliesRead() async => api('POST', '/inquiries/read', await SyncService.instance.serverToken());

/// 기기 정보: 안드로이드는 'Android 16 (SDK 36) · 제조사 모델'(네이티브), 그 밖은 Dart가 아는 OS 버전 글
Future<String> _deviceInfo() async {
  if (Platform.isAndroid) {
    try {
      final v = await const MethodChannel('app.covebook/app').invokeMethod<String>('deviceInfo');
      if (v != null && v.isNotEmpty) return v;
    } catch (_) {
      // 옛 네이티브 코드면 아래 값으로
    }
  }
  return Platform.operatingSystemVersion;
}

Future<InquiryQuota> fetchInquiryQuota() async => _quotaOf(await api('GET', '/inquiries/today', await SyncService.instance.serverToken()));

/// 문의 하나 보내기. 앱 버전 · 기기(플랫폼 · OS 버전)를 함께 보낸다(화면에 알린다)
Future<InquiryQuota> sendInquiry({required String kind, required String body}) async {
  String? info;
  try {
    final p = await PackageInfo.fromPlatform();
    info = '${p.version}+${p.buildNumber}';
  } catch (_) {
    // 버전을 못 읽어도 문의는 보낸다
  }
  final r = await api('POST', '/inquiries', await SyncService.instance.serverToken(), {
    'category': kind,
    'body': body.trim(),
    'appVersion': ?info,
    'platform': Platform.isAndroid ? 'android' : Platform.isIOS ? 'ios' : Platform.operatingSystem,
    'osVersion': await _deviceInfo(),
  });
  return _quotaOf(r);
}
