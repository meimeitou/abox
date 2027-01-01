import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:abox/connection_runtime.dart';
import 'package:abox/core.dart';
import 'package:abox/conversations.dart';

import 'lan_pair.dart';

import 'package:abox/directories.dart';
import 'package:abox/lan.dart';
import 'package:abox/services_panel.dart';
import 'package:abox/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'p37_test.dart' show Model;
import 'p39_test.dart' show a, b, c, make;

class _Wire extends Fake implements Lan {
  _Wire(this.path);
  @override
  final String path;
}

class _NoUI extends Fake implements BuildContext {}

void connect(Conversations one, Conversations two, {List<Json>? sent}) {
  final x = one.execution, y = two.execution;
  x.mesh.transport = (p, q) async {
    if (p.id != y.self) throw 'offline';
    final Json request = jsonDecode(q['query']);
    sent?.add(request);
    final response = await y.mesh.reply(x.self, p.session, request);
    return {'v': 1, ...jsonDecode(jsonEncode(response)) as Json};
  };
}

Future<Model> configure(Conversations host) async {
  await host.put(
    Profile('对话', 'https://example.invalid/v1', 'qwen', id: 'model1'),
    'fixture-only',
  );
  final model = Model()..done = true;
  host.execution.portFactory = () => model;
  return model;
}

