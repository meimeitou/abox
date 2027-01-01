import 'package:abox/core.dart';
import 'package:flutter/widgets.dart';
import 'package:abox/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('shows actual core status without claiming a VPN connection', (
    tester,
  ) async {
    // The active core can keep a connection indicator animating.
    Future<void> advance() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await tester.pumpWidget(const AboxApp());
    await tester.tap(find.byTooltip("导航"));
    await advance();
    await tester.tap(find.byTooltip("设置"));
    await advance();
    await tester.tap(find.text("通用"));
    await advance();
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -480));
    await advance();
    expect(
      find.text(
        libraryPath.isEmpty
            ? '未连接 · 未指定 ABOX_LIB'
            : '已加载 · ABI v$expectedAbiVersion',
      ),
      findsOneWidget,
    );
    expect(find.text('尚未接入 · 未修改系统网络'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    // Drain the final background-grant report after disposing the live core.
    await tester.pump(const Duration(seconds: 6));
  });
}
