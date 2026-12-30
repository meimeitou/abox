import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:abox/task_lane.dart';
import 'package:abox/receive_center.dart';
import 'package:abox/share_inbox.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('one executor owns the lane through save and failure', () async {
    final lane = TaskLane();
    final write = Completer<void>();
    final pending = lane.run(() => write.future);
    expect(lane.busy, isTrue);
    await expectLater(
      lane.run(() async => fail('concurrent dispatch')),
      throwsStateError,
    );
    final failed = expectLater(pending, throwsStateError);
    write.completeError(StateError('journal unavailable'));
    await failed;
    expect(lane.busy, isFalse);
    expect(await lane.run(() async => 1), 1);
  });
  test(
    'failed rows do not block remaining items or replay completed rows',
    () async {
      final dir = await Directory.systemTemp.createTemp('p10-');
      addTearDown(() => dir.delete(recursive: true));
      final j = FileBatch(dir, [
        for (var i = 1; i <= 3; i++)
          {
            'created': 1798600000000,
            'token': '$i'.padLeft(32, '0'),
            'name': '$i.txt',
            'target': 'a' * 64,
            'size': i,
          },
      ]);
      j.advance();
      j.current = 1;
      await j.save('queued');
      final invalid = await Directory('${dir.path}/batch.tmp').create();
      await expectLater(j.save('paused'), throwsA(isA<FileSystemException>()));
      expect(j.storageError, isTrue);
      expect((await FileBatch.load(dir)).state, 'queued');
      await invalid.delete();
      j.moveFailuresToEnd('no space');
      await j.save('queued');
      final rotating = await FileBatch.load(dir);
      expect(rotating.current, 0);
      expect(rotating.rows.first['name'], '3.txt');
      expect(rotating.completed, 1);
      expect(rotating.sent, 1);
      expect(rotating.priority, 1798600000000);
      expect(j.rows.first['name'], '3.txt');
      expect(j.total, 6);
      j.advance();
      await j.save('failed');
      final restored = await FileBatch.load(dir);
      expect(restored.rows.single['failure'], 'no space');
      expect(restored.rows.single['name'], '2.txt');
      expect(restored.completed, 2);
      expect(restored.sent, 4);
      expect(restored.total, 6);
      final q = ShareInbox(() => null, (_) {})..jobs.add(restored);
      await q.change(restored, 'queued');
      expect(restored.rows.single['failure'], isNull);
      q.dispose();
    },
  );
  test(
    'receipt lives independently from the timeline, ignores partial trees',
    () async {
      final dir = await Directory.systemTemp.createTemp('p10-receipts-');
      addTearDown(() => dir.delete(recursive: true));
      final id = 'b' * 64;
      final data = {
        'id': id,
        'incoming': true,
        'peer': 'a' * 64,
        'name': 'Docs',
        'tree': {'count': 1, 'completed': 1},
        'size': 1,
        'done': 1,
        'protocol': 4,
        'status': 'complete',
      };
      await File('${dir.path}/$id.json').writeAsString(jsonEncode(data));
      expect(await receipts(dir.path), isEmpty);
      final tree = await Directory('${dir.path}/$id.tree').create();
      await Directory('${tree.path}/空').create();
      await File('${tree.path}/1.txt').writeAsString('1');
      final info = Information(() async {});
      info.transfers([Transfer(data)]);
      final item = SharedItem.read({...info.items.single.row, 'id': id});
      expect(item.file!.directory, true);
      info.remove({id});
      final record = (await receipts(dir.path)).single;
      expect(record.type, '文件夹');
      expect(await treePaths(record.path), ['1.txt', '空/']);
      final snapshot = '${dir.path}/snapshot';
      await copyTree(tree.path, snapshot);
      expect(await treePaths(snapshot), ['1.txt', '空/']);
      await Link('${tree.path}/link').create(snapshot);
      await expectLater(
        copyTree(tree.path, '${dir.path}/blocked'),
        throwsA(anything),
      );
    },
  );
}
