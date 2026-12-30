import 'package:abox/lan.dart';
import 'package:abox/result_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final width in [320, 1280]) {
    testWidgets('result selection and destination at $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), 844);
      addTearDown(tester.view.reset);
      Peer peer(String key) => Peer({
        'id': key * 64,
        'code': 'c' * 24,
        'connected': true,
        'trusted': true,
        'nearby': true,
      })..alias = 'Device $key';
      final a = peer('a'), b = peer('b');
      String? last;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                ResultCard(
                  job: {
                    'id': 'demo',
                    'plan': {
                      'steps': ['search'],
                    },
                    'rows': [
                      for (int i = 0; i < 3; i++)
                        <String, dynamic>{
                          'peer': a.id,
                          'path': 'very long filename on a phone $i.pdf',
                          'size': 900,
                        },
                    ],
                    'results': <String>[],
                  },
                  peers: [a, b],
                  busy: false,
                  submit: (s) => last = s,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('全部下载'));
      expect(last, '下载这些文件');
      await tester.tap(find.text('选择文件'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pick-demo-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载选中项 (1)'));
      expect(last, '下载第2个文件');
      await tester.tap(find.text('发送到…'));
      await tester.pumpAndSettle();
      expect(find.text(a.cardName), findsNothing);
      await tester.tap(find.text(b.cardName));
      await tester.pumpAndSettle();
      expect(last, '把第2个发送到 @${b.label}');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('下载后预览第3项'));
      expect(last, '下载第3个文件');
      expect(tester.takeException(), isNull);
    });
  }
}
