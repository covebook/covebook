// 내 서재(판본 · 내 책 · 독서 회차 · 독서 세션 · 갈피 · 장정)와 기간 통계. 지금 앱 domain/library.ts를 옮긴 것.
// toJson은 지금 앱 객체와 같은 모양(빈 선택 값은 키를 만들지 않는다): 지금 앱이 읽은 서재와 그대로 견준다(test/library_matches_app_test.dart)
library;

import 'dart:math' as math;

/// 고친 사본에서 '주지 않음'(null = 비움과 구별)
const Object _keep = Object();

typedef Json = Map<String, Object?>;

void _put(Json o, String key, Object? v) {
  if (v != null) o[key] = v;
}

enum ReadStatus { want, reading, read, paused }

ReadStatus readStatusOf(String s) => ReadStatus.values.firstWhere((v) => v.name == s, orElse: () => ReadStatus.want);

/// 재장정 계산값(판본에 한 번 계산해 둔 장정)
class BookArtParams {
  const BookArtParams(this.baseColor, this.inkColor, this.accentColor, this.motifId, this.layoutVariant, this.heightClass,
      this.thicknessClass, this.generatedAt, this.version);
  final String baseColor, inkColor, accentColor, motifId, layoutVariant, heightClass, thicknessClass, generatedAt;
  final num version;

  Json toJson() => {
        'baseColor': baseColor,
        'inkColor': inkColor,
        'accentColor': accentColor,
        'motifId': motifId,
        'layoutVariant': layoutVariant,
        'heightClass': heightClass,
        'thicknessClass': thicknessClass,
        'generatedAt': generatedAt,
        'version': version,
      };
}

class Edition {
  Edition({
    required this.id,
    required this.title,
    required this.authors,
    required this.source,
    required this.createdAt,
    required this.updatedAt,
    this.isbn13,
    this.publisher,
    this.publishedAt,
    this.pageCount,
    this.widthMm,
    this.heightMm,
    this.coverUri,
    this.coverSource,
    this.category,
    this.seriesTitle,
    this.sourceName,
    this.productId,
    this.link,
    this.art,
  });
  final String id, title, source, createdAt, updatedAt;
  final List<String> authors;
  final String? isbn13, publisher, publishedAt, coverUri, coverSource, category, seriesTitle, sourceName, productId, link;
  final num? pageCount, widthMm, heightMm;
  final BookArtParams? art;

  /// 고친 때만 바꾼 사본
  Edition renewed(String updated) => withArt(art, updated);

  /// 장정 값만 바꾼 사본
  Edition withArt(BookArtParams? art, String updated) => Edition(
        id: id,
        title: title,
        authors: authors,
        source: source,
        createdAt: createdAt,
        updatedAt: updated,
        isbn13: isbn13,
        publisher: publisher,
        publishedAt: publishedAt,
        pageCount: pageCount,
        widthMm: widthMm,
        heightMm: heightMm,
        coverUri: coverUri,
        coverSource: coverSource,
        category: category,
        seriesTitle: seriesTitle,
        sourceName: sourceName,
        productId: productId,
        link: link,
        art: art,
      );

  Json toJson() {
    final e = <String, Object?>{'id': id, 'title': title, 'authors': authors, 'source': source, 'createdAt': createdAt, 'updatedAt': updatedAt};
    _put(e, 'isbn13', isbn13);
    _put(e, 'publisher', publisher);
    _put(e, 'publishedAt', publishedAt);
    _put(e, 'pageCount', pageCount);
    if (widthMm != null && heightMm != null) e['size'] = {'widthMm': widthMm, 'heightMm': heightMm};
    _put(e, 'coverUri', coverUri);
    _put(e, 'coverSource', coverSource);
    _put(e, 'category', category);
    _put(e, 'seriesTitle', seriesTitle);
    _put(e, 'sourceName', sourceName);
    _put(e, 'productId', productId);
    _put(e, 'link', link);
    if (art != null) e['art'] = art!.toJson();
    return e;
  }
}

class MyBook {
  MyBook({
    required this.id,
    required this.editionId,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.rating,
    this.note,
    this.ribbonColor,
    this.currentPage,
    this.bindingId,
    this.hiddenAt,
    this.tags = const [],
    this.shelfHeightMm,
    this.shelfThickMm,
    this.memo,
  });
  final String id, editionId, createdAt, updatedAt;
  final ReadStatus status;
  final num? rating, currentPage;
  final String? note, ribbonColor, bindingId, hiddenAt;

