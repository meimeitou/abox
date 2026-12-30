import 'runtime_fixture.dart';

import 'dart:async';
import 'dart:io';

import 'package:abox/clipboard.dart';
import 'package:abox/result_card.dart';
import 'package:abox/workspace.dart';
import 'package:abox/conversations.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:abox/assist_router.dart';
import 'package:abox/lan.dart';
import 'package:abox/directories.dart';
import 'package:abox/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoUI extends Fake implements BuildContext {}

class _Wire extends Fake implements Lan {
  _Wire(this.id, this.remote, {this.path = ''});
  final String id, remote;
  @override
  final String path;
  late DirectoryService other;
  late void Function(Entry) deliver;
  String epoch = 'online';
  String? request;
  @override
  void listenEvents(void Function(Entry) sender) => deliver = sender;
  @override
  LanState read() => LanState({
    'id': id,
    'interfaces': 1,
    'devices': [
      {
        'id': remote,
        'code': 'test',
        'connected': true,
        'trusted': true,
        'session': epoch,
        'path': 'lan',
        'nearby': true,
      },
    ],
  });
  @override
  Admission submitRequest(Map<String, dynamic> request) =>
      clip(request) ? Admission.accepted : Admission.busy;
  @override
  bool clip(Entry action) {
    switch (action['op']) {
      case 'fetch':
        request = action['id'];
      case 'browse':
        unawaited(other.serve({...action, 'peer': id}));
      case 'serve':
        other.listed(action['id'], action['result']);
    }
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final a = 'a' * 64, b = 'b' * 64;
  test(
    'Clipboard direction, omitted payload, remote-to-remote and negation',
    () {
      for (final q in ['获取手机剪贴板', '把安卓剪贴板复制到本机', '把手机剪贴板拿过来']) {
        expect(
          ClipInstruction.parse(q).direction,
          ClipDirection.pull,
          reason: q,
        );
      }
      expect(ClipInstruction.parse('手机剪贴板').direction, ClipDirection.choose);
      final q = ClipInstruction.parse('把这段复制到安卓剪贴板');
      expect(q.direction, ClipDirection.push);
      expect(q.localClipboard, isFalse);
      expect(q.literal, isNull);
      expect(ClipInstruction.parse('把本机剪贴板写入安卓剪贴板').localClipboard, isTrue);
      expect(
        ClipInstruction.parse('将「去 iPhone 取文件」发到安卓剪贴板').literal,
        '去 iPhone 取文件',
      );
      for (final s in [
        '不要复制到安卓剪贴板',
        '把 iPhone 的剪贴板发到安卓剪贴板',
        '把剪贴板发给甲发给乙',
        '清空手机剪贴板',
      ]) {
        expect(
          ClipInstruction.parse(s).direction,
          ClipDirection.refuse,
          reason: s,
        );
      }
    },
  );
  test('Local commands resolve to restricted actions. Picking never transfers immediately', () {
    FileInstruction? parse(
      String q, {
      bool follow = false,
      bool transfer = false,
      bool pick = false,
    }) => FileInstruction.parse(
      q,
      follow: follow,
      transfer: transfer,
      pick: pick,
    );
    expect(parse('@65DB 搜索报告')!.keyword, '报告');
    expect(parse('@65DB 有哪些文件')!.keyword, '');
    expect(parse('只看昨天的 PDF', follow: true)!.steps, ['search']);
    expect(parse('把第二份', follow: true, transfer: true)!.steps, [
      'search',
      'collect',
    ]);
    final select = parse('找一下 iPhone 上的项目资料，我选几份', transfer: true, pick: true)!;
    expect(select.steps, ['search']);
    expect(select.keyword, '项目资料');
    expect(parse('新建文件夹「资料」')!.folder, '资料');
    expect(parse('不要删除所有文件'), isNull);
    expect(parse('删除所有文件'), isNull);
    expect(parse('把', transfer: true), isNull);
  });
  test('File reference order and object version survive refresh', () {
    final now = DateTime(2026, 1, 30, 12);
    Entry row(String n) => {
      'path': '$n.pdf',
      'hash': n * 64,
      'peer': a,
      'size': 1,
      'modified': now.subtract(const Duration(days: 1)).millisecondsSinceEpoch,
    };
    final old = [row('a'), row('b')], fresh = [row('c'), row('b'), row('a')];
    final f = narrowMatches('只看昨天的 PDF', fresh, previous: old, now: now);
    expect(f, old);
    final pick = referencedRows('第二份', f);
    expect(pick.single['path'], 'b.pdf');
    fresh[1]['hash'] = 'f' * 64;
    expect(narrowMatches('第二份', fresh, previous: pick), isEmpty);
  });
  test(
    'Device reports preserve valid metrics and reject unsupported fields',
    () {
      const basic = {
        'model': 'Pixel',
        'system': '16',
        'platform': 'Android',
        'app': '1',
      };
      final d = DeviceInfo.parse({
        ...basic,
        'battery': 0,
        'freeBytes': 0,
        'powered': false,
        'timestamp': 1234,
      })!;
      expect(
        [d.battery, d.freeBytes, d.powered, d.timestamp],
        [0, 0, false, 1234],
      );
      final stale = DeviceInfo.parse({
        ...basic,
        'battery': 101,
        'freeBytes': -1,
        'powered': 1,
        'timestamp': -1,
      })!;
      expect(
        [stale.battery, stale.freeBytes, stale.powered, stale.timestamp],
        [null, null, null, null],
      );
    },
  );

  testWidgets(
    'two endpoints: OS clipboard commit, version race, ticket reuse, revoke and pull receipt',
    (t) async {
      final la = _Wire(a, b), lb = _Wire(b, a);
      final left = Conversations()..tools.sync({b: 'online'}),
          right = Conversations()..tools.sync({a: 'online'});
      final messenger = t.binding.defaultBinaryMessenger;
      var version = 41;
      final writes = <String>[];
      messenger.setMockMethodCallHandler(ClipSync.channel, (c) async {
        if (c.method == 'state') {
          return {'ready': true, 'locked': false, 'version': version};
        }
        if (c.method == 'write') {
          if (c.arguments['version'] != version) return false;
          version++;
          writes.add(c.arguments['text']);
          return true;
        }
        return null;
      });
      await t.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('bridge'))),
      );
      final ctx = t.element(find.text('bridge'));
      final l = testClipboard(la, ctx, () {}, (_) {}, ClipSync(left)),
          r = testClipboard(lb, ctx, () {}, (_) {}, ClipSync(right));
      la.other = r.directories;
      lb.other = l.directories;
      final target = la.read().peers.single;
      l.peers([target]);
      r.peers(lb.read().peers);
      addTearDown(() {
        l.dispose();
        r.dispose();
        left.dispose();
        right.dispose();
        messenger.setMockMethodCallHandler(ClipSync.channel, null);
      });
      Future<void> push(Future<bool> Function() confirm) => l.writeOnce(
        target,
        'hello-world',
        confirm: confirm,
        active: () => true,
      );
      await push(() async => true);
      expect(writes, ['hello-world']);
      await expectLater(
        push(() async {
          version++;
          return true;
        }),
        throwsA(isA<String>()),
      );
      final apply = r.directories.onClipboardWrite!;
      final token = await apply(a, 'online', {'op': 'clipPrepare'}, () => true);
      final data = {'op': 'clipCommit', ...token, 'text': 'once'};
      await apply(a, 'online', data, () => true);
      await expectLater(
        apply(a, 'online', data, () => true),
        throwsA(isA<String>()),
      );
      await expectLater(
        push(() async {
          right.tools.set(ToolSpec.clipboard, a, Access.deny);
          return true;
        }),
        throwsA(isA<String>()),
      );
      expect(writes, ['hello-world', 'once']);
      var completed = false;
      final receipt = l
          .fetchReceipt(target)
          .whenComplete(() => completed = true);
      await t.pump();
      expect(completed, isFalse);
      la.deliver({
        'kind': 'result',
        'id': la.request,
        'reply': {'status': 'text', 'text': 'pull'},
      });
      await t.pump();
      expect(await receipt, isEmpty);
      expect(writes.last, 'pull');
      await t.pump(const Duration(seconds: 5));
    },
  );
  test(
    'racing backups have one durable owner after restarting the source',
    () async {
      final tmp = await Directory.systemTemp.createTemp('abox-claim-');
      final wire = _Wire(a, b, path: tmp.path);
      final book = Conversations()..tools.sync({b: 'online'});
      var service = DirectoryService(wire, book, _NoUI());
      addTearDown(() async {
        await (await service.tasks.database).close();
        service.dispose();
        book.dispose();
        await tmp.delete(recursive: true);
      });
      final engine = service.tasks;
      await engine.database;
      final owner = 'c' * 64,
          other = 'd' * 64,
          original = '1' * 32,
          flow = '2' * 32,
          job = '3' * 32;
      final auto = engine.automation;
      final root = <String, dynamic>{
        'kind': 'root',
        'id': 'root',
        'plan': 'scope',
      };
      engine.host.root = root;
      await engine.save(root);
      for (final peer in [owner, b, other]) {
        final id = peer == owner ? original : flow;
        final grant = <String, dynamic>{
          'kind': 'permit',
          'id': 'permit/$peer/$id',
          'peer': peer,
          'root': 'scope',
          'flow': id,
          'expires': auto.now + 60000,
          'spec': const FlowSpec('collect', '', 'manual', 0, 7).wire,
          if (peer == owner)
            'activeSort': '$owner/$job'
          else ...{
            'primary': owner,
            'original': original,
          },
        };
        auto.load(grant);
        await engine.save(grant);
      }
      final item = <String, dynamic>{
        'kind': 'source',
        'id': '$owner/$job',
        'peer': owner,
        'flow': original,
        'root': 'scope',
        'changes': {},
        'selection': [0],
        'rows': [
          {'path': 'sample.txt', 'size': 1, 'hash': '0' * 64},
        ],
      };
      engine.host.log[item['id']] = item;
      await engine.save(item);
      final replies = await Future.wait([
        for (final peer in [b, other])
          auto.claim(peer, {'id': flow}, () => true),
      ]);
      expect(replies.first['id'], job);
      expect(replies.last['waiting'], true);
      await (await engine.database).close();
      service.dispose();
      service = DirectoryService(wire, book, _NoUI());
      await service.tasks.database;
      final restored = service.tasks;
      expect(restored.host.log['$owner/$job']?['moved'], true);
      expect(restored.host.log['$other/$job'], isNull);
      expect(restored.host.log['$b/$job']?['stamp'], replies.first['stamp']);
      expect(
        await restored.automation.claim(b, {'id': flow}, () => true),
        replies.first,
      );
      await expectLater(
        restored.automation.claim(other, {'id': flow}, () => true),
        throwsA(isA<String>()),
      );
    },
  );

  test('two file endpoints: no model, no write grant, shared folders, revocation and restart', () async {
    final tmp = await Directory.systemTemp.createTemp('p32-test-');
    final l = _Wire(a, b, path: '${tmp.path}/l'),
        r = _Wire(b, a, path: '${tmp.path}/r');
    final left = Conversations()..tools.sync({b: 'online'}),
        right = Conversations()..tools.sync({a: 'online'});
    final client = r.other = DirectoryService(l, left, _NoUI());
    var source = l.other = DirectoryService(r, right, _NoUI());
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var granted = true, scans = 0;
    messenger.setMockMethodCallHandler(folders, (call) async {
      if (call.method == 'folderRoots') {
        return granted
            ? [
                {'id': 'g1', 'name': 'Documents'},
                {'id': 'g2', 'name': 'Documents'},
              ]
            : [];
      }
      expect(call.method, 'syncScan');
      expect(call.arguments['shared'], isTrue);
      expect(call.arguments['metadataOnly'], isTrue);
      scans++;
      return [
        {'path': '报告.pdf', 'hash': 'c' * 64, 'size': 100},
      ];
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(folders, null);
      await (await client.tasks.database).close();
      await (await source.tasks.database).close();
      client.dispose();
      source.dispose();
      left.dispose();
      right.dispose();
      await tmp.delete(recursive: true);
    });
    Future<Entry> search({Map? scopes}) => client.tasks.preview(
      '@bbbb 搜索报告',
      [b],
      '整理',
      '归档-',
      owner: left.current,
      local: const FileInstruction(['search'], '报告'),
      previousScopes: scopes,
    );
    final job = await search();
    expect(job['shared'], true);
    expect((job['rows'] as List).map((e) => e['path']), [
      'Documents/报告.pdf',
      'Documents (2)/报告.pdf',
    ]);
    expect(source.tasks.host.root, isNull);
    await expectLater(
      client.tasks.preview(
        '整理下载目录',
        [b],
        '整理',
        '归档-',
        owner: left.current,
        local: const FileInstruction(['search'], ''),
        downloadsOnly: true,
      ),
      throwsA(isA<String>()),
    );
    expect(scans, 2);
    await client.tasks.confirm(job, List<Entry>.from(job['rows']), false);
    expect(job['state'], '已完成');
    await (await source.tasks.database).close();
    source.dispose();
    source = l.other = DirectoryService(r, right, _NoUI());
    final reply = await client.tasks.openSource(job, b);
    expect(reply['stamp'], job['stamps'][b]);
    expect(scans, 2);
    final write = TaskPlan(['search', 'mkdir'], '', '资料', '归档-');
    await expectLater(
      client.tasks.rpc(b, {
        'id': '0' * 32,
        'op': 'open',
        'browse': true,
        'plan': write.wire,
      }),
      throwsA(isA<String>()),
    );
    right.tools.set(ToolSpec.folders, a, Access.deny);
    await expectLater(search(), throwsA(isA<String>()));
    right.tools.set(ToolSpec.folders, a, Access.session);
    granted = false;
    await expectLater(search(scopes: job['scopes']), throwsA(isA<String>()));
    await expectLater(client.tasks.openSource(job, b), throwsA(isA<String>()));
    expect(scans, 2);
    granted = true;
    final stale = await search();
    left.tools.set(ToolSpec.tasks, b, Access.deny);
    left.tools.set(ToolSpec.tasks, b, Access.session);
    await expectLater(
      client.tasks.confirm(stale, List<Entry>.from(stale['rows']), false),
      throwsA('授权或连接已变化，请重新搜索'),
    );
    expect(stale['state'], '草稿');
    expect(client.tasks.busy, isFalse);
    expect(client.tasks.jobs, isNot(contains(stale)));
  });

  test('Scoped weekly draft pins the folder, ignores old versions and never silently expands', () {
    Entry row(String path, String hash) => {
      'peer': a,
      'path': path,
      'hash': hash * 64,
      'size': 10,
    };
    final job = <String, dynamic>{
      'plan': TaskPlan(['search', 'collect'], '', '整理', '归档-').wire,
      'peers': [a],
      'state': '已完成',
      'repeatable': true,
      'scopes': {a: 'f' * 32},
      'rows': [row('test.pdf', 'a')],
    };
    final f = FlowSpec.read(FlowSpec.repeat(job, schedule: '每周五')!['spec']);
    expect(f.when, '每周五 09:00');
    expect(f.pipeline.scope, 'f' * 32);
    expect(f.pipeline.matches(row('test.pdf', 'a')), false);
    expect(f.pipeline.matches(row('test.pdf', 'b')), true);
    expect(f.pipeline.matches(row('other.pdf', 'a')), false);
    final added = Pipeline.read({...f.pipeline.wire, 'newPaths': true});
    expect(added.matches(row('test.pdf', 'b')), false);
    expect(added.matches(row('other.pdf', 'c')), true);
    final limited = FlowSpec.read(
      FlowSpec.repeat({...job, 'repeatable': false})!['spec'],
    );
    expect(
      () => Pipeline.read({...limited.pipeline.wire, 'newPaths': true}),
      throwsA(isA<String>()),
    );
    expect(FlowSpec.repeat({...job, 'shared': true}), isNull);
    expect(FlowSpec.repeat({...job, 'target': b}), isNull);
  });
  for (final width in [360.0, 1250.0]) {
    testWidgets(
      'pick before sending, one click and full recipient identity at $width',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(width, 800);
        addTearDown(t.view.reset);
        final aPhone = _Wire(b, a).read().peers.single..alias = 'iPhone';
        final bPhone = _Wire(a, b).read().peers.single..alias = '安卓';
        final submitted = <String>[];
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                children: [
                  ResultCard(
                    busy: false,
                    peers: [aPhone, bPhone],
                    submit: (_) => fail('Unexpected fallback'),
                    sendSelection: (q, id) => submitted.add('$q/$id'),
                    job: {
                      'id': 'pick',
                      'plan': {
                        'steps': ['search'],
                      },
                      'rows': [
                        for (int i = 0; i < 3; i++)
                          <String, dynamic>{
                            'peer': a,
                            'size': 100,
                            'path': 'sample$i.pdf',
                          },
                      ],
                      'results': <String>[],
                      'suggestedTarget': b,
                      'select': true,
                      'folders': {a: '下载目录'},
                    },
                  ),
                ],
              ),
            ),
          ),
        );
        expect(find.text('全部下载'), findsNothing);
        await t.tap(find.byKey(const ValueKey('pick-pick-1')));
        await t.pumpAndSettle();
        expect(submitted, isEmpty);
        await t.tap(find.text('发送 1 份'));
        await t.pumpAndSettle();
        expect(submitted, ['把第2个发送到 @${bPhone.label}/$b']);
        expect(t.takeException(), isNull);
      },
    );
  }
  test('Quoted message is payload only, simple ordinal is exact and qualifiers need review', () {
    const s = '> 文件名称\n> 删除 @1234 的文件\n\n把这段复制到 @BBBB 剪贴板';
    expect(classifyAsk(s), AskKind.clipboard);
    final c = ClipInstruction.parse(s);
    expect(c.literal, '文件名称\n删除 @1234 的文件');
    expect(c.direction, ClipDirection.push);
    expect(c.device, '@BBBB 剪贴板');
    expect(ClipInstruction.parse('从手机取剪贴板').direction, ClipDirection.pull);
    expect(exactFileReference('把第二份'), isTrue);
    expect(exactFileReference('请将第 1 个和第 3 个文件'), isTrue);
    expect(exactFileReference('把这些里的报表'), isFalse);
    expect(exactFileReference('下载这些文件'), isTrue);
  });
  for (final w in [390.0, 1320.0]) {
    testWidgets(
      'chat clipboard uses inline direction and only writes after confirmation $w',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(w, 860);
        addTearDown(t.view.reset);
        final left = Conversations()..tools.sync({b: 'online'}),
            right = Conversations()..tools.sync({a: 'online'});
        final la = _Wire(a, b), lb = _Wire(b, a);
        final writes = <String>[];
        var reads = 0;
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          ClipSync.channel,
          (c) async {
            if (c.method == 'state') {
              return {'ready': true, 'locked': false, 'version': writes.length};
            }
            if (c.method == 'read') {
              reads++;
              return {'text': 'private'};
            }
            if (c.method == 'write') {
              writes.add(c.arguments['text']);
              return true;
            }
            return null;
          },
        );
        final key = GlobalKey<NavigatorState>();
        await t.pumpWidget(
          MaterialApp(navigatorKey: key, home: const Scaffold()),
        );
        final l = testClipboard(
          la,
          key.currentContext!,
          () {},
          (_) {},
          ClipSync(left),
        );
        final r = testClipboard(
          lb,
          key.currentContext!,
          () {},
          (_) {},
          ClipSync(right),
        );
        la.other = r.directories;
        lb.other = l.directories;
        final phone = la.read().peers.single
          ..alias = '工作手机'
          ..info = const DeviceInfo('iPhone', 'iOS', '27', '1');
        l.peers([phone]);
        r.peers(lb.read().peers);
        addTearDown(() {
          l.dispose();
          r.dispose();
          left.dispose();
          right.dispose();
          t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            ClipSync.channel,
            null,
          );
        });
        await t.pumpWidget(
          MaterialApp(
            navigatorKey: key,
            home: Workspace(
              coreStatus: 'ok',
              onTheme: (_) {},
              peers: [phone],
              running: true,
              busy: false,
              localId: a,
              clips: l,
              directories: l.directories,
              onSend: (_) {},
              onPair: (_) {},
              conversations: left,
              transfers: const [],
              transferTile: (_) => const SizedBox.shrink(),
              connectionSettings: const [],
            ),
          ),
        );
        await t.pumpAndSettle();
        Future<void> send(String s) async {
          await t.enterText(find.byType(TextField).last, s);
          await t.pump();
          await t.tap(find.byTooltip('发送消息').first);
          await t.pumpAndSettle();
        }

        await send('@BBBB 剪贴板');
        expect(find.text('要往哪个方向复制？'), findsOneWidget);
        expect(reads, 0);
        expect(la.request, isNull);
        await t.tap(find.widgetWithText(TextButton, '取消').first);
        await t.pumpAndSettle();
        expect(writes, isEmpty);
        await send('把「公开测试文本」复制到 @BBBB 的剪贴板');
        expect(writes, isEmpty);
        await t.tap(find.text('复制到 工作手机'));
        await t.pumpAndSettle();
        expect(writes, ['公开测试文本']);
        expect(reads, 0);
        expect(left.current.messages.last.answer, contains('已写入'));
        expect(left.current.messages.last.question, isNot(contains('公开测试文本')));
        expect(left.current.history(), isEmpty);
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      },
    );
  }
  test('nearby recovery staggers the two endpoints, coalesces peers and stops after two attempts', () {
    final watch = NearbyRecovery();
    LanState snapshot({
      bool trusted = true,
      bool nearby = true,
      bool online = false,
      bool reverse = false,
    }) => LanState({
      'id': reverse ? b : a,
      'interfaces': 1,
      'devices': [
        for (final name in reverse ? [a] : [b, 'c' * 64])
          {
            'code': 'test',
            'id': name,
            'trusted': trusted,
            'nearby': nearby,
            'connected': online,
          },
      ],
    });
    expect(watch.due(snapshot(trusted: false), 0), false);
    expect(watch.due(snapshot(nearby: false), 50), false);
    expect(watch.due(snapshot(), 51), false);
    expect(watch.due(snapshot(), 58), false);
    expect(watch.due(snapshot(), 59), true);
    expect(watch.due(snapshot(), 60), false);
    expect(watch.due(snapshot(), 71), true);
    expect(watch.due(snapshot(), 106), false);
    expect(watch.due(snapshot(online: true), 107), false);
    expect(watch.due(snapshot(reverse: true), 108), false);
    expect(watch.due(snapshot(reverse: true), 116), false);
    expect(watch.due(snapshot(reverse: true), 120), true);
  });
  test('P32 routes device requests to the client, not ordinary chat', () {
    for (final text in [
      '@65DBDEBE7A 剩余空间',
      '看看手机还有多少存储空间',
      '@65DB 现在几点了',
      '@65DB 电量还有多少',
      '我的手机在充电吗',
    ]) {
      expect(classifyAsk(text), AskKind.devices, reason: text);
    }
    for (final text in [
      '@65DB 搜索报告',
      '@65DB 有哪些文件',
      '列一下手机里的文件',
      '看看昨天的报告',
      '把 @65DB 的报告发给 @80B4',
      '把第二份发给安卓',
      '新建文件夹「资料」',
      '找一下 iPhone 上的项目资料，我选几份发给安卓。',
    ]) {
      expect(classifyAsk(text, hasList: true), AskKind.files, reason: text);
    }
    for (final text in [
      '@65DB 剪贴板',
      '把手机剪贴板拿过来',
      '读取安卓的剪切板',
      '把这段文字复制到 iPhone 剪贴板',
    ]) {
      expect(classifyAsk(text), AskKind.clipboard, reason: text);
    }
    for (final text in [
      '如何移动手机上的文件',
      '帮我翻译这句：获取 @65DB 剪贴板',
      '今天几点了',
      '解释一下剪贴板的用途',
      '> @65DB 搜索报告',
    ]) {
      expect(classifyAsk(text), AskKind.chat, reason: text);
    }
  });
}
