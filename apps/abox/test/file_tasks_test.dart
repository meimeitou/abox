import 'dart:convert';

import 'package:abox/directories.dart';
import 'package:abox/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TaskPlan plan(
    List<String> ops, {
    String folder = '归档',
    String prefix = '项目-',
  }) => TaskPlan.parse({
    'keyword': 'test',
    'steps': ops,
    'folder': folder,
    'prefix': prefix,
  }, question: '处理test ${ops.join(" ")}');
  Entry row(String peer, String name, String hash) => {
    'peer': peer,
    'path': name,
    'hash': hash * 64,
    'size': 3,
  };
  test('compound request stays one move and never adds deletion', () {
    const q = '给 test 文件改名后移动';
    TaskPlan parse(List<String> ops, String key, String text) => TaskPlan.parse(
      {'keyword': key, 'steps': ops, 'folder': '整理', 'prefix': '新-'},
      question: text,
    );
    expect(TaskPlan.prompt(q), contains('rename'));
    expect(parse(['copy', 'rename', 'move'], 'test', q).steps, [
      'search',
      'mkdir',
      'rename',
      'move',
    ]);
    expect(() => parse(['move'], '', q), throwsA(isA<String>()));
    expect(() => parse(['trash'], 'test', q), throwsA(isA<String>()));
    expect(
      () => parse(['move'], 'test', '只读 test 不要移动'),
      throwsA(isA<String>()),
    );
    expect(() => parse(['copy'], 'test', '搜索 test'), throwsA(isA<String>()));
  });
  test('canonical dependencies and durable preview survive restart', () {
    final p = plan(['organize', 'duplicates', 'read', 'move', 'rename']);
    expect(p.steps, [
      'search',
      'duplicates',
      'read',
      'collect',
      'organize',
      'mkdir',
      'rename',
      'move',
    ]);
    expect(p.target('A/test.txt'), '归档/A/项目-test.txt');
    expect(TaskPlan.parse(jsonDecode(jsonEncode(p.wire))).wire, p.wire);
  });
  test('duplicate content skips only redundant downloads, never a different hash of same size', () {
    final a = row('a', 'test.txt', 'a'),
        b = row('b', 'test.txt', 'a'),
        c = row('b', 'test2.txt', 'b');
    final p = plan(['collect', 'duplicates']);
    expect(taskActions(p, [a, b, c], ['a', 'b']).length, 2);
    expect(b['duplicate'], true);
    expect(taskActions(p, [b, c], ['b']).length, 2);
    expect(b['duplicate'], false);
    expect(
      taskActions(p, [a, b, c], ['a', 'b'], skipDuplicates: false).length,
      3,
    );
  });
  test('reject unsupported, ambiguous and unsafe modification proposals', () {
    for (final ops in <List<String>>[
      [],
      ['delete'],
      ['trash', 'move'],
      ['copy', 'move'],
      ['read', 'read'],
    ]) {
      expect(() => plan(ops), throwsA(isA<String>()));
    }
    for (final path in [
      '../',
      '/x',
      '.',
      'bad:name',
      '..',
      '\\abc',
      'a\u202eb',
    ]) {
      expect(() => plan(['move'], folder: path), throwsA(isA<String>()));
    }
    expect(() => plan(['rename']).target('a' * 240), throwsA(isA<String>()));
  });
  test('cross-peer or forged manifest entries never enter execution', () {
    final p = plan(['collect']);
    for (final r in [
      row('a', 'test', 'g'),
      row('x', 'test', 'a'),
      row('a', '../test', 'a'),
    ]) {
      expect(() => taskActions(p, [r], ['a']), throwsA(isA<String>()));
    }
  });
  test('existing bulk and folder grants never upgrade to task writes', () {
    final t = ToolRegistry(() {})..sync({'a': 's'});
    t.grantAll('a', 's', true);
    expect(t.allGranted('a', 's'), true);
    expect(t.access(ToolSpec.tasks, 'a'), Access.ask);
    expect(t.grantSession(ToolSpec.tasks, 'a', 's'), true);
    final before = t.fileRevision('a');
    t.set(ToolSpec.folders, 'a', Access.deny);
    expect(t.fileRevision('a'), isNot(before));
    expect(t.authorized(ToolSpec.tasks, 'a', 's'), false);
    t.set(ToolSpec.folders, 'a', Access.ask);
    expect(t.grantSession(ToolSpec.tasks, 'a', 's'), true);
    t.sync({'a': 'next'});
    expect(t.authorized(ToolSpec.tasks, 'a', 'next'), false);
  });
}