  /// 책장에서 고친 크기(2026-12-02 사용자 '책장에서 책 조정할 때 측면이랑 크기'): 책장에 그리는 높이 · 두께 mm. 없으면 판형 · 쪽수대로
  final num? shelfHeightMm, shelfThickMm;

  /// 책 메모(2026-12-16 사용자 '평가쪽에도 책 자체에 대한 메모'): 등장인물 · 줄거리 · 궁금한 점처럼 책에 대해 자유롭게 적는 글 하나.
  /// 문장에 대한 내 생각은 갈피 메모([Bookmark.memo])
  final String? memo;

  /// 내 태그(2026-11-30 사용자 '태그 느낌으로 유저가 추가하고 필터에서 복수 선택'): 붙인 차례, 같은 이름 없이
  final List<String> tags;

  /// 고친 사본: 별점·감상·현재 쪽·갈피 색은 null을 주면 비운다(주지 않으면 그대로)
  MyBook patch(
          {ReadStatus? status,
          Object? rating = _keep,
          Object? note = _keep,
          Object? currentPage = _keep,
          Object? ribbonColor = _keep,
          Object? hiddenAt = _keep,
          String? bindingId,
          List<String>? tags,
          Object? shelfHeightMm = _keep,
          Object? shelfThickMm = _keep,
          Object? memo = _keep,
          required String updatedAt}) =>
      MyBook(
        id: id,
        editionId: editionId,
        status: status ?? this.status,
        createdAt: createdAt,
        updatedAt: updatedAt,
        rating: identical(rating, _keep) ? this.rating : rating as num?,
        note: identical(note, _keep) ? this.note : note as String?,
        ribbonColor: identical(ribbonColor, _keep) ? this.ribbonColor : ribbonColor as String?,
        currentPage: identical(currentPage, _keep) ? this.currentPage : currentPage as num?,
        bindingId: bindingId ?? this.bindingId,
        hiddenAt: identical(hiddenAt, _keep) ? this.hiddenAt : hiddenAt as String?,
        tags: tags ?? this.tags,
        shelfHeightMm: identical(shelfHeightMm, _keep) ? this.shelfHeightMm : shelfHeightMm as num?,
        shelfThickMm: identical(shelfThickMm, _keep) ? this.shelfThickMm : shelfThickMm as num?,
        memo: identical(memo, _keep) ? this.memo : memo as String?,
      );

  /// 연도 책장에서 그때 값으로 본 사본(숨김 표시는 뺀다, 지금 앱 bookcaseLibrary). 메모 · 태그는 남긴 적 없으면(null) 지금 값
  MyBook asOf({required ReadStatus status, num? rating, String? note, String? ribbonColor, num? currentPage, String? bindingId, String? memo, List<String>? tags}) => MyBook(
        id: id,
        editionId: editionId,
        status: status,
        createdAt: createdAt,
        updatedAt: updatedAt,
        rating: rating,
        note: note,
        ribbonColor: ribbonColor,
        currentPage: currentPage,
        bindingId: bindingId,
        tags: tags ?? this.tags,
        shelfHeightMm: shelfHeightMm,
        shelfThickMm: shelfThickMm,
        memo: memo == null ? this.memo : (memo.isEmpty ? null : memo),
      );

  /// 상태·현재 쪽을 바꾼 사본
  MyBook copyWith({ReadStatus? status, num? currentPage, required String updatedAt}) => MyBook(
        id: id,
        editionId: editionId,
        status: status ?? this.status,
        createdAt: createdAt,
        updatedAt: updatedAt,
        rating: rating,
        note: note,
        ribbonColor: ribbonColor,
        currentPage: currentPage ?? this.currentPage,
        bindingId: bindingId,
        hiddenAt: hiddenAt,
        tags: tags,
        shelfHeightMm: shelfHeightMm,
        shelfThickMm: shelfThickMm,
        memo: memo,
      );

