// 알림(내 정보 > 알림): 결제 고지가 쌓이는 알림함(ADR-0003 L8: 앱 안 알림함이 고지의 기준. 앱을 열면 반드시 볼 수 있어야 한다).
// 창으로 한 번 뜨고 사라지는 안내와 달리, 닫은 뒤에도 다시 볼 수 있다. 서버에 보낸 기록이 남는다(L11).
// 결제 고지에는 혜택 홍보나 권유를 섞지 않는다. 화면을 열면 전부 읽음으로 표시한다.
// 운영자가 올린 안내(홈 팝업)도 여기에 남는다(2026-12-17 사용자 '이런 거 띄우면 … 알람에 기록되고 누르면 페이지 따로'): 한 줄을 누르면 그 안내의
// 페이지(features/home/news_screen.dart). 새해 책장 안내(12월 25일 ~ 1월, store/year_notice)도 한 줄: 남긴 뒤에는 누르면 그해 책장으로 간다. 구매를 권하는 팝업(스토어로 보내는 것)은 서버가 빼고 준다(popups.go inbox, ADR-0003 L7)
library;

import 'package:flutter/material.dart';

import '../../services/iap.dart' show IapNotice, IapNoticesUnavailable, fetchIapNotices, markIapNoticesRead;
import '../../services/popup.dart';
import '../../store/entitlement_store.dart' show EntitlementStore;
import '../../store/year_notice.dart' show YearNotices;
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../home/news_screen.dart';
import '../home/year_notice_dialog.dart' show goYearShelf;
import 'notice.dart';
import 'subscription_screen.dart' show iapDate, openSubscription;

/// 안 읽은 알림 수: 결제 고지 + 운영자 안내 + 새해 책장 안내. 책장 머리 종의 빨간 점과 내 정보 '새 알림 N개'
int get unreadAlerts => EntitlementStore.instance.unreadNotices + newsUnread.value + (YearNotices.instance.unread ? 1 : 0);
final Listenable unreadAlertsChanged = Listenable.merge([EntitlementStore.instance, newsUnread, YearNotices.instance]);

Future<void> openNotices(BuildContext context) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/me/notices'), builder: (_) => const NoticesScreen()));

class NoticesScreen extends StatefulWidget {
  const NoticesScreen({super.key, this.items, this.news});

  /// 시험에서 서버 없이 넣는 목록(결제 고지 · 운영자 안내)
  final List<IapNotice>? items;
  final List<HomePopup>? news;

  @override
  State<NoticesScreen> createState() => _NoticesScreenState();
}

class _NoticesScreenState extends State<NoticesScreen> {
  List<IapNotice>? _items;
  List<HomePopup>? _news;

  /// 둘 중 하나라도 못 받았다. 받은 쪽은 그대로 보이고 아래에 다시 시도를 둔다
  bool _failed = false;

  /// 새해 책장 안내와, 이 화면을 열 때 안 읽은 것이었는지(열면 읽은 것이 되지만 점은 그대로 보인다)
  final _year = YearNotices.instance.current;
  final _yearUnread = YearNotices.instance.unread;

  /// 이 화면에서 열어 본 안내: 돌아오면 점이 없다
  final _opened = <int>{};

  void _open(HomePopup p) {
    openNews(context, p);
    setState(() => _opened.add(p.id));
  }

  @override
  void initState() {
    super.initState();
    _items = widget.items;
    _news = widget.news ?? (widget.items == null ? null : const []);
    if (_items == null) _load();
    // 종의 점이 바로 사라지게. 그리는 중에 알리지 않으려고 첫 화면 뒤에
    WidgetsBinding.instance.addPostFrameCallback((_) => YearNotices.instance.markRead());
  }

  Future<void> _load() async {
    setState(() => _failed = false);
    final (list, news) = await (_fetchItems(), _fetchNews()).wait;
    if (!mounted) return;
    setState(() {
      _items = list ?? _items;
      _news = news ?? _news;
      _failed = list == null || news == null;
    });
    // 목록을 본 것으로 친다. 이 화면에는 방금까지 안 읽었던 표시를 그대로 둔다(무엇이 새것인지 보이게)
    if (list != null && list.any((n) => n.unread)) markIapNoticesRead();
    for (final p in news ?? const <HomePopup>[]) {
      if (!p.unread) continue;
      markNewsSeen(p);
      logPopup(p.id, 'read').ignore();
    }
  }

  // 통신 오류면 null: 다시 시도를 보인다
  static Future<List<IapNotice>?> _fetchItems() async {
    try {
      return await fetchIapNotices();
    } on IapNoticesUnavailable {
      return null;
    }
  }

