import 'dart:async';

import 'package:abox/app_notice.dart';
import 'package:abox/conversations.dart';
import 'package:abox/model_catalog.dart';
import 'package:abox/model_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Endpoint extends ModelEndpoint {
  _Endpoint(this.load) : super(Profile.ompUrl, 'abox-loopback', ModelApi.chat);
  final Future<List<String>> Function() load;
  bool closed = false;
  @override
  Future<List<String>> list() => load();
  @override
  void cancel() => closed = true;
}

void main() {
  Future<BuildContext> host(
    WidgetTester t,
    Size size, {
    TargetPlatform platform = TargetPlatform.android,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: const Scaffold(body: SizedBox()),
      ),
    );
    return t.element(find.byType(Scaffold));
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'mobile feedback clears the status bar, replaces earlier text and keeps undo: $platform',
      (t) async {
        final ctx = await host(t, const Size(390, 850), platform: platform);
        t.view.padding = const FakeViewPadding(top: 50);
        t.view.viewInsets = const FakeViewPadding(bottom: 330);
        await t.pumpAndSettle();
        showAppNotice(ctx, '复制成功');
        await t.pump();
        final rect = t.getRect(find.byKey(const ValueKey('top-notice')));
        expect(rect.top, greaterThanOrEqualTo(50));
        expect(rect.bottom, lessThan(150));
        expect(find.byType(SnackBar), findsNothing);
        var taps = 0;
        showAppNotice(
          ctx,
          '同步成功',
          action: SnackBarAction(
            label: '撤销',
            onPressed: () {
              taps++;
            },
          ),
        );
        await t.pump();
        expect(find.text('复制成功'), findsNothing);
        expect(find.text('同步成功'), findsOneWidget);
        await t.tap(find.text('撤销'));
        await t.pump();
        expect(taps, 1);
        expect(find.byKey(const ValueKey('top-notice')), findsNothing);
      },
    );
  }

  testWidgets('desktop keeps the native Scaffold feedback position', (t) async {
    final ctx = await host(
      t,
      const Size(1080, 720),
      platform: TargetPlatform.macOS,
    );
    showAppNotice(ctx, '同步成功');
    await t.pumpAndSettle();
    expect(find.byType(SnackBar), findsOneWidget);
    expect(t.getTopLeft(find.text('同步成功')).dy, greaterThan(500));
  });

  for (final size in [const Size(350, 720), const Size(1250, 820)]) {
    testWidgets(
      'model catalog filters, retains multi-selection and excludes existing IDs at $size',
      (t) async {
        final ctx = await host(t, size);
        final api = _Endpoint(
          () async => [
            'existing',
            'chat-v1',
            'chat-v2',
            'vision',
            ...List.generate(1200, (i) => 'extra-$i'),
          ],
        );
        final result = showModelPicker(
          ctx,
          endpoint: api,
          existing: {'existing'},
        );
        await t.pumpAndSettle();
        expect(find.byType(Dialog), findsOneWidget);
        expect(find.textContaining('默认上下文窗口'), findsNothing);
        expect(find.text('已添加'), findsOneWidget);
        expect(
          t
              .widget<CheckboxListTile>(
                find.byKey(const ValueKey('catalog-existing')),
              )
              .onChanged,
          isNull,
        );
        await t.tap(find.text('vision'));
        await t.pumpAndSettle();
        final input = find.byKey(const ValueKey('catalog-search'));
        await t.enterText(input, 'CHAT');
        await t.pumpAndSettle();
        await t.tap(find.text('全选可添加项'));
        await t.pumpAndSettle();
        await t.enterText(input, 'no-match');
        await t.pumpAndSettle();
        expect(find.text('没有找到匹配的模型'), findsOneWidget);
        await t.tap(find.text('添加所选模型 (3)'));
        await t.pumpAndSettle();
        expect(await result, unorderedEquals(['chat-v1', 'chat-v2', 'vision']));
        expect(api.closed, isTrue);
      },
    );
  }

  testWidgets(
    'keyboard can resize a live catalog without losing selection or search',
    (t) async {
      final ctx = await host(t, const Size(760, 350));
      final result = showModelPicker(
        ctx,
        existing: {},
        endpoint: _Endpoint(() async => ['a', 'b']),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('a'));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('catalog-search')), 'b');
      t.view.viewInsets = const FakeViewPadding(bottom: 220);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(
        t
            .widget<TextField>(find.byKey(const ValueKey('catalog-search')))
            .controller!
            .text,
        'b',
      );
      await t.tap(find.text('添加所选模型 (1)'));
      await t.pumpAndSettle();
      expect(await result, ['a']);
    },
  );

  testWidgets(
    'manual entry validates inside the dialog and supports keyboard submission',
    (t) async {
      final ctx = await host(t, const Size(350, 660));
      final result = showModelPicker(ctx, existing: {'a'});
      await t.pumpAndSettle();
      final input = find.byKey(const ValueKey('manual-id'));
      expect(find.textContaining('默认上下文窗口'), findsNothing);
      for (final id in ['two words', 'a']) {
        await t.enterText(input, id);
        await t.pump();
        await t.tap(find.text('添加'));
        await t.pumpAndSettle();
        expect(find.text(id == 'a' ? '已添加该模型' : '请输入有效的模型 ID'), findsOneWidget);
        expect(find.byType(Dialog), findsOneWidget);
      }
      await t.enterText(input, 'draft');
      await t.pump();
      t.view.viewInsets = const FakeViewPadding(bottom: 412);
      await t.pumpAndSettle();
      expect(find.text('draft'), findsOneWidget);
      await t.enterText(input, '  team/model-01  ');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(await result, ['team/model-01']);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('cancel aborts an in-flight list without a late dialog or save', (
    t,
  ) async {
    final ctx = await host(t, const Size(320, 640));
    final gate = Completer<List<String>>();
    final api = _Endpoint(() => gate.future);
    final result = showModelPicker(ctx, endpoint: api, existing: {});
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('正在拉取模型列表…'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(await result, isNull);
    expect(api.closed, isTrue);
    gate.complete(['ignored']);
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('retry an empty response without leaving settings', (t) async {
    final ctx = await host(t, const Size(365, 740));
    var n = 0;
    final api = _Endpoint(() async => ++n == 1 ? [] : ['model-b']);
    final result = showModelPicker(ctx, endpoint: api, existing: {});
    await t.pumpAndSettle();
    expect(find.text('供应商没有返回可添加的模型。'), findsOneWidget);
    await t.tap(find.text('重试'));
    await t.pumpAndSettle();
    expect(find.text('model-b'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(await result, isNull);
  });
}
