import 'dart:convert';
import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  Conversations make() {
    final b = Conversations();
    addTearDown(b.dispose);
    return b;
  }

  test('assistant and model overrides stay in the same topic and preserve defaults', () {
    final book = make();
    final first = Profile('模型甲', 'https://example.invalid/v1', 'a', id: 'a');
    final second = Profile('模型乙', 'https://example.invalid/v1', 'b', id: 'b');
    book.profiles.addAll([first, second]);
    book.defaultId = first.id;
    final home = book.agents.putAgent('默认', 'base', first.id);
    book.agents.defaultAgent = home;
    final alternate = book.agents.putAgent('临时', 'extra', first.id);
    final topic = book.current;
    topic.draft = '保留草稿';
    expect(book.switchAssistant(alternate), isTrue);
    expect(book.switchModel(second.id), isTrue);
    expect(book.switchModel('missing'), isFalse);
    expect(book.current, same(topic));
    expect(topic.draft, '保留草稿');
    expect(topic.route?['id'], alternate);
    expect(topic.profileId, second.id);
    expect(book.defaultId, first.id);
    expect(book.agents.defaultAgent, home);
    expect(book.agents.body(alternate)?['model'], first.id);
    expect(book.switchAssistant(''), isTrue);
    expect(topic.route, isNull);
    expect(topic.profileId, first.id);
  });
  final peer = Peer({
    'id': 'a' * 64,
    'code': '1' * 24,
    'nearby': true,
    'trusted': true,
    'connected': true,
    'session': 'b' * 64,
  });
  final p = Profile('公开模型', 'https://example.invalid/v1', 'test', id: 'test');
  test(
    'offline concurrent edits converge after explicit resolution and rollback',
    () {
      final a = make().agents, b = make().agents;
      final id = a.putAgent('原版', 'base', 'test');
      final orig = a.records[id]!.first;
      b.merge(id, orig);
      a.putAgent('本机', 'local', 'test', id: id);
      b.putAgent('对端', 'remote', 'test', id: id);
      a.merge(id, b.records[id]!.first);
      b.merge(id, a.records[id]!.first);
      expect(a.conflicts[id], hasLength(1));
      expect(a.merge(id, b.records[id]!.first), isFalse);
      a.restoreVersion(id, a.conflicts[id]!.first);
      expect(b.merge(id, a.records[id]!.first), isTrue);
      expect(b.conflicts, isEmpty);
      expect(b.body(id)!['system'], 'remote');
      a.restoreVersion(id, orig);
      expect(b.merge(id, a.records[id]!.first), isTrue);
      expect(b.body(id)!['system'], 'base');
      b.edit(id, null);
      a.merge(id, b.records[id]!.first);
      expect(a.agents, isEmpty);
      expect(a.merge(id, orig), isFalse);
    },
  );

  test(
    'model edits converge to one version and a deleted model stays deleted',
    () async {
      final a = make(), b = make();
      await a.put(p, '');
      final original = a.agents.records['m:test']!.single;
      b.agents.merge('p:test', a.agents.records['p:test']!.single);
      b.agents.merge('m:test', original);
      Future<void> resize(Conversations book, int size) async {
        final old = book.find('test')!;
        await book.put(
          Profile.read({...old.toJson(), 'window_size': size}),
          '',
          previous: old,
          activate: false,
        );
      }

      await resize(a, 524288);
      await resize(b, 1048576);
      final left = a.agents.records['m:test']!.single..['time'] = 10;
      final right = b.agents.records['m:test']!.single..['time'] = 20;
      a.agents.merge('m:test', right);
      b.agents.merge('m:test', left);
      for (final book in [a, b]) {
        expect(book.find('test')!.window, 1048576);
        expect(book.agents.conflicts, isEmpty);
        expect(book.agents.records['m:test']!.single['rev'], right['rev']);
        expect(book.agents.merge('m:test', original), isFalse);
        expect(
          () => book.agents.restoreVersion('m:test', original),
          throwsArgumentError,
        );
      }
      await a.deleteProfile(a.find('test')!);
      await resize(b, 2097152);
      final deleted = a.agents.records['m:test']!.single;
      final modified = b.agents.records['m:test']!.single;
      a.agents.merge('m:test', modified);
      b.agents.merge('m:test', deleted);
      for (final book in [a, b]) {
        expect(book.agents.records['m:test']!.single['body'], isNull);
        expect(book.find('test'), isNull);
        expect(book.agents.merge('m:test', modified), isFalse);
        expect(book.agents.merge('m:test', original), isFalse);
        expect(book.agents.conflicts, isEmpty);
      }
      expect(a.agents.records['d:default']!.single['body'], isNull);
      expect(
        () => a.agents.merge('m:test', {
          ...modified,
          'clock': {a.agents.site: 30, b.agents.site: 30},
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'SQLite retains one model snapshot and preserves agent versions',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'abox-settings-restart',
      );
      addTearDown(() => dir.delete(recursive: true));
      Conversations open() => Conversations(
        file: File('${dir.path}/conversations.sqlite3'),
        factory: databaseFactoryFfi,
      );
      final b = open();
      await b.load();
      await b.put(p, '');
      final id = b.agents.putAgent('助手', 'old prompt', p.id);
      b.agents.defaultAgent = id;
      b.agents.putAgent('助手', 'new prompt', p.id, id: id);
      final prev = b.agents.records['m:test']!.single;
      await b.put(
        Profile.read({...p.toJson(), 'window_size': 1048576}),
        '',
        previous: p,
        activate: false,
      );
      b.setDefault(b.find('test')!);
      await b.save();
      b.dispose();
      final c = open();
      await c.load();
      expect(c.warning, isNull);
      expect(c.agents.defaultAgent, id);
      expect(c.find('test')!.window, 1048576);
      expect(c.defaultId, 'test');
      expect(c.agents.records[id], hasLength(2));
      expect(c.agents.conflicts, isEmpty);
      expect(c.agents.merge('m:test', prev), isFalse);
      final db = await databaseFactoryFfi.openDatabase(
        '${dir.path}/conversations.sqlite3',
        options: OpenDatabaseOptions(singleInstance: false),
      );
      try {
        final row = (await db.query('agent_config')).single;
        final data = jsonDecode(row['data'] as String);
        expect(data['records']['m:test'], hasLength(1));
        expect(data['records']['d:default'], hasLength(1));
        expect(data['records'][id], hasLength(2));
        expect(data['conflicts'], isEmpty);
      } finally {
        await db.close();
        c.dispose();
      }
    },
  );

  test(
    'only provider fetch on an active sync connection includes a key',
    () async {
      final a = make();
      await a.put(p, 'private-fixture-123');
      final m = a.agents.mesh;
      m.online[peer.id] = peer;
      Future<Json> ask(String op, [String id = 'p:test']) =>
          m.reply(peer.id, peer.session, {'op': op, 'id': id, 'sync': true});
      expect((await ask('catalog'))['offers'], isEmpty);
      expect((await ask('catalog'))['index'], isNull);
      await expectLater(ask('get'), throwsA(isA<String>()));
      a.agents.peers.add(peer.id);
      expect(
        jsonEncode(await ask('catalog')),
        isNot(contains('private-fixture')),
      );
      expect(
        jsonEncode(await ask('get', 'm:test')),
        isNot(contains('private-fixture')),
      );
      expect((await ask('get'))['apiKey'], 'private-fixture-123');
      await expectLater(ask('key'), throwsA(isA<String>()));
      m.grant(peer.id, 'm:test', true);
      expect((await ask('catalog'))['offers'], hasLength(1));
      m.disconnect(peer.id);
      expect(m.grants, isEmpty);
      await expectLater(ask('catalog'), throwsA(isA<String>()));
    },
  );
  test(
    'remote profile cannot redirect credentials or publish a saved-key flag',
    () async {
      final a = make();
      await a.put(p, 'fake-private');
      final b = make();
      b.agents.merge(
        'p:test',
        a.agents.records['p:test']!.first,
        apiKey: 'example',
      );
      b.agents.merge('m:test', a.agents.records['m:test']!.first);
      final bad = AgentSettings.cleanModel(p)
        ..['url'] = 'https://other.invalid/v1';
      b.agents.edit('m:test', bad);
      expect(
        () => a.agents.merge('m:test', b.agents.records['m:test']!.first),
        throwsFormatException,
      );
      expect(a.find('test')!.url, p.url);
      final previous = a.agents.records['p:test']!.first;
      final next = {
        ...previous,
        'rev': 'later',
        'clock': {a.agents.site: 3},
      };
      for (final key in ['', 'invalid key', 'x' * 4097, null]) {
        expect(
          () => a.agents.merge('p:test', next, apiKey: key),
          throwsFormatException,
        );
      }
      expect(
        () => a.agents.merge('p:test', {
          ...next,
          'body': {
            ...a.agents.body('p:test')!,
            'url': 'https://other.invalid/v1',
          },
        }, apiKey: 'wrong'),
        throwsFormatException,
      );
      expect(await a.token(p), 'fake-private');
      expect(a.agents.version('p:test'), previous['rev']);

      expect(
        () => b.agents.edit('m:test', {...bad, 'savedKey': true}),
        throwsFormatException,
      );
    },
  );
  test('SQLite stores a provider credential but not invocation grants or keys in portable configs', () async {
    final dir = await Directory.systemTemp.createTemp('abox-p19');
    addTearDown(() => dir.delete(recursive: true));
    Conversations open() => Conversations(
      file: File('${dir.path}/conversations.sqlite3'),
      factory: databaseFactoryFfi,
    );
    final b = open();
    await b.load();
    await b.put(p, 'provider-fixture');
    final id = b.agents.putAgent('助手', 'test prompt', 'test');
    b.agents.peers.add(peer.id);
    b.agents.mesh.online[peer.id] = peer;
    b.agents.mesh.grant(peer.id, id, true);
    await b.save();
    b.dispose();
    final c = open();
    await c.load();
    expect(c.agents.body(id)?['label'], '助手');
    expect(c.agents.mesh.grants, isEmpty);
    expect(c.agents.peers, contains(peer.id));
    expect(await c.token(c.find('test')!), 'provider-fixture');
    expect(c.agents.exportAgent(id), isNot(contains('provider-fixture')));
    expect(jsonEncode(c.agents.data), isNot(contains('provider-fixture')));
    c.dispose();
  });
  test(
    'portable prompts exclude credentials and never grant tools on import',
    () {
      final a = make().agents;
      final id = a.putAgent('文件助手', 'hello', 'test', tools: true);
      final imported = AgentSettings.portable(a.exportAgent(id));
      expect(imported['tools'], isFalse);
      expect(imported['system'], 'hello');
      expect(
        () => AgentSettings.portable('{"format":"abox-agent-v1","agent":{}}'),
        throwsA(anything),
      );
    },
  );
  test('versioned default changes future topics only and invalidates shared models on edits', () async {
    final host = make();
    await host.put(p, 'fake');
    final second = Profile(
      '备用',
      'https://example.invalid/v1',
      'another',
      id: 'test2',
    );
    await host.put(second, 'value');
    final b = make();
    for (final e in host.agents.records.entries) {
      b.agents.merge(e.key, e.value.first);
    }
    b.create(profile: p.id);
    host.setDefault(second);
    b.agents.merge('d:default', host.agents.records['d:default']!.first);
    expect(b.defaultId, second.id);
    expect(b.current.profileId, p.id);
    final id = b.agents.putAgent('公开助手', 'hi', p.id);
    final mesh = b.agents.mesh;
    mesh.online[peer.id] = peer;
    mesh.grant(peer.id, id, true);
    expect(mesh.grants[peer.id], contains(id));
    b.agents.putAgent('changed', 'edit', p.id, id: id);
    expect(mesh.grants[peer.id], isEmpty);
  });
}