  Json toJson() {
    final b = <String, Object?>{'id': id, 'editionId': editionId, 'status': status.name, 'createdAt': createdAt, 'updatedAt': updatedAt};
    _put(b, 'rating', rating);
    _put(b, 'note', note);
    _put(b, 'ribbonColor', ribbonColor);
    _put(b, 'currentPage', currentPage);
    _put(b, 'bindingId', bindingId);
    _put(b, 'hiddenAt', hiddenAt);
    if (tags.isNotEmpty) b['tags'] = tags;
    _put(b, 'shelfHeightMm', shelfHeightMm);
    _put(b, 'shelfThickMm', shelfThickMm);
    _put(b, 'memo', memo);
    return b;
  }
}

class Round {
  Round({required this.id, required this.myBookId, required this.index, required this.createdAt, required this.updatedAt, this.startedAt, this.finishedAt, this.paused = false});
  final String id, myBookId, createdAt, updatedAt;
  final int index;

  /// YYYY-MM-DD. finishedAt이 있으면 이 회차는 완독
  final String? startedAt, finishedAt;
  final bool paused;

  /// 날짜·보류만 바꾼 사본(startedAt·finishedAt에 null을 주면 비운다)
  Round copyWith({Object? startedAt = _keep, Object? finishedAt = _keep, bool? paused, required String updatedAt}) => Round(
        id: id,
        myBookId: myBookId,
        index: index,
        createdAt: createdAt,
        updatedAt: updatedAt,
        startedAt: identical(startedAt, _keep) ? this.startedAt : startedAt as String?,
        finishedAt: identical(finishedAt, _keep) ? this.finishedAt : finishedAt as String?,
        paused: paused ?? this.paused,
      );

  Json toJson() {
    final o = <String, Object?>{'id': id, 'myBookId': myBookId, 'index': index, 'createdAt': createdAt, 'updatedAt': updatedAt};
    _put(o, 'startedAt', startedAt);
    _put(o, 'finishedAt', finishedAt);
    if (paused) o['paused'] = true;
    return o;
  }
}

class Session {
  Session({
    required this.id,
    required this.startedAt,
    required this.endedAt,
    required this.durationMs,
    required this.createdAt,
    required this.updatedAt,
    this.myBookId,
    this.roundId,
    this.startPage,
    this.pagesRead,
    this.memo,
  });
  final String id, startedAt, endedAt, createdAt, updatedAt;
  final num durationMs;
  final String? myBookId, roundId, memo;
  final num? startPage, pagesRead;

  Json toJson() {
    final s = <String, Object?>{'id': id, 'startedAt': startedAt, 'endedAt': endedAt, 'durationMs': durationMs, 'createdAt': createdAt, 'updatedAt': updatedAt};
    _put(s, 'myBookId', myBookId);
    _put(s, 'roundId', roundId);
    _put(s, 'startPage', startPage);
    _put(s, 'pagesRead', pagesRead);
    _put(s, 'memo', memo);
    return s;
  }
}

class Bookmark {
  Bookmark({
    required this.id,
    required this.myBookId,
    required this.text,
    required this.createdAt,
    required this.updatedAt,
    this.page,
    this.memo,
    this.photoUri,
    this.photoRatio,
    this.sessionId,
    this.savedAt,
    this.boardX,
    this.boardY,
    this.boardRot,
    this.boardW,
  });
  final String id, myBookId, text, createdAt, updatedAt;
  final num? page, photoRatio, boardX, boardY, boardRot, boardW;
  final String? memo, photoUri, sessionId, savedAt;

  /// 내용 고친 사본(쪽·메모·사진은 null을 주면 비운다)
  Bookmark edit({required String text, Object? page = _keep, Object? memo = _keep, Object? photoUri = _keep, Object? photoRatio = _keep, required String updated}) => Bookmark(
        id: id,
        myBookId: myBookId,
        text: text,
        createdAt: createdAt,
        updatedAt: updated,
        page: identical(page, _keep) ? this.page : page as num?,
        memo: identical(memo, _keep) ? this.memo : memo as String?,
        photoUri: identical(photoUri, _keep) ? this.photoUri : photoUri as String?,
        photoRatio: identical(photoRatio, _keep) ? this.photoRatio : photoRatio as num?,
        sessionId: sessionId,
        savedAt: savedAt,
        boardX: boardX,
        boardY: boardY,
        boardRot: boardRot,
        boardW: boardW,
      );

