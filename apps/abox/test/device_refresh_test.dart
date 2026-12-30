import 'package:abox/conversations.dart';
import 'package:abox/directories.dart';
import 'package:abox/lan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Slots implements Lan {
  late DirectoryService service;
  int calls = 0;
  int full = 2;
  String session = 'original';
  @override
  final deviceInfo = <String, (String, DeviceInfo)>{};
  @override
  LanState read() => LanState({
    'id': 'a' * 64,
    'interfaces': 1,
    'devices': [
      {
        'id': 'b' * 64,
        'code': 'test',
        'connected': true,
        'nearby': true,
        'trusted': true,
        'session': session,
      },
    ],
  });
  @override
  Admission submitRequest(Map<String, dynamic> request) =>
      clip(request) ? Admission.accepted : Admission.busy;
  @override
  bool clip(Map<String, dynamic> action) {
    calls++;
    if (calls <= full) return false;
    service.listed(action['id'], {
      'model': 'desktop',
      'platform': 'macOS',
      'app': '1',
      'system': '1',
    });
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'device refresh waits only for a free slot on the same connection',
    (tester) async {
      await tester.pumpWidget(const SizedBox());
      final lan = _Slots();
      final book = Conversations();
      addTearDown(book.dispose);
      final service = lan.service = DirectoryService(
        lan,
        book,
        tester.element(find.byType(SizedBox)),
      );
      final peer = lan.read().peers.single;
      final result = service.refreshInfo(peer);
      await tester.pump(const Duration(milliseconds: 150));
      expect(await result, isTrue);
      expect(lan.calls, 3);
      expect(lan.deviceInfo[peer.id]?.$1, 'original');
      lan.full = 100;
      final busy = service.refreshInfo(peer);
      await tester.pump(const Duration(milliseconds: 300));
      expect(await busy, isFalse);
      expect(lan.calls, 7);
      final stale = service.refreshInfo(peer);
      lan.session = 'replaced';
      await tester.pump(const Duration(milliseconds: 50));
      expect(await stale, isFalse);
      expect(lan.calls, 8);
      expect(service.pending, isEmpty);
    },
  );
}
