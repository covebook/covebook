// 도서 검색 연결부(지금 앱 services/book-search.ts). 책 정보는 YES24 기준이다.
// 우리 서버(API_URL, 서버가 YES24를 부른다) → 서버에 닿지 않거나 결과가 없을 때만 Google Books → Open Library.
// - 우리 서버 /books/search: YES24 키는 서버에만 둔다. YES24는 쪽수·가로·세로(mm)·분류·시리즈까지 준다.
//   YES24 약관: 앱에 보일 때 출처(YES24)와 상품 페이지 링크(link)를 함께 보인다.
// - Google Books: 키가 없으면 공용 할당량(하루 한도가 차면 429).
// - Open Library: 검색 색인에는 판본별 쪽수가 없고, 판본 기록(/books/{id}.json)에 number_of_pages·physical_dimensions가 있다.
// 쪽수·판형은 판본 기록에 있을 때만 '확인된 정보'로 쓴다(없으면 비워 두고 추정값을 채워 넣지 않는다)
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;

/// 우리 서버 주소(빌드 때 --dart-define=API_URL=…, 없으면 운영 서버. 지금 앱 EXPO_PUBLIC_API_URL과 같은 기본값)
const apiUrl = String.fromEnvironment('API_URL', defaultValue: 'https://covebook.kodeploy.com');
const _googleKey = String.fromEnvironment('GOOGLE_BOOKS_KEY');

typedef SizeMm = ({int widthMm, int heightMm});

class BookCandidate {
  const BookCandidate({
    required this.key,
    required this.title,
    required this.authors,
    required this.sourceName,
    this.publisher,
    this.publishedAt,
    this.isbn13,
    this.pageCount,
    this.size,
    this.coverUrl,
    this.category,
    this.seriesTitle,
    this.detailRef,
    this.link,
    this.productId,
  });
  final String key, title, sourceName;
  final List<String> authors;
  final String? publisher, publishedAt, isbn13, coverUrl, category, seriesTitle, detailRef, link, productId;
  final int? pageCount;
  final SizeMm? size;

  BookCandidate copyWith({int? pageCount, SizeMm? size, String? isbn13, String? publisher, String? publishedAt, String? coverUrl}) => BookCandidate(
        key: key,
        title: title,
        authors: authors,
        sourceName: sourceName,
        publisher: publisher ?? this.publisher,
        publishedAt: publishedAt ?? this.publishedAt,
        isbn13: isbn13 ?? this.isbn13,
        pageCount: pageCount ?? this.pageCount,
        size: size ?? this.size,
        coverUrl: coverUrl ?? this.coverUrl,
        category: category,
        seriesTitle: seriesTitle,
        detailRef: detailRef,
        link: link,
        productId: productId,
      );
}

/// 검색 결과: 성공(목록·제공처) 또는 실패(network · quota · auth · unknown)
typedef SearchResult = ({bool ok, List<BookCandidate> items, String? provider, String? reason, String? message, String? diag});

SearchResult _ok(List<BookCandidate> items, [String? provider, String? diag]) => (ok: true, items: items, provider: provider, reason: null, message: null, diag: diag);
SearchResult _fail(String reason, String message, String diag) => (ok: false, items: const [], provider: null, reason: reason, message: message, diag: diag);

// 화면에 보이는 실패 문장(상태 번호 · 영어는 diag로만, docs/design/DESIGN.md 9장 '실패 알림'). 오프라인 문장은 errorText와 같다
const _offline = '인터넷 연결을 확인하고 다시 시도해 주세요.';
const _trouble = '검색에 잠시 문제가 있어요. 잠시 뒤 다시 시도해 주세요.';
const _quota = '검색 사용량 한도가 찼어요. 잠시 뒤 다시 시도해 주세요.';
const _providerName = {'yes24': 'YES24'};

final _http = HttpClient()..connectionTimeout = const Duration(seconds: 12);

/// 요청 하나(연결 · 응답 머리 · 본문 다 받기까지)를 기다리는 한도. 넘으면 끊고 TimeoutException(인터넷 문제로 본다)
const requestTimeout = Duration(seconds: 20);

/// GET → (상태, JSON). 끊기면 SocketException 등을, [requestTimeout] 안에 본문까지 다 받지 못하면 요청을 끊고 TimeoutException을 던진다
/// (2026-11-20 QA: 머리만 15초를 기다리고 본문 읽기는 한도가 없어, 응답이 멈추면 목록 가져오기 '그만 찾기'가 끝나지 않았다)
Future<(int, Object?)> _getJson(String url) => getJsonWith(_http, url);