  static Future<List<HomePopup>?> _fetchNews() async {
    try {
      return await fetchNews();
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 결제 고지와 운영자 안내를 한 줄로 섞어 최근 것부터(같은 때면 결제 고지가 위). 날짜를 모르는 것은 맨 아래
    final rows = <(DateTime?, Widget)>[
      if (_year case final n?)
        (n.from, _Row(topic: NoticeTopic.bookcase, title: n.title, notes: n.body.split('\n\n'), at: n.from, unread: _yearUnread, onPress: n.action == null ? null : () => goYearShelf(context, n.year))),
      for (final n in _items ?? const <IapNotice>[])
        if (n.card case final c?) (n.createdAt, _Row(topic: c.topic, title: c.title, facts: c.facts, notes: c.notes, at: n.createdAt, unread: n.unread)),
      for (final p in _news ?? const <HomePopup>[])
        (p.at, _Row(topic: NoticeTopic.news, title: p.inbox.title, notes: [if (p.inbox.body.isNotEmpty) p.inbox.body], clip: true, at: p.at, unread: p.unread && !_opened.contains(p.id), onPress: () => _open(p))),
    ];
    final order = [for (var i = 0; i < rows.length; i++) i]
      ..sort((a, b) {
        final (x, y) = (rows[a].$1, rows[b].$1);
        final c = x == null || y == null ? (x == null ? 1 : 0) - (y == null ? 1 : 0) : y.compareTo(x);
        return c != 0 ? c : a - b;
      });
    return Screen(title: '알림', children: [
      if (_items == null && _news == null && !_failed)
        const Padding(padding: EdgeInsets.only(top: Space.section), child: Loading())
      else if (rows.isEmpty && !_failed)
        Padding(padding: const EdgeInsets.only(top: Space.s, bottom: Space.item), child: WordText('받은 알림이 없어요.', style: AppType.body)),
      // 상자 대신 여백과 옅은 선으로 나눈다(DESIGN 1장)
      for (final (k, i) in order.indexed) ...[if (k > 0) const Hairline(), rows[i].$2],
      if (rows.isNotEmpty) const Hairline(),
      if (_failed) ...[
        Padding(padding: const EdgeInsets.only(top: Space.s, bottom: Space.item), child: WordText(rows.isEmpty ? '알림을 불러오지 못했어요.' : '알림 일부를 불러오지 못했어요.', style: AppType.body)),
        Btn(label: '다시 시도', kind: 'secondary', size: 'l', onPress: _load),
      ],
      const SizedBox(height: Space.item),
      WordText('결제와 구독 안내, 새 소식이 여기에 남아요.', style: AppType.sub),
      TextLink(label: '구독 관리 열기', start: true, onPress: () => openSubscription(context)),
    ]);
  }
}

/// 알림 하나: 위 줄에 종류(아이콘 · 이름)와 날짜, 제목, 이름 · 값 줄, 나머지 안내.
/// 누르면 열리는 것은 오른쪽 꺾쇠. clip이면 안내를 두 줄까지(나머지는 페이지에서), 결제 고지는 다 보인다
class _Row extends StatelessWidget {
  const _Row({required this.topic, required this.title, this.facts = const [], this.notes = const [], this.clip = false, required this.at, required this.unread, this.onPress});
  final NoticeTopic topic;
  final String title;
  final List<(String, String)> facts;
  final List<String> notes;
  final bool clip;
  final DateTime? at;
  final bool unread;
  final VoidCallback? onPress;

  @override
  Widget build(BuildContext context) {
    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.rowL),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        // 큰 글씨에서 종류와 날짜가 한 줄에 안 들어가면 날짜가 아래로 내려간다
        Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: Space.s, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            LucideIcon(topic.icon, size: IconSize.small, color: AppColors.icon),
            const SizedBox(width: Space.xs),
            Text(topic.label, style: AppType.caption),
            // 안 읽은 것: 작은 점
            if (unread) Padding(padding: const EdgeInsets.only(left: Space.s), child: Container(width: 8, height: 8, decoration: const BoxDecoration(color: AppColors.accent, shape: BoxShape.circle))),
          ]),
          if (at != null) Text(iapDate(at!), style: AppType.caption),
        ]),
        const SizedBox(height: Space.xs),
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              WordText(title, style: AppType.rowStrong),
              if (facts.isNotEmpty) Padding(padding: const EdgeInsets.only(top: Space.s), child: _Facts(facts)),
              for (final (i, note) in notes.indexed)
                Padding(
                  padding: EdgeInsets.only(top: i == 0 ? Space.s : Space.xs),
                  child: WordText(note, style: AppType.sub, maxLines: clip ? 2 : null, overflow: clip ? TextOverflow.ellipsis : null),
                ),
            ]),
          ),
          if (onPress != null) const Padding(padding: EdgeInsets.only(left: Space.s), child: Chevron()),
        ]),
      ]),
    );
    return Semantics(
      container: true,
      button: onPress != null,
      onTap: onPress,
      label: [if (unread) '새 알림', topic.label, title, for (final (name, value) in facts) '$name $value', ...notes, if (at != null) iapDate(at!)].join(', '),
      excludeSemantics: true,
      child: onPress == null ? body : Pressable(onPress: onPress, dim: true, bleed: Space.page, child: body),
    );
  }
}

/// 이름 · 값 줄. 값은 가장 긴 이름에 맞춰 한 줄로 선다. 이름이 폭의 3분의 1을 넘는 큰 글씨면 값을 이름 아래에 둔다
class _Facts extends StatelessWidget {
  const _Facts(this.facts);
  final List<(String, String)> facts;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        var names = 0.0;
        for (final (name, _) in facts) {
          final p = TextPainter(text: TextSpan(text: name, style: AppType.caption), textDirection: TextDirection.ltr, textScaler: MediaQuery.textScalerOf(context), maxLines: 1)..layout();
          if (p.width > names) names = p.width;
          p.dispose();
        }
        final stacked = names > box.maxWidth * 0.35;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          for (final (i, (name, value)) in facts.indexed)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : Space.xs),
              child: stacked
                  ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [WordText(name, style: AppType.caption), WordText(value, style: AppType.bodySmall)])
                  : Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                      SizedBox(width: names.ceilToDouble() + Space.l, child: Text(name, style: AppType.caption)),
                      Expanded(child: WordText(value, style: AppType.bodySmall)),
                    ]),
            ),
        ]);
      });
}
