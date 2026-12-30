import 'runtime_fixture.dart';

import 'dart:io';

import 'package:abox/agent_runtime.dart';
import 'package:abox/assist_router.dart';
import 'package:abox/clipboard.dart';
import 'package:abox/conversations.dart';
import 'package:abox/core.dart';
import 'package:abox/directories.dart';
import 'package:abox/lan.dart';
import 'package:abox/tool_registry.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lan_pair.dart';

import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _NoPrompt extends Fake implements BuildContext {
  @override
  bool get mounted => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Iroh: file-manager grants, 3-party delivery, replay and clipboard receipt',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final tmp = await Directory.systemTemp.createTemp('abox-p32-');
      final m =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final payload = List<int>.generate(1024 * 1024 + 7, (i) => i % 251);
      final hash = sha256.convert(payload).toString();
      late ClipboardController source;
      var count = 0, version = 14;
      final written = <String>[];
      m.setMockMethodCallHandler(ClipSync.channel, (call) async {
        if (call.method == 'state') {
          return {'ready': true, 'locked': false, 'version': version};
        }
        if (call.method == 'write') {
          if (call.arguments['version'] != version) return false;
          written.add(call.arguments['text']);
          version++;
          return true;
        }
        return null;
      });
      m.setMockMethodCallHandler(folders, (call) async {
        switch (call.method) {
          case 'directory':
            return '${tmp.path}/${count++}';
          case 'deviceInfo':
            return {
              'model': 'Test source',
              'system': '1',
              'app': '1',
              'platform': 'macOS',
            };
          case 'folderRoots':
            return [
              {'id': 'grant', 'name': '下载'},
            ];
          case 'syncScan':
            expect(call.arguments['shared'], true);
            if (call.arguments['metadataOnly'] != true) {
              final file = File(
                '${source.lan.path}/sync/${call.arguments["plan"]}/objects/$hash',
              );
              await file.parent.create(recursive: true);
              await file.writeAsBytes(payload);
            }
            return [
              {'path': '公开样本.txt', 'size': payload.length, 'hash': hash},
            ];
          default:
            throw StateError(call.method);
        }
      });
      addTearDown(() async {
        m.setMockMethodCallHandler(ClipSync.channel, null);
        m.setMockMethodCallHandler(folders, null);
        await tmp.delete(recursive: true);
      });
      Future<ClipboardController> open() async {
        final node = await Lan.open();
        final book = Conversations();
        final clips = testClipboard(
          node,
          _NoPrompt(),
          () {},
          (_) {},
          ClipSync(book),
        );
        await clips.directories.tasks.database;
        addTearDown(() async {
          await (await clips.directories.tasks.database).close();
          clips.dispose();
          node.close();
          book.dispose();
        });
        return clips;
      }

      final controller = await open();
      source = await open();
      await pairLocal(controller.lan, source.lan);
      final dest = await open();
      await pairLocal(controller.lan, dest.lan);
      await pairLocal(source.lan, dest.lan);
      final nodes = [controller, source, dest];
      for (final c in nodes) {
        final paired = c.directories.online
            .where((p) => nodes.any((n) => n.lan.read().id == p.id))
            .toList();
        expect(paired.length, 2);
        c.peers(paired);
        c.sync.book.tools.sync({for (final p in paired) p.id: p.session});
      }
      final from = source.lan.read().id, to = dest.lan.read().id;
      final tasks = controller.directories.tasks;
      // Simulate an unrelated file approval on the receiver.
      dest.directories.asking = true;
      await controller.writeOnce(
        tasks.live(to)!,
        'ABox public sample',
        confirm: () async => true,
        active: () => true,
      );
      expect(written, ['ABox public sample']);
      expect(dest.directories.asking, isTrue);
      final sender = dest.directories.tasks.live(controller.lan.read().id)!;
      dest.sync.book.tools.grantAll(sender.id, sender.session, false);
      await expectLater(
        controller.writeOnce(
          tasks.live(to)!,
          'requires a dialog',
          confirm: () async => true,
          active: () => true,
        ),
        throwsA(contains('正在审批')),
      );
      expect(written, ['ABox public sample']);
      expect(dest.directories.asking, isTrue);
      dest.sync.book.tools.grantAll(sender.id, sender.session, true);
      dest.directories.asking = false;
      // Replay a bounded model proposal through the same Iroh engine used by
      // the card. Only the controller supplies actual endpoint identities.
      final offered = AgentPlan.offered(tasks.book.tools, remote: true);
      final AgentPlan plan;
      if (const bool.fromEnvironment('ABOX_TEST_REAL_PLAN')) {
        // In-memory only. No credentials in test arguments or SQLite, no
        // device names or endpoint IDs in the model prompt.
        final model = Profile(
          'Test',
          Platform.environment['ABOX_TEST_URL']!,
          Platform.environment['ABOX_TEST_MODEL']!,
        );
        final plannerBook = Conversations();
        addTearDown(plannerBook.dispose);
        await plannerBook.addModels([
          model,
        ], Platform.environment['ABOX_TEST_KEY']!);
        final run = FilePlanRun(plannerBook, []);
        addTearDown(run.cancel);
        plan = await AgentPlan.request(
          '查询来源设备信息，列出授权目录，搜索文件名包含公开样本的文件，按从小到大排序，将最小的一份转发到接收端',
          offered,
          remote: true,
          guard: () {},
          ask: (prompt) =>
              run.modelPlan(model, null, task: prompt, proposal: true),
        );
        expect(plan.steps.map((s) => s.name), [
          'info',
          'roots',
          'search',
          'smallest',
          'forward',
        ]);
        expect(plan.keyword, '公开样本');
        expect(plan.limit, 1);
        final peer = controller.directories.online.firstWhere(
          (p) => p.id == from,
        );
        expect(await controller.directories.refreshInfo(peer), isTrue);
        final roots = await controller.directories.request(peer, {
          'action': 'roots',
          'root': '',
          'path': [],
          'query': '',
        });
        expect(roots['rows'], isNotEmpty);
      } else {
        plan = AgentPlan.validate(
          {
            'steps': ['search', 'smallest', 'forward'],
            'keyword': '公开样本',
            'limit': 1,
          },
          '把公开样本中最小的一份发到接收端',
          offered,
          remote: true,
        );
      }
      final job = await tasks.preview(
        '把公开样本发到接收端',
        [from],
        '整理',
        '归档-',
        owner: tasks.book.current,
        destination: to,
        local: plan.instruction,
        expectedSteps: plan.instruction.steps,
      );
      expect(job['shared'], true);
      await tasks.confirm(
        job,
        plan.select(List<Entry>.from(job['rows'])),
        false,
      );
      expect(job['state'], '已完成', reason: '${job['error']}');
      await tasks.execute(job);
      expect(controller.lan.read().transfers, isEmpty);
      final received = dest.lan
          .read()
          .transfers
          .where((t) => t.incoming)
          .single;
      expect(received.peer, from);
      expect(received.status, 'complete');
      final actual = await File('${dest.lan.path}/inbox/${received.id}.data')
          .readAsBytes();
      expect(sha256.convert(actual).toString(), hash);
      final listing = await tasks.preview(
        '两台设备搜索公开样本',
        [from, to],
        '整理',
        '归档-',
        owner: tasks.book.current,
        local: const FileInstruction(['search'], '公开样本'),
      );
      expect(
        (listing['rows'] as List).map((row) => row['peer']),
        unorderedEquals([from, to]),
      );
      final distinct = AgentPlan.validate(
        {
          'steps': ['search', 'unique'],
          'keyword': '公开样本',
          'limit': 0,
        },
        '两台设备搜索公开样本并去重',
        AgentPlan.offered(tasks.book.tools, remote: false),
        remote: false,
      );
      expect(distinct.select(List<Entry>.from(listing['rows'])), hasLength(1));
      expect(controller.lan.read().transfers, isEmpty);
      source.sync.book.tools.set(
        ToolSpec.folders,
        controller.lan.read().id,
        Access.deny,
      );
      await expectLater(tasks.openSource(job, from), throwsA(isA<String>()));
    },
    skip:
        !Platform.isMacOS ||
        libraryPath.isEmpty ||
        !const bool.fromEnvironment('ABOX_TEST_LAN'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
