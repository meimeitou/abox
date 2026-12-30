import 'dart:convert';

import 'package:abox/directories.dart';
import 'package:abox/lan.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('peer metadata is bounded, cannot override the local alias and never replaces pairing ID', () {
    const raw = {
      'platform': 'Android',
      'model': 'Pixel 8',
      'system': '16',
      'app': '0.1.0',
    };
    for (final changed in <Map<String, dynamic>>[
      {'model': '\u202eFake'},
      {'model': 'A' * 65},
      {'platform': 'unsupported'},
      {'system': null},
      {'app': 'a\nb'},
    ]) {
      expect(DeviceInfo.parse({...raw, ...changed}), isNull);
    }
    final peer = Peer({
      'id': 'abc123456789',
      'code': '1234',
      'nearby': true,
      'connected': true,
      'trusted': true,
    });
    expect(peer.cardName, '设备 · ABC1');
    peer.info = DeviceInfo.parse(raw);
    expect(peer.cardName, 'Pixel 8 · ABC1');
    expect(peer.info!.summary, 'Android 16 · ABox 0.1.0');
    peer.alias = '我的手机';
    expect(peer.cardName, '我的手机 · ABC1');
    expect(peer.label, 'ABC1234567');
  });

  final h = 'a' * 64, h2 = 'b' * 64;
  Entry row(String hash, int a, int b) => {
    'path': '文档/file',
    'hash': hash,
    'a': a,
    'b': b,
    'size': hash.isEmpty ? 0 : 1,
  };
  SyncPlan task({bool host = true, bool backup = false}) =>
      SyncPlan({'host': host, 'backup': backup, 'id': 'f' * 32});
  test(
    'sync conditions persist and fail closed without network or power status',
    () {
      final p = task();
      expect(p.blockedBy(null), isNull);
      p.config['wifiOnly'] = true;
      p.config['savePower'] = true;
      final plan = SyncPlan(jsonDecode(jsonEncode(p)));
      expect(plan.blockedBy(null), isNotNull);
      expect(plan.blockedBy({'wifi': false, 'low': false}), isNotNull);
      expect(plan.blockedBy({'wifi': true, 'low': true}), isNotNull);
      expect(plan.blockedBy({'wifi': true, 'low': false}), isNull);
    },
  );
  test('reject unsafe paths, sizes, hashes and clocks', () {
    final valid = row(h, 1, 0);
    expect(validSyncRow(valid), isTrue);
    for (final path in [
      '',
      '../dir',
      'dir/..',
      'dir/.hidden',
      '/file',
      'x:y',
      'x\\y',
      'a/' * 33 + 'name',
    ]) {
      expect(validSyncRow({...valid, 'path': path}), isFalse);
    }
    expect(validSyncRow(row('a', 1, 1)), isFalse);
    expect(validSyncRow(row(h, -1, 1)), isFalse);
    expect(validSyncRow(row(h, 0, 0)), isFalse);
    expect(validSyncRow({...valid, 'size': (16 << 30) + 1}), isFalse);
  });
  test('causal ordering and deletion review', () {
    final local = row(h, 1, 1);
    SyncDecision decide(Entry r) => reconcileSync(local, r, backup: false);
    expect(decide(row(h2, 1, 2)), SyncDecision.fetch);
    expect(decide(row(h2, 1, 0)), SyncDecision.keep);
    expect(decide(row(h2, 0, 2)), SyncDecision.conflict);
    expect(decide(row(h2, 1, 1)), SyncDecision.conflict);
    expect(decide(row('', 2, 1)), SyncDecision.conflict);
    expect(decide(row(h, 0, 3)), SyncDecision.merge);
    final chosen = task().merged(local, row(h2, 0, 2), resolve: true);
    expect(
      reconcileSync(row(h2, 0, 2), chosen, backup: false),
      SyncDecision.fetch,
    );
  });
  test('backup never mirrors deletes and protects local changes', () {
    final remote = row(h, 2, 0);
    expect(
      reconcileSync(row(h2, 1, 0), remote, backup: true),
      SyncDecision.fetch,
    );
    expect(
      reconcileSync(row(h2, 1, 0), row('', 2, 0), backup: true),
      SyncDecision.keep,
    );
    final local = row(h2, 1, 1);
    expect(reconcileSync(local, remote, backup: true), SyncDecision.conflict);
    final kept = task(
      host: false,
      backup: true,
    ).merged(local, remote, resolve: true);
    expect(reconcileSync(kept, remote, backup: true), SyncDecision.keep);
  });
  test(
    'unchanged files do not advance clocks and history survives restart',
    () {
      final p = task();
      for (var i = 0; i < 14; i++) {
        final files = [
          {'path': 'file', 'hash': i.isEven ? h : h2, 'size': 5},
        ];
        p.scan(files);
        final v = p.revision;
        p.scan(files);
        expect(p.revision, v);
      }
      final restored = SyncPlan(jsonDecode(jsonEncode(p)));
      expect(restored.history.length, 10);
      expect(restored.rows['file']!['a'], 14);
      restored.scan([]);
      expect(restored.rows['file']!['hash'], '');
      expect(restored.history.length, 10);
    },
  );
  test('publishing keeps one consistent snapshot while applying changes', () {
    final p = task();
    p.scan(List.generate(501, (i) => {'path': 'item$i', 'hash': h, 'size': 1}));
    final start = p.publishedPage({'query': '', 'offset': 0});
    p.scan([]);
    final next = p.publishedPage({'query': start['revision'], 'offset': 500});
    expect(next['rows'].single['hash'], h);
    expect(next['revision'], start['revision']);
    expect(p.reading, isNull);
    expect(
      p.publishedPage({
        'query': start['revision'],
        'offset': 0,
      })['rows'].first['hash'],
      '',
    );
  });
  test('paging refuses mixed snapshots', () {
    final p = task();
    p.scan(List.generate(501, (i) => {'path': 'item$i', 'hash': h, 'size': 1}));
    final page = p.page({'query': '', 'offset': 0});
    expect(page['more'], true);
    expect(p.page({'query': p.revision, 'offset': 0})['unchanged'], true);
    expect(p.page({'query': '0' * 32, 'offset': 0})['rows'], hasLength(500));
    expect(p.page({'query': page['revision'], 'offset': 500})['more'], false);
    p.scan([]);
    expect(
      () => p.page({'query': page['revision'], 'offset': 500}),
      throwsA(anything),
    );
  });
}
