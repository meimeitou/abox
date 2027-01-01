import 'dart:convert';
import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:abox/directories.dart';
import 'package:abox/lan.dart';
import 'package:abox/transfer_center.dart';
import 'package:material_ui/material_ui.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'p37_test.dart' show Model;

final a = 'a' * 64, b = 'b' * 64, c = 'c' * 64;
Peer peer(String id) => Peer({
  'id': id,
  'code': 'xyz',
  'trusted': true,
  'session': 'first',
  'connected': true,
  'nearby': true,
});
Conversations make(String id) {
  final x = Conversations(factory: databaseFactoryFfi);
  x.execution.identify(id);
  for (final p in [a, b, c].where((p) => p != id)) {
    x.agents.mesh.online[p] = peer(p);
  }
  x.tools.sync({for (final p in x.agents.mesh.online.keys) p: 'first'});
  addTearDown(x.dispose);
  return x;
}

Json req([String id = 'teststep12345678']) => {
  'op': 'openRequest',
  'issued': DateTime.now().millisecondsSinceEpoch,
  'step': id,
  'from': a,
  'kind': 'file',
  'value': '湖畔.png',
  'digest': 'd' * 64,
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  test('Only unambiguous supported operations can be requested', () {
    final op = OpenInstruction.parse('把湖畔这张原图发到 @$b 并打开')!;
    expect(op.value, '湖畔');
    expect(op.resolve([peer(b), peer(c)], '')?.id, b);
    expect(OpenInstruction.parse('在 @$b 上打开计算器')!.kind, 'app');
    expect(OpenInstruction.parse('不要打开计算器'), isNull);
    expect(OpenInstruction.parse('把 @$c 文件名为湖畔.png发送到 @$b 并打开'), isNull);
    for (final s in [
      'http://example.org',
      'https://u@example.org',
      'file:///abc',
      'javascript:test',
      'https://a.org\\evil',
    ]) {
      expect(RemoteActions.https(s), isNull);
    }
    expect(
      RemoteActions.https('https://example.org/a'),
      'https://example.org/a',
    );
  });
  test(
    'push delivers incremental text and final snapshot without read polling',
    () async {
      final client = make(a), host = make(b), model = Model();
      await host.put(
        Profile('QA', 'https://example.invalid/v1', 'model', id: 'qwen'),
        'fixture',
      );
      host.execution.portFactory = () => model;
      final before = <String>[], events = <Json>[];
      client.agents.mesh.transport = (p, q) async {
        final Json m = jsonDecode(q['query']);
        before.add(m['op']);
        return {'v': 1, ...await host.agents.mesh.reply(a, p.session, m)};
      };
      host.agents.mesh.transport = (p, q) async {
        final Json m = jsonDecode(q['query']);
        events.add(m);
        final ack = await client.agents.mesh.reply(b, p.session, m);
        if (events.length == 1) {
          model.done = true;
          await client.agents.mesh.reply(b, p.session, m);
        }
        return {'v': 1, ...ack};
      };
      client.execution.select(
        client.current,
        b,
        offer: (await client.execution.offers(b)).single,
      );
      await client.send('hello', null);
      expect(before, isNot(contains('readRun')));
      expect(events.length, 2);
      expect(events.last['data']['run']['text'], 'wer');
      expect(client.current.messages.single.answer, 'answer');
      expect(model.starts, 1);
    },
  );
  test(
    'only the target can complete a restored step, first receipt wins',
    () async {
      final host = make(b);
      final x = host.execution;
      const id = 'userTurn12345678';
      final step = sha256.convert(utf8.encode('$a/$id')).toString();
      final j = await x.beginOpen(
        step,
        c,
        a,
        'file',
        '湖畔.png',
        digest: 'd' * 64,
      );
      j.addAll({'submitted': true, 'state': 'pending'});
      final snapshot = jsonDecode(jsonEncode(x.encode()));
      snapshot['runs']['$a/$id'] = <String, dynamic>{'busy': true, 'seq': 3};
      final restored = make(b).execution..restore(snapshot);
      expect(restored.encode()['runs']['$a/$id']['busy'], true);
      final receipt = {'step': step, 'state': 'saved'};
      expect(await restored.onReceipt(a, receipt), isEmpty);
      expect(restored.actions.values.single['state'], 'pending');
      expect((await restored.onReceipt(c, receipt))['received'], true);
      await restored.onReceipt(c, {...receipt, 'state': 'opened'});
      expect(restored.actions.values.single['state'], 'saved');
      final again = make(b).execution
        ..restore(jsonDecode(jsonEncode(restored.encode())));
      final run = again.encode()['runs']['$a/$id'];
      expect(run['summary'], '已送达 · 仅保存，未打开');
      expect(run['busy'], false);
    },
  );
  test(
    'restart only resumes a staged source and cancel prevents re-delivery',
    () async {
      final x = make(b).execution;
      final j = await x.beginOpen(
        'teststep12345678',
        c,
        a,
        'file',
        '湖畔.png',
        digest: 'd' * 64,
      );
      j['path'] = ['湖畔.png'];
      await x.beginOpen(
        'teststep12345679',
        c,
        a,
        'file',
        '湖畔.png',
        digest: 'd' * 64,
      );
      final next = make(b).execution
        ..restore(jsonDecode(jsonEncode(x.encode())));
      final rows = next.actions.values;
      expect(rows.map((r) => r['state']), ['paused', 'interrupted']);
      await next.cancelOpen(rows.first);
      next.recoverFile = (_) async => fail('should not resume');
      next.tickActions();
      expect(rows.first['state'], 'cancelled');
    },
  );
  test('discovery ignores stale revisions and expires on disconnect', () async {
    final mesh = make(a).agents.mesh;
    Json packet(int rev) => {
      'op': 'capabilities',
      'version': 1,
      'revision': rev,
      'operations': rev == 2 ? ['openLink'] : [],
      'apps': [],
    };
    await mesh.reply(b, 'first', packet(2));
    await mesh.reply(b, 'first', packet(1));
    expect(mesh.book.execution.capabilities(b)!.operations, {'openLink'});
    await mesh.reply(b, 'first', {...packet(3), 'version': 2});
    expect(mesh.book.execution.capabilities(b)!.operations, isEmpty);
    mesh.disconnect(b);
    expect(mesh.book.execution.capabilities(b), isNull);
    await expectLater(mesh.reply(b, 'first', packet(3)), throwsA(anything));
  });
  test(
    'open requests bind the resource and expire, app sharing is opt-in',
    () async {
      final x = make(b).execution;
      final app = {
        ...req(),
        'kind': 'app',
        'value': x.localApps.single,
        'digest': null,
      };
      expect((await x.receiveOpen(a, app))['state'], 'revoked');
      x.shareApp(a, true);
      expect(
        (await x.receiveOpen(a, {...app, 'issued': 0}))['state'],
        'expired',
      );
      await expectLater(
        x.receiveOpen(a, {...app, 'value': 'unlisted'}),
        throwsA(anything),
      );
      expect((await x.receiveOpen(a, app))['state'], 'pending');
      x.shareApp(a, false);
      expect((await x.receiveOpen(a, app))['state'], 'revoked');
      final link = {
        ...req('separateLink1234'),
        'kind': 'link',
        'value': 'https://example.org/',
        'digest': null,
      };
      expect((await x.receiveOpen(a, link))['state'], 'pending');
      await expectLater(
        x.receiveOpen(a, {...link, 'value': 'https://other.org/'}),
        throwsA(anything),
      );
      expect(
        (await x.receiveOpen(a, {...link, 'op': 'openCancel'}))['state'],
        'cancelled',
      );
      expect((await x.receiveOpen(a, link))['state'], 'cancelled');
    },
  );

  test(
    'lost open acknowledgement reconciles without dispatching twice',
    () async {
      final host = make(a), target = make(b);
      final ops = <String>[];
      host.agents.mesh.transport = (p, q) async {
        final Json msg = jsonDecode(q['query']);
        ops.add(msg['op']);
        final response = await target.agents.mesh.reply(a, p.session, msg);
        if (ops.length == 1) throw 'lost acknowledgement';
        return {'v': 1, ...response};
      };
      final job = await host.execution.beginOpen(
        'openStep12345678',
        b,
        a,
        'file',
        '湖畔.png',
        digest: 'd' * 64,
      );
      await host.execution.sendOpen(job);
      await target.execution.decide(
        target.execution.actions.values.single,
        false,
      );
      job['state'] = 'unknown';
      await host.execution.refreshReceipt(job);
      await host.execution.sendOpen(job);
      expect(ops, ['openRequest', 'openStatus']);
      expect(job['state'], 'saved');
    },
  );

  testWidgets('only target sees consent, save only does not launch', (
    tester,
  ) async {
    final x = make(b).execution;
    x.dispatchOpen = (_, _) async => fail('must not open');
    await x.receiveOpen(a, req());
    final row = x.actions.values.single;
    Future<void> show(Json job) => tester.pumpWidget(
      MaterialApp(home: Scaffold(body: RemoteActionTile(x, job))),
    );
    await show({...row, 'incoming': false});
    expect(find.text('允许一次'), findsNothing);
    await show(row);
    expect(find.text('允许一次'), findsOneWidget);
    await tester.tap(find.text('仅保存'));
    await tester.pumpAndSettle();
    await show(row);
    expect(find.text('允许一次'), findsNothing);
    expect(find.text('仅保存，未打开'), findsOneWidget);
  });

  test('one decision, one dispatch across races, restart and replay', () async {
    final x = make(b).execution;
    int calls = 0;
    x.dispatchOpen = (job, live) async {
      calls++;
      return live();
    };
    await x.receiveOpen(a, req());
    final row = x.actions.values.single;
    final launch = x.decide(row, true);
    final crashed = make(b).execution
      ..restore(jsonDecode(jsonEncode(x.encode())));
    expect(crashed.actions.values.single['state'], 'unknown');
    await x.decide(row, true);
    await launch;
    expect((await x.receiveOpen(a, req()))['state'], 'opened');
    expect(calls, 1);
    await expectLater(
      x.receiveOpen(a, {...req(), 'value': 'other.pdf'}),
      throwsA(anything),
    );
    expect(
      (await x.receiveOpen(c, {...req(), 'op': 'openStatus'}))['state'],
      'missing',
    );
  });
  test(
    'delegated file never auto launches, refusal and revocation survive replay',
    () async {
      final x = make(b).execution..setOpenPolicy(a, 'images');
      final msg = {...req(), 'from': c};
      await x.receiveOpen(a, msg);
      expect(x.actions.values.single['state'], 'pending');
      await x.decide(x.actions.values.single, false);
      expect((await x.receiveOpen(a, msg))['state'], 'saved');
      final other = {...req('secondstep123456'), 'from': c};
      await x.receiveOpen(a, other);
      x.setOpenPolicy(a, 'deny');
      expect((await x.receiveOpen(a, other))['state'], 'revoked');
      expect(
        (await x.receiveOpen(a, req('thirdstep1234567')))['state'],
        'revoked',
      );
    },
  );
  test(
    'open is tied to original sender and bytes in committed receipt',
    () async {
      final root = await Directory.systemTemp.createTemp('p39-inbox');
      addTearDown(() => root.delete(recursive: true));
      await Directory('${root.path}/inbox').create();
      final path = '${root.path}/inbox/$c';
      final data = File('$path.data');
      await data.writeAsString('abc');
      await File('$path.json').writeAsString(
        jsonEncode({
          'id': c,
          'peer': a,
          'size': 3,
          'done': 3,
          'status': 'complete',
          'name': '湖畔.png',
          'incoming': true,
        }),
      );
      final job = {
        ...req(),
        'digest': sha256.convert(utf8.encode('abc')).toString(),
        'peer': a,
      };
      expect((await verifiedInbox(root.path, job))?.id, c);
      expect(await verifiedInbox(root.path, {...job, 'peer': b}), isNull);
      await data.writeAsString('def');
      expect(await verifiedInbox(root.path, job), isNull);
    },
  );
}
