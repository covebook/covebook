// 정지하고 저장이 끝나기 전에 다시 읽기를 시작해도 독서 끝 화면('끝낸 독서가 없어요')으로 가지 않는다(2026-12-17 QA 민혁 F1)
import 'dart:async';
import 'dart:io';

import 'package:chaekjang/domain/library.dart';
import 'package:chaekjang/domain/reading.dart';
import 'package:chaekjang/features/reading/start_book.dart';
import 'package:chaekjang/store/finish_reading.dart';
import 'package:chaekjang/store/library_model.dart';
import 'package:chaekjang/db/library_write.dart' show applyLocalChanges;
import 'package:chaekjang/store/reading_store.dart';
import 'package:chaekjang/store/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

const t1 = '2026-11-16T01:00:00.000Z';

void main() {
  setUp(() async {
    databaseFactory = databaseFactorySqflitePlugin;
    final msg = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    msg.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => Directory.systemTemp.path);
    msg.setMockMethodCallHandler(const MethodChannel('com.tekartik.sqflite'), (c) async {
      final sql = ((c.arguments as Map?)?['sql'] as String?) ?? '';
      if (c.method == 'openDatabase') return 1;
      if (c.method == 'query') return sql.contains('user_version') || sql.contains('journal') ? {'columns': ['user_version'], 'rows': [[10]]} : {'columns': <String>[], 'rows': <List<Object?>>[]};
      return null;
    });
    await SettingsStore.instance.load();
  });

  testWidgets('저장이 느려도 새 독서가 시작된다', (t) async {
    final m = LibraryModel.instance;
    final gate = Completer<void>(); // 느린 저장 공간
    m.useForTest(Library(
      editions: {'ed1': Edition(id: 'ed1', title: '데미안', authors: const ['헤르만 헤세'], source: 'manual', createdAt: t1, updatedAt: t1)},
      books: {'bk1': MyBook(id: 'bk1', editionId: 'ed1', status: ReadStatus.reading, createdAt: t1, updatedAt: t1)},
    ));
    m.writeChanges = (_) => gate.future;
    addTearDown(() => m.writeChanges = applyLocalChanges);
    final rs = ReadingStore.instance;
    final now = DateTime.now().millisecondsSinceEpoch;
    rs.active = Active(id: 'ss1', myBookId: 'bk1', startedAt: isoOf(now - 180000), accumulatedMs: 180000, runningSince: null, lastBeat: now, startPage: null);
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    })));

    late final Future<bool> saved;
    final opened = <bool>[];
    late final Future<void> begun;
    await t.runAsync(() async {
      saved = saveDraftAsIs(rs.finish()!);
      begun = beginReading(ctx, 'bk1', show: ({required bool finish}) => opened.add(finish));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await t.pump();
    expect(rs.pending, isNotNull, reason: '아직 저장하는 중');
    expect(opened, isEmpty, reason: '저장이 끝나기를 기다린다');
    gate.complete();
    for (var i = 0; i < 20 && opened.isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(opened, [false], reason: '독서 끝 화면이 아니라 읽기 장면');
    expect(await t.runAsync(() => saved), isTrue);
    await t.runAsync(() => begun);
    expect(m.lib.sessions.keys, contains('ss1'));
    expect(rs.active?.myBookId, 'bk1');
    await t.runAsync(() {
      rs.finish();
      return rs.clearPending();
    });
    for (var i = 0; i < 3; i++) {
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump();
    }
  });
}
