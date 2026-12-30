import 'dart:async';

import 'package:abox/background_grant.dart';
import 'package:abox/connection_runtime.dart';
import 'package:abox/conversations.dart';
import 'package:abox/directories.dart' show DirectoryService;
import 'package:abox/lan.dart';
import 'package:abox/request_broker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _Node extends Fake implements Lan {
  int retries = 0;
  @override
  void retry() {
    retries++;
  }

  int listens = 0, closes = 0, submits = 0, aborts = 0;
  late void Function(RequestData) event;
  String epoch = 'first', id = '';
  Admission outcome = Admission.accepted;
  @override
  void listenEvents(void Function(RequestData) onEvent) {
    expect(++listens, 1);
    event = onEvent;
  }

  @override
  void close() {
    closes++;
  }

  @override
  LanState read() => LanState({
    'id': 'a' * 64,
    'interfaces': 1,
    'devices': [
      {
        'id': 'b' * 64,
        'session': epoch,
        'connected': true,
        'trusted': true,
        'nearby': true,
        'code': 'ok',
      },
    ],
  });
  @override
  Admission submitRequest(RequestData q) {
    id = q['id'];
    submits++;
    return outcome;
  }

  @override
  bool clip(RequestData q) {
    if (q['op'] == 'abort') aborts++;
    return true;
  }
}

