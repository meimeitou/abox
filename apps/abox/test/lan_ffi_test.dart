import 'dart:io';

import 'package:abox/core.dart';
import 'package:abox/lan.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lan_pair.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'one data directory survives real native restarts and rejects concurrent writers',
    () async {
      final root = await Directory.systemTemp.createTemp('abox-reopen-');
      const channel = MethodChannel('abox/lan');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => root.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await root.delete(recursive: true);
      });
      final first = await Lan.open();
      addTearDown(first.close);
      final identity = first.read().id;
      expect(identity, hasLength(64));
      await expectLater(
        Lan.open(),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'runtime lock',
            contains('目录正在使用'),
          ),
        ),
      );
      first.close();
      for (var i = 0; i < 10; i++) {
        final next = await Lan.open();
        try {
          expect(next.read().id, identity);
        } finally {
          next.close();
        }
      }
    },
    skip:
        !Platform.isMacOS ||
        libraryPath.isEmpty ||
        !const bool.fromEnvironment('ABOX_TEST_LAN'),
    timeout: const Timeout(Duration(minutes: 1)),
  );
  test(
    'Three LAN nodes isolate pulls and exchange files and heartbeats',
    () async {
      final root = await Directory.systemTemp.createTemp('abox-ffi-');
      var count = 0;
      const channel = MethodChannel('abox/lan');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => '${root.path}/${count++}',
      );
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await root.delete(recursive: true);
      });
      final a = await Lan.open();
      addTearDown(a.close);
      final b = await Lan.open();
      addTearDown(b.close);
      Future<void> wait(bool Function() ready) async {
        final caller = StackTrace.current
            .toString()
            .split('\n')
            .take(3)
            .join('\n');
        for (var i = 0; i < 150; i++) {
          if (ready()) return;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        fail('Timed out waiting for a LAN state change\n$caller');
      }

      await pairLocal(a, b);
      final aid = a.read().id;
      final bid = b.read().id;
      Peer fromA() => a.read().peers.firstWhere((p) => p.id == bid);
      Peer fromB() => b.read().peers.firstWhere((p) => p.id == aid);
      final c = await Lan.open();
      addTearDown(c.close);
      await pairLocal(a, c);
      final events = {
        for (final node in [a, b, c]) node: <Map<String, dynamic>>[],
      };
      for (final node in events.keys) {
        node.listenEvents(events[node]!.add);
      }
      bool fetch(Lan from, Lan to, String token) =>
          from.clip({'op': 'fetch', 'peer': to.read().id, 'id': token * 32});
      bool answer(Lan node, String id, String value) => node.clip({
        'op': 'reply',
        'id': id,
        'reply': {'status': 'text', 'text': value},
      });
      Future<Map<String, dynamic>> event(Lan node, String kind) async {
        final q = events[node]!;
        await wait(() => q.any((e) => e['kind'] == kind));
        return q.removeAt(q.indexWhere((e) => e['kind'] == kind));
      }

      expect(fetch(a, b, '1'), isTrue);
      final first = await event(b, 'ask');
      expect(first['policy'], 'ask');
      expect(first['peer'], aid);
      expect(events[c], isEmpty);
      expect(fetch(a, c, '2'), isTrue);
      final second = await event(c, 'ask');
      await event(b, 'end');
      expect(answer(b, first['id'], 'stale'), isFalse);
      expect(answer(c, second['id'], 'a' * 65537), isFalse);
      final boundary = '中' * 21845 + 'x';
      expect(answer(c, second['id'], boundary), isTrue);
      final result = await event(a, 'result');
      expect(result['id'], '2' * 32);
      expect(result['reply']['text'], boundary);
      expect(answer(c, second['id'], 'replay'), isFalse);
      expect(a.clip({'op': 'policy', 'peer': bid, 'policy': 'allow'}), isTrue);
      await wait(() => fromA().clipboard == 'allow');
      expect(fetch(b, a, '3'), isTrue);
      final get = await event(a, 'ask');
      expect(get['policy'], 'allow');
      const sample = '多行文本 📋\nhttps://example.org/abc\nfoo\u0000bar';
      expect(answer(a, get['id'], sample), isTrue);
      expect((await event(b, 'result'))['reply']['text'], sample);
      expect(a.clip({'op': 'policy', 'peer': bid, 'policy': 'block'}), isTrue);
      await wait(() => fromA().clipboard == 'block');
      expect(fetch(b, a, '4'), isTrue);
      expect((await event(b, 'result'))['reply']['status'], 'denied');
      expect(events[a]!.any((e) => e['kind'] == 'ask'), isFalse);
      expect(fetch(b, c, '5'), isTrue);
      expect((await event(b, 'result'))['reply']['status'], isNot('text'));
      expect(events[c]!.any((e) => e['kind'] == 'ask'), isFalse);
      expect(a.clip({'op': 'policy', 'peer': bid, 'policy': 'ask'}), isTrue);
      await wait(() => fromA().clipboard == 'ask');
      int sequence = 0;
      Future<void> transfer(
        Lan from,
        Lan to,
        int size, {
        bool accept = true,
      }) async {
        final token = (++sequence).toRadixString(16).padLeft(32, '0');
        final staging = await Directory('${from.path}/outbox')
            .create(recursive: true);
        final payload = List.generate(size, (index) => index % 251);
        await File('${staging.path}/$token').writeAsBytes(payload);
        expect(from.send(to.read().id, token, '资料 📷.bin'), isTrue);
        await wait(
          () => to.read().transfers.any(
            (t) => t.incoming && t.status == 'waiting',
          ),
        );
        final job = to.read().transfers.firstWhere(
          (t) => t.incoming && t.status == 'waiting',
        );
        expect(job.done, 0);
        expect(to.answer(job.id, accept), isTrue);
        final status = accept ? 'complete' : 'rejected';
        // The two runtimes publish snapshots independently.
        Transfer? sent() => from
            .read()
            .transfers
            .where((t) => t.token == token && !t.incoming)
            .firstOrNull;
        Transfer? received() =>
            to.read().transfers.where((t) => t.id == job.id).firstOrNull;
        await wait(
          () => sent()?.status == status && received()?.status == status,
        );
        final result = File('${to.path}/inbox/${job.id}.data');
        if (accept) {
          for (final summary in [sent()!, received()!]) {
            expect(summary.protocol, 3);
            expect(summary.elapsedMs, greaterThan(0));
            expect(summary.done, size);
            if (size > 0) expect(summary.bytesPerSecond, greaterThan(0));
          }
          expect(await result.readAsBytes(), orderedEquals(payload));
        } else {
          expect(await result.exists(), isFalse);
        }
      }

      await transfer(a, b, 64, accept: false);
      await transfer(a, b, 0);
      await transfer(b, a, 1);
      await transfer(b, a, 1024 * 1024 + 13);
      final concurrent = transfer(a, b, 10 * 1024 * 1024);
      await wait(
        () => b.read().transfers.any((t) => t.size == 10 * 1024 * 1024),
      );
      expect(fetch(b, a, '6'), isTrue);
      final during = await event(a, 'ask');
      expect(answer(a, during['id'], sample), isTrue);
      expect((await event(b, 'result'))['reply']['text'], sample);
      await concurrent;
      // Pull the verified receipt back. A grant is checked again after hashing
      // and before releasing the manifest. A denial must leave no new receipt.
      final original = b.read().transfers.firstWhere(
        (t) => t.incoming && t.size == 10 * 1024 * 1024,
      );
      Future<Map<String, dynamic>> pull(
        String token,
        bool allow, {
        bool blocks = true,
      }) async {
        final packet = <String, dynamic>{
          'op': 'browse',
          'peer': bid,
          'session': fromA().session,
          'id': token * 32,
          'request': {
            'action': blocks ? 'library_blocks' : 'library_file',
            'root': original.id,
            'path': [original.digest, original.name],
            'query': original.size.toString(),
            'offset': 0,
          },
        };
        expect(a.submitRequest({...packet, 'id': ''}), Admission.invalid);
        expect(a.submitRequest(packet), Admission.accepted);
        expect(a.submitRequest(packet), Admission.duplicate);
        for (final approved in [if (blocks) true, allow]) {
          final request = await event(b, 'directory');
          expect(request['session'], fromB().session);
          expect(request['request']['root'], original.id);
          expect(
            b.clip({
              'op': 'serve',
              'id': request['id'],
              'result': {'approved': approved},
            }),
            isTrue,
          );
        }
        return (await event(a, 'listed'))['result'];
      }

      // A one-shot receipt pull must also use the verified chunk stream.
      final single = Transfer(
        (await pull('9', true, blocks: false))['transfer'],
      );
      expect(single.protocol, 3);
      expect(single.status, 'complete');
      expect(single.digest, original.digest);
      expect(single.done, original.size);
      expect(single.resumed, 0);
      expect((await pull('7', false))['error'], isNotNull);
      expect(a.read().transfers.where((t) => t.blockPull), isEmpty);
      final report = Transfer((await pull('8', true))['transfer']);
      expect(report.blockPull, isTrue);
      expect(report.digest, original.digest);
      expect(report.done, original.size);
      expect(report.sources, {bid: original.size});
      expect(report.payload, original.size);
      expect(report.resumed, 0);
      expect(report.parallel, 1);
      final local = File('${a.path}/inbox/${report.id}.data');
      expect(await local.length(), original.size);

      // Native trees preserve empty folders and hidden files without an archive.
      Future<Transfer> sendTree({required bool skip}) async {
        final folderToken = (skip ? 'e' : 'd') * 32;
        final folder = '${a.path}/outbox/$folderToken';
        await Directory('$folder/nested/empty').create(recursive: true);
        await File('$folder/nested/.sample')
            .writeAsString(skip ? '新版' : '目录样本');
        expect(a.send(bid, folderToken, '样本'), isTrue);
        Transfer? pending() => b
            .read()
            .transfers
            .where((t) => t.directory && t.incoming && t.status == 'waiting')
            .firstOrNull;
        await wait(() => pending() != null);
        final offer = pending()!;
        expect(offer.tree!['conflict'], skip);
        expect(
          skip
              ? b.resolveTree(offer.id, replace: false)
              : b.answer(offer.id, true),
          isTrue,
        );
        final status = skip ? 'skipped' : 'complete';
        await wait(
          () => b.read().transfers.any(
            (t) => t.id == offer.id && t.status == status,
          ),
        );
        return offer;
      }

      final tree = await sendTree(skip: false);
      final nested = '${b.path}/inbox/${tree.id}.tree/nested';
      expect(await Directory('$nested/empty').exists(), isTrue);
      expect(await File('$nested/.sample').readAsString(), '目录样本');
      await sendTree(skip: true);
      expect(await File('$nested/.sample').readAsString(), '目录样本');
      expect(a.trust(bid, false), isTrue);
      await wait(() => !fromA().trusted && !fromB().connected);
    },
    skip:
        !Platform.isMacOS ||
        libraryPath.isEmpty ||
        !const bool.fromEnvironment('ABOX_TEST_LAN'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