@visibleForTesting
Future<(int, Object?)> getJsonWith(HttpClient http, String url, {Duration timeout = requestTimeout}) async {
  HttpClientRequest? req;
  Future<(int, Object?)> run() async {
    final r = req = await http.getUrl(Uri.parse(url));
    final res = await r.close();
    final body = await res.transform(utf8.decoder).join();
    Object? json;
    try {
      json = body.isEmpty ? null : jsonDecode(body);
    } catch (_) {
      json = null;
    }
    return (res.statusCode, json);
  }

  try {
    return await run().timeout(timeout);
  } on TimeoutException {
    // 늦게 오는 응답은 버린다(소켓을 닫아 붙잡고 있지 않게)
    req?.abort();
    rethrow;
  }
}

String? _s(Object? v) => v is String && v.isNotEmpty ? v : null;
int? _i(Object? v) => v is num && v > 0 ? v.round() : null;

/// 서버 검색 결과 한 권(server/internal/server/books.go searchItem)
BookCandidate fromServer(Map<String, Object?> i) {
  final w = _i(i['widthMm']), h = _i(i['heightMm']);
  final isbn = _s(i['isbn13']);
  return BookCandidate(
    key: '${i['provider'] ?? 'server'}:${isbn ?? ''}',
    title: _s(i['title']) ?? '(제목 없음)',
    authors: [for (final a in (i['authors'] as List?) ?? const []) a as String],
    publisher: _s(i['publisher']),
    publishedAt: _s(i['publishedAt']),
    isbn13: isbn,
    pageCount: _i(i['pages']),
    size: w != null && h != null ? (widthMm: math.min(w, h), heightMm: math.max(w, h)) : null,
    coverUrl: _s(i['thumbnailUrl'])?.replaceFirst(RegExp(r'^http:'), 'https:'),
    category: _s(i['category']),
    seriesTitle: _s(i['series']),
    sourceName: _providerName[i['provider']] ?? '도서 정보',
    link: _s(i['link']),
    productId: _s(i['productId']),
  );
}

List<BookCandidate> _serverItems(Object? json) => [
      for (final i in ((json as Map?)?['items'] as List?)?.cast<Map<String, Object?>>() ?? const <Map<String, Object?>>[])
        if (i['provider'] != null && i['provider'] != 'mock') fromServer(i),
    ];

/// 인기 책(책 추가 첫 화면): 서버의 YES24 베스트셀러. 못 받으면 빈 목록(화면은 검색창만)
List<BookCandidate>? _popularCache;
Future<List<BookCandidate>> popularBooks() async {
  final hit = _popularCache;
  if (hit != null) return hit;
  try {
    final (status, json) = await _getJson('$apiUrl/books/popular');
    if (status != 200) return const [];
    final items = _serverItems(json);
    if (items.isNotEmpty) _popularCache = items;
    return items;
  } catch (_) {
    return const [];
  }
}

Future<SearchResult> _searchServer(String q) async {
  try {
    final (status, json) = await _getJson('$apiUrl/books/search?q=${Uri.encodeQueryComponent(q)}');
    if (status != 200) return _fail(status == 429 ? 'quota' : 'unknown', status == 429 ? _quota : _trouble, 'server $status');
    final items = _serverItems(json);
    return _ok(items, items.isNotEmpty ? items.first.sourceName : '서버');
  } catch (e) {
    return _fail('network', _offline, 'server network $e');
  }
}

int? _cm(Object? v) {
  final n = v is String ? double.tryParse(v.replaceAll(RegExp(r'[^\d.]'), '')) : null;
  return n != null && n.isFinite && n > 0 ? (n * 10).round() : null; // '0.00 cm'로 오는 책이 있다
}

/// "21 x 14 x 2 centimeters", "8.5 x 5.5 x 1 inches" → 가로·세로(mm)
SizeMm? parseDimensions(String? s) {
  if (s == null) return null;
  final nums = [for (final m in RegExp(r'[\d.]+').allMatches(s)) ?double.tryParse(m.group(0)!)].where((n) => n > 0).toList();
  if (nums.length < 2) return null;
  final k = RegExp('inch', caseSensitive: false).hasMatch(s)
      ? 25.4
      : RegExp('mm|millimet', caseSensitive: false).hasMatch(s)
          ? 1.0
          : 10.0;
  final a = (nums[0] * k).round(), b = (nums[1] * k).round();
  if (math.max(a, b) < 80 || math.max(a, b) > 450) return null; // 두께·잘못된 값 거르기
  return (widthMm: math.min(a, b), heightMm: math.max(a, b));
}

