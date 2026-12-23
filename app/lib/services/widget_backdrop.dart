// 아이폰 투명 위젯의 배경 맞추기(domain/backdrop.dart): 맞추는 동안 위젯을 색으로 칠하고(calibrate), 고른 캡처 두 장에서 자리를 찾아
// 빈 화면의 그 자리를 잘라 위젯에 넘긴다(AppDelegate ShelfWidgetBridge). 안드로이드 위젯은 원래 비쳐서 쓰지 않는다
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../app/app_env.dart';
import '../domain/backdrop.dart';
import 'shelf_widget.dart' show qaUnlockWidget, setShelfWidgetLocked;

const _channel = MethodChannel('app.covebook/shelf_widget');

/// 놓인 투명 위젯의 크기(cut-m · cut-l)와 배경을 맞춘 크기. 위젯을 쓸 수 없는 기기면 null
typedef BackdropState = ({Set<String> placed, Set<String> done});

Future<BackdropState?> backdropState() async {
  if (!Platform.isIOS) return null;
  try {
    final m = await _channel.invokeMapMethod<String, Object?>('backdropState');
    Set<String> of(String k) => {...?(m?[k] as List?)?.cast<String>()};
    return (placed: of('placed'), done: of('done'));
  } catch (_) {
    return null;
  }
}

/// 맞추는 동안 투명 위젯을 한 가지 색으로 칠한다(끄면 책장으로 돌아온다)
Future<void> calibrateBackdrop(bool on) async {
  if (!Platform.isIOS) return;
  try {
    await _channel.invokeMethod<void>('calibrate', {'on': on});
  } catch (_) {
    // 위젯을 쓸 수 없는 기기
  }
}

Future<void> clearBackdrops() async {
  for (final slot in backdropMarks.keys) {
    await _channel.invokeMethod<void>('setBackdrop', {'slot': slot, 'path': null});
  }
}

enum BackdropProblem { size, noWidget, sameTwo, notEmpty }

/// 캡처 두 장(순서는 상관없다)으로 맞춘다. 맞춘 크기들, 또는 못 맞춘 까닭
Future<(Set<String>, BackdropProblem?)> applyBackdrops(Uint8List a, Uint8List b) async {
  final one = await _decode(a), two = await _decode(b);
  try {
    if (one.width != two.width || one.height != two.height) return (const <String>{}, BackdropProblem.size);
    final inOne = await _marks(one), inTwo = await _marks(two);
    if (inOne.isEmpty && inTwo.isEmpty) return (const <String>{}, BackdropProblem.noWidget);
    if (inOne.isNotEmpty && inTwo.isNotEmpty) return (const <String>{}, BackdropProblem.sameTwo);
    final (empty, marked) = inOne.isEmpty ? (one, two) : (two, one);
    final found = {...inOne, ...inTwo};
    if (!await _sameAround(marked, empty, [...found.values])) return (const <String>{}, BackdropProblem.notEmpty);
    final dir = await getTemporaryDirectory(); // 넘기면 앱 그룹 폴더로 옮긴다
    final done = <String>{};
    for (final MapEntry(key: slot, value: r) in found.entries) {
      final f = File('${dir.path}/backdrop-$slot-${DateTime.now().millisecondsSinceEpoch}.png');
      await f.writeAsBytes(await _crop(marked, empty, r, slot), flush: true);
      await _channel.invokeMethod<void>('setBackdrop', {'slot': slot, 'path': f.path});
      done.add(slot);
    }
    return (done, null);
  } finally {
    one.dispose();
    two.dispose();
  }
}

Future<ui.Image> _decode(Uint8List bytes) async => (await (await ui.instantiateImageCodec(bytes)).getNextFrame()).image;

Future<Map<String, PxRect>> _marks(ui.Image img) async {
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return compute(_findAll, (data!.buffer.asUint8List(), img.width, img.height));
}

Future<bool> _sameAround(ui.Image a, ui.Image b, List<PxRect> rects) async {
  final x = await a.toByteData(format: ui.ImageByteFormat.rawRgba), y = await b.toByteData(format: ui.ImageByteFormat.rawRgba);
  return rects.every((r) => sameAround(x!.buffer.asUint8List(), y!.buffer.asUint8List(), a.width, a.height, r));
}

Map<String, PxRect> _findAll((Uint8List, int, int) i) => {
      for (final slot in backdropMarks.keys)
        if (findMark(i.$1, i.$2, i.$3, slot) case final PxRect r) slot: r,
    };

Future<Uint8List> _crop(ui.Image marked, ui.Image empty, PxRect r, String slot) async {
  final m = await marked.toByteData(format: ui.ImageByteFormat.rawRgba), e = await empty.toByteData(format: ui.ImageByteFormat.rawRgba);
  final px = await compute(_cut, (m!.buffer.asUint8List(), e!.buffer.asUint8List(), empty.width, r, slot));
  final buffer = await ui.ImmutableBuffer.fromUint8List(px);
  final desc = ui.ImageDescriptor.raw(buffer, width: r.w, height: r.h, pixelFormat: ui.PixelFormat.rgba8888);
  final out = (await (await desc.instantiateCodec()).getNextFrame()).image;
  final png = await out.toByteData(format: ui.ImageByteFormat.png);
  out.dispose();
  desc.dispose();
  buffer.dispose();
  return png!.buffer.asUint8List();
}

Uint8List _cut((Uint8List, Uint8List, int, PxRect, String) i) => cutBackdrop(i.$1, i.$2, i.$3, i.$4, i.$5);

/// 가상 아이폰 점검(시험 서재 빌드만): 문서 폴더의 qa-backdrop에 'unlock'이 생기면 투명 위젯의 잠금을 풀고, 'on'이 생기면 색으로 칠하고, 캡처 두 장(a.png · b.png)이 오면 맞춘다
Future<void> watchQaBackdrop() async {
  if (!const bool.fromEnvironment('QA_SEED_LIB') || !Platform.isIOS) return;
  final dir = Directory('${(await appHome()).path}/qa-backdrop')..createSync(recursive: true);
  Timer.periodic(const Duration(seconds: 2), (t) async {
    File f(String n) => File('${dir.path}/$n');
    if (f('unlock').existsSync()) {
      f('unlock').deleteSync();
      qaUnlockWidget = true;
      await setShelfWidgetLocked(false);
      f('unlock-done').writeAsStringSync('ok');
    }
    if (f('on').existsSync()) {
      f('on').deleteSync();
      await calibrateBackdrop(true);
      f('on-done').writeAsStringSync('ok');
    }
    if (f('ready').existsSync()) {
      f('ready').deleteSync();
      try {
        final (done, problem) = await applyBackdrops(f('a.png').readAsBytesSync(), f('b.png').readAsBytesSync());
        await calibrateBackdrop(false);
        f('result.txt').writeAsStringSync('$done $problem');
      } catch (e) {
        f('result.txt').writeAsStringSync('$e');
      }
    }
  });
}
