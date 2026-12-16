// 페이지 찍기(2026-12-01 사용자 시안): 흰 머리(왼쪽 닫기 · 가운데 '페이지 찍기' · 오른쪽 플래시), 좌우를 꽉 채운 카메라,
// 아래 흰 칸 가운데 갈색 셔터 · 왼쪽 앨범. 찍거나 앨범에서 고르면 자르기 없이 바로 문장 고르기로 간다
// (전에는 시스템 카메라 → 사진 자르기 화면이 자동으로 떴다).
// - 앨범 칸에는 이 앱에서 마지막으로 남긴 페이지 사진을 작게 보인다(휴대폰 사진첩을 미리 읽으려면 사진 전체 권한이 들어 쓰지 않는다. 누르면 사진 고르기 창).
// - 카메라는 이 화면이 보일 때만 켠다: 문장 고르기 · 사진 고르기 창으로 가거나 앱을 내리면 끄고, 돌아오면 다시 켠다.
// - 권한이 꺼졌거나 카메라가 없으면 카메라 자리에 회색 안내를 두고 앨범은 그대로 쓸 수 있다(DESIGN 11장 '권한 거부')
library;

import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:image_picker/image_picker.dart';

import '../../services/photos.dart';
import '../../store/settings_store.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'form_parts.dart' show photoFailNotice;
import 'photo_plate.dart' show BookmarkPhoto;
import 'sentence_pick_screen.dart';

/// 페이지 찍기 열기. pickText: 찍은 뒤 문장 고르기로(사진 갈피는 false: 찍은 사진을 바로 돌려준다). albumThumb: 앨범 칸에 보일 사진
Future<PagePick?> openPageCamera(BuildContext context, {bool pickText = true, String? albumThumb}) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<PagePick>(
      settings: const RouteSettings(name: '/bookmark/camera'),
      builder: (_) => PageCameraScreen(pickText: pickText, albumThumb: albumThumb),
    ));

/// 사진 고르기 창에서 한 장(자르기 없이). 고른 원본 크기는 머리에서만 읽는다
Future<PhotoResult> pickAlbumPhoto() async {
  try {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 85);
    if (x == null) return const PhotoFail('canceled');
    final size = await photoSize(x.path);
    return PhotoOk(Uri.file(x.path).toString(), width: size?.width.round(), height: size?.height.round());
  } catch (e) {
    final s = '$e';
    if (s.contains('denied') || s.contains('access')) return const PhotoFail('denied');
    return PhotoFail('error', s);
  }
}

/// 사진 파일의 가로 · 세로(돌려 세운 방향)
Future<Size?> photoSize(String path) async {
  try {
    final buf = await ui.ImmutableBuffer.fromFilePath(path);
    final d = await ui.ImageDescriptor.encoded(buf);
    final s = Size(d.width.toDouble(), d.height.toDouble());
    d.dispose();
    buf.dispose();
    return s;
  } catch (_) {
    return null;
  }
}

class PageCameraScreen extends StatefulWidget {
  const PageCameraScreen({super.key, this.pickText = true, this.albumThumb, this.pickAlbum = pickAlbumPhoto, this.cameras = availableCameras});
  final bool pickText;
  final String? albumThumb;
  final Future<PhotoResult> Function() pickAlbum;

  /// 기기 카메라 목록(시험에서 바꾼다)
  final Future<List<CameraDescription>> Function() cameras;

  @override
  State<PageCameraScreen> createState() => _PageCameraScreenState();
}

class _PageCameraScreenState extends State<PageCameraScreen> with WidgetsBindingObserver {
  CameraController? _cam;

  /// 카메라를 못 켠 까닭: denied · none · error
  String? _error;
  ({String text, bool error})? _msg;
  bool _busy = false, _torch = false, _away = false, _disposed = false;

  /// 켜는 중(권한 창이 떠 있을 수 있다). 켜는 동안에는 새로 켜거나 끄지 않는다
  Future<void>? _starting;

