import 'package:abox/relay_port.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('relay port is decimal and nonzero', () {
    for (final bad in ['', '0', '-1', '+1', '0x50', '65536', '1:2', '1/']) {
      expect(parseRelayPort(bad), isNull);
    }
    expect(parseRelayPort('1'), 1);
    expect(parseRelayPort('65535'), 65535);
  });

  test('HTTPS relays and short lived pairing invitations', () {
    expect(normalizeRelay('HTTPS://Example.org:443/'), 'example.org');
    expect(normalizeRelay('192.0.2.1:18443'), '192.0.2.1:18443');
    for (final value in [
      'http://example.org',
      'test.com?query',
      'relay.org:0',
      'host.local:65536',
      'a.b@c.d',
      '127.0.0.1',
      'foo.com/path',
      '1.2.3.500',
    ]) {
      expect(() => normalizeRelay(value), throwsFormatException);
    }
    final a = 'a' * 64, b = 'b' * 64;
    final v = PairInvite.issue(a, 'example.org:18443');
    expect(
      () => PairInvite.read(v.code.replaceFirst('/2?', '/1?'), b),
      throwsFormatException,
    );
    final imported = PairInvite.read(v.code, b);
    expect(imported.id, a);
    expect(imported.token, v.token);
    expect(imported.relay, v.relay);
    expect(() => PairInvite.read(v.code, a), throwsFormatException);
    expect(
      () => PairInvite.read(v.code.replaceAll(v.token, 'bad'), b),
      throwsFormatException,
    );
    expect(
      () => PairInvite.read(
        v.code.replaceFirst(RegExp('until=[0-9]+'), 'until=1'),
        b,
      ),
      throwsFormatException,
    );
    expect(() => PairInvite.read('${v.code}&id=$b', b), throwsFormatException);
  });
}
