// 글씨체 시트(내 정보 › 글씨체, 2026-11-30): 책장 한켠 글꼴 · 휴대폰 기본 글꼴 · 휴대폰에 있는 한글 글꼴(안드로이드: /system/fonts 등에서 한글이 있는 것) ·
// 넣은 글꼴 파일, 맨 아래 '글꼴 파일 넣기'(.ttf · .otf). 고르면 바로 앱 전체 화면 글자가 바뀌고 시트가 닫힌다
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app/font_choice.dart' show keepFontFile;
import '../../services/font_files.dart';
import '../../store/settings_store.dart';
import '../../ui/kit.dart';

/// 내 정보 줄 오른쪽 값
String fontRowValue(SettingsStore s) => switch (s.font) {
      'system' => '휴대폰',
      'device' || 'file' => s.fontName ?? '내 글꼴',
      _ => '책장 한켠',
    };

Future<void> showFontSheet(BuildContext context) => showSheet<void>(
      context,
      title: '글씨체',
      description: '고르면 앱 화면 글자가 바로 바뀌어요. 갈피 문장과 감상 본문은 책 글꼴 그대로예요.',
      scroll: true,
      builder: (_) => const _FontSheet(),
    );

class _FontSheet extends StatefulWidget {
  const _FontSheet();

  @override
  State<_FontSheet> createState() => _FontSheetState();
}

class _FontSheetState extends State<_FontSheet> {
  final _s = SettingsStore.instance;
  List<FontFileInfo>? _device;
  bool _picking = false;
  String? _note;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      scanDeviceHangulFonts().then((l) {
        if (mounted) setState(() => _device = l);
      }, onError: (_) {
        if (mounted) setState(() => _device = const []);
      });
    }
  }

  void _choose(Map<String, Object?> patch) {
    _s.set(patch);
    Navigator.of(context).pop();
  }

  Future<void> _pickFile() async {
    setState(() {
      _picking = true;
      _note = null;
    });
    try {
      // 확장자 거르기는 기기마다 글꼴 형식을 다르게 알아 흐리게 막히기도 해서 모든 파일을 보이고 고른 뒤 확인한다(책 목록 가져오기와 같다)
      final f = await FilePicker.pickFile(type: FileType.any, dialogTitle: '글꼴 파일 고르기');
      if (f == null || !mounted) return;
      final info = await keepFontFile(await f.xFile.readAsBytes(), f.name);
      if (!mounted) return;
      if (info == null) {
        setState(() => _note = '글꼴 파일이 아니에요. .ttf나 .otf 파일을 골라 주세요.');
        return;
      }
      _s.set({'font': 'file', 'fontPath': info.path, 'fontName': info.name});
      if (!info.hangul) {
        setState(() => _note = '‘${info.name}’에는 한글이 없어서 한글은 휴대폰 기본 글꼴로 보여요.');
        return;
      }
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) setState(() => _note = '글꼴 파일을 열지 못했어요. 다른 파일로 다시 골라 주세요.');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  // 묶음 이름 아래 글꼴 줄은 16 들여 쓴다(오른쪽 고름 표시 자리는 다른 줄과 같다, 2026-12-01 전후 페이지 댓글 '그 밑에 있는 것들을 들여쓰기')
  Widget _indent(Widget row) => Padding(padding: const EdgeInsets.only(left: Space.l), child: row);

  @override
  Widget build(BuildContext context) {
    final font = _s.font;
    final device = _device;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      FilterOption(label: '책장 한켠 글꼴', selected: font == 'app', onPress: () => _choose({'font': 'app'})),
      FilterOption(label: '휴대폰 기본 글꼴', selected: font == 'system', onPress: () => _choose({'font': 'system'})),
      if (font == 'file' && _s.fontPath != null && !Platform.isAndroid) FilterOption(label: '넣은 글꼴 · ${_s.fontName ?? '내 글꼴'}', selected: true, onPress: () => Navigator.of(context).pop()),
      if (Platform.isAndroid) ...[
        const SizedBox(height: Space.l),
        const SheetLabel('휴대폰에 있는 한글 글꼴', list: true),
        if (device == null)
          const Padding(padding: EdgeInsets.symmetric(vertical: Space.m), child: Center(child: Spinner()))
        else if (device.isEmpty)
          const EmptyLine('찾은 한글 글꼴이 없어요.')
        else
          for (final d in device)
            _indent(FilterOption(
              label: d.name,
              selected: font == 'device' && _s.fontPath == d.path,
              onPress: () => _choose({'font': 'device', 'fontPath': d.path, 'fontName': d.name}),
            )),
        // 넣은 글꼴 파일도 같은 묶음으로
        if (font == 'file' && _s.fontPath != null) _indent(FilterOption(label: '넣은 글꼴 · ${_s.fontName ?? '내 글꼴'}', selected: true, onPress: () => Navigator.of(context).pop())),
      ],
      const SizedBox(height: Space.s),
      // 묶음 밖 동작: 들여 쓰지 않고 '+'(2026-12-02 전후 페이지 댓글)
      TextLink(label: _picking ? '여는 중…' : '글꼴 파일 넣기(.ttf · .otf)', icon: 'Plus', soft: true, start: true, disabled: _picking, onPress: _pickFile),
      if (_note != null) NoticeText(_note!),
      const SizedBox(height: Space.s),
    ]);
  }
}
