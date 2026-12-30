import 'dart:async';
import 'dart:io';

import 'package:abox/lan.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lan_pair.dart';

// Local transport baseline, no access to the user's system clipboard.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Two-way 1 KiB clipboard timing over two local endpoints',
    () async {
      final root = await Directory.systemTemp.createTemp('abox-clip-');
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
      await pairLocal(a, b);
      final aid = a.read().id, bid = b.read().id;
      final pending = <String, Completer<String>>{};
      final sample = '剪贴板📋\n${'x' * 1010}';
      for (final node in [a, b]) {
        node.listenEvents((e) {
          if (e['kind'] == 'ask') {
            expect(
              node.clip({
                'op': 'reply',
                'id': e['id'],
                'reply': {'status': 'text', 'text': sample},
              }),
              isTrue,
            );
          }
          if (e['kind'] == 'result') {
            final reply = e['reply'];
            pending.remove(e['id'])!.complete(reply['text'] ?? reply['status']);
          }
        });
      }
      final times = [<int>[], <int>[]];
      for (var i = 0; i < 60; i++) {
        final dir = i % 2;
        final token = i.toRadixString(16).padLeft(32, '0');
        final done = pending[token] = Completer<String>();
        final sw = Stopwatch()..start();
        expect(
          (dir == 0 ? a : b).clip({
            'op': 'fetch',
            'peer': dir == 0 ? bid : aid,
            'id': token,
          }),
          isTrue,
        );
        final text = await done.future.timeout(const Duration(seconds: 6));
        sw.stop();
        expect(text, sample);
        times[dir].add(sw.elapsedMicroseconds);
        if (dir == 1) {
          await Future<void>.delayed(const Duration(milliseconds: 480));
        }
      }
      for (final samples in times) {
        samples.sort();
        debugPrint(
          'local ABC1 n=${samples.length} median=${(samples[14] + samples[15]) / 2000} ms p95=${samples[28] / 1000} ms',
        );
      }
    },
    skip: !Platform.isMacOS || !const bool.fromEnvironment('ABOX_CLIP_BENCH'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
