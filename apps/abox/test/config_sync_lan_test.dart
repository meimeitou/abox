import 'dart:async';

import 'package:abox/connection_runtime.dart';

import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:abox/core.dart';
import 'package:abox/directories.dart';
import 'package:abox/lan.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_test/flutter_test.dart';

import 'lan_pair.dart';

// No file UI on this path. Consent is supplied by a controlled test callback.
class _NoUI extends Fake implements BuildContext {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'real Iroh directory RPC exchanges models and agents only after consent',
    () async {
      final root = await Directory.systemTemp.createTemp('abox-synccheck-');
      var instance = 0;
      const channel = MethodChannel('abox/lan');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => '${root.path}/${instance++}',
      );
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await root.delete(recursive: true);
      });
      Future<void> wait(bool Function() ok) async {
        final trace = StackTrace.current;
        for (var n = 0; n < 150; n++) {
          if (ok()) return;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        fail('Timed out at $trace');
      }

      Future<DirectoryService> open() async {
        final lan = await Lan.open();
        final book = Conversations();
        final service = DirectoryService(lan, book, _NoUI());
        bindDeviceEvents(service, null);
        addTearDown(() {
          service.dispose();
          book.dispose();
          lan.close();
        });
        return service;
      }

      final a = await open(), b = await open();
      final left = a.book.agents.mesh, right = b.book.agents.mesh;
      await pairLocal(a.lan, b.lan);
      final aid = a.lan.read().id, bid = b.lan.read().id;
      final receiverSession = b.online.singleWhere((v) => v.id == aid).session;
      b.book.tools.sync({aid: receiverSession});
      expect(b.book.tools.allGranted(aid, receiverSession), true);
      b.book.tools.grantAll(aid, receiverSession, false);
      left.connections(a.online, a.request);
      right.connections(b.online, b.request);
      final request = Completer<bool>();
      var requests = 0;
      right.reviewSync = (id, valid) async {
        requests++;
        expect(id, aid);
        expect(valid(), isTrue);
        return request.future;
      };
      final model = Profile(
        '公开测试模型',
        'https://example.invalid/v1',
        'test',
        id: 'public',
        providerApi: ModelApi.responses,
        window: 1048576,
      );
      await a.book.put(model, 'iroh-key-fixture');
      final agent = a.book.agents.putAgent('公开助手', 'fixture', model.id);
      a.book.agents.defaultAgent = agent;
      left.sync(bid, true);
      await wait(() => !left.busy(bid));
      expect(
        left.status(bid),
        ConfigSyncStatus.waiting,
        reason: left.error(bid),
      );
      expect(requests, 1);
      expect(b.book.profiles, isEmpty);
      request.complete(true);
      await wait(() => right.settings.peers.contains(aid) && !right.busy(aid));
      expect(
        right.status(aid),
        ConfigSyncStatus.synced,
        reason: right.error(aid),
      );
      expect(b.book.profiles.single.window, 1048576);
      expect(b.book.profiles.single.api, ModelApi.responses);
      expect(b.book.agents.defaultAgent, agent);
      expect(b.book.agents.body(agent)?['system'], 'fixture');
      expect(await b.book.token(b.book.profiles.single), 'iroh-key-fixture');
      await left.refresh(bid);
      expect(left.status(bid), ConfigSyncStatus.synced);
      b.book.agents.putAgent('手机改名', 'verified', model.id, id: agent);
      expect(right.status(aid), ConfigSyncStatus.pending);
      await left.refresh(bid);
      expect(a.book.agents.body(agent)?['system'], 'verified');
      left.sync(bid, false);
      a.book.agents.putAgent('本机修改', 'private', model.id, id: agent);
      await right.refresh(aid);
      expect(right.status(aid), ConfigSyncStatus.failed);
      expect(b.book.agents.body(agent)?['system'], 'verified');
      // Start another exchange with fresh configuration state on the same
      // authenticated transport. No approval UI is needed in the default mode.
      b.book.tools.grantAll(aid, receiverSession, true);
      b.book.agents.revoke(aid);
      right.connections(b.online, b.request);
      left.sync(bid, true);
      await wait(() => right.settings.peers.contains(aid) && !right.busy(aid));
      await wait(() => !left.busy(bid));
      await right.refresh(aid);
      expect(b.book.agents.body(agent)?['system'], 'private');
      expect(await b.book.token(b.book.profiles.single), 'iroh-key-fixture');
      expect(requests, 1);
    },
    skip:
        !Platform.isMacOS ||
        libraryPath.isEmpty ||
        !const bool.fromEnvironment('ABOX_TEST_LAN'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