  /// 독서 기록 연결만 비운 사본(그 기록을 지웠을 때)
  Bookmark withoutSession(String updated) => Bookmark(
        id: id,
        myBookId: myBookId,
        text: text,
        createdAt: createdAt,
        updatedAt: updated,
        page: page,
        memo: memo,
        photoUri: photoUri,
        photoRatio: photoRatio,
        savedAt: savedAt,
        boardX: boardX,
        boardY: boardY,
        boardRot: boardRot,
        boardW: boardW,
      );

  /// 보드 자리를 바꾼 사본(폭은 주지 않으면 그대로)
  Bookmark withBoard(num x, num y, num rot, String updated, {num? w}) => Bookmark(
        id: id,
        myBookId: myBookId,
        text: text,
        createdAt: createdAt,
        updatedAt: updated,
        page: page,
        memo: memo,
        photoUri: photoUri,
        photoRatio: photoRatio,
        sessionId: sessionId,
        savedAt: savedAt,
        boardX: x,
        boardY: y,
        boardRot: rot,
        boardW: w ?? boardW,
      );

  /// 아껴둔 때를 바꾼 사본(null이면 아껴둔 표시를 뺀다)
  Bookmark withSaved(String? at, String updated) => Bookmark(
        id: id,
        myBookId: myBookId,
        text: text,
        createdAt: createdAt,
        updatedAt: updated,
        page: page,
        memo: memo,
        photoUri: photoUri,
        photoRatio: photoRatio,
        sessionId: sessionId,
        savedAt: at,
        boardX: boardX,
        boardY: boardY,
        boardRot: boardRot,
        boardW: boardW,
      );

  Json toJson() {
    final m = <String, Object?>{'id': id, 'myBookId': myBookId, 'text': text, 'createdAt': createdAt, 'updatedAt': updatedAt};
    _put(m, 'page', page);
    _put(m, 'memo', memo);
    _put(m, 'photoUri', photoUri);
    _put(m, 'photoRatio', photoRatio);
    _put(m, 'sessionId', sessionId);
    _put(m, 'savedAt', savedAt);
    _put(m, 'boardX', boardX);
    _put(m, 'boardY', boardY);
    _put(m, 'boardRot', boardRot);
    _put(m, 'boardW', boardW);
    return m;
  }
}

/// 긴 감상(2026-11-16 기록 > 감상): 책 한 권에 여러 편 쓸 수 있는 긴 글. 별점·한 줄 감상(MyBook.note)·갈피 메모·독서 메모와 따로 둔다(덮거나 합치지 않는다).
/// 제목은 고르지 않아도 된다(없으면 본문 첫 부분을 미리보기로)
class Essay {
  Essay({required this.id, required this.myBookId, required this.body, required this.createdAt, required this.updatedAt, this.title, this.photos = const []});
  final String id, myBookId, body, createdAt, updatedAt;
  final String? title;

  /// 감상에 붙인 사진(2026-11-30 사용자 '감상평 → 이미지 기록 추가'): 붙인 차례, 앱 보관 폴더 파일과 가로/세로 비율
  final List<EssayPhoto> photos;

  /// 제목·본문·사진을 고친 사본(제목을 비우면 null, 사진은 주지 않으면 그대로)
  Essay edit({String? title, required String body, List<EssayPhoto>? photos, required String updated}) => Essay(
      id: id,
      myBookId: myBookId,
      title: (title ?? '').trim().isEmpty ? null : title!.trim(),
      body: body,
      photos: photos ?? this.photos,
      createdAt: createdAt,
      updatedAt: updated);

  Json toJson() {
    final m = <String, Object?>{'id': id, 'myBookId': myBookId, 'body': body, 'createdAt': createdAt, 'updatedAt': updatedAt};
    _put(m, 'title', title);
    if (photos.isNotEmpty) m['photos'] = [for (final p in photos) p.toJson()];
    return m;
  }
}

/// 감상 사진 한 장: 앱 보관 폴더 파일(file://)과 가로/세로 비율
class EssayPhoto {
  const EssayPhoto(this.uri, [this.ratio]);
  final String uri;
  final num? ratio;

  Json toJson() => {'uri': uri, if (ratio != null) 'ratio': ratio};

