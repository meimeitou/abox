import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:abox/space_index.dart';
import 'package:abox/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  final peer = '1' * 64, other = '2' * 64, file = '3' * 64;
  Information sample() {
    final i = Information(() async {});
    i.add('P17 public');
    i.favorite(i.items.single);
    i.transfers([
      Transfer({
        'id': file,
        'peer': other,
        'name': 'note.txt',
        'incoming': true,
        'status': 'complete',
        'size': 42,
        'done': 42,
      }),
    ]);
    return i;
  }

  test(
    'favorites remain local, even on a device with an explicit file index',
    () {
      final info = sample();
      final lib = info.library..enable(peer, 'test');
      final link = lib.links[peer]!;
      expect(lib.projection(link), isEmpty);
      final item = info.items.first;
      if (!item.star) info.favorite(item);
      lib.update(item, '私人', true);
      expect(lib.projection(link), isEmpty);
      link.listFiles = true;
      final row = lib.projection(link).single;
      expect(
        row.keys,
        unorderedEquals(['id', 'kind', 'body', 'time', 'size', 'tree']),
      );
      bool valid(Json value) => validLibraryPage({
        'rows': [value],
        'more': false,
      });
      expect(valid(row), true);
      expect(valid({...row, 'star': true}), false);
      expect(valid({...row, 'kind': '文本'}), false);
      expect(valid({...row, 'body': '../bad'}), false);
      expect(row['body'], 'note.txt');
      expect(row.containsKey('peer'), false);
      expect(item.star, true);
    },
  );
  test('file index does not grant file reads or permit substitution', () {
    final info = sample();
    final lib = info.library..enable(peer, 'a');
    final link = lib.links[peer]!..listFiles = true;
    expect(lib.projection(link), hasLength(1));
    final q = {
      'action': 'library_file',
      'path': ['note.txt'],
      'root': file,
      'query': '42',
    };
    expect(lib.canServe(peer, q), isFalse);
    link.allowFiles = true;
    expect(lib.canServe(peer, q), isTrue);
    expect(lib.canServe(peer, {...q, 'query': '1'}), isFalse);
    expect(
      lib.canServe(peer, {
        ...q,
        'path': ['x'],
      }),
      isFalse,
    );
    expect(lib.canServe(other, q), isFalse);
    lib.revoke(peer);
    expect(lib.canServe(peer, q), isFalse);
  });
  test(
    'changing a local favorite does not alter an authorized file projection',
    () {
      final info = sample(), lib = info.library..enable(peer, 'mobile');
      final link = lib.links[peer]!..listFiles = true;
      final before = lib.projection(link).single;
      info.favorite(info.items.first);
      expect(lib.projection(link).single, equals(before));
    },
  );
  test('cancellation survives refresh and revoked downloads discard jobs', () {
    final info = sample();
    info.favorite(info.items.first);
    final lib = info.library..enable(peer, 'a');
    final link = lib.links[peer]!..listFiles = true;
    void pull(bool permit) =>
        link.merge('v', lib.projection(link).toList(), fetch: permit);
    pull(true);
    expect(link.entries[file]!.job, isEmpty);
    lib.queue(link, link.entries[file]!, 'skip');
    pull(true);
    expect(link.entries[file]!.job, 'skip');
    lib.queue(link, link.entries[file]!, 'queued');
    pull(false);
    expect(link.entries[file]!.job, '');
    expect(link.entries[file]!.matches(ItemQuery('note', '文件')), true);
    lib.revoke(peer);
    expect(link.entries, isEmpty);
  });
  test(
    'restart with offline file index, queued file, explicit deny and purge',
    () async {
      final dir = await Directory.systemTemp.createTemp('abox-test-library-');
      addTearDown(() => dir.delete(recursive: true));
      Future<Conversations> open() async {
        final b = Conversations(
          file: File('${dir.path}/conversations.sqlite3'),
          factory: databaseFactoryFfi,
        );
        await b.load();
        expect(b.warning, isNull);
        return b;
      }

      var book = await open();
      book.info.add('old note');
      book.info.favorite(book.info.items.first);
      await book.save();
      book.dispose();
      book = await open();
      expect(book.info.items.single.star, true);
      book.info.pin(book.info.items.single);
      final lib = book.info.library..enable(peer, 'name');
      final link = lib.links[peer]!..listFiles = true;
      link.merge('v', sample().library.projection(link).toList(), fetch: true);
      lib.enable(other, 'not shared');
      lib.queue(link, link.entries[file]!, 'queued');
      await book.save();
      book.dispose();
      book = await open();
      final index = book.info.library.links[peer]!.entries;
      expect(index[file]!.job, 'queued');
      expect(book.info.library.links.containsKey(other), false);
      expect(index[file]!.row.containsKey('star'), false);
      expect(book.info.items.single.pinned, true);
      book.tools.set(ToolSpec.space, peer, Access.deny);
      expect(book.info.library.links, isEmpty);
      await book.save();
      book.dispose();
      book = await open();
      expect(book.info.library.links, isEmpty);
      expect(book.info.library.allowed(peer), isFalse);
      book.dispose();
    },
  );
}
