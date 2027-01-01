import 'package:abox/linux_management.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'Linux management requires a local grant and rejects stale changes',
    (tester) async {
      final id = '1' * 64;
      final calls = <LinuxManagementData>[];
      var authorized = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: LinuxManagement(
                request: (op) async {
                  calls.add(op);
                  if (!authorized) {
                    return {'authorized': false, 'requester': id};
                  }
                  if (op['op'] != 'status') return {'conflict': true};
                  return {
                    'authorized': true,
                    'revision': 42,
                    'name': 'Test NAS',
                    'roots': ['docs'],
                    'devices': [],
                    'logs': [],
                    'active': [],
                    'relay': '',
                    'relayActive': '',
                    'receive': true,
                    'paused': false,
                  };
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final refresh = find.byKey(const ValueKey('linux-refresh'));
      final pause = find.byKey(const ValueKey('linux-pause'));
      expect(find.text('abox admin grant $id'), findsOneWidget);
      expect(pause, findsNothing);
      authorized = true;
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(find.text('Test NAS'), findsOneWidget);
      await tester.tap(pause);
      await tester.pumpAndSettle();
      expect(calls.last, {'op': 'pause', 'enabled': true, 'revision': 42});
      expect(find.textContaining('其他设备修改'), findsOneWidget);
      expect(pause, findsNothing);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      authorized = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final before = calls.length;
      await tester.pump(const Duration(seconds: 13));
      await tester.pumpAndSettle();
      expect(calls.length, before + 1);
      expect(pause, findsNothing);
      expect(find.text('abox admin grant $id'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