  @override
  bool operator ==(Object other) => other is EssayPhoto && other.uri == uri && other.ratio == ratio;

  @override
  int get hashCode => Object.hash(uri, ratio);
}

/// 감상 한 편에 붙일 수 있는 사진 수
const essayPhotoMax = 10;

// 기록 한도(2026-12-02 사용자 '갯수제한 필요하지 않나' → '제한을 걸어야 하는 건 맞는 거 같아'): 보통 쓰는 사람은 닿지 않는 넉넉한 값.
// 서버(server/internal/server/limits.go)는 조금 더 넉넉히 막는다(서버 한도를 넘으면 동기화가 멈추니 앱이 먼저 막는다)

/// 개수(지운 것은 세지 않는다)
const bookMax = 20000;
const bookmarkMax = 100000;
const essayMax = 10000;

/// 글 칸 길이(글자 = 코드 포인트, 문의하기와 같이 센다). 넘으면 칸 아래 안내하고 저장을 막는다(붙여 넣은 글을 자르지 않는다)
const markTextMax = 5000;
const markMemoMax = 2000;
const essayTitleMax = 100;
const essayBodyMax = 20000;
const readingMemoMax = 2000;
const bookMemoMax = 5000;

/// 책 직접 추가 · 책 정보 고치기의 글 칸(제목 · 저자 · 출판사)
const bookFieldMax = 200;

/// 글이 한도를 넘었는지
bool overLimit(String s, int max) => s.runes.length > max;

/// 한도까지만 남긴다(묻지 않고 저장하는 길: 독서 끝 화면을 나갈 때)
String clipText(String s, int max) => overLimit(s, max) ? String.fromCharCodes(s.runes.take(max)) : s;

/// 1234567 → '1,234,567'
String groupDigits(int n) => n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

/// 개수 한도 안내: (20000, '권') → '2만 권', (1500, '개') → '1,500개'
String countText(int n, String unit) => n >= 10000 && n % 10000 == 0 ? '${n ~/ 10000}만 $unit' : '${groupDigits(n)}$unit';

/// 태그 한 개의 글자 수(코드 포인트)와 책 한 권의 태그 수
const tagMaxChars = 20;
const tagMaxPerBook = 30;

/// 태그 이름 다듬기: 앞뒤 빈칸 · 앞의 '#' 빼고, 안 빈칸은 하나로. 비거나 너무 길면 null
String? tidyTag(String raw) {
  final t = raw.trim().replaceFirst(RegExp(r'^#+'), '').trim().replaceAll(RegExp(r'\s+'), ' ');
  if (t.isEmpty) return null;
  final r = t.runes.toList();
  return r.length > tagMaxChars ? String.fromCharCodes(r.take(tagMaxChars)) : t;
}

/// 서재 전체 태그(이름 차례 없이 많이 쓴 차례, 같으면 가나다)와 붙은 책 수(숨긴 책 빼고)
List<({String name, int count})> libraryTags(Library lib) {
  final n = <String, int>{};
  for (final b in lib.books.values) {
    if (b.hiddenAt != null) continue;
    for (final t in b.tags) {
      n[t] = (n[t] ?? 0) + 1;
    }
  }
  final out = [for (final e in n.entries) (name: e.key, count: e.value)];
  out.sort((a, b) => a.count != b.count ? b.count.compareTo(a.count) : a.name.compareTo(b.name));
  return out;
}

/// 감상 목록에 보일 제목: 쓴 제목, 없으면 본문 첫 줄(길면 줄임)
String essayHeadline(Essay e, [int max = 40]) {
  final t = e.title?.trim() ?? '';
  if (t.isNotEmpty) return t;
  final first = e.body.trim().split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '').trim();
  // 글자(코드 포인트) 단위로 자른다(그림 글자가 반으로 갈리지 않게)
  final r = first.runes;
  return r.length > max ? '${String.fromCharCodes(r.take(max))}…' : first;
}

