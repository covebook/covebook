// 푸시 알림 시트(화면 목록 456, 내 정보 › 내 기록 › 푸시 알림): 종류마다 스위치 하나. 고치는 대로 바뀐다(DESIGN 12장)
library;

import 'dart:async' show TimeoutException;

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter/material.dart';

import '../../services/push.dart';
import '../../ui/feedback.dart' show errorText;
import '../../ui/kit.dart';

/// 내 정보 줄에 보이는 값
String pushRowValue(Push p) => !p.on ? '끔' : [if (p.service) '결제 · 문의', if (p.news) '소식'].join(', ');

Future<void> showPushSheet(BuildContext context, {Push? push}) => showSheet<void>(
      context,
      title: '푸시 알림',
      description: '앱을 열지 않아도 휴대폰에 알려요. 결제 안내는 꺼도 앱 안 알림에 남아요.',
      builder: (_) => _PushBody(push ?? Push.instance),
    );

class _PushBody extends StatefulWidget {
  const _PushBody(this.push);
  final Push push;

  @override
  State<_PushBody> createState() => _PushBodyState();
}

class _PushBodyState extends State<_PushBody> {
  bool _busy = false;

  /// 켜는 동안 스위치에 보일 값(Firebase와 서버의 답을 기다린다). 실패하면 전으로 돌아간다
  ({bool service, bool news})? _want;

  /// 켜지 못한 까닭. 권한을 거절한 것은 사용자가 고른 일이라 회색, 실패는 빨강(DESIGN 11장)
  ({String text, bool error})? _note;

  Future<void> _set({bool? service, bool? news}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _want = (service: service ?? widget.push.service, news: news ?? widget.push.news);
      _note = null;
    });
    try {
      if (!await widget.push.set(service: service, news: news)) _note = (text: '알림 권한이 꺼져 있어요. 기기 설정에서 켜 주세요.', error: false);
    } catch (e) {
      _note = (text: e is TimeoutException || e is FirebaseException ? '알림을 바꾸지 못했어요. 인터넷 연결을 확인하고 다시 시도해 주세요.' : '알림을 바꾸지 못했어요. ${errorText(e)}', error: true);
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _want = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        ListItem(label: '결제 · 문의 답변', right: Toggle(label: '결제 · 문의 답변', value: _want?.service ?? widget.push.service, onChange: (v) => _set(service: v))),
        ListItem(label: '소식(점검 · 바뀐 기능)', right: Toggle(label: '소식(점검 · 바뀐 기능)', value: _want?.news ?? widget.push.news, onChange: (v) => _set(news: v))),
        if (_note != null) NoticeText(_note!.text, error: _note!.error),
      ]);
}
