import 'package:abox/lan.dart';
import 'package:abox/relay_port.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final a = 'a' * 64, b = 'b' * 64;
  test(
    'direct invitation pins identity, deduplicates routes and has no relay',
    () {
      final offer = PairInvite.issue(
        a,
        '10.0.2.2:17890\nMac.local:2222,[::1]:17890 mac.local:2222',
        direct: true,
      );
      final v = PairInvite.read(offer.code, b);
      expect(v.direct, isTrue);
      expect(v.relay, isEmpty);
      expect(v.id, a);
      expect(v.token, offer.token);
      expect(v.addresses, ['10.0.2.2:17890', 'mac.local:2222', '[::1]:17890']);
      for (final invalid in [
        '${offer.code}&relay=example.org',
        offer.code.replaceFirst('direct=', 'unknown='),
        offer.code.replaceFirst(RegExp('until=[0-9]+'), 'until=1'),
      ]) {
        expect(() => PairInvite.read(invalid, b), throwsFormatException);
      }
      expect(() => PairInvite.read(offer.code, a), throwsFormatException);
    },
  );

  test('bad address or oversize list is rejected before dialing', () {
    for (final value in [
      '',
      'foo',
      'https://host:443',
      '224.1.1.1:1',
      '[::]:1',
      '[ff02::1]:77',
      '999.1.2.3:1',
      '0.0.0.0:9',
      '[::1]:0',
      'a.b:65536',
      'b@host:1',
      'a:80/b',
      List.generate(9, (i) => 'a:${i + 1}').join('\n'),
    ]) {
      expect(
        () => PairInvite.issue(a, value, direct: true),
        throwsFormatException,
        reason: value,
      );
    }
  });

  test(
    'a passive listener does not trigger endpoint rechecks for this peer',
    () {
      LanState state(String direction) => LanState({
        'id': a,
        'interfaces': 1,
        'devices': [
          {
            'id': b,
            'code': 'code',
            'trusted': true,
            'connected': false,
            'nearby': direction == 'listen',
            'route': {
              'direction': direction,
              'addresses': ['mac.local:90'],
            },
          },
        ],
      });
      final r = NearbyRecovery();
      expect(r.due(state('listen'), 0), isFalse);
      expect(r.due(state('listen'), 18), isFalse);
      expect(r.due(state('dial'), 19), isFalse);
      expect(r.due(state('dial'), 29), isTrue);
    },
  );
}