/// 감상 목록 미리보기 글: 제목이 있으면 본문 앞부분, 없으면 첫 줄 다음부터(제목 자리에 첫 줄을 이미 썼다)
String essayPreview(Essay e) {
  final body = e.body.trim();
  if ((e.title?.trim() ?? '').isNotEmpty) return body.replaceAll(RegExp(r'\s*\n+\s*'), ' ');
  final lines = body.split('\n').where((l) => l.trim().isNotEmpty).toList();
  if (lines.isEmpty) return '';
  final rest = lines.skip(1).join(' ').trim();
  // 첫 줄이 제목 자리에서 잘렸으면 첫 줄부터 보인다
  return rest.isEmpty ? (lines.first.trim().runes.length > 40 ? lines.first.trim() : '') : rest;
}

class Binding {
  Binding({
    required this.id,
    required this.myBookId,
    required this.spineColor,
    required this.motif,
    required this.source,
    required this.status,
    required this.seed,
    required this.createdAt,
    required this.updatedAt,
    this.inkColor,
    this.accentColor,
    this.layout,
    this.material,
    this.coverArtUri,
    this.coverArtId,
    this.spineArtUri,
  });
  final String id, myBookId, spineColor, motif, source, status, createdAt, updatedAt;
  final num seed;
  final String? inkColor, accentColor, layout, material, coverArtUri, coverArtId, spineArtUri;

  /// 고친 때만 바꾼 사본
  Binding renewed(String updated) => copyAs(id, myBookId, updated);

  /// 다른 id·책으로 옮긴 같은 장정(연도 책장의 그해 장정 복사본)
  Binding copyAs(String newId, String bookId, [String? updated]) => Binding(
        id: newId,
        myBookId: bookId,
        spineColor: spineColor,
        motif: motif,
        source: source,
        status: status,
        seed: seed,
        createdAt: createdAt,
        updatedAt: updated ?? updatedAt,
        inkColor: inkColor,
        accentColor: accentColor,
        layout: layout,
        material: material,
        coverArtUri: coverArtUri,
        coverArtId: coverArtId,
        spineArtUri: spineArtUri,
      );

  /// 책 색·글자색·강조색만 바꾼 사본
  Binding withColors(String spine, String ink, String accent, String updated) => Binding(
        id: id,
        myBookId: myBookId,
        spineColor: spine,
        motif: motif,
        source: source,
        status: status,
        seed: seed,
        createdAt: createdAt,
        updatedAt: updated,
        inkColor: ink,
        accentColor: accent,
        layout: layout,
        material: material,
        coverArtUri: coverArtUri,
        coverArtId: coverArtId,
        spineArtUri: spineArtUri,
      );

  Json toJson() {
    final b = <String, Object?>{
      'id': id, 'myBookId': myBookId, 'spineColor': spineColor, 'motif': motif, 'source': source, 'status': status, 'seed': seed,
      'createdAt': createdAt, 'updatedAt': updatedAt, //
    };
    _put(b, 'inkColor', inkColor);
    _put(b, 'accentColor', accentColor);
    _put(b, 'layout', layout);
    _put(b, 'material', material);
    _put(b, 'coverArtUri', coverArtUri);
    _put(b, 'coverArtId', coverArtId);
    _put(b, 'spineArtUri', spineArtUri);
    return b;
  }
}

/// 서재 한 벌(종류마다 id → 항목)
class Library {
  Library({Map<String, Edition>? editions, Map<String, MyBook>? books, Map<String, Round>? rounds, Map<String, Session>? sessions,
      Map<String, Bookmark>? bookmarks, Map<String, Binding>? bindings, Map<String, Essay>? essays})
      : editions = editions ?? {},
        books = books ?? {},
        rounds = rounds ?? {},
        sessions = sessions ?? {},
        bookmarks = bookmarks ?? {},
        bindings = bindings ?? {},
        essays = essays ?? {};
  final Map<String, Edition> editions;
  final Map<String, MyBook> books;
  final Map<String, Round> rounds;
  final Map<String, Session> sessions;
  final Map<String, Bookmark> bookmarks;
  final Map<String, Binding> bindings;

  /// 긴 감상(Flutter만: 지금 앱에는 없다)
  final Map<String, Essay> essays;

