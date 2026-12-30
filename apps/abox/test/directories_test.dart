import 'dart:io';

import 'package:abox/share_inbox.dart';
import 'package:abox/lan.dart';

import 'package:abox/directories.dart';
import 'package:abox/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('batch conflicts reserve existing suffixes, sanitize and respect UTF-8 limits', () {
    final names = [
      'One.txt',
      'one.txt',
      'ONE (2).txt',
      'a/b',
      'a:b',
      '中' * 80,
      '中' * 80,
    ];
    final files = [
      for (var n = 0; n < names.length; n++)
        {'name': names[n], 'token': n.toString().padLeft(32, '0')},
    ];
    final renamed = resolveNames(files);
    expect(renamed.map((r) => r['name']).take(5), [
      'One.txt',
      'one (3).txt',
      'ONE (2).txt',
      'a_b',
      'a_b (2)',
    ]);
    expect(resolveNames(files, skip: true), hasLength(4));
    expect(resolveNames(renamed), renamed);
    expect(files[1]['name'], 'one.txt');
    expect(
      () => resolveNames(
        List.generate(
          101,
          (n) => {'name': 'file', 'token': n.toString().padLeft(32, '0')},
        ),
      ),
      throwsFormatException,
    );
  });
  test('batch progress restores at the next item with an empty tail', () async {
    final dir = await Directory.systemTemp.createTemp('abox-progress-');
    addTearDown(() => dir.delete(recursive: true));
    final batch = FileBatch(dir, [
      for (final n in [12, 28, 0])
        {
          'target': 'a' * 64,
          'token': n.toString().padLeft(32, '0'),
          'size': n,
          'name': '$n.txt',
          'created': 12,
        },
    ]);
    batch.current = 6;
    expect(batch.fraction, 0.15);
    batch.advance();
    batch.current = 5;
    await batch.save('paused');
    final job = await FileBatch.load(dir);
    expect(job.state, 'paused');
    expect(job.completed, 1);
    expect(job.sent, 12);
    expect(job.total, 40);
    expect(job.current, 5);
    expect(job.count, 3);
    job.current = 8;
    expect(job.fraction, 0.5);
    job.advance();
    expect(job.completed, 2);
    expect(job.fraction, 1);
    expect(job.rows.single['name'], '0.txt');
  });
  test('offline staging survives restart and stays pinned until discarded', () async {
    final root = await Directory.systemTemp.createTemp('abox-share-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      ShareInbox.channel,
      (_) async => root.path,
    );
    addTearDown(() async {
      messenger.setMockMethodCallHandler(ShareInbox.channel, null);
      await root.delete(recursive: true);
    });
    final file = File('${root.path}/sample.txt');
    await file.writeAsString('public sample');
    final peer = Peer({
      'id': 'a' * 64,
      'code': '1' * 24,
      'connected': true,
      'trusted': true,
      'nearby': true,
    });
    final queue = ShareInbox(() => null, (_) {});
    await queue.stage(peer, file, 'sample.txt', move: true);
    expect(file.existsSync(), false);
    await queue.change(queue.jobs.single, 'paused');
    await queue.stage(
      peer,
      File(
        '${queue.jobs.single.folder.path}/${queue.jobs.single.rows.first["token"]}',
      ),
      'another.txt',
    );
    expect(queue.jobs.length, 2);
    queue.dispose();
    final restored = ShareInbox(() => null, (_) {});
    await restored.scan();
    expect(restored.jobs, hasLength(2));
    final job = restored.jobs.firstWhere((j) => j.state == 'paused');
    final second = restored.jobs.singleWhere((j) => j.state == 'queued');
    expect(second.rows.first['name'], 'another.txt');
    await restored.change(second, 'removed');
    await restored.change(job, 'queued');
    expect(restored.jobs.single.state, 'queued');
    expect(job.target, peer.id);
    expect(job.rows.single['name'], 'sample.txt');
    expect(
      await File('${job.folder.path}/${job.rows.single['token']}')
          .readAsString(),
      'public sample',
    );
    await restored.change(job, 'removed');
    expect(root.listSync(), isEmpty);
    restored.dispose();
  });
  test('分享只接受本地凭据，拒绝路径和空白文本', () {
    expect(
      parseShare('[{"text":"https://example.org"}]').single['text'],
      'https://example.org',
    );
    for (final invalid in [
      '[]',
      '{}',
      '[null]',
      '[{"target":42,"text":"hi"}]',
      '[{"text":" "}]',
      '[{"name":"note.txt","token":"../secret"}]',
    ]) {
      expect(() => parseShare(invalid), throwsFormatException);
    }
  });
  test('只接受当前目录下名称和路径匹配的条目', () {
    final q = {
      'action': 'list',
      'path': ['docs'],
    };
    final item = {
      'dir': false,
      'name': 'a',
      'size': 12,
      'path': ['docs', 'a'],
    };
    expect(
      validListing(q, {
        'rows': [item],
      }),
      isTrue,
    );
    for (final path in [
      ['docs', 'b'],
      ['other', 'a'],
      ['docs', '..', 'a'],
    ]) {
      expect(
        validListing(q, {
          'rows': [
            {...item, 'path': path},
          ],
        }),
        isFalse,
      );
    }
  });
  test('目录权限绑定连接，拒绝优先且重连清除', () {
    final tools = ToolRegistry(() {});
    tools.sync({'device': 'first'});
    tools.grantAll('device', 'first', true);
    expect(tools.folderAllowed('device', 'first'), isTrue);
    expect(tools.folderAllowed('other', 'first'), isFalse);
    tools.sync({'device': 'second'});
    expect(tools.folderAllowed('device', 'second'), isFalse);
    tools.set(ToolSpec.folders, 'device', Access.deny);
    tools.grantAll('device', 'second', true);
    expect(tools.folderAllowed('device', 'second'), isFalse);
  });
  test('递归搜索、分页、隐藏文件和撤销', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(folders, (call) async {
      expect(call.method, 'folderList');
      if (call.arguments['path'].isEmpty) {
        return [
          {'name': 'docs', 'dir': true},
          {'name': '.note', 'dir': false},
          {'name': '../note', 'dir': false},
        ];
      }
      return [
        for (var i = 0; i < 51; i++) {'name': 'Note$i', 'dir': false},
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(folders, null));
    final q = {
      'action': 'search',
      'root': 'test',
      'query': 'NOTE',
      'path': <String>[],
    };
    final first = await enumerate(q, () => true);
    expect(first['rows'], hasLength(50));
    expect(first['more'], true);
    expect(first['rows'].first['path'], ['docs', 'Note0']);
    final next = await enumerate({...q, 'offset': 50}, () => true);
    expect(next['rows'], hasLength(1));
    expect(next['rows'].first['name'], 'Note9');
    await expectLater(enumerate(q, () => false), throwsA('请求失效'));
  });
  test('预览截断文本，拒绝二进制', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/note.txt');
    await file.writeAsString('a' * 33000);
    final result = await previewFile(file, 'note.txt');
    expect(result['text'], hasLength(32768));
    expect(result['truncated'], true);
    await file.writeAsBytes([0, 1]);
    await expectLater(previewFile(file, 'note.txt'), throwsA(isA<String>()));
  });
}
