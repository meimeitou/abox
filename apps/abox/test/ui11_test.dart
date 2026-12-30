import 'runtime_fixture.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:abox/agent_center.dart';
import 'package:abox/app_notice.dart';
import 'package:abox/clipboard.dart';
import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:abox/workspace.dart';
import 'package:abox/tool_registry.dart';
import 'package:abox/directories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Peer peer(String prefix, {String session = 'session', bool trusted = true}) =>
    Peer({
      'id': prefix.padRight(64, '0'),
      'code': 'test',
      'nearby': session.isNotEmpty,
      'connected': session.isNotEmpty,
      'trusted': trusted,
      'session': session,
    });
final mac = peer('9ec3'), phone = peer('6f04');
Profile model(String id, {ModelApi api = ModelApi.chat}) => Profile(
  '测试 $id',
  'https://example.invalid/v1',
  'q-$id',
  id: id,
  providerId: 'fixture',
  providerLabel: '演示供应商',
  providerApi: api,
  window: 524288,
);

void connect(Conversations a, Conversations b, {List<String>? wire}) {
  void bind(Conversations local, Peer from, Conversations target, Peer to) {
    final l = local.agents.mesh;
    l.online[to.id] = to;
    l.transport = (device, request) async {
      final result = await target.agents.mesh.reply(
        from.id,
        from.session,
        jsonDecode(request['query']),
      );
      wire?.add(jsonEncode([request, result]));
      return {'v': 1, ...jsonDecode(jsonEncode(result)) as Json};
    };
  }

  bind(a, mac, b, phone);
  bind(b, phone, a, mac);
}

class _TestLan extends Fake implements Lan {
  late void Function(Json) deliver;
  late String request;
  Json? reply;
  @override
  void listenEvents(void Function(Json) callback) => deliver = callback;
  @override
  Admission submitRequest(Map<String, dynamic> request) =>
      clip(request) ? Admission.accepted : Admission.busy;
  @override
  bool clip(Json action) {
    if (action['op'] == 'fetch') request = action['id'];
    if (action['op'] == 'reply') reply = action['reply'];
    return true;
  }

  @override
  LanState read() => LanState({
    'id': phone.id,
    'interfaces': 1,
    'devices': [
      {
        'id': mac.id,
        'code': 'test',
        'connected': true,
        'trusted': true,
        'nearby': true,
        'session': mac.session,
      },
    ],
  });
}