BookCandidate _fromGoogle(Map<String, Object?> v) {
  final i = (v['volumeInfo'] as Map?)?.cast<String, Object?>() ?? const {};
  final dims = (i['dimensions'] as Map?)?.cast<String, Object?>();
  final h = _cm(dims?['height']), w = _cm(dims?['width']);
  final links = (i['imageLinks'] as Map?)?.cast<String, Object?>();
  final thumb = _s(links?['thumbnail']) ?? _s(links?['smallThumbnail']);
  final ids = ((i['industryIdentifiers'] as List?) ?? const []).cast<Map<String, Object?>>();
  return BookCandidate(
    key: v['id'] as String,
    title: [?_s(i['title']), ?_s(i['subtitle'])].join(': ').isEmpty ? '(제목 없음)' : [?_s(i['title']), ?_s(i['subtitle'])].join(': '),
    authors: [for (final a in (i['authors'] as List?) ?? const []) a as String],
    publisher: _s(i['publisher']),
    publishedAt: _s(i['publishedDate']),
    isbn13: _s(ids.where((x) => x['type'] == 'ISBN_13').firstOrNull?['identifier']),
    pageCount: _i(i['pageCount']),
    size: h != null && w != null ? (widthMm: math.min(w, h), heightMm: math.max(w, h)) : null,
    coverUrl: thumb?.replaceFirst(RegExp(r'^http:'), 'https:').replaceAll('&edge=curl', ''),
    category: (i['categories'] as List?)?.join('>'),
    sourceName: 'Google Books',
    detailRef: 'https://www.googleapis.com/books/v1/volumes/${v['id']}${_googleKey.isNotEmpty ? '?key=$_googleKey' : ''}',
  );
}

Future<SearchResult> _searchGoogle(String q) async {
  try {
    final (status, json) =
        await _getJson('https://www.googleapis.com/books/v1/volumes?q=${Uri.encodeQueryComponent(q)}&maxResults=20&printType=books${_googleKey.isNotEmpty ? '&key=$_googleKey' : ''}');
    if (status != 200) {
      final err = (json as Map?)?['error'] as Map?;
      final reason = (((err?['errors'] as List?)?.firstOrNull as Map?)?['reason'] ?? err?['status'] ?? '') as String;
      final diag = 'Google Books $status $reason';
      if (status == 429 || RegExp('rateLimit|quota', caseSensitive: false).hasMatch(reason)) return _fail('quota', _quota, diag);
      if (status == 400 || status == 401 || status == 403) return _fail('auth', _trouble, diag);
      return _fail('unknown', _trouble, diag);
    }
    return _ok([for (final v in ((json as Map?)?['items'] as List?)?.cast<Map<String, Object?>>() ?? const <Map<String, Object?>>[]) _fromGoogle(v)], 'Google Books');
  } catch (e) {
    return _fail('network', _offline, 'network $e');
  }
}

Future<SearchResult> _searchOpenLibrary(String q) async {
  try {
    const fields = 'key,title,author_name,editions,editions.key,editions.title,editions.publisher,editions.publish_date,editions.isbn,editions.cover_i';
    final (status, json) = await _getJson('https://openlibrary.org/search.json?q=${Uri.encodeQueryComponent(q)}&limit=20&fields=$fields');
    if (status != 200) return _fail('unknown', _trouble, 'Open Library $status');
    return _ok([
      for (final d in ((json as Map?)?['docs'] as List?)?.cast<Map<String, Object?>>() ?? const <Map<String, Object?>>[])
        () {
          final ed = (((d['editions'] as Map?)?['docs'] as List?)?.firstOrNull as Map?)?.cast<String, Object?>();
          final cover = ed?['cover_i'];
          return BookCandidate(
            key: 'ol:${ed?['key'] ?? d['key']}',
            title: _s(ed?['title']) ?? _s(d['title']) ?? '(제목 없음)',
            authors: [for (final a in (d['author_name'] as List?) ?? const []) a as String],
            publisher: _s((ed?['publisher'] as List?)?.firstOrNull),
            publishedAt: _s((ed?['publish_date'] as List?)?.firstOrNull),
            isbn13: _s(((ed?['isbn'] as List?) ?? const []).cast<String>().where((x) => x.length == 13).firstOrNull),
            coverUrl: cover != null ? 'https://covers.openlibrary.org/b/id/$cover-M.jpg' : null,
            sourceName: 'Open Library',
            detailRef: ed?['key'] != null ? 'https://openlibrary.org${ed!['key']}.json' : null,
          );
        }(),
    ], 'Open Library');
  } catch (e) {
    return _fail('network', _offline, 'network $e');
  }
}

/// 검색(서버 → Google Books → Open Library). 모든 곳에 닿지 않을 때만 '인터넷 연결 없음'.
/// 어디서도 못 찾았으면 우리 서버의 답을 따른다: 서버가 정상 0건이면 0건, 서버가 고장이면 실패('맞는 책이 없어요'로 보였다, 2026-12-17 QA)
Future<SearchResult> searchBooks(String query) async {
  final q = query.trim();
  if (q.isEmpty) return _ok(const []);
  final sv = await _searchServer(q);
  if (sv.ok && sv.items.isNotEmpty) return sv;
  final g = await _searchGoogle(q);
  if (g.ok && g.items.isNotEmpty) return (ok: true, items: g.items, provider: g.provider, reason: null, message: null, diag: !sv.ok ? '서버 검색 실패(${sv.diag}) → Google Books' : g.diag);
  if (!sv.ok && !g.ok && g.reason == 'network') return g;
  final o = await _searchOpenLibrary(q);
  if (o.ok && o.items.isNotEmpty) return o;
  return noneFound(sv);
}

