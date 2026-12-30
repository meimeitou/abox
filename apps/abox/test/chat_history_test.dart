import 'package:abox/chat.dart';
import 'package:abox/workspace.dart';
import 'package:abox/conversations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'open a long thread at its newest reply and keep manual scroll during streaming',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(380, 800);
      addTearDown(tester.view.reset);
      final topic = Topic();
      for (int i = 0; i < 500; i++) {
        topic.append(
          Turn('Question $i', '')
            ..answer = 'Answer **$i**'
            ..status = 'complete',
        );
      }
      Future<void> show() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Chat(
                topic: topic,
                device: 'Auto',
                model: null,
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
        await tester.pump();
      }

      await show();
      final list = find.byWidgetPredicate(
        (w) => w is ListView && w.scrollDirection == Axis.vertical,
      );
      final scroll = tester.widget<ListView>(list).controller!;
      expect(scroll.offset, 0);
      expect(find.text('Question 499'), findsOneWidget);
      expect(find.text('Question 0'), findsNothing);
      expect(find.byType(AnswerMarkdown).evaluate().length, lessThan(12));
      expect(
        tester.getTopLeft(find.text('Question 498')).dy,
        lessThan(tester.getTopLeft(find.text('Question 499')).dy),
      );
      await tester.drag(list, const Offset(0, 460));
      await tester.pumpAndSettle();
      final before = scroll.offset;
      expect(before, greaterThan(42));
      topic.messages.last
        ..status = 'streaming'
        ..answer += ' x';
      await show();
      expect(scroll.offset, closeTo(before, 1));
      topic.messages.last.status = 'complete';
      topic.append(
        Turn('next', '')
          ..status = 'complete'
          ..answer = 'new',
      );
      await show();
      expect(scroll.offset, 0);
      expect(find.text('next'), findsOneWidget);
    },
  );

  testWidgets(
    'switching tabs keeps history, excludes hidden input and reloads drafts',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 800);
      addTearDown(tester.view.reset);
      final book = Conversations();
      addTearDown(book.dispose);
      final topic = book.current;
      for (int i = 0; i < 50; i++) {
        topic.append(
          Turn('Question $i', '')
            ..answer = 'Answer $i'
            ..status = 'complete',
        );
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Workspace(
            coreStatus: 'ok',
            onTheme: (_) {},
            peers: const [],
            running: true,
            busy: false,
            localId: 'e' * 64,
            clips: null,
            onSend: (_) {},
            onPair: (_) {},
            conversations: book,
            transfers: const [],
            transferTile: (_) => const SizedBox.shrink(),
            connectionSettings: const [],
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f.first);
        await tester.tap(f.first);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('助手'));
      final chat = find.byType(Chat);
      final list = find.descendant(
        of: chat,
        matching: find.byWidgetPredicate(
          (w) => w is ListView && w.scrollDirection == Axis.vertical,
        ),
      );
      final scroll = tester.widget<ListView>(list).controller!;
      await tester.drag(list, const Offset(0, 480));
      await tester.pumpAndSettle();
      final position = scroll.offset;
      expect(position, greaterThan(42));
      await tap(find.byTooltip('任务'));
      expect(chat, findsNothing);
      expect(find.byTooltip('发送消息'), findsNothing);
      await tap(find.byTooltip('设备'));
      await tap(find.byTooltip('助手'));
      expect(tester.widget<ListView>(list).controller, same(scroll));
      expect(scroll.offset, closeTo(position, 1));
      topic.draft = 'different draft';
      await tap(find.byTooltip('任务'));
      expect(find.byType(Chat, skipOffstage: false), findsNothing);
      await tap(find.byTooltip('助手'));
      expect(find.text('different draft'), findsOneWidget);
    },
  );
}
