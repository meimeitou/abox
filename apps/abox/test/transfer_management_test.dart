import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:abox/share_inbox.dart';
import 'package:abox/tool_registry.dart';
import 'package:abox/storage_center.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final a = 'a' * 64, b = 'b' * 64;
  test(
    'receipt permissions require a current trusted session and match mode',
    () {
      final tools = ToolRegistry(() {})..sync({a: '1', b: '2'});
      expect(
        () => tools.set(ToolSpec.clipboard, a, Access.always),
        throwsArgumentError,
      );
      expect(
        () => tools.set(ToolSpec.receive, '', Access.local),
        throwsArgumentError,
      );
      expect(tools.automatic(b, '2'), true);
      tools.grantAll(b, '2', false);
      tools.set(ToolSpec.receive, a, Access.local);
      expect(tools.automatic(a, '1'), true);
      expect(tools.automatic(b, '2'), false);
      expect(tools.automatic(a, '1', internet: true), false);
      tools.grantAll(a, '1', true);
      expect(tools.automatic(a, '1', internet: true), false);
      tools.sync({a: '3'});
      expect(tools.automatic(a, '1'), false);
      expect(tools.automatic(a, '3'), true);
      expect(tools.folderAllowed(a, '3'), true);
      tools.set(ToolSpec.files, a, Access.deny);
      expect(tools.automatic(a, '3'), false);
      tools.set(ToolSpec.files, a, Access.ask);
      expect(tools.automatic(a, '3'), false);
      tools.set(ToolSpec.receive, a, Access.deny);
      tools.grantAll(a, '3', true);
      expect(tools.reception(a, '3', internet: false), Access.deny);
    },
  );
  test('SQLite restores only explicit persistent choices and forgets unpaired devices', () async {
    final root = await Directory.systemTemp.createTemp('abox-policy-');
    addTearDown(() => root.delete(recursive: true));
    Future<Conversations> open() async {
      final book = Conversations(
        file: File('${root.path}/conversations.sqlite3'),
        factory: databaseFactoryFfi,
      );
      await book.load();
      expect(book.warning, isNull);
      addTearDown(book.dispose);
      book.tools.sync({a: 'new', b: 'new'});
      return book;
    }

    final first = await open();
    first.tools.grantAll(a, 'new', false);
    first.tools.grantAll(b, 'new', false);
    first.tools.set(ToolSpec.receive, a, Access.always);
    first.tools.set(ToolSpec.receive, b, Access.session);
    await first.save();
    final second = await open();
    expect(second.tools.automatic(a, 'new', internet: true), true);
    expect(second.tools.automatic(b, 'new'), false);
    second.tools.revokeDevice(a);
    await second.save();
    expect(second.tools.automatic(a, 'new'), false);
    final repaired = await open();
    expect(repaired.tools.receipts.containsKey(a), false);
    expect(repaired.tools.allGranted(a, 'new'), true);
    expect(repaired.tools.allGranted(b, 'new'), false);
  });
  test(
    'queue prefers distinct devices, respects name, network, pause and slots',
    () {
      final q = ShareInbox(() => null, (_) {});
      addTearDown(q.dispose);
      FileBatch job(
        String peer,
        String name, {
        bool internet = true,
        String state = 'queued',
      }) => FileBatch(Directory(name), [
        {
          'name': name,
          'target': peer,
          'internet': internet,
          'state': state,
          'size': 10,
        },
      ]);
      final one = job(a, 'Photo'),
          two = job(a, 'video'),
          three = job(b, 'Photo');
      q.jobs.addAll([
        job(a, 'private', internet: false),
        job(b, 'paused', state: 'paused'),
        one,
        job(a, 'photo'),
        two,
        job(a, 'third'),
        three,
      ]);
      expect(q.schedule({a, b}, true), [one, three, two]);
      q.running.addAll([one, three]);
      expect(q.schedule({a, b}, true), [two]);
      q.running.add(two);
      expect(q.schedule({a, b}, false), isEmpty);
      q.running.clear();
      expect(q.schedule({b}, false), [three]);
      expect(q.queueBytes, 70);
    },
  );
  test(
    'partial retention defaults to seven days and supports disabling',
    () async {
      final dir = await Directory.systemTemp.createTemp('abox-expiry-');
      addTearDown(() => dir.delete(recursive: true));
      final s = TransferStorage(dir.path);
      expect(await s.retention(), 7);
      await s.change(0);
      expect(await TransferStorage(dir.path).retention(), 0);
      await expectLater(s.change(-1), throwsArgumentError);
      expect(await s.retention(), 0);
    },
  );
}
