import 'provider_helper.dart';

import 'package:abox/lan.dart';
import 'package:abox/conversations.dart';
import 'package:abox/tool_registry.dart';
import 'package:abox/tool_center.dart';
import 'package:abox/workspace.dart';
import 'package:abox/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('approval center hides only the enabled peer settings', (
    tester,
  ) async {
    final book = Conversations();
    addTearDown(book.dispose);
    final p = Peer({
      'id': 'a' * 64,
      'code': 'b' * 24,
      'session': 'online',
      'trusted': true,
      'nearby': true,
      'connected': true,
    });
    book.tools.sync({p.id: p.session});
    await tester.pumpWidget(MaterialApp(home: ToolCenter(book, () => [p])));
    expect(find.text('设备权限'), findsNothing);
    expect(find.text('审批记录'), findsOneWidget);
    expect(find.text('全部允许'), findsNothing);
    expect(book.tools.allGranted(p.id, p.session), isTrue);
  });

  for (final width in [320, 1280]) {
    testWidgets(
      'device details isolate history, policies and offline actions at $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width.toDouble(), 720);
        addTearDown(tester.view.reset);
        final book = Conversations();
        addTearDown(book.dispose);
        Peer make(String key, bool connected) =>
            Peer({
                'id': key * 64,
                'code': 'c' * 24,
                'session': connected ? 'session-$key' : '',
                'trusted': true,
                'nearby': connected,
                'connected': connected,
              })
              ..info = connected
                  ? const DeviceInfo(
                      'Very long mobile device model for narrow screens',
                      'Android',
                      '16',
                      '0.1.0',
                    )
                  : null;
        final a = make('a', true), b = make('b', false);
        book.info.items.addAll([
          SharedItem('a', 'one', '文本', a.id, 100, clip: true),
          SharedItem('b', 'two', '文本', b.id, 200, clip: true),
        ]);
        book.tools.sync({a.id: a.session});
        book.tools.set(ToolSpec.notes, a.id, Access.deny);
        Peer? deleted;
        Peer? sent;
        await tester.pumpWidget(
          MaterialApp(
            home: Workspace(
              coreStatus: 'ok',
              onTheme: (_) {},
              peers: [a, b],
              running: true,
              busy: false,
              localId: 'e' * 64,
              clips: null,
              onSend: (x) => sent = x,
              onPair: (p) => deleted = p,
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

        await tap(find.byTooltip('设备'));
        await tap(find.byKey(ValueKey('home-${a.id}')));
        await tap(find.byKey(const ValueKey('detail-sync')));
        await tap(find.text('最近剪贴板'));
        expect(find.text('one'), findsOneWidget);
        expect(find.text('two'), findsNothing);
        await tap(find.byKey(const ValueKey('detail-permissions')));
        expect(book.tools.allGranted(a.id, a.session), isTrue);
        expect(
          find.byKey(ValueKey('policy-${a.id}-remote_files')),
          findsNothing,
        );
        await tap(find.text('全部允许'));
        expect(book.tools.allGranted(a.id, a.session), isFalse);
        expect(
          find.byKey(ValueKey('policy-${a.id}-remote_files')),
          findsOneWidget,
        );
        await tap(find.text('全部允许'));
        expect(book.tools.allGranted(a.id, a.session), isTrue);
        expect(
          find.byKey(ValueKey('policy-${a.id}-remote_files')),
          findsNothing,
        );
        expect(find.text('剪贴板同步'), findsNothing);
        expect(book.tools.access(ToolSpec.notes, a.id), Access.deny);
        expect(book.tools.access(ToolSpec.folders, a.id), Access.session);
        expect(book.tools.access(ToolSpec.folders, b.id), Access.ask);
        await tap(find.text('全部允许'));
        expect(
          find.byKey(ValueKey('policy-${a.id}-remote_files')),
          findsOneWidget,
        );
        expect(book.tools.access(ToolSpec.folders, a.id), Access.ask);
        if (width == 320) {
          await tap(find.byTooltip('返回'));
          await tap(find.byKey(ValueKey('home-${b.id}')));
        } else {
          await tap(find.byKey(ValueKey('home-${b.id}')));
        }
        await tap(find.byKey(const ValueKey('detail-info')));
        expect(find.text('最近传输'), findsOneWidget);
        await tap(find.text('发送文件').last);
        expect(sent, same(b));
        await tap(find.byKey(const ValueKey('detail-sync')));
        await tap(find.text('最近剪贴板'));
        expect(find.text('two'), findsOneWidget);
        expect(find.text('one'), findsNothing);
        await tap(find.byKey(const ValueKey('detail-permissions')));
        expect(
          tester
              .widget<SwitchListTile>(find.byKey(ValueKey('grant-${b.label}')))
              .onChanged,
          isNull,
        );
        await tap(find.byKey(const ValueKey('detail-info')));
        await tap(find.byKey(ValueKey('delete-${b.id}')));
        expect(deleted, same(b));
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final width in [320, 390, 1280]) {
    testWidgets('approval and device navigation at $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), 844);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const AboxApp());
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f.first);
        await tester.tap(f.first);
        await tester.pumpAndSettle();
      }

      expect(find.text('今天想做点什么？'), findsOneWidget);
      await tap(find.byTooltip('助手'));
      await tap(find.byTooltip('选择目标设备'));
      await tap(find.text('仅对话'));
      expect(find.text('仅对话'), findsOneWidget);
      await addTestModel(tester);
      await tap(find.byTooltip('设备'));
      expect(find.text('跨网连接'), findsWidgets);
      await tap(find.byTooltip('活动'));
      expect(find.textContaining('共享内容、传输'), findsOneWidget);
    });
  }

  testWidgets(
    'trusted peers route actions by id and invitations reveal transfers',
    (tester) async {
      final peer = Peer({
        'id': 'a' * 64,
        'code': '1' * 24,
        'trusted': true,
        'connected': true,
        'nearby': true,
      });
      final file = Transfer({
        'id': 't',
        'peer': peer.id,
        'name': 'report.txt',
        'size': 10,
        'done': 0,
        'incoming': true,
        'status': 'waiting',
      });
      Peer? sent, picker;
      await tester.pumpWidget(
        MaterialApp(
          home: Workspace(
            onPickFiles: (p) => picker = p,
            coreStatus: 'ok',
            onTheme: (_) {},
            peers: [peer],
            running: true,
            busy: false,
            localId: 'b' * 64,
            clips: null,
            onSend: (p) => sent = p,
            onPair: (_) {},
            transfers: [file],
            transferTile: (t) => Text(t.name),
            connectionSettings: const [],
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('发送文件'));
      await tester.tap(find.text('发送文件'));
      await tester.pumpAndSettle();
      expect(picker, same(peer));
      expect(sent, isNull);
      await tester.tap(find.byTooltip('设备'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('quick-${peer.id}')));
      expect(sent, same(peer));
      sent = null;
      await tester.tap(find.byKey(ValueKey('home-${peer.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发送文件').last);
      expect(sent, same(peer));
      await tester.tap(find.byKey(const ValueKey('detail-info')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('让助手操作'));
      await tester.tap(find.text('让助手操作'));
      await tester.pumpAndSettle();
      expect(find.text(peer.cardName), findsOneWidget);
      await tester.tap(find.text('有文件等待接收'));
      await tester.pumpAndSettle();
      expect(find.text('report.txt'), findsOneWidget);
    },
  );
}
