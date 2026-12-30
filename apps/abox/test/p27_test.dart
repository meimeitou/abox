import 'package:abox/conversations.dart';
import 'package:abox/directories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'p25_test.dart' show TestEngine;

import 'dart:convert';

import 'package:flutter/foundation.dart';

void main() {
  test('restart reads oversized UTF-8 task records in journal order', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute(
      'CREATE TABLE journal (id TEXT PRIMARY KEY, body TEXT NOT NULL)',
    );
    final rows = [
      {'id': 'one', 'value': '旧'},
      {'id': 'big', 'value': '跨端📦' * 250000},
      {'id': 'new', 'value': '新'},
    ];
    for (final row in rows) {
      await db.insert('journal', {'id': row['id'], 'body': jsonEncode(row)});
    }
    expect(await readTaskJournal(db), rows.reversed.toList());
  });
  test('indexed recall ranks 1000 authorized local memories, honors topic and revocation', () {
    final b = Conversations(), r = b.replica;
    for (var i = 0; i < 1000; i++) {
      r.memory['m$i'] = {'value': '演练设备编号 $i 常用偏好'};
      r.modelMemory.add('m$i');
    }
    final times = <int>[];
    for (var i = 0; i < 100; i++) {
      final n = 900 + i;
      final sw = Stopwatch()..start();
      expect(r.relevant('编号 $n').first, contains('编号 $n '));
      times.add(sw.elapsedMicroseconds);
    }
    times.sort();
    debugPrint('Memory 1000 / 100 median=${times[49]}us p95=${times[94]}us');
    r.memoryTopics['m999'] = 'different';
    expect(r.relevant('编号 999').join(), isNot(contains('编号 999 ')));
    r.forget('m998');
    expect(r.relevant('编号 998').join(), isNot(contains('编号 998 ')));
  });
  test('twenty editable gates serialize without device identity or grants', () {
    final rules = [
      for (int i = 0; i < 20; i++) FileRule('exclude', 'skip-$i/'),
    ];
    final p = Pipeline(rules: rules);
    final skill = AssistantSkill(
      '整理',
      FlowSpec('sort', '文件', 'manual', 0, 7, p),
      3,
    );
    final s = AssistantSkill.read(
      jsonDecode(jsonEncode({...skill.wire, 'peer': 'x', 'expires': 0})),
    );
    expect(s.wire, skill.wire);
    expect(s.spec.pipeline.matches({'size': 1, 'path': 'ok/文件'}), isTrue);
    for (int i = 0; i < 20; i++) {
      expect(
        s.spec.pipeline.matches({'size': 1, 'path': 'skip-$i/文件'}),
        isFalse,
      );
    }
    expect(
      () => Pipeline.read({
        ...p.wire,
        'rules': [...rules.map((e) => e.wire), rules.first.wire],
      }),
      throwsA(anything),
    );
    expect(
      () => FileRule.read({'kind': 'shell', 'value': 'x'}),
      throwsA(anything),
    );
    expect(
      () => FileRule.read({'kind': 'max', 'value': '-1'}),
      throwsA(anything),
    );
  });
  test('any and all branches never bypass global filters', () {
    const p = Pipeline(
      any: true,
      ext: 'md',
      rules: [FileRule('prefix', 'doc'), FileRule('max', '10')],
    );
    expect(p.matches({'path': 'abc.md', 'size': 10}), isTrue);
    expect(p.matches({'path': 'abc.md', 'size': 11}), isFalse);
    expect(p.matches({'path': 'doc.txt', 'size': 10}), isFalse);
    expect(p.matches({'path': 'doc.md', 'size': 11}), isTrue);
  });
  test('large approval is explicit, bounded and sorting only', () {
    final f = FlowSpec.parse('每天整理 10000 个文件');
    expect(f.pipeline.capacity, 10000);
    expect(FlowSpec.parse('整理文件').pipeline.capacity, 1000);
    expect(
      () => FlowSpec.read({...f.wire, 'action': 'collect'}),
      throwsA(anything),
    );
    final actions = taskActions(
      f.plan,
      [
        for (int i = 0; i < 10000; i++)
          {'path': '$i.txt', 'size': 1, 'hash': '0' * 64, 'peer': 'a'},
      ],
      ['a'],
    );
    final batches = actions.where((a) => a['op'] == 'sort');
    expect(batches.length, 20);
    expect(batches.expand((a) => a['keys'] as List).toSet().length, 10000);
  });
  test(
    'standby cannot escalate, reuse a revoked grant or change the directory',
    () {
      final e = TestEngine(), a = Automation(e);
      final s = FlowSpec.parse('整理文件');
      final id = 'c' * 32;
      e.host.root = {'plan': 'a'};
      final g = <String, dynamic>{
        'kind': 'permit',
        'id': 'permit/m/$id',
        'root': 'a',
        'spec': s.wire,
        'expires': a.now + 10000,
      };
      a.load(g);
      expect(a.primaryPermit('m', id, s), g);
      expect(a.primaryPermit('m', id, FlowSpec.parse('备份文件')), isNull);
      expect(a.primaryPermit('x', id, s), isNull);
      e.host.root = {'plan': 'b'};
      expect(a.primaryPermit('m', id, s), isNull);
      e.host.root = {'plan': 'a'};
      g['revoked'] = true;
      expect(a.primaryPermit('m', id, s), isNull);
    },
  );
  test('local group and favorites persist and stay out of sync', () {
    final b = Conversations(), r = b.replica;
    r.groups['a'] = '重要';
    r.favorites.add('私人指令');
    expect(jsonEncode(r.page(null, 0)), isNot(contains('私人指令')));
    final other = Conversations().replica..restore(r.json);
    expect(other.groups['a'], '重要');
    expect(other.favorites.single, '私人指令');
  });
}
