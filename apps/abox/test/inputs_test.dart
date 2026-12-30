import 'package:abox/chat.dart';
import 'package:abox/conversations.dart';
import 'package:abox/input_fields.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('narrow composer reserves space for device and send action', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    const name = '工作手机 · F95E';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Chat(
            topic: Topic()..target = 'f95e',
            book: Conversations(),
            device: name,
            model: Profile(
              'Qwen3 VL 30B',
              'https://example.invalid/v1',
              'demo',
            ),
            chooseDevice: () {},
            chooseModel: () {},
            submit: (_) {},
            cancel: () {},
            blocked: false,
            replay: (_, _) {},
            version: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(find.text(name)).width, greaterThanOrEqualTo(48));
    expect(find.byTooltip('切换当前模型').hitTestable(), findsOneWidget);
    expect(find.text('Qwen3 VL 30B'), findsOneWidget);
    final surface = tester.getRect(
      find.byKey(const ValueKey('message-surface')),
    );
    final send = tester.getRect(find.byTooltip('发送消息'));
    expect(surface.right - send.right, inInclusiveRange(0, 16));
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop draft respects shift, IME composition and enter', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1050, 720);
    addTearDown(tester.view.reset);
    final sent = <String>[];
    final topic = Topic();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Chat(
            topic: topic,
            device: '自动选择',
            model: Profile('Example', 'https://example.invalid/v1', 'demo'),
            chooseDevice: () {},
            chooseModel: () {},
            submit: sent.add,
            cancel: () {},
            blocked: false,
            replay: (_, _) {},
            version: (_, _) {},
          ),
        ),
      ),
    );
    final field = find.byType(TextField).last;
    final send = find.widgetWithIcon(IconButton, Icons.arrow_upward_rounded);
    final controller = tester.widget<TextField>(field).controller!;
    await tester.enterText(field, '   ');
    await tester.pump();
    expect(tester.widget<IconButton>(send).onPressed, isNull);
    await tester.enterText(field, '第一行');
    await tester.pump();
    expect(tester.widget<IconButton>(send).onPressed, isNotNull);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(controller.text, '第一行\n');
    expect(topic.draft, controller.text);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '第一行\nni',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 4, end: 6),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(sent, isEmpty);
    await tester.enterText(field, '第一行\n你好');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(sent, ['第一行\n你好']);
    expect(controller.text, isEmpty);
    expect(tester.widget<IconButton>(send).onPressed, isNull);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
  });
  testWidgets(
    'clear updates search and preserves the filter and editing focus',
    (tester) async {
      final changes = <String>[];
      final node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SearchInput(
              hint: '搜索',
              onChanged: changes.add,
              focusNode: node,
              trailing: const Icon(Icons.tune),
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), '设备');
      await tester.pump();
      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pumpAndSettle();
      expect(changes, ['设备', '']);
      expect(find.byTooltip('清空搜索'), findsNothing);
      expect(find.byIcon(Icons.tune), findsOneWidget);
      expect(node.hasFocus, isTrue);
    },
  );
  testWidgets('file search submits explicitly and resets on clear', (
    tester,
  ) async {
    final submitted = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchInput(hint: '搜索文件', onSubmitted: submitted.add),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'abc');
    await tester.pump();
    expect(submitted, isEmpty);
    await tester.tap(find.byTooltip('搜索文件'));
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle();
    expect(submitted, ['abc', '']);
  });
}
