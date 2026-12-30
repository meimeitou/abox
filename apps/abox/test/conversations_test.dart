import 'dart:io';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:abox/tool_registry.dart';

import 'package:abox/agent.dart';
import 'package:abox/chat.dart';
import 'package:abox/conversations.dart';
import 'package:abox/tool_approval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class TestLan implements AgentPort {
  final commands = <Map<String, dynamic>>[];
  final state = <String, dynamic>{'busy': false};

  @override
  bool agent(Map<String, dynamic> action) {
    commands.add(action);
    if (action['action'] == 'start') {
      state['busy'] = true;
      state['run'] = {
        'peer': action['peer'],
        'status': 'streaming',
        'chunks': 1,
        'text': '第一段',
      };
    }
    return true;
  }

  @override
  Map<String, dynamic> agentState() => state;
}

void main() {
  sqfliteFfiInit();
  test('SQLite round trips branches, approvals and settings', () async {
    final root = await Directory.systemTemp.createTemp('abox-sqlite-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/conversations.sqlite3');
    final p = Profile('Local', Profile.ompUrl, 'm');
    Future<Conversations> load() async {
      final b = Conversations(file: file, factory: databaseFactoryFfi);
      addTearDown(b.dispose);
      await b.load();
      expect(b.warning, isNull);
      return b;
    }

    final initial = await load();
    await initial.put(p, '');
    initial.current
      ..title = '旧话题'
      ..customTitle = true;
    for (final question in ['一', '二']) {
      initial.current.append(
        Turn(question, '')
          ..status = 'complete'
          ..answer = 'answer$question',
      );
    }
    await initial.save();
    final b = await load();
    final t = b.current;
    expect(t.messages.length, 2);
    t.append(
      Turn('三', '')
        ..status = 'complete'
        ..answer = 'new',
      replacing: t.messages.first,
    );
    b.tools.set(ToolSpec.remote, 'device', Access.deny);
    b.tools.set(ToolSpec.remote, 'temporary', Access.session);
    b.audit(ToolSpec.remote, 'device', '已拒绝');
    await b.save();
    final next = await load();
    expect(next.current.messages.single.question, '三');
    expect(next.current.title, '旧话题');
    expect(next.tools.records.single.outcome, '已拒绝');
    expect(next.tools.access(ToolSpec.remote, 'device'), Access.deny);
    expect(next.tools.access(ToolSpec.remote, 'temporary'), Access.ask);
    next.version(
      next.current.messages.single,
      next.current.alternatives.firstWhere((v) => v.question == '一'),
    );
    expect(next.current.history(), [
      ['一', 'answer一'],
      ['二', 'answer二'],
    ]);
    next.remove(next.current);
    await next.save();
    expect((await load()).current.messages, isEmpty);
  });
  test(
    'unknown SQLite version is refused without rewriting user data',
    () async {
      final root = await Directory.systemTemp.createTemp('abox-invalid-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/conversations.sqlite3');
      final db = await databaseFactoryFfi.openDatabase(file.path);
      await db.execute('CREATE TABLE original (value TEXT)');
      await db.insert('original', {'value': 'keep'});
      await db.setVersion(6);
      await db.close();
      final book = Conversations(file: file, factory: databaseFactoryFfi);
      addTearDown(book.dispose);
      await book.load();
      expect(book.storageUnavailable, isTrue);
      final check = await databaseFactoryFfi.openDatabase(file.path);
      expect(await check.getVersion(), 6);
      expect((await check.query('original')).single['value'], 'keep');
      await check.close();
    },
  );
  test('context keeps the most recent complete pairs within both limits', () {
    final topic = Topic();
    for (var i = 0; i < 22; i++) {
      topic.messages.add(
        Turn('q$i', '')
          ..answer = 'a$i'
          ..status = 'complete',
      );
    }
    expect(topic.history().length, 20);
    expect(topic.history().first, ['q2', 'a2']);
    topic.messages.addAll([
      for (var i = 0; i < 3; i++)
        Turn('问$i', '')
          ..answer = '字' * 10000
          ..status = 'complete',
      Turn('cancelled', '')..status = 'cancelled',
    ]);
    expect(topic.history().map((pair) => pair.first), ['问1', '问2']);
  });

  test(
    'one provider key in SQLite survives restart, rotates and is removed',
    () async {
      final root = await Directory.systemTemp.createTemp('abox-keys-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/conversations.sqlite3');
      final book = Conversations(file: file, factory: databaseFactoryFfi);
      addTearDown(book.dispose);
      await book.load();
      final first = Profile('A', 'https://example.org/v1', 'a');
      final other = Profile('B', 'https://example.net/v1', 'b');
      await book.put(first, 'fake-key-1');
      await book.save();
      final db = await databaseFactoryFfi.openDatabase(
        file.path,
        options: OpenDatabaseOptions(singleInstance: false, readOnly: true),
      );
      addTearDown(db.close);
      expect((await db.query('providers')).single['api_key'], 'fake-key-1');
      for (final name in [
        'agent_config',
        'models',
        'messages',
        'conversations',
        'app_state',
      ]) {
        expect((await db.query(name)).toString(), isNot(contains('fake-key')));
      }
      final restored = Conversations(file: file, factory: databaseFactoryFfi);
      addTearDown(restored.dispose);
      await restored.load();
      expect(await restored.token(restored.selected!), 'fake-key-1');
      await restored.put(first, 'rotated', previous: restored.selected);
      expect((await db.query('providers')).single['api_key'], 'rotated');
      await restored.put(other, 'fake-key-2', previous: restored.selected);
      expect(await restored.token(first), isNull);
      expect(await restored.token(other), 'fake-key-2');
      await restored.deleteProfile(other);
      await restored.save();
      expect(await restored.token(other), isNull);
      expect(restored.selected, isNull);
      expect(await db.query("providers"), isEmpty);
    },
  );

  test('history excludes interrupted turns, survives restart, and stays with its model', () async {
    final root = await Directory.systemTemp.createTemp('abox-conversations-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/conversations.sqlite3');
    final book = Conversations(file: file, factory: databaseFactoryFfi);
    addTearDown(book.dispose);
    await book.load();
    final profile = Profile('Model', 'https://example.com/v1', 'sample');
    await book.put(profile, 'test-secret');
    final t = book.current;
    t.messages.addAll([
      Turn('question', '')
        ..answer = 'first'
        ..status = 'complete',
      Turn('rejected', '')..status = 'denied',
      Turn('query device', 'a' * 64)
        ..tool = 'approved'
        ..result = {'platform': 'ios', 'unix_time': 123}
        ..answer = 'ios 123'
        ..status = 'complete',
      Turn('in progress', ''),
    ]);
    await book.save();
    expect(book.agents.data.toString(), isNot(contains('test-secret')));
    final next = Conversations(file: file, factory: databaseFactoryFfi);
    addTearDown(next.dispose);
    await next.load();
    expect(next.current.history(), [
      ['question', 'first'],
    ]);
    expect(next.current.messages.last.status, 'cancelled');
    expect(next.current.messages[2].result!['unix_time'], 123);
    expect(next.selected!.id, profile.id);
    next.create();
    expect(next.current.history(), isEmpty);
    next.open(next.topics.last);
    await next.put(Profile('Other', Profile.ompUrl, 'other'), '');
    expect(next.current.history(), isEmpty);
    expect(next.topics.last.history(), [
      ['question', 'first'],
    ]);
    await next.save();
  });

  test('configuration rejects nonlocal HTTP, embedded credentials, query strings and fragments', () {
    for (final url in [
      'http://server/v1',
      'https://me:secret@example.com',
      'https://example.com?key=oops',
      'http://127.0.0.1.evil.org',
      'https://example.com/#secret',
    ]) {
      expect(Profile.validUrl(url), false);
    }
    expect(Profile.validUrl(Profile.ompUrl), true);
    expect(Profile.validUrl('https://example.com/v1'), true);
  });
  testWidgets('Rig routes plain history and remote tool requests separately', (
    tester,
  ) async {
    final plain = TestLan(), remote = TestLan();
    final book = Conversations(plain: plain);
    addTearDown(book.dispose);
    await book.put(Profile('Local', Profile.ompUrl, 'test'), '');
    book.current.messages.add(
      Turn('one', '')
        ..status = 'complete'
        ..answer = 'two',
    );
    await book.send('next', remote);
    expect(plain.commands.single['context']['history'], [
      ['one', 'two'],
    ]);
    expect(plain.commands.single['tool'], false);
    expect(remote.commands, isEmpty);
    plain.state['run'].addAll({
      'status': 'complete',
      'chunks': 2,
      'text': 'three',
      'tool': '',
      'result': null,
      'error': null,
    });
    plain.state['busy'] = false;
    await tester.pump(const Duration(milliseconds: 100));
    expect(book.current.messages.last.answer, 'three');
    book.create(target: 'a' * 64);
    await book.send('查询对端', remote);
    expect(remote.commands.single['tool'], true);
    expect(remote.commands.single['peer'], 'a' * 64);
    book.cancel();
    expect(remote.commands.last['action'], 'cancel');
    remote.state['busy'] = false;
    remote.state['run'].addAll({
      'status': 'cancelled',
      'tool': 'interrupted',
      'text': '',
      'chunks': 0,
    });
    await tester.pump(const Duration(milliseconds: 100));
    expect(book.current.history(), isEmpty);
  });

  testWidgets('Markdown formats model text and never fetches external images', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AnswerMarkdown(
            '**ABOX**\n\n- Apple\n- Android\n\n![private](https://example.invalid/private.png)',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final rendered = tester
        .widgetList<EditableText>(find.byType(EditableText))
        .map((e) => e.controller.text)
        .join();
    expect(rendered, contains('ABOX'));
    expect(rendered, isNot(contains('**')));
    expect(find.byType(Image), findsNothing);
  });

  for (final action in ['允许一次', '拒绝请求', '过期', '退到后台']) {
    testWidgets('Remote tool approval · $action', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      var valid = true;
      Access? answer;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  answer = await reviewTool(
                    context,
                    'abcde12345ffff',
                    () => valid,
                  );
                },
                child: const Text('请求'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('请求'));
      await tester.pumpAndSettle();
      expect(find.textContaining('ABCDE12345'), findsOneWidget);
      expect(answer, isNull);
      if (action == '过期') {
        valid = false;
        await tester.pump(const Duration(milliseconds: 300));
      } else {
        if (action == '退到后台') {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        }
        await tester.tap(find.text(action == '退到后台' ? '允许一次' : action));
      }
      await tester.pumpAndSettle();
      expect(find.text('远程工具审批'), findsNothing);
      expect(answer, action == '允许一次' ? Access.ask : null);
    });
  }
}
