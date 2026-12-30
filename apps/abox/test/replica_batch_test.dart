import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  test('overlapping replicated batches retain local tools, branches and edits after restart', () async {
    final root = await Directory.systemTemp.createTemp('replica-pages-');
    addTearDown(() => root.delete(recursive: true));
    Future<Conversations> open() async {
      final b = Conversations(
        file: File('${root.path}/conversations.sqlite3'),
        factory: databaseFactoryFfi,
      );
      await b.load();
      addTearDown(b.dispose);
      return b;
    }

    final b = await open();
    final local = Turn('local', '')
      ..answer = 'old'
      ..status = 'complete'
      ..tool = 'approved'
      ..toolName = 'file_tasks'
      ..result = {'count': 4};
    b.current.append(local);
    await b.save();
    final topics = List.generate(5, (_) => Topic());
    Json item(int i, int topic, String? parent) => {
      'id': i.toString().padLeft(24, '0'),
      'topic': topics[topic].id,
      'q': 'row $i',
      'a': 'ok',
      'parent': parent,
      'type': 'turn',
      'time': i,
    };
    final rows = [
      for (int i = 0; i < 1700; i++)
        item(
          i,
          i ~/ 400,
          i % 400 == 0 ? null : (i - 1).toString().padLeft(24, '0'),
        ),
    ];
    final r = b.replica;
    await r.receivePage(rows.take(800).toList());
    final first = r.page(null, 0);
    await Future.wait([
      r.receivePage(rows.sublist(700, 1500)),
      r.receivePage(rows.sublist(1200)),
    ]);
    expect(r.page(first['epoch'], 800)['events'], hasLength(900));
    expect(r.page(first['epoch'], 1600)['events'], hasLength(100));
    await r.receivePage([item(2000, 1, rows.first['id'])]);
    expect(r.page(first['epoch'], 1700)['events'], isEmpty);
    final write = r.receivePage([item(2001, 0, rows.first['id'])]);
    local.answer = 'new';
    await Future.wait([write, b.save()]);
    await r.receivePage(rows);
    expect(b.warning, isNull);
    final restored = await open();
    expect(restored.warning, isNull);
    final all = restored.topics.expand((t) => t.all).toList();
    expect(all.length, 1702);
    expect(all.map((m) => m.id).toSet().length, 1702);
    final tool = all.singleWhere((m) => m.id == local.id);
    expect(tool.result?['count'], 4);
    expect(tool.answer, 'new');
    final topic = restored.topics.singleWhere((t) => t.id == topics[0].id);
    expect(topic.taskCandidates, isEmpty);
    final waiting = Turn('when online', '')
      ..tool = 'approved'
      ..status = 'complete'
      ..result = {
        'waiting': ['peer'],
      };
    topic.append(waiting);
    expect(topic.taskCandidates.single, waiting);
    await restored.save();
    final again = await open();
    final thread = again.topics.singleWhere((t) => t.id == topic.id);
    expect(thread.taskCandidates.single.question, 'when online');
    final priorTurn = thread.messages.first;
    final active = Turn('replace', '')..status = 'starting';
    thread.append(active, replacing: priorTurn);
    expect(thread.taskCandidates.single, active);
    active.status = 'cancelled';
    thread.selectVersion(active, priorTurn);
    expect(
      thread.taskCandidates.any((t) => t.question == 'when online'),
      isTrue,
    );
    expect(
      restored.topics
          .singleWhere((t) => t.id == topics[0].id)
          .alternatives
          .single
          .question,
      'row 2001',
    );
  });
}