  bool get _ready => _cam?.value.isInitialized ?? false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _release(_cam);
    super.dispose();
  }

  // 앱을 내리면 끄고 돌아오면 켠다. 켜는 중에는 끄지 않는다: 처음 켤 때 뜨는 권한 창도 앱을 잠시 멈추게 해,
  // 켜던 카메라를 꺼 버려 '카메라를 열지 못했어요'가 됐다(2026-12-01 에뮬 확인)
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      if (_starting == null && _ready) _stop();
    } else if (state == AppLifecycleState.resumed && !_away) {
      _start();
    }
  }

  /// 카메라 끄기(이미 꺼지는 중이면 나는 오류는 버린다)
  static Future<void> _release(CameraController? c) async {
    try {
      await c?.dispose();
    } catch (e) {
      debugPrint('[camera] dispose $e');
    }
  }

  Future<void> _start() {
    if (_cam != null || _disposed) return Future.value();
    return _starting ??= _open().whenComplete(() => _starting = null);
  }

  Future<void> _open() async {
    try {
      final cams = await widget.cameras();
      if (cams.isEmpty) {
        if (mounted) setState(() => _error = 'none');
        return;
      }
      final back = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
      // 글자를 읽을 사진이라 가장 큰 해상도. 소리는 쓰지 않는다(마이크 권한을 묻지 않게)
      final c = CameraController(back, ResolutionPreset.max, enableAudio: false, imageFormatGroup: ImageFormatGroup.jpeg);
      _cam = c;
      await c.initialize();
      if (_disposed || _away || _cam != c) {
        if (_cam == c) _cam = null;
        await _release(c);
        return;
      }
      try {
        await c.setFlashMode(FlashMode.off);
      } catch (_) {}
      if (mounted) setState(() => _error = null);
    } on CameraException catch (e) {
      debugPrint('[camera] ${e.code} ${e.description}');
      final c = _cam;
      _cam = null;
      await _release(c);
      final code = e.code.toLowerCase();
      if (mounted) setState(() => _error = code.contains('access') || code.contains('permission') ? 'denied' : 'error');
    } catch (e) {
      debugPrint('[camera] $e');
      final c = _cam;
      _cam = null;
      await _release(c);
      if (mounted) setState(() => _error = 'error');
    }
  }

  Future<void> _stop() async {
    await _starting;
    final c = _cam;
    _cam = null;
    _torch = false;
    if (mounted && !_disposed) setState(() {});
    await _release(c);
  }

  Future<void> _toggleTorch() async {
    final c = _cam;
    if (c == null || !_ready) return;
    final on = !_torch;
    try {
      await c.setFlashMode(on ? FlashMode.torch : FlashMode.off);
      if (mounted) setState(() => _torch = on);
    } catch (e) {
      debugPrint('[camera] flash $e');
      if (mounted) setState(() => _msg = (text: '이 카메라는 플래시를 켤 수 없어요.', error: false));
    }
  }

  Future<void> _shoot() async {
    final c = _cam;
    if (c == null || !_ready || _busy) return;
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final x = await c.takePicture();
      final size = await photoSize(x.path);
      await _next(Uri.file(x.path).toString(), size == null || size.height == 0 ? null : size.width / size.height);
    } catch (e) {
      debugPrint('[camera] shoot $e');
      if (mounted) setState(() => _msg = (text: '사진을 찍지 못했어요. 다시 찍어 주세요.', error: true));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _album() async {
    if (_busy) return;
    // 고르는 동안 다시 누르지 못하게(두 번 누르면 둘째 요청이 거절돼 오류 글이 떴다)
    setState(() {
      _msg = null;
      _busy = true;
    });
    _away = true;
    final PhotoResult r;
    try {
      await _stop();
      r = await widget.pickAlbum();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    switch (r) {
      case PhotoOk(:final uri, :final width, :final height):
        await _next(uri, width != null && height != null && height > 0 ? width / height : null, stopped: true);
      case PhotoFail(:final reason, :final message):
        setState(() => _msg = photoFailNotice('library', reason, message));
        _resume();
    }
  }

  void _resume() {
    _away = false;
    _start();
  }

  /// 찍거나 고른 사진: 문장 고르기로(돌아오면 다시 찍기), 사진 갈피면 바로 돌려준다
  Future<void> _next(String uri, double? ratio, {bool stopped = false}) async {
    // 닫히는 중이면(셔터를 누르고 바로 X) 아래 화면까지 닫지 않게 여기서 멈춘다
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (!widget.pickText) {
      Navigator.pop<PagePick>(context, (uri: uri, ratio: ratio, scan: null, span: null, photoOnly: true, source: null));
      return;
    }
    if (!stopped) {
      _away = true;
      await _stop();
    }
    if (!mounted) return;
    final r = await openSentencePick(context, uri: uri, ratio: ratio);
    if (!mounted) return;
    if (r != null) {
      Navigator.pop<PagePick>(context, r);
      return;
    }
    _resume();
  }

  @override
  Widget build(BuildContext context) {
    return Screen(
      title: '페이지 찍기',
      scroll: false,
      fixedHead: true,
      left: IconBtn(label: '닫기', onPress: () => Navigator.maybePop(context), child: const LucideIcon('X', size: IconSize.back, color: AppColors.title)),
      right: IconBtn(
        label: _torch ? '플래시 끄기' : '플래시 켜기',
        disabled: !_ready,
        onPress: _toggleTorch,
        child: HeadIcon(_torch ? 'Zap' : 'ZapOff', color: _ready ? AppColors.title : AppColors.inkFaint),
      ),
      footer: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_msg case final m?) Padding(padding: const EdgeInsets.only(bottom: Space.s), child: NoticeText(m.text, error: m.error, center: true)),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.m),
          child: SizedBox(
            height: ControlSize.shutter,
            child: Stack(alignment: Alignment.center, children: [
              Align(alignment: Alignment.centerLeft, child: _AlbumButton(thumb: widget.albumThumb, onPress: _album)),
              _Shutter(busy: _busy, disabled: !_ready, onPress: _shoot),
            ]),
          ),
        ),
      ]),
      children: [Expanded(child: Bleed(child: _preview()))],
    );
  }

  Widget _preview() {
    final c = _cam;
    final err = _error;
    if (err != null) {
      return ColoredBox(
        color: AppColors.surface,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(Space.l),
            child: NoticeText(
              switch (err) {
                'denied' => '카메라 권한이 꺼져 있어요. 기기 설정에서 켜거나, 아래 앨범에서 사진을 골라 주세요.',
                'none' => '이 기기에서는 카메라를 쓸 수 없어요. 아래 앨범에서 사진을 골라 주세요.',
                _ => '카메라를 열지 못했어요. 잠시 뒤 다시 열거나, 아래 앨범에서 사진을 골라 주세요.',
              },
              center: true,
            ),
          ),
        ),
      );
    }
    if (c == null || !_ready) return const ColoredBox(color: AppColors.surface);
    final ps = c.value.previewSize;
    // 세로로 든 화면: 미리보기 크기는 가로 기준이라 뒤집어 맞추고, 칸을 꽉 채운다(넘치는 위아래 · 좌우는 잘린다)
    return Semantics(
      label: '카메라 미리보기',
      child: ClipRect(
        child: FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(width: ps?.height ?? 3, height: ps?.width ?? 4, child: CameraPreview(c)),
        ),
      ),
    );
  }
}

