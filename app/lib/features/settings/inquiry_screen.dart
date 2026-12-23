// 문의하기(내 정보 › 문의하기, 2026-11-30 사용자 '설정에 문의하기 넣고 db에 누가 언제 어떻게, 하루 최대 3개 00시 기준').
// 종류(고르는 칸 → 하나 고르기 시트) · 내용(여러 줄) · '문의 보내기'. 답장 이메일은 받지 않고 답은 앱 안 '내 문의'에서 읽는다
// (2026-11-30 사용자 댓글 '답장 받을 이메일 없애고 앱 내에서'). 하루 3개(한국 시간 0시에 다시 채워짐)는 서버가 센다:
// 화면은 남은 수를 보이고 다 쓰면 단추를 끈다. 앱 버전과 기기 정보가 함께 간다는 것을 화면에 적는다. 서버에 닿지 못하면 메일로 보내는 길을 남긴다
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/iap.dart' show iapRoute;
import '../../services/inquiry.dart';
import '../../store/draft_store.dart' show Draft, DraftKeys;
import '../../store/entitlement_store.dart';
import '../../ui/alert.dart';
import '../../ui/auto_draft.dart';
import '../../ui/draft_guard.dart';
import '../../ui/feedback.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../book/labels.dart' show dateShort;
import '../iap/subscription_screen.dart' show showRefundSheet, storeName;

const _mail = 'yuntyu01@gmail.com';

/// 메일로 보내기. 메일 앱이 없으면 주소를 알려 준다
Future<void> mailToUs(BuildContext context) async {
  final ok = await launchUrl(Uri.parse('mailto:$_mail')).catchError((_) => false);
  if (ok || !context.mounted) return;
  // '…com로'처럼 주소 끝 조사가 틀려 주소 뒤에 '주소로'를 붙인다(2026-11-20)
  appAlert(context, '메일 앱을 열 수 없어요', '$_mail 주소로 보내 주세요.', [
    const AlertButton('확인', style: AlertStyle.cancel),
    AlertButton('주소 복사', onPress: () {
      Clipboard.setData(const ClipboardData(text: _mail));
      showToast(context, '메일 주소를 복사했어요.');
    }),
  ]);
}

/// 문의하기 열기(내 정보 · 홈 팝업). 서버에 닿지 못할 때 · 사진을 붙이고 싶을 때는 화면 안에서 메일로 보낸다
Future<void> openInquiry(BuildContext context) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/me/inquiry'), builder: (c) => InquiryScreen(mail: () => mailToUs(c))));

class InquiryScreen extends StatefulWidget {
  const InquiryScreen({super.key, required this.mail});
  final VoidCallback mail;

  @override
  State<InquiryScreen> createState() => _InquiryScreenState();
}

class _InquiryScreenState extends State<InquiryScreen> with AutoDraft {
  String _kind = inquiryKinds.first.id;
  String _body = '';
  InquiryQuota? _quota;

  /// 내 문의(답 포함). 처음 열 때 받아 오고, 안 읽은 답이 있으면 읽음으로 알린다
  List<InquiryItem>? _mine;
  bool _sending = false;
  bool _tried = false;
  String? _error;

  // 임시 저장(AutoDraft): 보내기 전까지 종류와 글을 남긴다
  @override
  final String draftKey = DraftKeys.inquiry;

  @override
  Draft? get draft => _body.trim().isEmpty ? null : {'kind': _kind, 'body': _body};

  @override
  void applyDraft(Draft d) {
    if (inquiryKinds.any((k) => k.id == d['kind'])) _kind = d['kind']! as String;
    _body = (d['body'] as String?) ?? '';
  }

  @override
  void resetDraft() {
    _kind = inquiryKinds.first.id;
    _body = '';
    _tried = false;
  }

  int get _left => _quota == null ? 1 : (_quota!.limit - _quota!.used).clamp(0, _quota!.limit);
  bool get _canSend => !_sending && _body.trim().isNotEmpty && _body.trim().runes.length <= inquiryBodyMax && _left > 0;

  @override
  void initState() {
    super.initState();
    _readQuota();
    _loadMine();
  }

  Timer? _refill;

  /// 남은 수를 읽고, 다시 채워지는 때(밤 12시)가 되면 또 읽는다(화면을 연 채 12시를 넘기면 단추가 꺼진 채였다, 2026-12-17 QA)
  Future<void> _readQuota() async {
    try {
      final q = await fetchInquiryQuota();
      if (!mounted) return;
      setState(() => _quota = q);
      _refill?.cancel();
      final wait = q.resetAt?.difference(DateTime.now());
      if (wait != null && !wait.isNegative) _refill = Timer(wait + const Duration(seconds: 2), _readQuota);
    } catch (_) {
      // 남은 수를 못 읽어도 보낼 수는 있다(서버가 다시 센다)
    }
  }

  @override
  void dispose() {
    _refill?.cancel();
    super.dispose();
  }

  Future<void> _loadMine() async {
    try {
      final r = await fetchMyInquiries();
      if (!mounted) return;
      setState(() => _mine = r.items);
      if (r.unread > 0) markInquiryRepliesRead().ignore();
    } catch (_) {
      if (mounted) setState(() => _mine ??= const []);
    }
  }

