import 'package:abox/lan.dart';
import 'package:flutter_test/flutter_test.dart';

/// Match the app's recovery loop. Queueing trust does not establish a session.
Future<void> pairLocal(Lan a, Lan b) async {
  Future<void> wait(String step, bool Function() ok) async {
    for (var i = 0; i < 300; i++) {
      if (ok()) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('Pairing timed out during $step');
  }

  await wait(
    'identity',
    () => a.read().id.length == 64 && b.read().id.length == 64,
  );
  final aid = a.read().id, bid = b.read().id;
  expect(aid, isNot(bid));
  Peer? other(Lan l, String id) =>
      l.read().peers.where((p) => p.id == id).firstOrNull;
  await wait('discovery', () => other(a, bid) != null);
  if (other(b, aid) == null) {
    expect(a.invite(bid), isTrue);
    await wait('invitation', () => other(b, aid) != null);
  }
  final code = other(a, bid)!.code;
  expect(code, isNotEmpty);
  expect(other(b, aid)!.code, code);
  expect(a.trust(bid, true), isTrue);
  await wait('first trust', () => other(a, bid)?.trusted == true);
  expect(b.trust(aid, true), isTrue);
  await wait('second trust', () => other(b, aid)?.trusted == true);
  await wait('authenticated session', () {
    final left = a.read(), right = b.read();
    a.checkNearby(left);
    b.checkNearby(right);
    return left.peers.any(
          (p) => p.id == bid && p.connected && p.session.isNotEmpty,
        ) &&
        right.peers.any(
          (p) => p.id == aid && p.connected && p.session.isNotEmpty,
        );
  });
}
