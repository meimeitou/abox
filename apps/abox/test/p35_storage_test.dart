import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  test(
    'appending synced turns preserves information and local branches',
    () async {
      final dir = await Directory.systemTemp.createTemp('abox-append-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/conversations.sqlite3');
      Conversations make() {
        final c = Conversations(file: file, factory: databaseFactoryFfi);
        addTearDown(c.dispose);
        return c;
      }

      final book = make();
      await book.load();
      const count = int.fromEnvironment('ABOX_APPEND_ITEMS', defaultValue: 100);
      for (int i = 0; i < count; i++) {
        book.info.items.add(SharedItem('sample-$i', 'item $i', 'text', '', i));
      }
      final t = book.current;
      t.append(
        Turn('origin', '')
          ..answer = 'original'
          ..status = 'complete',
      );
      await book.save();
      expect(book.warning, isNull);
      final times = <int>[];
      for (int i = 0; i < 16; i++) {
        final timer = Stopwatch()..start();
        await book.replica.receivePage([
          {
            'type': 'turn',
            'topic': t.id,
            'id': 'synced_message_${i.toString().padLeft(3, '0')}',
            'parent': t.messages.last.id,
            'q': 'hello',
            'a': 'ok',
            'time': i,
          },
        ]);
        if (i > 0) times.add(timer.elapsedMicroseconds);
      }
      times.sort();
      if (count >= 10000) {
        // ignore: avoid_print
        print('append n=$count median=${times[7]}us p95=${times.last}us');
      }
      expect(book.warning, isNull);
      expect(t.messages.length, 17);
      final restored = make();
      await restored.load();
      expect(restored.warning, isNull);
      expect(restored.info.items.length, count);
      expect(restored.topics.single.messages.length, 17);
      expect(restored.topics.single.messages.first.answer, 'original');
    },
  );
  test('failed SQLite append rolls back, then full save preserves edits and tool history', () async {
    final dir = await Directory.systemTemp.createTemp('abox-rollback-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/book.sqlite3');
    Conversations make() {
      final c = Conversations(file: file, factory: databaseFactoryFfi);
      addTearDown(c.dispose);
      return c;
    }

    final c = make();
    await c.load();
    final t = c.current;
    t.append(
      Turn('first', '')
        ..status = 'complete'
        ..tool = 'complete'
        ..toolName = 'list_devices',
    );
    await c.save();
    final db = await databaseFactoryFfi.openDatabase(
      file.path,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(db.close);
    await db.execute(
      "CREATE TRIGGER blocked BEFORE INSERT ON messages BEGIN SELECT RAISE(ABORT,'test'); END",
    );
    await c.replica.receivePage([
      {
        'type': 'turn',
        'topic': t.id,
        'id': 'synced_message_101',
        'parent': t.messages.last.id,
        'q': 'hello',
        'a': 'ok',
        'time': 1,
      },
    ]);
    expect(c.warning, isNotNull);
    expect((await db.query('messages')).length, 1);
    await db.execute('DROP TRIGGER blocked');
    c.info.items.add(SharedItem('sample', 'after', 'text', '', 1));
    await c.save();
    final restored = make();
    await restored.load();
    expect(restored.warning, isNull);
    expect(restored.info.items.single.id, 'sample');
    expect(restored.topics.single.messages.first.toolName, 'list_devices');
    expect(restored.topics.single.messages.last.answer, 'ok');
  });
}