  /// 몇 가지 표만 바꾼 새 서재(나머지는 같은 표를 함께 쓴다)
  Library copy({Map<String, Edition>? editions, Map<String, MyBook>? books, Map<String, Round>? rounds, Map<String, Session>? sessions,
          Map<String, Bookmark>? bookmarks, Map<String, Binding>? bindings, Map<String, Essay>? essays}) =>
      Library(
        editions: editions ?? this.editions,
        books: books ?? this.books,
        rounds: rounds ?? this.rounds,
        sessions: sessions ?? this.sessions,
        bookmarks: bookmarks ?? this.bookmarks,
        bindings: bindings ?? this.bindings,
        essays: essays ?? this.essays,
      );

  // 감상은 있을 때만 적는다(지금 앱 서재와 같은 모양으로 견주는 시험·지금 앱 백업 형식 그대로)
  Json toJson() => {
        'editions': {for (final e in editions.entries) e.key: e.value.toJson()},
        'books': {for (final e in books.entries) e.key: e.value.toJson()},
        'rounds': {for (final e in rounds.entries) e.key: e.value.toJson()},
        'sessions': {for (final e in sessions.entries) e.key: e.value.toJson()},
        'bookmarks': {for (final e in bookmarks.entries) e.key: e.value.toJson()},
        'bindings': {for (final e in bindings.entries) e.key: e.value.toJson()},
        if (essays.isNotEmpty) 'essays': {for (final e in essays.entries) e.key: e.value.toJson()},
      };
}

// ---------- 날짜·기간 ----------
String _p2(int n) => n.toString().padLeft(2, '0');

/// 기기 현지 날짜(YYYY-MM-DD)
String today([DateTime? d]) {
  final t = (d ?? DateTime.now()).toLocal();
  return '${t.year}-${_p2(t.month)}-${_p2(t.day)}';
}

/// 기간(YYYY-MM-DD, 양끝 포함)
class Period {
  const Period(this.from, this.to);
  final String from;
  final String to;
}

Period monthPeriod(int y, int m) {
  final last = DateTime(y, m + 1, 0).day;
  return Period('$y-${_p2(m)}-01', '$y-${_p2(m)}-${_p2(last)}');
}

Period yearPeriod(int y) => Period('$y-01-01', '$y-12-31');

bool _inPeriod(String? day, Period p) => day != null && day.compareTo(p.from) >= 0 && day.compareTo(p.to) <= 0;

final _sessionDays = Expando<String>();
final _markDays = Expando<String>();

/// 세션 날짜: 기기 현지 날짜(시작 시각 기준)
String sessionDay(Session s) => _sessionDays[s] ??= today(DateTime.parse(s.startedAt));

/// 갈피 날짜: 만든 시각의 기기 현지 날짜
String bookmarkDay(Bookmark m) => _markDays[m] ??= today(DateTime.parse(m.createdAt));

/// 책의 회차들(1회차부터)
List<Round> roundsOf(Library lib, String myBookId) {
  final list = [for (final r in lib.rounds.values) if (r.myBookId == myBookId) r];
  list.sort((a, b) => a.index.compareTo(b.index));
  return list;
}

Round? currentRound(Library lib, String myBookId) {
  final r = roundsOf(lib, myBookId);
  return r.isEmpty ? null : r.last;
}

class PeriodStats {
  const PeriodStats(this.completedBooks, this.completedRounds, this.rereads, this.readMs, this.sessions, this.bookmarkCount, this.booksRead);
  final List<String> completedBooks;
  int get completedCount => completedBooks.length;
  final int completedRounds;
  final int rereads;
  final num readMs;
  final List<Session> sessions;
  final int bookmarkCount;
  final List<String> booksRead;
}