void main() {
  testWidgets('network callbacks coalesce and cannot wake a replacement node', (
    t,
  ) async {
    await t.pumpWidget(const SizedBox());
    final book = Conversations();
    final runtime = ConnectionRuntime(book);
    final node = _Node();
    await runtime.start(
      open: () async => node,
      directories: (lan) =>
          DirectoryService(lan, book, t.element(find.byType(SizedBox))),
      attachClipboard: (_) => null,
      refresh: () {},
      syncSupported: false,
    );
    for (var i = 0; i < 30; i++) {
      runtime.networkChanged();
    }
    await t.pump(const Duration(milliseconds: 260));
    expect(node.retries, 1);
    runtime.networkChanged();
    runtime.stop();
    await t.pump(const Duration(seconds: 1));
    expect(node.retries, 1);
    expect(node.closes, 1);
    book.dispose();
  });
  test('idle refresh and maintenance follow lifecycle and pressure', () {
    final book = Conversations();
    final runtime = ConnectionRuntime(book);
    expect(runtime.refreshDelay.inSeconds, 1);
    runtime.background(true);
    expect(runtime.refreshDelay.inSeconds, 3);
    expect(book.backgroundLanes, 2);
    book.powerLimited = true;
    expect(runtime.refreshDelay.inSeconds, 5);
    expect(book.deferMaintenance, isTrue);
    expect(book.backgroundLanes, 1);
    expect(book.replicaPages, 1);
    runtime.background(false);
    book.powerLimited = false;
    expect(book.deferMaintenance, isFalse);
    book.memoryPressure();
    expect(book.deferMaintenance, isTrue);
    book.dispose();
  });
  test(
    'failed open allows immediate retry from the same error handler',
    () async {
      final owner = ConnectionOwner<int>((_) {});
      var tries = 0;
      Future<int> open() async {
        if (++tries == 1) throw StateError('open failed');
        return 1;
      }

      final recovered = await owner
          .start(open)
          .catchError((Object _) => owner.start(open));
      expect(recovered, 1);
      expect(tries, 2);
      owner.stop();
    },
  );
  const query = {'action': 'device_info', 'root': '', 'path': []};
  test(
    'stop while native handle is opening drains stale starts before reopen',
    () async {
      final closed = <int>[];
      final handles = ConnectionOwner<int>(closed.add);
      final pending = Completer<int>();
      final previous = handles.start(() => pending.future);
      await Future<void>.delayed(Duration.zero);
      handles.stop();
      final next = handles.start(() async {
        expect(closed, [1]);
        return 2;
      });
      pending.complete(1);
      expect(await previous, isNull);
      expect(await next, 2);
      handles.stop();
      handles.stop();
      expect(closed, [1, 2]);
    },
  );

  testWidgets(
    '100 cycles share one listener and dispatch RPC without a clipboard',
    (t) async {
      await t.pumpWidget(const SizedBox());
      final book = Conversations();
      final rt = ConnectionRuntime(book);
      final ctx = t.element(find.byType(SizedBox));
      int wakes = 0;
      for (var i = 0; i < 100; i++) {
        final node = _Node();
        Future<void> start() => rt.start(
          open: () async => node,
          directories: (lan) => DirectoryService(lan, book, ctx),
          attachClipboard: (_) => null,
          refresh: () {
            wakes++;
          },
          syncSupported: false,
        );
        await Future.wait([start(), start()]);
        expect(rt.clipboard, isNull);
        expect(node.listens, 1);
        final files = rt.files!;
        final res = files.request(node.read().peers.single, query);
        node.event({
          'kind': 'listed',
          'id': node.id,
          'result': {'ok': true},
        });
        expect(await res, {'ok': true});
        final lateResult = files.request(node.read().peers.single, query);
        rt.stop();
        node.event({
          'kind': 'listed',
          'id': node.id,
          'result': {'ok': true},
        });
        await expectLater(lateResult, throwsA('连接已关闭'));
        expect(node.closes, 1);
        expect(node.aborts, 1);
        expect(files.inFlight, 0);
      }
      await t.pump(const Duration(seconds: 2));
      expect(wakes, 100);
      book.dispose();
    },
  );

  testWidgets('busy is retryable, invalid duplicate and closed are terminal', (
    t,
  ) async {
    final node = _Node();
    final broker = RequestBroker(node, (_) => (0, 0));
    for (final outcome in [
      Admission.invalid,
      Admission.duplicate,
      Admission.closed,
    ]) {
      node.outcome = outcome;
      await expectLater(
        broker.send(node.read().peers.single, query),
        throwsA(isA<String>()),
      );
    }
    expect(node.submits, 3);
    node.outcome = Admission.busy;
    final next = broker.send(node.read().peers.single, query);
    final id = node.id;
    node.outcome = Admission.accepted;
    await t.pump(const Duration(milliseconds: 50));
    expect(node.id, id);
    expect(node.submits, 5);
    broker.receive(id, {'ok': true});
    expect(await next, {'ok': true});
    expect(broker.isEmpty, true);
  });
  testWidgets(
    'no retry after admission even on timeout, cancel or late reply',
    (t) async {
      final node = _Node();
      final broker = RequestBroker(node, (_) => (0, 0));
      final peer = node.read().peers.single;
      final timed = expectLater(
        broker.send(peer, {'action': 'agent_rpc', 'query': '{"op":"start"}'}),
        throwsA('请求超时'),
      );
      await t.pump(const Duration(seconds: 6));
      await timed;
      broker.receive(node.id, {'ok': true});
      late void Function() cancel;
      final second = broker.send(
        peer,
        query,
        onCancel: (stop) => cancel = stop,
      );
      cancel();
      cancel();
      await expectLater(second, throwsA('已取消'));
      expect(node.submits, 2);
      expect(node.aborts, 2);
      expect(broker.isEmpty, true);
    },
  );

  test(
    'reconcile invalidates permission revision and session even before a reply',
    () async {
      var revision = 0;
      final node = _Node();
      final broker = RequestBroker(node, (_) => (revision, 0));
      final peer = node.read().peers.single;
      final pending = broker.send(peer, query);
      revision++;
      broker.reconcile(node.read().peers);
      await expectLater(pending, throwsA('权限或连接已改变'));
      final changed = broker.send(peer, query);
      node.epoch = 'new';
      broker.receive(node.id, {'data': 'stale'});
      await expectLater(changed, throwsA('权限或连接已改变'));
      expect(broker.isEmpty, true);
    },
  );
  test('host denial is sticky until foreground and identical progress is reported again', () async {
    var calls = 0;
    final g = BackgroundGrant(() {});
    Future<bool> report() async => ++calls > 1;
    await g.publish(true, '42', report);
    expect(g.state, BackgroundState.denied);
    await g.publish(true, '43', report);
    expect(calls, 1);
    g.reset();
    await g.publish(true, '42', report);
    expect(calls, 2);
    expect(g.state, BackgroundState.running);
    g.expire();
    expect(g.restricted, true);
    await g.publish(false, 'stop', () async => false);
    expect(g.state, BackgroundState.idle);
  });
  test(
    'late acknowledgement cannot restart released work or renew expired time',
    () async {
      final g = BackgroundGrant(() {});
      final delayed = Completer<bool>();
      final pending = g.publish(true, 'job', () => delayed.future);
      await g.publish(false, 'stop', () async => true);
      delayed.complete(true);
      await pending;
      expect(g.state, BackgroundState.idle);
      final next = g.publish(true, 'new', () async => true);
      g.expire();
      await next;
      expect(g.state, BackgroundState.expired);
    },
  );
}
