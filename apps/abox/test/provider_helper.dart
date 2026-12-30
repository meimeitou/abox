import 'package:abox/conversations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<void> addTestModel(WidgetTester t) async {
  Future<void> tap(String label) async {
    final item = find.text(label).first;
    await t.ensureVisible(item);
    await t.tap(item);
    await t.pumpAndSettle();
  }

  await tap('配置模型');
  await tap('新增供应商');
  await t.enterText(find.byKey(const ValueKey('供应商名称')), '本机服务');
  await t.enterText(find.byKey(const ValueKey('服务地址')), Profile.ompUrl);
  await t.pumpAndSettle();
  await tap('手动添加');
  await t.enterText(find.byKey(const ValueKey('manual-id')), Profile.ompModel);
  await t.pump();
  await tap('添加');
  if (find.text('返回应用').evaluate().isNotEmpty) {
    await tap('返回应用');
  } else {
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
  }
}