/// 어디서도 찾지 못했을 때의 답: 우리 서버가 정상 0건이면 0건, 서버가 고장이면 실패(인터넷은 되니 '인터넷 연결'이라 하지 않는다)
SearchResult noneFound(SearchResult server) =>
    server.ok ? _ok(const [], server.provider, server.diag) : _fail(server.reason == 'quota' ? 'quota' : 'unknown', server.reason == 'quota' ? _quota : _trouble, server.diag ?? '');

/// 고른 판본의 상세(쪽수·판형·ISBN)를 읽어 채운다. 실패하면 목록 값 그대로
Future<BookCandidate> candidateDetails(BookCandidate c) async {
  final ref = c.detailRef;
  if (ref == null) return c;
  try {
    final (status, json) = await _getJson(ref);
    if (status != 200 || json is! Map) return c;
    final j = json.cast<String, Object?>();
    if (c.sourceName == 'Open Library') {
      final covers = (j['covers'] as List?)?.cast<num>();
      return c.copyWith(
        pageCount: _i(j['number_of_pages']),
        size: parseDimensions(_s(j['physical_dimensions'])),
        isbn13: _s((j['isbn_13'] as List?)?.firstOrNull),
        publisher: _s((j['publishers'] as List?)?.firstOrNull),
        publishedAt: _s(j['publish_date']),
        coverUrl: c.coverUrl ?? (covers != null && covers.isNotEmpty ? 'https://covers.openlibrary.org/b/id/${covers.first}-M.jpg' : null),
      );
    }
    final v = _fromGoogle(j);
    return c.copyWith(pageCount: v.pageCount, size: v.size, isbn13: v.isbn13);
  } catch (_) {
    return c;
  }
}

/// YES24 책 소개(2026-11-26 사용자 '책 정보에 yes24에서 책 내용 요약 있잖아 그거 넣어서'): 서버 GET /books/{isbn}의 description
/// (YES24 itemDetail contentDetail.bookIntroduction, 키는 서버에만). 서버가 YES24로 찾은 책(source yes24)일 때만, 없으면 null.
/// 받은 글은 기기에 저장하지 않고 앱이 켜져 있는 동안만 기억한다(YES24 답변: 일시 캐싱만). 서버에 닿지 않으면 예외(기억하지 않아 다시 시도된다)
final Map<String, String?> _introCache = {};
Future<String?> bookIntro(String isbn13) async {
  if (_introCache.containsKey(isbn13)) return _introCache[isbn13];
  final (status, json) = await _getJson('$apiUrl/books/${Uri.encodeComponent(isbn13)}');
  if (status == 404 || status == 400) return _introCache[isbn13] = null;
  if (status != 200 || json is! Map) throw HttpException('book $status');
  final j = json.cast<String, Object?>();
  final text = j['source'] == 'yes24' ? introText(_s(j['description']) ?? '') : '';
  return _introCache[isbn13] = text.isEmpty ? null : text;
}

/// 책 소개 글을 보일 글자로: 글은 고치지 않고 줄바꿈 표시(<br> · </p>)만 줄로, 다른 꺾쇠 표시는 빼고, 글자 표시(&amp; 등)를 글자로 푼다.
/// 빈 줄은 두지 않는다(접어 둔 다섯 줄 중 한 줄이 빈 줄로 비어 '더 보기' 위가 휑했다, 2026-11-26 에뮬 확인)
String introText(String raw) {
  var s = raw.replaceAll(RegExp(r'<br\s*/?>|</p>', caseSensitive: false), '\n').replaceAll(RegExp(r'<[^>]+>'), '');
  const named = {'&nbsp;': ' ', '&lt;': '<', '&gt;': '>', '&quot;': '"', '&#39;': "'", '&apos;': "'", '&middot;': '·', '&hellip;': '…', '&lsquo;': '‘', '&rsquo;': '’', '&ldquo;': '“', '&rdquo;': '”'};
  named.forEach((k, v) => s = s.replaceAll(k, v));
  s = s.replaceAllMapped(RegExp(r'&#(x?)([0-9a-fA-F]+);'), (m) {
    final n = int.tryParse(m[2]!, radix: m[1]!.isEmpty ? 10 : 16);
    return n == null || n <= 0 || n > 0x10FFFF ? m[0]! : String.fromCharCode(n);
  });
  s = s.replaceAll('&amp;', '&').replaceAll('\r', '');
  s = s.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).join('\n');
  return s.trim();
}