/// 기간 통계. bookId를 주면 그 책만. 완독 권수(같은 책 여러 번 완독도 1권)·완독 회차 수·재독 횟수를 따로 센다
PeriodStats periodStats(Library lib, Period p, [String? bookId]) {
  bool mine(String? id) => id != null && lib.books.containsKey(id) && (bookId == null || id == bookId);
  final finished = [for (final r in lib.rounds.values) if (_inPeriod(r.finishedAt, p) && mine(r.myBookId)) r];
  final completedBooks = <String>[];
  for (final r in finished) {
    if (!completedBooks.contains(r.myBookId)) completedBooks.add(r.myBookId);
  }
  final rereads = finished.where((r) => r.index > 1).length;
  final sessions = [
    for (final s in lib.sessions.values)
      if (_inPeriod(sessionDay(s), p) && (bookId == null || s.myBookId == bookId)) s,
  ]..sort((a, b) => b.startedAt.compareTo(a.startedAt));
  final readMs = sessions.fold<num>(0, (a, s) => a + s.durationMs);
  final bookmarks = lib.bookmarks.values.where((b) => _inPeriod(bookmarkDay(b), p) && mine(b.myBookId)).length;
  final touched = <String>[...completedBooks];
  void touch(String id) {
    if (!touched.contains(id)) touched.add(id);
  }

  for (final s in sessions) {
    if (mine(s.myBookId)) touch(s.myBookId!);
  }
  for (final r in lib.rounds.values) {
    if (!mine(r.myBookId) || r.startedAt == null) continue;
    final end = r.finishedAt ?? '9999-12-31';
    if (r.startedAt!.compareTo(p.to) <= 0 && end.compareTo(p.from) >= 0) touch(r.myBookId);
  }
  return PeriodStats(completedBooks, finished.length, rereads, readMs, sessions, bookmarks, touched);
}

/// 달력에 있는 날짜인지(YYYY-MM-DD)
bool isDay(String v) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(v);
  if (m == null) return false;
  final y = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), d = int.parse(m.group(3)!);
  final t = DateTime(y, mo, d);
  return t.year == y && t.month == mo && t.day == d;
}

num bookReadMs(Library lib, String myBookId) => lib.sessions.values.fold<num>(0, (a, s) => a + (s.myBookId == myBookId ? s.durationMs : 0));

/// 책의 갈피(최근 것부터)
List<Bookmark> bookmarksOf(Library lib, String myBookId) =>
    [for (final b in lib.bookmarks.values) if (b.myBookId == myBookId) b]..sort((a, b) => b.createdAt.compareTo(a.createdAt));

int completions(Library lib, String myBookId) => roundsOf(lib, myBookId).where((r) => r.finishedAt != null).length;

/// 완독 연도(가장 최근 완독 회차의 연도)
int? finishedYear(Library lib, String myBookId) {
  final f = roundsOf(lib, myBookId).where((r) => r.finishedAt != null).toList();
  return f.isEmpty ? null : int.parse(f.last.finishedAt!.substring(0, 4));
}

/// 초까지: 20초, 1분 20초, 1시간 2분 3초
String formatDurationPrecise(num ms) {
  final t = math.max(0, (ms / 1000 + 0.5).floor());
  final h = t ~/ 3600, m = (t % 3600) ~/ 60, sec = t % 60;
  return [if (h > 0) '$h시간', if (m > 0) '$m분', if (sec > 0 || (h == 0 && m == 0)) '$sec초'].join(' ');
}

String formatDuration(num ms) {
  final m = (ms / 60000).floor();
  final h = m ~/ 60;
  if (h > 0) return '$h시간 ${m % 60}분';
  if (m > 0) return '$m분';
  return ms > 0 ? '1분 미만' : '0분';
}

/// 지난 시간: 1분이 안 되면 초까지('45초'), 그 밖은 분까지('3분'). 독서 끝 · 책 바꾸기 · 통계가 같이 쓴다(같은 식이 세 곳에 있었다)
String formatDurationShort(num ms) => ms < 60000 ? formatDurationPrecise(ms) : formatDuration(ms);

/// 작가 줄: 여러 작가는 쉼표로('클레어 키건, 홍한별'). 책 줄 · 책 정보 · 공유 그림이 모두 이것을 쓴다
String authorLine(List<String> authors) => authors.join(', ');

/// 책 색 표(장정이 없을 때 첫 색)
const spinePalette = ['#3D5F57', '#1D426B', '#BE5D47', '#893E41', '#B5C7D7', '#F8C69F', '#E39E8A', '#4E6B60', '#F7E8D5', '#FAEDDE', '#6B5B7A', '#C9A46A'];

/// 책장 책의 책 색(지금 앱 toShelfBook themeColor): 장정 책등 색 → 판본 장정 바탕색 → 첫 색
String themeColorOf(Library lib, String myBookId) {
  final b = lib.books[myBookId];
  final bd = b?.bindingId == null ? null : lib.bindings[b!.bindingId];
  final e = b == null ? null : lib.editions[b.editionId];
  return bd?.spineColor ?? e?.art?.baseColor ?? spinePalette[0];
}