  Future<void> _send() async {
    setState(() => _tried = true);
    if (!_canSend) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await sendInquiry(kind: _kind, body: _body);
      endDraft();
      if (!mounted) return;
      final nav = Navigator.of(context);
      nav.pop();
      if (nav.mounted) showToast(nav.context, '문의를 보냈어요.');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (isInquiryLimit(e)) _quota = (used: _quota?.limit ?? 3, limit: _quota?.limit ?? 3, resetAt: _quota?.resetAt);
        // 공통 규칙 11장: 쓰던 글이 있는 화면의 실패는 화면 안 글(쓴 글은 그대로)
        _error = isInquiryLimit(e) ? errorText(e) : '문의를 보내지 못했어요. 쓴 글은 그대로 있어요. ${errorText(e)}';
      });
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _pickKind() => showSheet<void>(
        context,
        title: '문의 종류',
        builder: (ctx) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          for (final k in inquiryKinds)
            FilterOption(
              label: k.label,
              selected: _kind == k.id,
              onPress: () {
                setState(() => _kind = k.id);
                Navigator.pop(ctx);
              },
            ),
        ]),
      );

  // 내용 칸 아래 한 줄 왼쪽(2026-12-02 전후 페이지 댓글 '너무 더럽게 설명하고 있어 깔끔하게'): 남은 수만. 하루 한도 · 다시 채워지는 때는 다 썼을 때만
  String get _quotaLine {
    if (_quota == null) return '';
    if (_left == 0) return '오늘은 다 보냈어요. 밤 12시에 다시 보낼 수 있어요.';
    return '오늘 $_left번 더 보낼 수 있어요';
  }

  /// '결제 · 구독'을 고르면: 환불은 스토어가 처리하니 문의 답을 기다리다 늦지 않게 신청하는 곳을 먼저 알린다. 문의는 그대로 보낼 수 있다
  List<Widget> _refundGuide(BuildContext context) {
    final sub = EntitlementStore.instance.subscription;
    final route = sub?.route ?? iapRoute;
    return [
      NoticeText('환불은 ${storeName(route)}에서 신청해 주세요. 결제했는데 기능이 열리지 않는 것 같은 문제는 여기에 적어 주세요.'),
      TextLink(label: '환불 안내 보기', soft: true, start: true, onPress: () => showRefundSheet(context, route, productId: sub?.productId)),
      const SizedBox(height: Space.s),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final count = _body.trim().runes.length;
    final screen = Screen(
      title: '문의하기',
      footer: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Btn(label: '문의 보내기', size: 'xlarge', onPress: _send, busy: _sending, disabled: !_canSend),
      ]),
      children: [
        const SizedBox(height: Space.m),
        ...draftNotice(),
        SelectField(label: '종류', value: inquiryKinds.firstWhere((k) => k.id == _kind).label, placeholder: '종류를 골라 주세요', onPress: _pickKind),
        if (_kind == 'payment') ..._refundGuide(context),
        Field(
          label: '내용',
          value: _body,
          onChange: (t) => setState(() => _body = t),
          placeholder: _kind == 'payment' ? '언제 무엇을 결제했고 어떤 일이 있었는지 적어 주세요' : '어떤 화면에서 무엇을 하다가 어떤 일이 있었는지 적어 주세요',
          multiline: true,
          minHeight: 220,
          bottom: Space.s,
          error: count > inquiryBodyMax ? '$inquiryBodyMax자까지 보낼 수 있어요. 지금 $count자예요.' : _tried && count == 0 ? '내용을 적어 주세요.' : null,
        ),
        // 칸 아래 한 줄: 왼쪽 남은 수 · 오른쪽 글자 수
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: WordText(_quotaLine, style: AppType.caption)),
          const SizedBox(width: Space.s),
          Text('$count/$inquiryBodyMax', style: AppType.caption.tnum),
        ]),
        const SizedBox(height: Space.xs),
        const NoticeText('앱 버전과 기기 정보가 함께 전달돼요.'),
        if (_error != null) NoticeText(_error!, error: true),
        const SizedBox(height: Space.m),
        // 사진을 붙이고 싶거나 서버에 닿지 않을 때(전에 쓰던 메일 문의)
        TextLink(label: '메일로 보내기', icon: 'Mail', soft: true, start: true, onPress: widget.mail),
        // 내 문의: 보낸 문의와 답(최신 먼저). 답이 오면 내 정보 › 문의하기 줄에 '새 답변 N'
        if (_mine != null && _mine!.isNotEmpty) ...[
          const SizedBox(height: Space.block),
          SectionHead(title: '내 문의', count: '${_mine!.length}개'),
          for (final m in _mine!) _InquiryRow(item: m),
        ],
      ],
    );
    return DraftGuard.keep(dirty: () => _body.trim().isNotEmpty && !draftEnded, onKept: () => draftLeft(context), saving: _sending, child: screen);
  }
}

/// 내 문의 한 줄: '종류 | 보낸 날 | 답변 완료 · 답변 대기', 내용(세 줄까지), 답이 있으면 아래 회색 선 상자에 '답변'과 답한 날
class _InquiryRow extends StatelessWidget {
  const _InquiryRow({required this.item});
  final InquiryItem item;

  @override
  Widget build(BuildContext context) {
    final reply = item.reply;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.m),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: MetaText([inquiryKindLabel(item.kind), dateShort(item.at.toIso8601String())].join(metaSep), style: AppType.caption, maxLines: 1)),
          Text(reply == null ? '답변 대기' : '답변 완료', style: AppType.caption.copyWith(color: reply == null ? AppColors.inkSoft : AppColors.accent)),
        ]),
        Padding(padding: const EdgeInsets.only(top: Space.xs), child: Text(item.body, maxLines: 3, overflow: TextOverflow.ellipsis, style: AppType.bodySmall)),
        if (reply != null)
          Padding(
            padding: const EdgeInsets.only(top: Space.s),
            child: OutlineBox(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(item.repliedAt == null ? '답변' : '답변 · ${dateShort(item.repliedAt!.toIso8601String())}', style: AppType.caption),
                Padding(padding: const EdgeInsets.only(top: Space.xs), child: SelectableText(reply, style: AppType.bodySmall)),
              ]),
            ),
          ),
      ]),
    );
  }
}

