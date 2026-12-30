import 'dart:convert';
import 'dart:io';

import 'package:abox/chat.dart';
import 'package:abox/conversations.dart';
import 'package:abox/mobile_picker.dart';
import 'package:flutter/services.dart';
import 'package:abox/directories.dart';
import 'package:abox/task_pages.dart';
import 'package:abox/lan.dart';
import 'package:abox/receipt_versions.dart';
import 'package:abox/result_card.dart';
import 'package:abox/receive_center.dart';
import 'package:abox/tool_approval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Map<String, dynamic> record(String id, {String from = 'a'}) => {
  'id': id * 64,
  'peer': from * 64,
  'name': '行程.pdf',
  'size': 3,
  'done': 3,
  'status': 'complete',
  'incoming': true,
};

class _Bus extends Fake implements Lan {
  int done = 1;
  @override
  LanState read() => LanState({
    'id': 'f' * 64,
    'interfaces': 1,
    'devices': [],
    'transfers': [
      {
        ...record('a'),
        'status': 'transferring',
        'done': done,
        'bytes_per_sec': 10000,
      },
    ],
  });
}

class _Commands extends Fake implements FileTasks {
  _Commands(this.service);
  @override
  final DirectoryService service;
  @override
  String? active = 'sample';
  @override
  bool get busy => active != null;
  @override
  bool get closed => false;
  @override
  void pause() {
    active = null;
  }

  @override
  Future<void> execute(Map<String, dynamic> job) async {
    active = job['id'];
  }

  @override
  Future<void> cancel(Map<String, dynamic> job) async {
    active = null;
    job['state'] = '已取消';
  }
}

