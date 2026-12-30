import 'dart:convert';

import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final hash = 'a' * 64, a = '1' * 64, b = '2' * 64;
  Transfer file(String id, String name, String digest) => Transfer({
    'id': id,
    'peer': a,
    'name': name,
    'size': 42,
    'done': 42,
    'status': 'complete',
    'incoming': true,
    'digest': digest,
  });
  Json row(String id, {String? fingerprint, String category = '项目'}) => {
    'id': id,
    'kind': '文件',
    'body': '同名.pdf',
    'time': 100,
    'category': category,
    'tree': false,
    'digest': fingerprint ?? hash,
    'size': 42,
  };
  Information setup() {
    final info = Information(() async {});
    for (final id in [a, b]) {
      info.library.enable(id, id);
      info.library.links[id]!.merge('r', [row(id)], fetch: true);
    }
    return info;
  }

  test('different names merge only on equal verified digest and size', () {
    final info = setup();
    info.transfers([
      file(a, 'A.pdf', hash),
      file(b, 'B.pdf', hash),
      file('3' * 64, 'A.pdf', 'b' * 64),
      file('4' * 64, 'B.pdf', ''),
    ]);
    final groups = workspaceGroups(info.items, []);
    expect(groups.length, 3);
    expect(groups.singleWhere((g) => g.local.length == 2).redundantBytes, 42);
    final original = info.items.singleWhere((i) => i.id == a);
    expect(
      SharedItem.read({...original.row, 'id': original.id}).file!.digest,
      hash,
    );
    expect(fileIdentity(hash, 42, true), '');
    expect(fileIdentity(hash, 41, false), isNot(fileIdentity(hash, 42, false)));
  });
  test('canonical links preserve query, case-sensitive paths and fragment, clips stay separate', () {
    String url(String v) => textIdentity(v, '链接');
    expect(url('https://EXAMPLE.org:443'), url('https://example.org/'));
    expect(
      url('https://example.org/?a=1#X'),
      isNot(url('https://example.org/?a=1#x')),
    );
    expect(
      url('https://example.org/Case'),
      isNot(url('https://example.org/case')),
    );
    final groups = workspaceGroups([
      SharedItem('i', 'abc', '文本', '', 1),
      SharedItem('j', 'abc', '文本', a, 2),
      SharedItem('k', 'abc', '文本', '', 3, clip: true),
    ], []);
    expect(groups.length, 2);
    expect(groups.last.copies, 2);
    expect(archiveOf('文件', 'README.MD'), '文档');
  });
  test('queue covers granted replicas, independent revoke and changed digest reset authority', () {
    final info = setup(), lib = info.library;
    final l = lib.links[a]!, r = lib.links[b]!;
    lib.requestCopies(l, l.entries[a]!, 'queued');
    expect(r.entries[b]!.job, 'queued');
    lib.revoke(a);
    expect(l.entries, isEmpty);
    expect(r.entries[b]!.job, 'queued');
    r.merge('s', [row(b, fingerprint: 'c' * 64)], fetch: true);
    expect(r.entries[b]!.job, isEmpty);
    r.merge('t', [row(b)], fetch: false);
    lib.requestCopies(r, r.entries[b]!, 'queued');
    expect(r.entries[b]!.job, isEmpty);
  });
  test('category rule covers new files, explicit manual and index restrictions survive reload', () {
    final info = setup(), lib = info.library;
    final l = lib.links[a]!;
    lib.configureCopies(
      [(link: l, copy: l.entries[a]!)],
      'wifi',
      category: true,
    );
    final restored = LibraryLink.read(a, jsonDecode(jsonEncode(l.settings)));
    restored.merge('s', [
      row(a),
      row(b),
      row('3' * 64, category: 'other'),
    ], fetch: true);
    expect(restored.entries.values.map((e) => e.job), ['auto', 'auto', '']);
    lib.configureCopies([(link: l, copy: l.entries[a]!)], 'index');
    final copy = LibraryCopy.read(jsonDecode(l.entries[a]!.encoded));
    expect(l.policy(copy), 'index');
    lib.requestCopies(l, l.entries[a]!, 'queued');
    expect(l.entries[a]!.job, '');
    expect(lib.links[b]!.entries[b]!.job, 'queued');
  });
  test('pinned then newest, local before remote only when same content', () {
    final info = setup(), lib = info.library;
    final l = lib.links[a]!;
    final groups = workspaceGroups(
      [
        SharedItem('id', 'x', '文本', '', 2, star: true, pinned: true),
        SharedItem('id2', 'y', '文本', '', 40),
      ],
      [(link: l, copy: l.entries[a]!)],
    );
    expect(groups.map((g) => g.time), [2, 100, 40]);
  });
  test(
    'exact receipt digest required and device ranking prefers LAN over relays',
    () {
      final info = setup(), lib = info.library;
      info.transfers([file(a, 'A.pdf', hash)]);
      info.favorite(info.items.single);
      lib.links[a]!.allowFiles = true;
      bool serve(String h) => lib.canServe(a, {
        'root': a,
        'query': '42',
        'path': [h, 'A.pdf'],
        'action': 'library_file',
      });
      expect(serve(hash), isFalse);
      lib.links[a]!.listFiles = true;
      expect(serve(hash), isTrue);
      expect(serve('b' * 64), isFalse);
      Peer peer(String path, int rtt) => Peer({
        'id': a,
        'code': '',
        'connected': true,
        'nearby': false,
        'trusted': true,
        'path': path,
        'rtt_ms': rtt,
      });
      final sorted = [
        peer('relay', 1),
        peer('lan', 100),
        peer('internet', 20),
        peer('lan', 20),
      ]..sort(compareSources);
      expect(sorted.map((p) => p.path), ['lan', 'lan', 'internet', 'relay']);
      expect(sorted.first.rtt, 20);
    },
  );
}