void main() {
  sqfliteFfiInit();
  Conversations book() {
    final b = Conversations();
    addTearDown(b.dispose);
    return b;
  }

  test('trusted report survives disconnect and restart; nickname wins, clearing it reveals the report', () {
    addTearDown(DeviceNames.clear);
    final live = peer('6f04')
      ..info = const DeviceInfo('PJZ110', 'Android', '16', '0.1.0');
    final id = live.id;
    expect(DeviceNames.rememberReport(live, live.info!), isTrue);
    expect(DeviceNames.rememberReport(live, live.info!), isFalse);
    final prefs = jsonEncode(DeviceNames.models);
    DeviceNames.clear();
    DeviceNames.models.addAll(Map<String, String>.from(jsonDecode(prefs)));
    Peer offline() => peer('6f04', session: '');
    final lost = offline();
    DeviceNames.update(mac.id, [lost], {id: '工作手机、测试机'});
    expect(lost.cardName, '工作手机 · 6F04');
    expect(DeviceNames.text(id), lost.cardName);
    final fresh = offline();
    DeviceNames.update(mac.id, [fresh], {});
    expect(fresh.cardName, 'PJZ110 · 6F04');
    expect(DeviceNames.text(id), fresh.cardName);
    expect(fresh.info, isNull);
    expect(
      DeviceNames.rememberReport(
        fresh,
        const DeviceInfo('假名', 'Android', '16', '1'),
      ),
      isFalse,
    );
    expect(
      DeviceNames.rememberReport(peer('6f04', trusted: false), live.info!),
      isFalse,
    );
    expect(peer('6f04', trusted: false).name, '设备');
    expect(peer('abcd', session: '').name, '未命名设备');
  });

  testWidgets(
    'successful clipboard fetch only announces the write at the top',
    (t) async {
      final lan = _TestLan();
      final sent = <String>[], notices = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(ClipSync.channel, (call) async {
        if (call.method == 'state') return {'ready': true, 'version': 1};
        if (call.method == 'write') {
          sent.add(call.arguments['text']);
          return true;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(ClipSync.channel, null),
      );
      await t.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('source'))),
      );
      final c = testClipboard(
        lan,
        t.element(find.text('source')),
        () {},
        notices.add,
        ClipSync(book()),
      );
      c.peers([mac]);
      await c.fetch(mac.id);
      lan.deliver({
        'kind': 'result',
        'id': lan.request,
        'reply': {'status': 'text', 'text': 'abc'},
      });
      await t.pumpAndSettle();
      expect(sent, ['abc']);
      expect(find.textContaining('已复制 · 3 字节'), findsOneWidget);
      expect(find.textContaining('abc'), findsNothing);
      expect(notices, isEmpty);
      expect(c.status, isEmpty);
      await c.fetch(mac.id);
      final oldRequest = lan.request;
      c.peers([peer('9ec3', session: 'reconnected')]);
      expect(c.pending, isFalse);
      lan.deliver({
        'kind': 'result',
        'id': oldRequest,
        'reply': {'status': 'text', 'text': 'stale'},
      });
      await t.pumpAndSettle();
      expect(sent, ['abc']);
      c.dispose();
      await t.pump();
    },
  );

  testWidgets(
    'trusted pull skips the ordinary prompt, rechecks sensitive text and opt-out',
    (t) async {
      final lan = _TestLan();
      final b = book()..tools.sync({mac.id: mac.session});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var sample = 'public text';
      messenger.setMockMethodCallHandler(ClipSync.channel, (call) async {
        if (call.method == 'state') return {'ready': true, 'version': 1};
        if (call.method == 'read') return {'status': 'text', 'text': sample};
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(ClipSync.channel, null),
      );
      await t.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('source'))),
      );
      final controller = testClipboard(
        lan,
        t.element(find.text('source')),
        () {},
        (_) {},
        ClipSync(b),
      );
      Future<void> ask(String id) async {
        lan.reply = null;
        lan.deliver({'kind': 'ask', 'id': id, 'policy': 'ask', 'peer': mac.id});
        await t.pumpAndSettle();
      }

      expect(controller.sync.targets(), isEmpty);
      await ask('first');
      expect(find.byType(AlertDialog), findsNothing);
      expect(lan.reply?['text'], sample);
      sample = '123456';
      await ask('sensitive');
      expect(find.text('可能包含敏感信息'), findsOneWidget);
      await t.tap(find.text('拒绝'));
      await t.pumpAndSettle();
      expect(lan.reply?['text'], isNull);
      sample = 'public text';
      b.tools.grantAll(mac.id, mac.session, false);
      await ask('manual');
      expect(find.text('允许获取剪贴板？'), findsOneWidget);
      await t.tap(find.text('拒绝'));
      await t.pumpAndSettle();
      expect(lan.reply?['status'], 'denied');
      b.tools.set(ToolSpec.clipboard, mac.id, Access.deny);
      b.tools.grantAll(mac.id, mac.session, true);
      await ask('denied');
      expect(lan.reply?['status'], 'denied');
      controller.dispose();
    },
  );

  for (final width in [360.0, 1280.0]) {
    testWidgets(
      'top feedback replaces older notice, does not block taps and expires $width',
      (t) async {
        t.view.physicalSize = Size(width, 680);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final n = TopNotice();
        var hits = 0;
        await t.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 680),
                padding: const EdgeInsets.only(top: 30),
              ),
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Align(
                    alignment: Alignment.topCenter,
                    child: TextButton(
                      onPressed: () => n.show(ctx, '已复制 ${++hits}'),
                      child: const Text('读取'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.tap(find.text('读取'));
        await t.pump();
        expect(find.text('已复制 1'), findsOneWidget);
        expect(t.getTopLeft(find.text('已复制 1')).dy, lessThan(120));
        expect(find.byType(SnackBar), findsNothing);
        await t.tap(find.text('读取'));
        await t.pump();
        expect(find.text('已复制 1'), findsNothing);
        expect(find.text('已复制 2'), findsOneWidget);
        await t.pump(const Duration(seconds: 4));
        await t.pump();
        expect(find.byKey(const ValueKey('top-notice')), findsNothing);
        n.close();
      },
    );
  }

  test('trusted config invitation skips approval but does not bypass explicit sync off', () async {
    final a = book(), b = book();
    connect(a, b);
    await a.put(model('m1'), 'private-fixture');
    final remote = b.agents.mesh;
    b.tools.sync({mac.id: mac.session});
    var reviews = 0;
    remote.reviewSync = (_, _) async {
      reviews++;
      return false;
    };
    await remote.reply(mac.id, mac.session, {'op': 'catalog', 'sync': true});
    expect(b.agents.peers, isEmpty);
    a.agents.mesh.sync(phone.id, true);
    await Future<void>.delayed(Duration.zero);
    expect(reviews, 0);
    expect(b.agents.peers, contains(mac.id));
    expect(b.profiles.single.id, 'm1');
    expect(await b.token(b.profiles.single), 'private-fixture');
    expect(remote.grants, isEmpty);
    remote.sync(mac.id, false);
    final restarted = book();
    restarted.agents.restore(jsonDecode(jsonEncode(b.agents.data)));
    connect(a, restarted);
    restarted.tools.sync({mac.id: mac.session});
    final result = await restarted.agents.mesh.reply(mac.id, mac.session, {
      'op': 'catalog',
      'sync': true,
      'invite': true,
    });
    expect(result['declined'], true);
    expect(result.containsKey('index'), false);
    expect(restarted.agents.peers, isEmpty);
  });

  test('provider credential changes sync independently and stop immediately when revoked', () async {
    final a = book(), b = book();
    connect(a, b);
    a.agents.peers.add(phone.id);
    b.agents.peers.add(mac.id);
    final right = b.agents.mesh;
    final service = ModelService(
      '演示供应商',
      'https://example.invalid/v1',
      ModelApi.chat,
      id: 'fixture',
    );
    await a.saveService(service, 'first');
    await right.refresh(mac.id);
    expect(await b.token(b.emptyServices['fixture']!), 'first');
    await a.addModels([model('m1'), model('m2')], '');
    await right.refresh(mac.id);
    final modelRevision = a.agents.version('m:m1');
    final old = a.find('m1')!;
    await a.put(old, 'second', previous: old, activate: false);
    expect(a.agents.version('m:m1'), modelRevision);
    await right.refresh(mac.id);
    for (final m in b.profiles) {
      expect(await b.token(m), 'second');
    }
    final second = b.find('m2')!;
    await b.put(second, 'third', previous: second, activate: false);
    await a.agents.mesh.refresh(phone.id);
    expect(await a.token(a.find('m1')!), 'third');
    final gate = Completer<void>();
    final transport = right.transport!;
    right.transport = (peer, q) async {
      final result = await transport(peer, q);
      if (result.containsKey('apiKey')) {
        gate.complete();
        right.sync(mac.id, false);
      }
      return result;
    };
    await a.put(model('m1'), 'fourth', previous: a.find('m1'));
    await right.refresh(mac.id);
    expect(gate.isCompleted, isTrue);
    expect(await b.token(b.find('m2')!), 'third');
    right.transport = transport;
    b.agents.peers.add(mac.id);
    await right.refresh(mac.id);
    expect(await b.token(b.find('m2')!), 'fourth');
    await a.deleteProvider(a.find('m1')!);
    await right.refresh(mac.id);
    expect(b.profiles, isEmpty);
    expect(b.emptyServices, isEmpty);
    expect(await b.token(second), isNull);
    expect(b.agents.records['p:fixture']!.single['body'], isNull);
  });

  test(
    'offline provider rotations converge, delete wins even over a new sibling',
    () async {
      final a = book(), b = book();
      connect(a, b);
      a.agents.peers.add(phone.id);
      b.agents.peers.add(mac.id);
      await a.addModels([model('m1'), model('m2')], 'first');
      final left = a.agents.mesh, right = b.agents.mesh;
      await right.refresh(mac.id);
      final assistant = b.agents.putAgent('demo', 'prompt', 'm1');
      right.grant(mac.id, assistant, true);
      await a.put(model('m1'), 'left', previous: a.find('m1'));
      await b.put(model('m2'), 'right', previous: b.find('m2'));
      a.agents.records['p:fixture']!.single['time'] = 20;
      b.agents.records['p:fixture']!.single['time'] = 10;
      await right.refresh(mac.id);
      await left.refresh(phone.id);
      expect(right.grants[mac.id], isEmpty);
      for (final c in [a, b]) {
        expect(await c.token(c.find('m1')!), 'left');
        expect(await c.token(c.find('m2')!), 'left');
        expect(c.agents.records['p:fixture'], hasLength(1));
      }
      await a.deleteProvider(a.find('m1')!);
      await b.addModels([model('m3')], 'rotated');
      for (int i = 0; i < 3; i++) {
        await left.refresh(phone.id);
        await right.refresh(mac.id);
      }
      for (final c in [a, b]) {
        expect(c.profiles, isEmpty);
        expect(c.emptyServices, isEmpty);
        expect(c.agents.body('p:fixture'), isNull);
        expect(c.agents.body('m:m3'), isNull);
      }
      expect(left.status(phone.id), ConfigSyncStatus.synced);
      expect(right.status(mac.id), ConfigSyncStatus.synced);
    },
  );

  test('first consent, pending edits, two-way merge, offline conflict, revoke and exactly one credential per provider', () async {
    final a = book(), b = book(), left = a.agents.mesh, right = b.agents.mesh;
    final messages = <String>[];
    connect(a, b, wire: messages);
    await a.addModels([model('m1'), model('m2')], 'fixture-shared');
    final agent = a.agents.putAgent('公开助手', 'initial', 'm1');
    a.agents.defaultAgent = agent;
    final answer = Completer<bool>();
    right.reviewSync = (id, valid) => answer.future;
    left.sync(phone.id, true);
    await Future<void>.delayed(Duration.zero);
    expect(left.status(phone.id), ConfigSyncStatus.waiting);
    expect(b.profiles, isEmpty);
    answer.complete(true);
    await Future<void>.delayed(Duration.zero);
    await left.refresh(phone.id);
    expect(left.status(phone.id), ConfigSyncStatus.synced);
    expect(b.profiles, hasLength(2));
    expect(b.agents.defaultAgent, agent);
    expect(await b.token(b.profiles.first), 'fixture-shared');
    expect(await b.token(b.profiles.last), 'fixture-shared');
    expect(messages.where((m) => m.contains('fixture-shared')), hasLength(1));
    expect(jsonEncode(b.agents.data), isNot(contains('fixture-shared')));
    left.disconnect(phone.id);
    right.disconnect(mac.id);
    expect(left.status(phone.id), ConfigSyncStatus.offline);
    a.agents.putAgent('Mac', 'one', 'm1', id: agent);
    b.agents.putAgent('手机', 'two', 'm1', id: agent);
    connect(a, b);
    await right.refresh(mac.id);
    await left.refresh(phone.id);
    expect(left.status(phone.id), ConfigSyncStatus.conflict);
    expect(right.status(mac.id), ConfigSyncStatus.conflict);
    final third = book();
    connect(a, third);
    third.agents.peers.add(mac.id);
    await third.agents.mesh.refresh(mac.id);
    expect(third.agents.mesh.status(mac.id), ConfigSyncStatus.remoteConflict);
    connect(a, b);
    b.agents.restoreVersion(agent, b.agents.conflicts[agent]!.single);
    expect(right.status(mac.id), ConfigSyncStatus.pending);
    await left.refresh(phone.id);
    await right.refresh(mac.id);
    expect(a.agents.body(agent)!['system'], 'one');
    expect(b.agents.body(agent)!['system'], 'one');
    expect(left.status(phone.id), ConfigSyncStatus.synced);
    left.sync(phone.id, false);
    expect(left.grants, isEmpty);
    a.agents.putAgent('本机', 'not shared', 'm1', id: agent);
    await right.refresh(mac.id);
    expect(right.status(mac.id), ConfigSyncStatus.failed);
    expect(right.error(mac.id), contains('对方未同意'));
    expect(b.agents.body(agent)!['system'], 'one');
  });

  test('rejection never grants access and old approval cannot survive session replacement', () async {
    final a = book(), b = book(), left = a.agents.mesh, right = b.agents.mesh;
    connect(a, b);
    var asks = 0;
    right.reviewSync = (_, _) async {
      asks++;
      return false;
    };
    left.sync(phone.id, true);
    await Future<void>.delayed(Duration.zero);
    await left.refresh(phone.id, manual: true);
    expect(asks, 1);
    expect(left.status(phone.id), ConfigSyncStatus.failed);
    expect(right.settings.peers, isEmpty);
    right.disconnect(mac.id);
    connect(a, b);
    final wait = Completer<bool>();
    right.reviewSync = (_, _) => wait.future;
    left.sync(phone.id, true);
    right.disconnect(mac.id);
    wait.complete(true);
    await Future<void>.delayed(Duration.zero);
    expect(right.settings.peers, isEmpty);
  });

  test('changing local data leaves sync pending until peer pulls and confirms the new revision', () async {
    final a = book(), b = book(), left = a.agents.mesh, right = b.agents.mesh;
    connect(a, b);
    a.agents.peers.add(phone.id);
    b.agents.peers.add(mac.id);
    await left.refresh(phone.id);
    expect(left.status(phone.id), ConfigSyncStatus.synced);
    await a.put(model('m1', api: ModelApi.anthropic), '');
    expect(left.status(phone.id), ConfigSyncStatus.pending);
    await left.refresh(phone.id);
    expect(left.status(phone.id), ConfigSyncStatus.pending);
    await right.refresh(mac.id);
    await left.refresh(phone.id);
    expect(left.status(phone.id), ConfigSyncStatus.synced);
    expect(b.profiles.single.api, ModelApi.anthropic);
    expect(b.profiles.single.window, 524288);
    await a.deleteProvider(a.profiles.single);
    await right.refresh(mac.id);
    expect(b.profiles, isEmpty);
    expect(b.current.profileId, isEmpty);
  });

  test('a rejected model cannot overwrite a pending provider or starve other records', () async {
    final a = book(), b = book();
    connect(a, b);
    a.agents.peers.add(phone.id);
    b.agents.peers.add(mac.id);
    await a.put(model('blocked'), '');
    await a.put(Profile('OK', 'https://other.invalid', 'ok', id: 'ok'), '');
    b.emptyServices['fixture'] = ModelService(
      'local',
      'https://different.invalid',
      ModelApi.chat,
      id: 'fixture',
    );
    await b.agents.mesh.refresh(mac.id);
    expect(b.agents.mesh.status(mac.id), ConfigSyncStatus.failed);
    expect(b.find('ok'), isNotNull);
    expect(b.find('blocked'), isNull);
    expect(b.emptyServices['fixture']!.url, 'https://different.invalid');
  });

  test(
    'initial sync does not replace an existing default and persists in SQLite',
    () async {
      final dir = await Directory.systemTemp.createTemp('abox-settings-sync-');
      addTearDown(() => dir.delete(recursive: true));
      Conversations open() => Conversations(
        file: File('${dir.path}/conversations.sqlite3'),
        factory: databaseFactoryFfi,
      );
      final a = book(), b = open();
      await b.load();
      connect(a, b);
      await a.put(model('m1'), 'persisted');
      a.agents.defaultAgent = a.agents.putAgent('A', 'base', 'm1');
      b.agents.defaultAgent = b.agents.putAgent('B', 'from B', 'm1');
      final preferred = b.agents.defaultAgent;
      a.agents.peers.add(phone.id);
      b.agents.peers.add(mac.id);
      await b.agents.mesh.refresh(mac.id);
      await b.save();
      b.dispose();
      final c = open();
      await c.load();
      expect(c.warning, isNull);
      expect(c.agents.defaultAgent, preferred);
      expect(c.agents.agents, hasLength(2));
      expect(c.profiles.single.service, '演示供应商');
      expect(await c.token(c.profiles.single), 'persisted');
      expect(c.agents.mesh.status(mac.id), ConfigSyncStatus.offline);
      c.dispose();
    },
  );

  testWidgets('first desktop pairing stays mounted after provisional trust', (
    t,
  ) async {
    t.view.physicalSize = const Size(1280, 840);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final b = book();
    final key = GlobalKey();
    Widget view(List<Peer> peers) => MaterialApp(
      home: Workspace(
        coreStatus: 'ok',
        onTheme: (_) {},
        peers: peers,
        running: true,
        busy: false,
        localId: mac.id,
        clips: null,
        onSend: (_) {},
        onPair: (_) {},
        transfers: const [],
        transferTile: (_) => const SizedBox.shrink(),
        connectionSettings: const [],
        conversations: b,
        pairing: (_, _) => SizedBox(key: key),
      ),
    );
    await t.pumpWidget(view([]));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('设备').first);
    await t.pumpAndSettle();
    final original = key.currentContext;
    expect(original, isNotNull);
    await t.pumpWidget(view([peer('6f04', session: '')]));
    await t.pumpAndSettle();
    expect(key.currentContext, same(original));
    await t.pumpWidget(view([phone]));
    await t.pumpAndSettle();
    expect(key.currentContext, same(original));
  });

  for (final drop in [false, true]) {
    testWidgets(
      'sync invitation needs a foreground approval, disconnect=$drop',
      (t) async {
        t.view.physicalSize = const Size(365, 710);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final a = book(), b = book();
        await a.put(model('test'), 'private-fixture');
        connect(a, b);
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(body: AgentCenter(b, peer: mac)),
          ),
        );
        final service = DirectoryService(
          _TestLan(),
          b,
          t.element(find.byType(AgentCenter)),
        );
        addTearDown(service.dispose);
        a.agents.mesh.sync(phone.id, true);
        await t.pumpAndSettle();
        expect(find.text('同步智能体与模型？'), findsOneWidget);
        expect(b.profiles, isEmpty);
        if (drop) {
          b.agents.mesh.disconnect(mac.id);
          await t.pump(const Duration(milliseconds: 300));
        } else {
          await t.tap(find.text('开启同步'));
        }
        await t.pumpAndSettle();
        expect(find.text('同步智能体与模型？'), findsNothing);
        expect(b.agents.peers.contains(mac.id), !drop);
        expect(b.profiles.length, drop ? 0 : 1);
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final width in [350.0, 1060.0]) {
    testWidgets(
      'configuration sync includes credentials without a second approval $width',
      (t) async {
        t.view.physicalSize = Size(width, 860);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final a = book(), b = book();
        connect(a, b);
        await a.addModels([model('m1'), model('m2')], 'key-fixture');
        b.agents.peers.add(mac.id);
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: AgentCenter(a, peer: phone)),
            ),
          ),
        );
        await t.tap(find.byKey(const ValueKey('agent-sync')));
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('等待对方接收本机更改'), findsOneWidget);
        await b.agents.mesh.refresh(mac.id);
        await t.tap(find.text('立即同步'));
        await t.pumpAndSettle();
        expect(find.text('双方配置已同步'), findsOneWidget);
        expect(find.textContaining('密钥随配置同步'), findsOneWidget);
        expect(find.text('允许领取一次'), findsNothing);
        expect(find.text('从对方领取'), findsNothing);
        expect(await b.token(b.profiles.first), 'key-fixture');
        expect(find.byType(AlertDialog), findsNothing);
        await t.tap(find.byKey(const ValueKey('agent-sync')));
        await t.pumpAndSettle();
        expect(a.agents.mesh.grants, isEmpty);
        expect(find.text('供应商密钥'), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }
}