void main() {
  testWidgets(
    'download card follows bytes, routes pause, resume and cancel, opens and forwards receipts',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 740);
      addTearDown(tester.view.reset);
      final book = Conversations(), lan = _Bus();
      addTearDown(book.dispose);
      final files = [Transfer(record('b')), Transfer(record('a'))];
      final rows = [
        for (final t in files)
          <String, dynamic>{'path': t.name, 'size': t.size, 'peer': t.peer},
      ];
      final job = <String, dynamic>{
        'id': 'sample',
        'plan': TaskPlan(['search', 'collect'], 'test', '归档', '项目-').wire,
        'rows': rows,
        'state': '执行中',
        'results': <String>[],
        'index': 1,
        'actions': [
          for (final row in rows)
            <String, dynamic>{'op': 'collect', 'row': row},
        ],
      };
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Container())));
      final engine = _Commands(
        DirectoryService(lan, book, tester.element(find.byType(Scaffold))),
      );
      Future<void> showCard(Widget child) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ListView(children: [child])),
        ),
      );
      Widget card() => TaskTile(engine, job, inline: true);
      await showCard(card());
      expect(find.text('66%'), findsOneWidget);
      lan.done = 2;
      await tester.pump(const Duration(milliseconds: 510));
      await tester.pump();
      expect(find.text('83%'), findsOneWidget);
      await tester.tap(find.text('暂停'));
      expect(engine.active, isNull);
      await showCard(card());
      await tester.tap(find.text('继续'));
      expect(engine.active, 'sample');
      await showCard(card());
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(engine.active, 'sample');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(job['state'], '已取消');
      Transfer? opened;
      List<Transfer>? forwarded;
      await showCard(
        ResultCard(
          job: {...job, 'state': '已完成'},
          peers: const [],
          busy: false,
          submit: (_) => fail('unexpected replay'),
          saved: {0: files[0], 1: files[1]},
          openSaved: (file) => opened = file,
          forwardSaved: (all) => forwarded = all,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      expect(opened, files[0]);
      await tester.tap(find.text('转发'));
      expect(forwarded, files);
    },
  );

  testWidgets('provider switch preserves the visible model filter', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 760);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Container())));
    final items = [
      for (final provider in ['First', 'Second'])
        for (final label in ['Qwen', 'DeepSeek'])
          Profile(
            label,
            'https://test.invalid/v1',
            label,
            providerId: provider,
            providerLabel: provider,
          ),
    ];
    final result = pickModel(
      tester.element(find.byType(Scaffold)),
      items,
      null,
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Qw');
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部服务商'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Qw',
    );
    expect(find.text('DeepSeek'), findsNothing);
    await tester.tap(find.text('Qwen'));
    await tester.pumpAndSettle();
    expect(await result, items[2].id);
  });

  testWidgets(
    'staging a file never submits the draft, including after a resize',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 740);
      addTearDown(tester.view.reset);
      const channel = MethodChannel('abox/lan');
      final messenger = tester.binding.defaultBinaryMessenger;
      final dir = Directory.systemTemp.createTempSync('abox-ui9-files-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final token = 'a' * 32;
      final file = File('${dir.path}/abox/lan/outbox/$token')
        ..createSync(recursive: true)
        ..writeAsStringSync('demo');
      messenger.setMockMethodCallHandler(
        channel,
        (c) async => switch (c.method) {
          'directory' => dir.path,
          'pickFiles' => [
            {'name': 'demo.txt', 'size': 4, 'token': token},
          ],
          _ => null,
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final book = Conversations();
      addTearDown(book.dispose);
      final topic = book.current;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Chat(
              topic: topic,
              device: '自动选择',
              model: Profile('Test', 'https://testing.invalid/v1', 'test'),
              chooseDevice: () {},
              chooseModel: () {},
              submit: (_) => fail('unintended submit'),
              cancel: () {},
              blocked: false,
              replay: (_, _) {},
              version: (_, _) {},
              quick: (_) {},
              book: book,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        'first\nsecond\nthird\nfourth',
      );
      await tester.tap(find.byTooltip('添加内容'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('文件'));
      await tester.pumpAndSettle();
      expect(find.text('demo.txt'), findsOneWidget);
      tester.view.physicalSize = const Size(615, 265);
      await tester.pumpAndSettle();
      expect(find.byTooltip('发送消息').hitTestable(), findsOneWidget);
      expect(topic.draft, contains('fourth'));
      await tester.tap(find.byTooltip('移除附件'));
      await tester.pumpAndSettle();
      expect(find.text('demo.txt'), findsNothing);
      // Flush the real filesystem operation and its widget-zone continuation.
      for (var i = 0; i < 30 && file.existsSync(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(file.existsSync(), isFalse);
    },
  );

  test('replacements persist, undo is reversible, stale/foreign receipts cannot replace current files', () async {
    final dir = await Directory.systemTemp.createTemp('abox-ui9-');
    addTearDown(() => dir.delete(recursive: true));
    final root = dir.path;
    for (final id in ['a', 'b', 'c', 'd', 'e']) {
      await File('$root/${id * 64}.json')
          .writeAsString(jsonEncode(record(id, from: id == 'd' ? 'b' : 'a')));
      await File('$root/${id * 64}.data')
          .writeAsString(id * (id == 'e' ? 2 : 3));
    }
    Future<void> replace(String a, String b, {bool undo = false}) =>
        ReceiptVersions.replace(root, {a * 64: b * 64}, undo: undo);
    Future<String?> next(String id) async =>
        (await receipts(root)).singleWhere((r) => r.t.id == id * 64).replacedBy;
    await replace('a', 'b');
    expect(await next('a'), 'b' * 64);
    expect(await next('b'), isNull);
    await expectLater(replace('a', 'c'), throwsA(anything));
    await expectLater(replace('b', 'd'), throwsA(anything));
    await expectLater(replace('b', 'e'), throwsA(anything));
    await replace('b', 'c');
    await expectLater(replace('a', 'b', undo: true), throwsA(anything));
    await replace('b', 'c', undo: true);
    await replace('a', 'b', undo: true);
    expect(await next('a'), isNull);
    expect(await next('b'), 'a' * 64);
    expect(await File('$root/${'a' * 64}.data').readAsString(), 'aaa');
    expect(await File('$root/${'b' * 64}.data').readAsString(), 'bbb');
    await File('$root/${'a' * 64}.data').delete();
    expect(await next('b'), isNull);
  });
  for (final width in [320, 1280]) {
    testWidgets('receipt scope, conflict and selection at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), 760);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Container())));
      final ctx = tester.element(find.byType(Scaffold));
      Future<void> tap(String label) async {
        final f = find.text(label);
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      for (final session in [true, false]) {
        final choice = reviewReceipt(
          ctx,
          Transfer(record('a')),
          session: session,
          internet: false,
        );
        await tester.pumpAndSettle();
        expect(find.text('允许一次'), findsOneWidget);
        if (session) {
          await tap('本次连接允许全部操作');
          expect(find.textContaining('断开连接后失效'), findsOneWidget);
          await tap('确认本次全部允许');
          expect(await choice, ReceiveDecision.all);
        } else {
          expect(find.text('本次连接允许全部操作'), findsNothing);
          await tap('允许一次');
          expect(await choice, ReceiveDecision.once);
        }
      }
      final conflict = compareReceipts(ctx, [
        (
          name: '行程.pdf',
          size: 4,
          time: null,
          oldSize: 2,
          oldTime: 1700000000000,
        ),
      ]);
      await tester.pumpAndSettle();
      await tap('保留两份');
      expect(await conflict, ConflictChoice.both);
      final download = reviewPlan(ctx, {
        'plan': TaskPlan(['search', 'collect'], 'test', '归档', '项目-').wire,
        'rows': [
          for (final name in ['a', 'b'])
            <String, dynamic>{
              'peer': 'a' * 64,
              'path': 'test-$name.pdf',
              'size': 12,
            },
        ],
      });
      await tester.pumpAndSettle();
      await tap('test-a.pdf');
      await tap('下载 1 份');
      expect((await download)!.rows.single['path'], 'test-b.pdf');
    });
  }
}