Future<void> announce(Conversations host, Conversations client) async {
  host.execution.announce(host.agents.mesh.online[client.execution.self]!);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  test(
    'Iroh publishes services without configuration sync, serves a loan and revokes',
    () async {
      final dir = await Directory.systemTemp.createTemp('abox-services-lan-');
      var next = 0;
      final bridge =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      bridge.setMockMethodCallHandler(
        folders,
        (_) async => '${dir.path}/${next++}',
      );
      addTearDown(() async {
        bridge.setMockMethodCallHandler(folders, null);
        await dir.delete(recursive: true);
      });
      Future<DirectoryService> open() async {
        final book = Conversations(), lan = await Lan.open();
        final service = DirectoryService(lan, book, _NoUI());
        bindDeviceEvents(service, null);
        addTearDown(() {
          service.dispose();
          book.dispose();
          lan.close();
        });
        return service;
      }

      final host = await open(), client = await open();
      await pairLocal(host.lan, client.lan);
      for (final endpoint in [host, client]) {
        endpoint.book.execution.identify(endpoint.lan.read().id);
        endpoint.book.tools.sync({
          for (final p in endpoint.online) p.id: p.session,
        });
        endpoint.book.agents.mesh.connections(
          endpoint.online,
          endpoint.request,
        );
      }
      final port = await configure(host.book);
      final peer = client.book.execution.self;
      final model = host.book.services.publish(peer, 'model', 'model1', 'Qwen');
      host.book.services.read = (item, term, live) async => {
        'matches': [
          {'source': 'notes.md', 'excerpt': term},
        ],
      };
      host.book.services.publish(peer, 'knowledge', 'local', '测试资料');
      final services = client.book.services;
      Future<void> wait(bool Function() done) async {
        for (int i = 0; i < 100; i++) {
          if (done()) return;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        fail('service list did not converge');
      }

      await wait(() => services.available('knowledge').isNotEmpty);
      final r = await services.fetch(
        services.available('knowledge').single,
        term: 'Iroh',
      );
      expect(r['matches'].single['excerpt'], 'Iroh');
      services.useModel(services.available('model').single);
      await client.book.send('public sample', null, plainOnly: true);
      expect(client.book.current.messages.single.answer, 'answer');
      expect(port.starts, 1);
      expect(client.book.agents.peers, isEmpty);
      expect(client.book.profiles, isEmpty);
      host.book.services.revoke(model);
      await wait(() => services.available('model').isEmpty);
    },
    skip:
        !Platform.isMacOS ||
        libraryPath.isEmpty ||
        !const bool.fromEnvironment('ABOX_TEST_LAN'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'model loan retains local execution, no config sync or secrets',
    () async {
      final guest = make(a), host = make(b);
      final calls = <Json>[], packets = <Json>[];
      connect(guest, host, sent: calls);
      connect(host, guest, sent: packets);
      final model = await configure(host);
      final id = host.services.publish(a, 'model', 'model1', 'Qwen');
      await Future<void>.delayed(Duration.zero);
      expect(host.agents.peers, isEmpty);
      expect(host.agents.mesh.grants, isEmpty);
      expect(host.services.listings(c), isEmpty);
      expect(guest.profiles, isEmpty);
      guest.services.useModel(guest.services.available('model').single);
      await guest.send('hello', null, plainOnly: true);
      final m = guest.current.messages.single;
      expect(m.answer, 'answer');
      expect(m.executor, a);
      expect(m.origin!['modelPeer'], b);
      expect(calls.first['service'], id);
      expect(jsonEncode([calls, packets]), isNot(contains('fixture-only')));
      expect(jsonEncode(packets), isNot(contains('example.invalid')));
      await expectLater(
        host.agents.mesh.reply(c, 'first', calls.first),
        throwsA(anything),
      );
      host.services.revoke(id);
      await guest.send('no retry', null, plainOnly: true);
      expect(guest.current.messages.last.status, 'error');
      expect(guest.active, isNull);
      expect(model.starts, 1);
    },
  );
  test(
    'revocation cancels a running inference and invalidates tickets',
    () async {
      final host = make(b);
      final model = await configure(host)
        ..done = false;
      final id = host.services.publish(a, 'model', 'model1', 'Qwen');
      final response = await host.agents.mesh.reply(a, 'first', {
        'op': 'start',
        'service': id,
        'prompt': 'hello',
        'history': [],
      });
      host.services.revoke(id);
      expect(model.cancels, 1);
      await expectLater(
        host.agents.mesh.reply(a, 'first', {
          'op': 'status',
          'ticket': response['ticket'],
        }),
        throwsA(anything),
      );
    },
  );
  test(
    'service requests cannot name another root or finish after revoke',
    () async {
      final host = make(b);
      final id = host.services.publish(a, 'knowledge', 'private-root', 'Docs');
      final gate = Completer<Json>();
      host.services.read = (item, term, live) => gate.future;
      final req = {'op': 'serviceRead', 'service': id, 'term': 'plan'};
      await expectLater(
        host.agents.mesh.reply(c, 'first', req),
        throwsA(anything),
      );
      await expectLater(
        host.agents.mesh.reply(a, 'first', {...req, 'path': 'other'}),
        throwsA(anything),
      );
      final future = host.agents.mesh.reply(a, 'first', req);
      host.services.removeRoot('private-root');
      gate.complete({'text': 'secret'});
      await expectLater(future, throwsA(anything));
      expect(host.services.listings(a), isEmpty);
    },
  );
  test('real staged files, excerpt lookup and static preview only read allowed resources', () async {
    final host = make(b), guest = make(a);
    connect(host, guest);
    connect(guest, host);
    final dir = await Directory.systemTemp.createTemp('abox-static-preview-');
    addTearDown(() => dir.delete(recursive: true));
    final bridge =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final documents = {
      'readme.md': 'ABox 第三批 提供检索。',
      'other.txt': 'unrelated',
      'index.html': '<body><h1>作品</h1><img src="logo.png"><script>secret</script><img src="https://other.test/file.jpg"><img src="../secret.png"><iframe src="file:///private">hidden</iframe></body>',
      'logo.png': 'sample',
    };
    final reads = <String>[];
    bridge.setMockMethodCallHandler(folders, (call) async {
      if (call.method == 'folderRoots') {
        return [
          {'id': 'documents', 'name': 'Docs'},
        ];
      }
      expect(call.arguments['root'], 'documents');
      if (call.method == 'folderList') {
        return [
          for (final e in documents.entries)
            {'name': e.key, 'dir': false, 'size': utf8.encode(e.value).length},
        ];
      }
      expect(call.method, 'folderStage');
      final name = call.arguments['path'].single as String;
      reads.add(name);
      final token = 'f' * 32;
      final f = File('${dir.path}/outbox/$token');
      await f.create(recursive: true);
      await f.writeAsString(documents[name]!);
      return token;
    });
    addTearDown(() => bridge.setMockMethodCallHandler(folders, null));
    DirectoryService(_Wire(dir.path), host, _NoUI());
    final docs = host.services.publish(a, 'knowledge', 'documents', '资料库');
    final web = host.services.publish(
      a,
      'web',
      'documents',
      '站点',
      page: 'index.html',
    );
    await Future<void>.delayed(Duration.zero);
    final hits = await guest.services.fetch(
      guest.services.available('knowledge').single,
      term: '第三批',
    );
    expect(hits['matches'].single['source'], 'readme.md');
    expect(hits['matches'].single['excerpt'], contains('第三批'));
    expect(jsonEncode(hits), isNot(contains('unrelated')));
    final data = await guest.services.fetch(
      guest.services.available('web').single,
    );
    expect(data['blocks'], [
      {'text': '作品'},
      {'image': base64Encode(utf8.encode('sample'))},
    ]);
    expect(reads, ['readme.md', 'other.txt', 'index.html', 'logo.png']);
    expect(Directory('${dir.path}/outbox').listSync(), isEmpty);
    expect(docs, isNot(web));
  });
  test(
    'recommendation filters version, busy/low power, source and permissions',
    () async {
      final client = make(a), host = make(b);
      final calls = <Json>[];
      connect(client, host, sent: calls);
      connect(host, client);
      await configure(client);
      final model = await configure(host);
      await announce(host, client);
      final x = client.execution, t = client.current;
      expect((await x.recommendations(t)).first.peer, isNull);
      client.powerLimited = true;
      final pick = (await x.recommendations(t)).first;
      expect(pick.peer?.id, b);
      expect(
        calls.every((v) => v.length == 1 && v['op'] == 'executors'),
        isTrue,
      );
      await client.send('real request', null, runAt: pick, plainOnly: true);
      expect(t.messages.single.executor, b);
      expect(t.execution, a);
      expect(model.starts, 1);
      t.agentId = 'a:missing';
      expect(await x.recommendations(t, requested: b), isEmpty);
      t.agentId = null;
      expect(
        await x.recommendations(t, requested: b, needsFiles: true, source: a),
        isEmpty,
      );
      host.tools.grantAll(a, 'first', false);
      expect(await x.recommendations(t, requested: b), isEmpty);
      x.mesh.disconnect(b);
      expect(await x.recommendations(t, requested: b), isEmpty);
    },
  );
  test('routing distinguishes targets from model and assistant requests', () {
    expect(executionCommand('看看 @Mac 的系统信息'), isNull);
    expect(executionCommand('用 Mac 的模型概括这段文字')?.model, true);
    expect(executionCommand('用 Mac 上的助手把原图发给 @电脑')?.host, 'Mac');
  });
  testWidgets('device panel exposes only services shared with that peer', (
    tester,
  ) async {
    final book = make(a);
    book.services.publish(b, 'knowledge', 'root', '测试文档');
    book.services.publish(c, 'knowledge', 'hidden', '不可见');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ListView(children: [ServicePanel(book, b)])),
      ),
    );
    await tester.tap(find.text('共享服务'));
    await tester.pumpAndSettle();
    expect(find.text('不可见'), findsNothing);
    expect(find.text('测试文档'), findsOneWidget);
    await tester.tap(find.text('停止共享'));
    await tester.pumpAndSettle();
    expect(book.services.listings(b), isEmpty);
    expect(book.services.listings(c), hasLength(1));
  });

  for (final width in [390.0, 1360.0]) {
    testWidgets('execution menu, confirmation and cancelled draft at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 870);
      addTearDown(tester.view.reset);
      final book = make(a), host = make(b);
      connect(book, host);
      connect(host, book);
      final port = await configure(host);
      host.execution.announce(host.agents.mesh.online[a]!);
      await tester.pumpWidget(
        MaterialApp(
          home: Workspace(
            onTheme: (_) {},
            coreStatus: 'ok',
            peers: [book.agents.mesh.online[b]!],
            running: true,
            busy: false,
            localId: a,
            clips: null,
            onSend: (_) {},
            onPair: (_) {},
            transfers: const [],
            transferTile: (_) => const SizedBox.shrink(),
            connectionSettings: const [],
            conversations: book,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('execution-device')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自动推荐').last);
      await tester.pumpAndSettle();
      expect(book.current.automatic, true);
      final input = find.descendant(
        of: find.byKey(const ValueKey('message-surface')),
        matching: find.byType(TextField),
      );
      await tester.enterText(input, '测试推荐');
      await tester.pump();
      await tester.tap(find.byTooltip('发送消息'));
      await tester.pumpAndSettle();
      expect(find.textContaining('执行本轮'), findsOneWidget);
      expect(port.starts, 0);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, '测试推荐');
      expect(book.current.messages, isEmpty);
    });
  }

  test(
    'SQLite keeps publisher grants local and revocation remains after restart',
    () async {
      final root = await Directory.systemTemp.createTemp('p39-grants-');
      addTearDown(() => root.delete(recursive: true));
      Future<Conversations> open() async {
        final book = Conversations(
          file: File('${root.path}/chat.sqlite'),
          factory: databaseFactoryFfi,
        );
        await book.load();
        expect(book.warning, isNull);
        book.execution.identify(a);
        return book;
      }

      final first = await open();
      await configure(first);
      final id = first.services.publish(b, 'model', 'model1', 'Remote Qwen');
      first.services.publish(c, 'web', 'site', '文档', page: 'index.html');
      await first.save();
      first.dispose();
      final second = await open();
      expect(second.services.listings(b).single['id'], id);
      expect(second.services.lookup(c, id), isNull);
      expect(second.services.listings(c).single['kind'], 'web');
      second.services.revoke(id);
      second.agents.revoke(c);
      await second.save();
      second.dispose();
      final third = await open();
      addTearDown(third.dispose);
      expect(third.services.listings(b), isEmpty);
      expect(third.services.listings(c), isEmpty);
    },
  );
  testWidgets('knowledge excerpts are inserted only by explicit choice', (
    tester,
  ) async {
    final client = make(a), provider = make(b);
    connect(client, provider);
    connect(provider, client);
    provider.services.publish(a, 'knowledge', 'notes', '公开知识库');
    provider.services.read = (item, term, live) async => {
      'matches': [
        {'source': 'docs/today.md', 'excerpt': '匹配内容'},
      ],
    };
    String? quote;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => readService(
                context,
                client,
                client.services.available('knowledge').single,
                quote: (v) => quote = v,
              ),
              child: const Text('查询'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('查询'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '内容');
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    expect(quote, isNull);
    await tester.tap(find.text('引用到输入框'));
    await tester.pumpAndSettle();
    expect(quote, contains('docs/today.md'));
    expect(quote, contains('匹配内容'));
    expect(client.current.messages, isEmpty);
  });

  test('send-only ends with delivery, no operating system request', () async {
    final x = make(a).execution;
    final instruction = OpenInstruction.parse('把执行端上的example.png发送到 @$b')!;
    expect(instruction.kind, 'delivery');
    expect(instruction.resolve(x.mesh.online.values.toList(), '')?.id, b);
    expect(OpenInstruction.parse('把example.png发送到 @$b 并打开')!.kind, 'file');
    expect(OpenInstruction.parse('把执行端上的example.exe发送到 @$b'), isNull);
    final calls = <Json>[];
    x.mesh.transport = (peer, request) async {
      calls.add(request);
      return {'v': 1};
    };
    final j = await x.beginOpen(
      'delivery123456789',
      b,
      c,
      'delivery',
      'example.png',
    );
    await x.sendOpen(j);
    expect(j['state'], 'delivered');
    expect(calls, isEmpty);
  });
  test(
    'eligible agent needs matching version and current tool grants',
    () async {
      final host = make(b), client = make(a);
      connect(client, host);
      connect(host, client);
      await configure(host);
      final id = host.agents.putAgent('资料助手', '测试', 'model1', tools: true);
      await configure(client);
      client.agents.restore(jsonDecode(jsonEncode(host.agents.data)));
      expect(client.switchAssistant(id), true);
      await announce(host, client);
      Future<List<ExecutionPick>> options() => client.execution.recommendations(
        client.current,
        requested: b,
        source: b,
        destination: c,
        needsFiles: true,
      );
      expect((await options()).single.peer!.id, b);
      host.agents.putAgent('资料助手', '改版', 'model1', id: id, tools: true);
      expect(await options(), isEmpty);
    },
  );
}
