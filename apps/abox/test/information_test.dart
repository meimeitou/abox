import 'dart:io';

import 'package:abox/clipboard.dart';
import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:abox/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  test('recent verified shares sort by device within online trusted peers', () {
    Peer device(String c, {bool connected = true, bool trusted = true}) =>
        Peer({
          'id': c * 64,
          'code': '1' * 24,
          'trusted': trusted,
          'connected': connected,
          'nearby': true,
        });
    final a = device('a'),
        b = device('b'),
        off = device('c', connected: false),
        newPeer = device('d', trusted: false);
    final info = Information(() async {});
    info.items.addAll([
      SharedItem('1', 'old', '文本', a.id, 1),
      SharedItem('2', 'sent', '文本', b.id, 3, outgoing: true),
      SharedItem('3', 'off', '文本', off.id, 4),
      SharedItem('4', 'unpaired', '文本', newPeer.id, 5),
    ]);
    expect(info.ranked([off, a, newPeer, b]), [b, a, off, newPeer]);
    info.remove({'2'});
    expect(info.ranked([b, a]), [a, b]);
  });
  test('system viewer only handles document and media extensions', () {
    expect(Lan.systemDocument('Report.PDF'), isTrue);
    expect(Lan.systemDocument('file.pdf.command'), isFalse);
    expect(Lan.systemDocument('app.apk'), isFalse);
    expect(Lan.systemDocument('note.txt'), isFalse);
  });
  test('same message keeps distinct devices and directions', () {
    final info = Information(() async {});
    info.add('shared', peer: 'a');
    info.add('shared', peer: 'b');
    info.add('shared', peer: 'a', outgoing: true);
    expect(info.items.map((i) => i.peer), ['a', 'b', 'a']);
    expect(info.items.map((i) => i.outgoing), [true, false, false]);
  });
  test('SQLite restart preserves stored preferences', () async {
    final dir = await Directory.systemTemp.createTemp('abox-info-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/conversations.sqlite3');
    Conversations open() =>
        Conversations(file: file, factory: databaseFactoryFfi);
    final a = open();
    await a.load();
    a.tools.set(ToolSpec.files, 'other', Access.deny);
    await a.save();
    a.dispose();
    final b = open();
    await b.load();
    expect(b.warning, isNull);
    expect(b.tools.access(ToolSpec.files, 'other'), Access.deny);
    b.info.toggle(true);
    b.info.add('https://example.org', clip: true);
    b.info.favorite(b.info.items.single);
    b.info.add('https://example.org', clip: true, peer: 'sample');
    await b.save();
    b.dispose();
    final c = open();
    await c.load();
    expect(c.warning, isNull);
    expect(c.info.history, isTrue);
    expect(c.info.items.single.kind, '链接');
    expect(c.info.items.single.peer, 'sample');
    expect(c.info.items.single.star, isTrue);
    c.dispose();
  });
  test('clipboard retention preserves favorites and explicit notes', () {
    final info = Information(() async {});
    info.add('pinned', clip: true);
    info.favorite(info.items.single);
    info.add('note');
    for (int i = 0; i < 204; i++) {
      info.add('sample-$i', clip: true);
    }
    expect(info.items.length, 202);
    expect(info.items.last.star, isTrue);
    expect(info.items.first.body, 'sample-203');
  });
  test('completed transfers appear once, removal survives refresh', () {
    final info = Information(() async {});
    final t = Transfer({
      'id': 'file1',
      'incoming': true,
      'name': 'example.png',
      'peer': 'remote',
      'size': 4,
      'done': 4,
      'status': 'complete',
    });
    info.transfers([t, t]);
    expect(info.items.single.kind, '图片');
    info.remove({'file1'});
    info.transfers([t]);
    expect(info.items, isEmpty);
  });
  test('clipboard sync checks session identity and deny before granting', () {
    final tools = ToolRegistry(() {});
    tools.sync({'A': '1', 'B': '2'});
    tools.set(ToolSpec.clipboard, 'B', Access.deny);
    for (final id in ['A', 'B']) {
      tools.grantAll(id, id == 'A' ? '1' : '2', true);
    }
    expect(tools.canSync('A', '1'), isFalse);
    tools.set(ToolSpec.clipboard, 'A', Access.session);
    expect(tools.canSync('A', '1'), isTrue);
    expect(tools.canSync('A', '2'), isFalse);
    expect(tools.canSync('B', '2'), isFalse);
    tools.sync({'A': '3'});
    expect(tools.canSync('A', '3'), isFalse);
    expect(tools.canSync('A', '1'), isFalse);
  });
  test('sensitive content and UTF-8 limits', () {
    for (final v in ['123456', 'password: sample', ' ', '界' * 22000]) {
      expect(ClipSync.safe(v), isFalse);
    }
    expect(ClipSync.safe('hello'), isTrue);
  });
}
