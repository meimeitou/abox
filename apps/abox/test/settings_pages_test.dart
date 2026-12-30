import 'package:abox/conversations.dart';
import 'package:abox/directories.dart';
import 'package:abox/task_pages.dart';
import 'package:abox/lan.dart';
import 'package:abox/settings_layout.dart';
import 'package:abox/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Directory implements DirectoryService {
  @override
  final book = Conversations();
  @override
  bool closed = false;
  @override
  List<Peer> get online => [];
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  for (final width in [320, 960, 1380]) {
    testWidgets('saved skills, versions and an offline workflow at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), 840);
      addTearDown(tester.view.reset);
      final service = _Directory(), engine = FileTasks(service);
      addTearDown(engine.dispose);
      addTearDown(service.book.dispose);
      final auto = engine.automation;
      final spec = FlowSpec.parse('每天 22:00 备份文件名包含 Demo 的文件');
      auto.settings['skills'] = [
        for (final version in [2, 1])
          AssistantSkill('增量备份', spec, version).wire,
      ];
      auto.flows['job'] = {
        'id': 'job',
        'peer': 'a' * 64,
        'enabled': true,
        'rootName': 'Demo',
        'expires': auto.now + 60000,
        'spec': spec.wire,
      };
      Future<void> show(int tab, String id) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SettingsScope(
                wide: width >= 900,
                selection: id,
                pick: (_) {},
                child: AutomationPage(
                  engine,
                  tab,
                  '',
                  key: ValueKey(tab),
                  embedded: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(5, 'skill:增量备份');
      expect(find.text('执行步骤'), findsOneWidget);
      await tester.tap(find.text('版本历史'));
      await tester.pumpAndSettle();
      expect(find.text('增量备份 · v1'), findsOneWidget);
      expect(find.text('增量备份 · v2'), findsOneWidget);
      if (width >= 900) {
        await tester.tap(find.text('新建技能'));
        await tester.pumpAndSettle();
        expect(find.text('技能名称'), findsOneWidget);
        expect(find.text('申请独立授权'), findsNothing);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
      }
      await show(0, 'job');
      expect(find.textContaining('等待设备上线'), findsOneWidget);
      expect(find.text('目录授权与管理'), findsOneWidget);
      expect(find.text('运行一次'), findsOneWidget);
      await show(0, '');
      expect(find.text('我的工作流 · 1'), findsOneWidget);
      await tester.tap(find.text('新建工作流'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('从模板开始'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    });
  }

  for (final width in [320, 1440]) {
    testWidgets(
      'automation and messages dismiss back to their caller at $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width.toDouble(), 620);
        addTearDown(tester.view.reset);
        final service = _Directory(), engine = FileTasks(service);
        addTearDown(engine.dispose);
        addTearDown(service.book.dispose);
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Text('原界面'))),
        );
        for (final tab in [0, 4]) {
          final closed = openAutomation(
            tester.element(find.text('原界面')),
            engine,
            tab: tab,
          );
          await tester.pumpAndSettle();
          expect(find.byType(Dialog), findsOneWidget);
          expect(find.text('原界面'), findsOneWidget);
          expect(find.text(tab == 4 ? '消息中心' : '自动化与协作'), findsOneWidget);
          if (tab == 4) {
            expect(find.text('今日简报'), findsOneWidget);
            expect(find.text('会话同步'), findsNothing);
          }
          if (width > 900) {
            await tester.tap(find.byType(CloseButton));
          } else {
            await tester.binding.handlePopRoute();
          }
          await tester.pumpAndSettle();
          await closed;
          expect(find.byType(Dialog), findsNothing);
        }
      },
    );
  }

  testWidgets(
    'phone dialogs and system back preserve the settings stack and draft',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final book = Conversations();
      addTearDown(book.dispose);
      final profile = Profile('Example', 'https://example.invalid/v1', 'demo');
      book.profiles.add(profile);
      book.defaultId = profile.id;
      final agent = book.agents.putAgent('测试助手', 'prompt', profile.id);
      book.agents.defaultAgent = agent;
      final topic = book.current..draft = '本地草稿';
      await tester.pumpWidget(
        MaterialApp(
          home: Workspace(
            coreStatus: 'ok',
            onTheme: (_) {},
            peers: const [],
            running: true,
            busy: false,
            localId: 'b' * 64,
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
      Future<void> tap(Finder f) async {
        await tester.tap(f.first);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('导航'));
      await tap(find.byTooltip('设置'));
      expect(find.text('返回应用'), findsNothing);
      await tap(find.text('智能体'));
      await tap(find.text('测试助手'));
      expect(find.text('跨设备协作'), findsNothing);
      expect(find.text('角色指令'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('新建智能体'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(find.text('模型服务'));
      await tap(find.text('example.invalid'));
      expect(find.text('256K'), findsOneWidget);
      expect(find.byKey(const ValueKey('供应商名称')), findsOneWidget);
      expect(find.byKey(const ValueKey('API Key')), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('返回应用'), findsNothing);
      expect(find.text('模型版本与已删除配置'), findsNothing);
      await tester.ensureVisible(find.text('256K'));
      await tap(find.text('256K'));
      await tester.pumpAndSettle();
      await tap(find.text('512K').last);
      expect(book.find(profile.id)!.window, 524288);
      expect(book.current, same(topic));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(find.text('智能体'));
      await tap(find.text('新建智能体'));
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('返回应用'), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('agentName')), '未保存的助手');
      tester.view.viewInsets = const FakeViewPadding(bottom: 610);
      await tester.pumpAndSettle();
      expect(find.text('未保存的助手'), findsOneWidget);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.text('未保存的助手'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('测试助手'), findsOneWidget);
      expect(book.agents.agents, hasLength(1));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('通用'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('设置'), findsNothing);
      expect(find.byTooltip('导航'), findsOneWidget);
      expect(book.current, same(topic));
      expect(topic.draft, '本地草稿');
      expect(book.agents.defaultAgent, agent);
    },
  );
}
