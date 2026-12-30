import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:abox/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'phone switchers preserve draft and defaults, disable offline targets and wrap long names',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 760);
      addTearDown(tester.view.reset);
      final book = Conversations();
      addTearDown(book.dispose);
      final one = Profile('Qwen3 VL 30B', 'https://first.invalid/v1', 'one');
      final two = Profile(
        '模型名称很长也需要完整显示 Qwen3 235B A22B',
        'https://second.invalid/v1',
        'two',
      );
      book.profiles.addAll([one, two]);
      book.defaultId = one.id;
      final agent = book.agents.putAgent('随身助手', 'prompt', one.id);
      book.agents.defaultAgent = agent;
      final topic = book.current..profileId = one.id;
      Peer peer(String id, String name, bool online) => Peer({
        'id': id * 64,
        'code': 'b' * 24,
        'nearby': online,
        'trusted': true,
        'connected': online,
        'path': 'lan',
      })..alias = name;
      final a = peer('a', '工作用的手机和随身便携式终端', true);
      final b = peer('b', '离线平板', false);
      await tester.pumpWidget(
        MaterialApp(
          home: Workspace(
            coreStatus: 'ok',
            onTheme: (_) {},
            running: true,
            busy: false,
            localId: 'c' * 64,
            clips: null,
            onSend: (_) {},
            onPair: (_) {},
            transfers: const [],
            transferTile: (_) => const SizedBox.shrink(),
            connectionSettings: const [],
            peers: [a, b],
            conversations: book,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f.last);
        await tester.tap(f.last);
        await tester.pumpAndSettle();
      }

      await tester.enterText(find.byType(TextField).last, '测试草稿');
      await tester.pumpAndSettle();
      await tap(find.byTooltip('选择目标设备'));
      expect(find.text(b.name), findsNothing);
      await tap(find.text('离线设备 · 1'));
      await tap(find.text(b.name));
      expect(topic.target, isEmpty);
      expect(find.text('选择设备'), findsOneWidget);
      await tap(find.text(a.name));
      expect(topic.target, a.id);
      await tap(find.byTooltip('切换当前模型'));
      await tap(find.text(two.label));
      expect(book.selected, same(two));
      expect(
        tester.getRect(find.text(a.name).last).bottom,
        lessThan(tester.getRect(find.text(two.label)).top),
      );
      for (final label in [a.name, two.label]) {
        expect(tester.widget<Text>(find.text(label).last).maxLines, isNull);
      }
      await tap(find.byTooltip('添加内容'));
      for (final label in ['图片', '文件', '文件夹', '剪贴板', '引用设备', '对话选项']) {
        expect(find.text(label), findsOneWidget);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(find.textContaining('通用对话'));
      await tap(find.text('随身助手'));
      expect(topic.route?['id'], agent);
      expect(find.text('测试草稿'), findsOneWidget);
      await tap(find.byTooltip('选择目标设备'));
      await tap(find.text('切换到通用对话'));
      await tap(find.text(a.name));
      expect(topic.route, isNull);
      expect(topic.target, a.id);
      expect(find.text('测试草稿'), findsOneWidget);
      await tap(find.byTooltip('导航'));
      await tap(find.byTooltip('设置'));
      await tap(find.text('模型服务'));
      await tap(find.text(one.service));
      await tap(find.text(one.service).first);
      expect(find.text('选择模型服务商'), findsOneWidget);
      await tap(find.text(two.service));
      expect(find.byKey(const ValueKey('供应商名称')), findsOneWidget);
      expect(find.text(two.service), findsWidgets);
      expect(book.defaultId, one.id);
      expect(book.agents.defaultAgent, agent);
      expect(tester.takeException(), isNull);
    },
  );
}
