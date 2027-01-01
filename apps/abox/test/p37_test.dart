import 'dart:convert';
import 'dart:io';

import 'package:abox/agent.dart';
import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class Model implements AgentPort {
  int starts = 0;
  int cancels = 0;
  bool done = false;
  @override
  bool agent(Json q) {
    if (q['action'] == 'start') starts++;
    if (q['action'] == 'cancel') cancels++;
    return true;
  }

  @override
  Json agentState() => {
    'busy': !done,
    'run': {
      'text': done ? 'answer' : 'ans',
      'chunks': 1,
      'status': done ? 'complete' : 'streaming',
    },
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final a = 'a' * 64, b = 'b' * 64, c = 'c' * 64;
  Peer peer(String id, String session) => Peer({
    'id': id,
    'code': '1' * 24,
    'nearby': true,
    'trusted': true,
    'connected': true,
    'session': session,
  });
  Future<Conversations> open(String id, {File? file}) async {
    final book = Conversations(file: file, factory: databaseFactoryFfi);
    if (file != null) await book.load();
    book.execution.identify(id);
    addTearDown(book.dispose);
    return book;
  }

  Future<void> setup(Conversations host, Model model) async {
    await host.put(
      Profile('model', 'https://example.invalid/v1', 'example', id: 'qwen'),
      'fixture-api-key',
    );
    host.execution.portFactory = () => model;
    host.tools.sync({a: 'first', c: 'other'});
    host.agents.mesh.online[a] = peer(a, 'first');
    host.agents.mesh.online[c] = peer(c, 'other');
  }

  test(
    'Windows and offline origin labels distinguish this device from a peer',
    () async {
      final app = await open(a);
      const label = 'Windows 电脑';
      final info = DeviceInfo.parse({
        'model': label,
        'system': '10.0.26100',
        'platform': 'Windows',
        'app': '桌面版',
      });
      expect(info?.model, label);
      expect(app.execution.name(a), '本机');
      expect(app.execution.name(b, '本机'), isNot(contains('本机')));
      expect(app.execution.name(b, label), contains(label));
      app.agents.mesh.online[b] = peer(b, 'first')..alias = '办公室';
      expect(app.execution.name(b, label), contains('办公室'));
    },
  );

  test(
    'interrupted executor jobs are terminal and cancellation is idempotent',
    () async {
      final host = await open(b);
      final model = Model();
      await setup(host, model);
      final run = {
        'op': 'execute',
        'run': 'userTurn12345678',
        'resource': 'm:qwen',
        'question': 'public question',
        'history': [],
      };
      Future<Json> request(String op) =>
          host.agents.mesh.reply(a, 'first', {...run, 'op': op});
      expect((await request('execute'))['busy'], isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(model.starts, 1);
      final snapshot = jsonDecode(jsonEncode(host.execution.encode()));
      expect(jsonEncode(snapshot), isNot(contains('fixture-api-key')));
      expect((await request('stopRun'))['run']['status'], 'cancelled');
      expect((await request('stopRun'))['busy'], false);
      expect(model.cancels, 1);
      final restarted = await open(b);
      await setup(restarted, model);
      restarted.execution.restore(snapshot);
      // Re-creating a provider under the same ID changes its revision.
      final changed = await restarted.agents.mesh.reply(a, 'first', run);
      expect(changed['denied'], true);
      restarted.agents.restore(jsonDecode(jsonEncode(host.agents.data)));
      final reply = await restarted.agents.mesh.reply(a, 'first', run);
      expect(reply['busy'], isFalse);
      expect(reply['run']['status'], 'error');
      expect(model.starts, 1);
    },
  );

  test(
    'one remote request survives a lost acknowledgement and connection change',
    () async {
      final client = await open(a), host = await open(b);
      final model = Model();
      await setup(host, model);
      final mesh = client.agents.mesh;
      var dropped = false;
      final destinations = <String>[];
      mesh.connections([peer(b, 'first')], (p, q) async {
        destinations.add(p.id);
        final Json message = jsonDecode(q['query']);
        final reply = await host.agents.mesh.reply(a, p.session, message);
        if (message['op'] == 'execute' && !dropped) {
          dropped = true;
          client.current.execution = c;
          mesh.online[c] = peer(c, 'other');
          mesh.disconnect(b);
          host.agents.mesh.disconnect(a);
          Future.delayed(const Duration(milliseconds: 350), () {
            host.tools.sync({a: 'second', c: 'other'});
            host.agents.mesh.online[a] = peer(a, 'second');
            mesh.online[b] = peer(b, 'second');
            model.done = true;
          });
          throw 'lost ack';
        }
        return {'v': 1, ...reply};
      });
      final offer = (await client.execution.offers(b)).single;
      client.execution.select(client.current, b, offer: offer);
      await client.send('公开问题', null);
      expect(destinations.toSet(), {b});
      client.current.execution = b;
      final turn = client.current.messages.single;
      expect(turn.answer, 'answer');
      expect(turn.sender, a);
      expect(turn.executor, b);
      expect(model.starts, 1);
      final query = {'op': 'readRun', 'resource': 'm:qwen', 'run': turn.id};
      expect(
        (await host.agents.mesh.reply(c, 'other', query))['missing'],
        true,
      );
      host.tools.grantAll(a, 'second', false);
      expect(
        (await host.agents.mesh.reply(a, 'second', query))['denied'],
        true,
      );
      final dest = await open(c);
      await dest.replica.receivePage(
        ConversationReplica.unpack(client.replica.page(null, 0)),
      );
      final t = dest.topics.first;
      expect(t.execution, b);
      expect(t.creator, a);
      expect(t.messages.single.executor, b);
      expect(dest.active, isNull);
      dest.execution.select(t, c);
      expect(dest.execution.remote(t), false);
      expect(t.messages.single.executor, b);
    },
  );
  test(
    'prompt refs bind full device IDs and survive config transport',
    () async {
      final app = await open(a);
      final id = app.agents.putAgent(
        'Agent',
        '工作电脑 @ [Mac] @[工作电脑]($b)',
        'model',
        tools: true,
        executor: c,
      );
      final body = AgentSettings.portable(app.agents.exportAgent(id));
      expect(body['executor'], c);
      final agent = app.agents.body(id);
      expect(app.execution.scoped('设备信息', agent), '@$b 设备信息');
      expect(app.execution.scoped('@1234 设备信息', agent), '@1234 设备信息');
      expect(ExecutionLocation.render(body['system']), isNot(contains(b)));
    },
  );
  test(
    'SQLite and sync retain provenance and safe summaries, never replay tools',
    () async {
      final d = await Directory.systemTemp.createTemp('abox-p37');
      addTearDown(() => d.delete(recursive: true));
      final f = File('${d.path}/book.db');
      final app = await open(a, file: f);
      final t = app.beginTask('列出设备', () {})
        ..status = 'complete'
        ..tool = 'complete'
        ..result = {'listedPeers': {}, 'secret': 'private-fixture'}
        ..answer = 'hidden payload';
      app.finishTask();
      await app.save();
      final restored = await open(a, file: f);
      final row = restored.current.messages.single;
      expect(row.executor, a);
      expect(row.summary, t.summary);
      final page = restored.replica.page(null, 0);
      expect(jsonEncode(page), isNot(contains('private-fixture')));
      expect(jsonEncode(page), isNot(contains('hidden payload')));
      final other = await open(c);
      final events = ConversationReplica.unpack(page);
      await other.replica.receivePage(events);
      await other.replica.receivePage(events);
      expect(other.topics.first.messages.single.result, isNull);
      expect(other.topics.first.history(), isEmpty);
    },
  );
}
