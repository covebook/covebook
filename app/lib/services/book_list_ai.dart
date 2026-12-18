// 책 목록 파일을 AI로 읽기(2026-12-17 사용자 'llm 붙이면 파일 양식 틀려도 되니까'): 앱이 스스로 읽지 못한 파일만, 사용자가 무엇을 어디로 보내는지 보고 누른 때만.
// 서버(POST /books/import)가 Google AI에 묻고, 파일에 실제로 적힌 책만 추려 돌려준다. 여기서 받은 줄은 파일에서 읽은 줄과 똑같이 검색 → 미리 보기로 간다.
// 서버에 AI 키가 없으면(healthz llmKeys 0) 이 기능은 보이지 않는다
library;

import 'dart:convert';

import '../domain/book_list_import.dart';
import 'sync.dart' show SyncService, api;

/// 서버가 받는 파일 크기(book_import.go importMaxBytes와 같다)
const aiFileMax = 256 * 1024;

/// 서버가 모델을 기다리는 한도(50초)에 주고받는 시간을 더한 것
const _wait = Duration(seconds: 70);

/// AI가 읽은 결과와 읽지 못한 줄 수(일부 조각이 실패했을 때)
typedef AiBookList = ({ImportParse parse, int unread});

/// 지금 AI로 읽을 수 있는지: 로그인했고 서버에 키가 있다. 인터넷이 없거나 서버가 답하지 않으면 false
Future<bool> aiImportReady() async {
  final s = SyncService.instance;
  if (!s.available || !s.loggedIn) return false;
  try {
    final h = await api('GET', '/healthz', null, null, const Duration(seconds: 6));
    return h is Map && h['llmKeys'] is num && (h['llmKeys'] as num) > 0;
  } catch (_) {
    return false;
  }
}

// PDF · 압축(새 한글 · 워드 포함) · 옛 엑셀과 한글 · 그림: 글자가 아니라 보내도 읽을 수 없다
const _binary = [
  [0x25, 0x50, 0x44, 0x46],
  [0x50, 0x4B, 0x03, 0x04],
  [0xD0, 0xCF, 0x11, 0xE0],
  [0x89, 0x50, 0x4E, 0x47],
  [0xFF, 0xD8, 0xFF],
  [0x47, 0x49, 0x46, 0x38],
];

/// AI에 보낼 내용: 글자 파일은 그대로(옛 인코딩은 서버가 읽는다), 엑셀은 칸을 탭으로 이은 글. 글자 파일이 아니거나 너무 크면 null
List<int>? aiBytesOf(List<int> bytes, String fileName) {
  var out = bytes;
  if (RegExp(r'\.xls[xm]$', caseSensitive: false).hasMatch(fileName)) {
    try {
      final table = readTable(bytes, fileName) ?? const [];
      out = utf8.encode([for (final r in table) r.map((c) => c.replaceAll(RegExp(r'\s+'), ' ')).join('\t')].join('\n'));
    } catch (_) {
      return null;
    }
  }
  if (out.isEmpty || out.length > aiFileMax) return null;
  bool starts(List<int> b) => out.length >= b.length && [for (var i = 0; i < b.length; i++) out[i] == b[i]].every((x) => x);
  if (_binary.any(starts)) return null;
  final utf16 = starts(const [0xFF, 0xFE]) || starts(const [0xFE, 0xFF]);
  return utf16 || !out.contains(0) ? out : null;
}

/// 확인창(features/book/import_list_screen.dart _askAi) 문구의 판. 서버(book_import.go importNotice)는 이보다 낮은 판의 앱이 보낸 것을 Google에 보내지 않는다
const aiNotice = 2;

/// 파일 내용을 서버로 보내 책 목록을 받는다(사용자가 확인창에서 'AI로 읽기'를 누른 뒤에만 부른다)
Future<AiBookList> readBookListWithAi(List<int> bytes) async =>
    aiListOf(await api('POST', '/books/import', await SyncService.instance.serverToken(), {'file': base64Encode(bytes), 'notice': aiNotice}, _wait));

/// 서버 답 → 가져올 줄(모르는 모양의 값은 빈 칸으로)
AiBookList aiListOf(Object? r, {DateTime? now}) {
  final m = r is Map ? r : const {};
  String text(Map x, String k) => x[k] is String ? (x[k] as String).trim() : '';
  final items = <AiRow>[
    for (final x in m['books'] is List ? m['books'] as List : const [])
      if (x is Map)
        (
          line: x['line'] is num ? (x['line'] as num).toInt() : 0,
          title: text(x, 'title'),
          author: text(x, 'author'),
          publisher: text(x, 'publisher'),
          isbn: text(x, 'isbn'),
          status: text(x, 'status'),
          finished: text(x, 'finished'),
          rating: text(x, 'rating'),
        ),
  ];
  return (parse: parseAiRows(items, now: now), unread: m['unread'] is num ? (m['unread'] as num).toInt() : 0);
}
