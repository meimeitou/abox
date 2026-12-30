import 'provider_helper.dart';

import 'package:abox/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final (size, keyboard) in [
    (const Size(915, 412), 222.0),
    (const Size(740, 360), 195.0),
  ]) {
    testWidgets('can send with landscape keyboard at $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.view.padding = const FakeViewPadding(top: 28);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const AboxApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('助手'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新对话'));
      await tester.pumpAndSettle();

      await addTestModel(tester);
      final input = find.byType(TextField).last;
      final send = find.byTooltip('发送消息');
      void checkInput(String draft) {
        final editable = tester.widget<EditableText>(
          find.byType(EditableText).last,
        );
        expect(editable.focusNode.hasFocus, isTrue);
        expect(editable.controller.text, draft);
        expect(send.hitTestable(), findsOneWidget);
        expect(
          tester.getBottomRight(send).dy,
          lessThanOrEqualTo(size.height - keyboard),
        );
      }

      await tester.enterText(input, '草稿');
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pumpAndSettle();
      checkInput('草稿');

      const message = '第一行\n第二行\n第三行\n第四行';
      await tester.enterText(input, message);
      await tester.pumpAndSettle();
      checkInput(message);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.text(message), findsOneWidget);
      expect(find.textContaining('启动 Rig'), findsOneWidget);
    });
  }
}
