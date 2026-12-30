import 'package:abox/agent.dart';
import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:abox/tool_registry.dart';
import 'package:abox/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Model extends Fake implements AgentPort {
  int calls = 0;
  @override
  bool agent(Json action) {
    calls++;
    return false;
  }
}

Peer phone(String prefix, {bool online = true, bool trusted = true}) => Peer({
  'id': prefix.padRight(64, 'a'),
  'code': 'test',
  'session': online ? 'session-$prefix' : '',
  'connected': online,
  'trusted': trusted,
  'nearby': online,
  'path': 'lan',
  'rtt_ms': 8,
});

void main() {
  for (final width in [390.0, 1360.0]) {
    testWidgets('agent uses the mentioned device and local reports at $width', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width, 850);
      addTearDown(t.view.reset);
      final model = _Model(), b = Conversations(plain: model);
      addTearDown(b.dispose);
      final ios = phone('65dbdebe7a')
        ..info = const DeviceInfo('iPhone 18 Pro', 'iOS', '27.3.0', '0.1.0');
      final android = phone('80b4')
        ..info = const DeviceInfo('Pixel 8', 'Android', '16', '0.1.1');
      final offline = phone('9977', online: false)..alias = '旧手机';
      final peers = [ios, android, offline, phone('bbbb', trusted: false)];
      DeviceNames.update('f' * 64, peers, {});
      addTearDown(DeviceNames.clear);
      final p = Profile('demo', Profile.ompUrl, 'demo');
      await b.addModels([p], '');
      final agent = b.agents.putAgent('文件管理助手', '核对设备', p.id, tools: true);
      expect(b.switchAssistant(agent), isTrue);
      // Replay a plain-text refusal saved before device routing was fixed.
      final old = Turn('@65DBDEBE7A 设备信息', '')
        ..answer = '无法查询'
        ..status = 'complete';
      b.current.append(old);
      await t.pumpWidget(
        MaterialApp(
          home: Workspace(
            coreStatus: 'ok',
            onTheme: (_) {},
            peers: peers,
            running: true,
            busy: false,
            localId: 'f' * 64,
            clips: null,
            onSend: (_) {},
            onPair: (_) {},
            conversations: b,
            transfers: const [],
            transferTile: (_) => const SizedBox.shrink(),
            connectionSettings: const [],
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('重新生成'));
      await t.pumpAndSettle();
      expect(model.calls, 0);
      expect(b.current.messages.single.result?['listedPeers'].keys, [ios.id]);
      expect(b.current.alternatives.single, old);
      expect(find.byTooltip('上一版本'), findsOneWidget);
      await t.tap(find.byTooltip('上一版本'));
      await t.pumpAndSettle();
      expect(b.current.messages.single, old);

      Future<Turn> send(String message) async {
        await t.enterText(find.byType(TextField).last, message);
        await t.pump();
        await t.tap(find.byTooltip('发送消息').first);
        await t.pumpAndSettle();
        expect(model.calls, 0, reason: 'device queries must stay local');
        return b.current.messages.last;
      }

      final one = await send('@iPhone 18 Pro · 65DB 设备信息');
      expect(one.question, '@65DBDEBE7A 设备信息');
      expect(one.result?['listedPeers'].keys, [ios.id]);
      expect(find.textContaining('iOS 27.3.0 · ABox 0.1.0'), findsOneWidget);
      expect(find.textContaining('局域网直连'), findsWidgets);
      b.current.target = android.id;
      final current = await send('设备信息');
      expect(current.result?['listedPeers'].keys, [android.id]);
      final explicit = await send('@65DB 设备信息');
      expect(explicit.result?['listedPeers'].keys, [ios.id]);
      final all = await send('查看已经连接的设备');
      expect(
        all.result?['listedPeers'].keys,
        unorderedEquals([ios.id, android.id]),
      );
      expect(all.answer, '已连接 2 台设备');
      final paired = await send('查看已配对的设备');
      expect(
        paired.result?['listedPeers'].keys,
        unorderedEquals([ios.id, android.id, offline.id]),
      );
      final missing = await send('@ffff 设备信息');
      expect(missing.answer, '没有匹配的已配对设备');
      final disconnected = await send('@9977 设备信息');
      expect(disconnected.result?['listedPeers'][offline.id], '离线');
      b.current.target = '';
      b.tools.set(ToolSpec.devices, '', Access.deny);
      final blocked = await send('@65DB 设备信息');
      expect(blocked.answer, contains('已关闭'));
      expect(blocked.result, isNull);
      b.tools.set(ToolSpec.devices, '', Access.ask);
      b.switchAssistant(b.agents.putAgent('仅对话', '', p.id));
      final chat = await send('@65DB 设备信息');
      expect(chat.result, isNull);
      expect(chat.answer, contains('工具'));
      b.switchAssistant(agent);
      b.current.autoTools = false;
      expect((await send('查看已经连接的设备')).answer, contains('工具'));
      b.current.autoTools = true;
      b.profiles.clear();
      b.save();
      await t.pumpAndSettle();
      expect((await send('查看已经连接的设备')).answer, '已连接 2 台设备');
      expect(b.current.history(), [
        [old.question, old.answer],
      ]);
      expect(t.takeException(), isNull);
    });
  }
}