/// 갈색 셔터: 갈색 테 안 흰 틈, 그 안 갈색 원(시안). 누르는 동안 흐려지고 찍는 중이면 흰 도는 원
class _Shutter extends StatelessWidget {
  const _Shutter({required this.busy, required this.disabled, required this.onPress});
  final bool busy, disabled;
  final VoidCallback onPress;

  @override
  Widget build(BuildContext context) => Semantics(
        container: true,
        button: true,
        enabled: !disabled && !busy,
        label: '찍기',
        onTap: disabled || busy ? null : onPress,
        excludeSemantics: true,
        child: Pressable(
          onPress: disabled || busy ? null : () {
            if (SettingsStore.instance.haptics) HapticFeedback.lightImpact();
            onPress();
          },
          disabled: disabled,
          child: Container(
            width: ControlSize.shutter,
            height: ControlSize.shutter,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: disabled ? AppColors.track : AppColors.accent, width: 4)),
            padding: const EdgeInsets.all(5),
            child: DecoratedBox(
              decoration: BoxDecoration(shape: BoxShape.circle, color: disabled ? AppColors.track : AppColors.accent),
              child: busy ? const Center(child: Spinner(color: AppColors.onAccent)) : null,
            ),
          ),
        ),
      );
}

/// 앨범 칸: 마지막 페이지 사진(없으면 사진 아이콘). 누르면 사진 고르기 창
class _AlbumButton extends StatelessWidget {
  const _AlbumButton({required this.thumb, required this.onPress});
  final String? thumb;
  final VoidCallback onPress;

  @override
  Widget build(BuildContext context) {
    final t = thumb;
    return Semantics(
      container: true,
      button: true,
      label: '앨범에서 사진 고르기',
      onTap: onPress,
      excludeSemantics: true,
      child: Pressable(
        onPress: onPress,
        // 보이는 칸 52(누르는 자리 48보다 크다)
        child: Container(
          width: ControlSize.album,
          height: ControlSize.album,
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(Shape.input),
            border: Border.all(color: AppColors.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: t == null ? const Center(child: LucideIcon('Image', color: AppColors.icon)) : BookmarkPhoto(uri: t),
        ),
      ),
    );
  }
}
