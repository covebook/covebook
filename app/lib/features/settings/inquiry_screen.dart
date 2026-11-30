// 문의하기(내 정보 › 문의하기, 2026-11-30 사용자 '설정에 문의하기 넣고 db에 누가 언제 어떻게, 하루 최대 3개 00시 기준').
// 종류(고르는 칸 → 하나 고르기 시트) · 내용(여러 줄) · 답장 받을 이메일(선택, 로그인 이메일을 미리 채움) · '문의 보내기'.
// 하루 3개(한국 시간 0시에 다시 채워짐)는 서버가 센다: 화면은 남은 수를 보이고 다 쓰면 단추를 끈다.
// 앱 버전과 기기 종류가 함께 간다는 것을 화면에 적는다. 서버에 닿지 못하면 메일로 보내는 길을 남긴다
library;

import 'package:flutter/material.dart';

import '../../services/inquiry.dart';
import '../../services/sync.dart' show SyncService;
import '../../ui/draft_guard.dart';
import '../../ui/feedback.dart';
import '../../ui/kit.dart';

/// 문의하기 열기. mail: 메일로 보내기(서버에 닿지 못할 때 · 사진을 붙이고 싶을 때)
Future<void> openInquiry(BuildContext context, {required VoidCallback mail}) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(settings: const RouteSettings(name: '/me/inquiry'), builder: (_) => InquiryScreen(mail: mail)));

class InquiryScreen extends StatefulWidget {
  const InquiryScreen({super.key, required this.mail});
  final VoidCallback mail;

  @override
  State<InquiryScreen> createState() => _InquiryScreenState();
}

class _InquiryScreenState extends State<InquiryScreen> {
  String _kind = inquiryKinds.first.id;
  String _body = '';
  late String _email = SyncService.instance.emails.values.firstOrNull ?? '';
  InquiryQuota? _quota;
  bool _sending = false;
  bool _tried = false;
  String? _error;

  int get _left => _quota == null ? 1 : (_quota!.limit - _quota!.used).clamp(0, _quota!.limit);
  bool get _emailOk => _email.trim().isEmpty || looksLikeEmail(_email);
  bool get _canSend => !_sending && _body.trim().isNotEmpty && _body.trim().runes.length <= inquiryBodyMax && _emailOk && _left > 0;

  @override
  void initState() {
    super.initState();
    fetchInquiryQuota().then((q) {
      if (mounted) setState(() => _quota = q);
    }, onError: (_) {
      // 남은 수를 못 읽어도 보낼 수는 있다(서버가 다시 센다)
    });
  }

  Future<void> _send() async {
    setState(() => _tried = true);
    if (!_canSend) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await sendInquiry(kind: _kind, body: _body, replyEmail: _email);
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

  String get _quotaLine {
    final q = _quota;
    if (q == null) return '문의는 하루 3개까지 보낼 수 있어요.';
    if (_left == 0) return '오늘은 문의를 ${q.limit}개 다 보냈어요. 밤 12시가 지나면 다시 보낼 수 있어요.';
    return '오늘 $_left개 더 보낼 수 있어요. 문의는 하루 ${q.limit}개까지, 밤 12시에 다시 채워져요.';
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
        SelectField(label: '종류', value: inquiryKinds.firstWhere((k) => k.id == _kind).label, placeholder: '종류를 골라 주세요', onPress: _pickKind),
        Field(
          label: '내용',
          value: _body,
          onChange: (t) => setState(() => _body = t),
          placeholder: '어떤 화면에서 무엇을 하다가 어떤 일이 있었는지 적어 주세요',
          multiline: true,
          minHeight: 220,
          hint: '$count/$inquiryBodyMax자',
          error: count > inquiryBodyMax ? '$inquiryBodyMax자까지 보낼 수 있어요. 지금 $count자예요.' : _tried && count == 0 ? '내용을 적어 주세요.' : null,
        ),
        Field(
          label: '답장 받을 이메일 (선택)',
          value: _email,
          onChange: (t) => setState(() => _email = t),
          placeholder: '답장이 필요하면 적어 주세요',
          error: _emailOk ? null : '이메일 주소를 확인해 주세요.',
        ),
        NoticeText(_quotaLine),
        const NoticeText('보낼 때 앱 버전과 기기 정보(기종 · 안드로이드나 iOS 버전)가 함께 전달돼요.'),
        if (_error != null) NoticeText(_error!, error: true),
        const SizedBox(height: Space.m),
        // 사진을 붙이고 싶거나 서버에 닿지 않을 때(전에 쓰던 메일 문의)
        TextLink(label: '메일로 보내기', soft: true, start: true, onPress: widget.mail),
      ],
    );
    return DraftGuard(dirty: () => _body.trim().isNotEmpty, child: screen);
  }
}
