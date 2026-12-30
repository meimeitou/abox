import 'package:abox/conversations.dart';
import 'package:abox/mobile_picker.dart';
import 'package:abox/model_services.dart';
import 'package:abox/provider_preset.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Finder field(String label) => find.byKey(ValueKey(label));
  TextField input(WidgetTester t, String label) =>
      t.widget<TextField>(field(label));
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<Conversations> show(WidgetTester t, double width) async {
    final book = Conversations();
    addTearDown(book.dispose);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 720);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: width > 900 ? ThemeData.dark() : ThemeData.light(),
        home: Scaffold(body: ProviderManager(book)),
      ),
    );
    await tap(t, find.text('新增供应商'));
    return book;
  }

  test('branding is based on the official HTTPS host, not a substring', () {
    expect(
      ProviderPreset.identify('https://API.DEEPSEEK.COM/v1'),
      ProviderPreset.deepseek,
    );
    for (final value in [
      'https://api.deepseek.com.example.org/v1',
      'https://example.org/api.openai.com',
      'https://example.org@api.openai.com',
      'http://api.openai.com',
      'http://127.0.0.1:8888/v1',
      '',
    ]) {
      expect(ProviderPreset.identify(value), isNull);
    }
  });

  for (final (i, preset) in ProviderPreset.values.indexed) {
    testWidgets(
      '${preset.label} only needs a key and uses the right protocol',
      (t) async {
        final b = await show(t, [320.0, 390.0, 430.0, 1024.0, 1440.0][i]);
        expect(input(t, '供应商名称').controller!.text, 'DeepSeek');
        if (preset != ProviderPreset.deepseek) {
          await tap(t, find.widgetWithText(OutlinedButton, preset.label));
        }
        expect(input(t, '供应商名称').controller!.text, preset.label);
        expect(input(t, '服务地址').controller!.text, preset.url);
        expect(find.text('推荐模型 · ${preset.model}'), findsOneWidget);
        expect(find.textContaining('SQLite'), findsNothing);
        expect(input(t, 'API Key').obscureText, isTrue);
        expect(
          t
              .widget<FilledButton>(find.widgetWithText(FilledButton, '快速添加'))
              .onPressed,
          isNull,
        );
        await t.enterText(field('API Key'), '  fixture-only  ');
        await t.pump();
        if (i == 0) {
          await t.testTextInput.receiveAction(TextInputAction.done);
          await t.pumpAndSettle();
        } else {
          await tap(t, find.text('快速添加'));
        }
        final model = b.profiles.single;
        expect(model.service, preset.label);
        expect(model.model, preset.model);
        expect(model.url, preset.url);
        expect(model.api, preset.api);
        expect(model.window, 262144);
        expect(await b.token(model), 'fixture-only');
        expect(b.selected, model);
        expect(b.emptyServices, isEmpty);
        expect(b.agents.agents, isEmpty);
        expect(find.byType(Dialog), findsNothing);
        expect(input(t, 'API Key').controller!.text, isEmpty);
        expect(find.textContaining('SQLite'), findsNothing);
        expect(find.byType(ProviderIcon), findsWidgets);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'switching providers clears and hides secrets, custom never adds a suggested model',
    (t) async {
      final b = await show(t, 390);
      await t.enterText(field('API Key'), 'fixture-initial');
      await tap(t, find.byTooltip('显示输入的密钥'));
      await tap(t, find.widgetWithText(OutlinedButton, 'OpenAI'));
      expect(input(t, 'API Key').obscureText, isTrue);
      expect(input(t, 'API Key').controller!.text, isEmpty);
      expect(find.text('Responses'), findsOneWidget);
      await tap(t, find.text('Responses'));
      expect(find.text('OpenAI Responses'), findsOneWidget);
      await tap(t, find.text('OpenAI Responses'));
      await t.enterText(field('API Key'), 'a b');
      await t.pump();
      await tap(t, find.text('快速添加'));
      expect(find.text('API Key 格式错误'), findsOneWidget);
      expect(b.profiles, isEmpty);
      await tap(t, find.widgetWithText(OutlinedButton, '自定义'));
      for (final label in ['API Key', '供应商名称', '服务地址']) {
        expect(input(t, label).controller!.text, isEmpty);
      }
      expect(find.text('快速添加'), findsNothing);
      await tap(t, find.widgetWithText(OutlinedButton, 'Kimi'));
      await t.enterText(field('API Key'), 'fixture-kimi');
      await t.enterText(field('服务地址'), 'https://example.org/v1');
      await t.pumpAndSettle();
      expect(input(t, 'API Key').controller!.text, isEmpty);
      expect(find.text('快速添加'), findsNothing);
      expect(find.text('手动添加'), findsOneWidget);
      expect(b.profiles, isEmpty);
    },
  );

  testWidgets(
    'renamed providers keep their icons in model and provider lists',
    (t) async {
      final profiles = [
        Profile(
          'test',
          ProviderPreset.deepseek.url,
          'demo',
          providerLabel: '我的账号',
        ),
        Profile(
          'test2',
          'https://proxy.invalid/v1',
          'demo2',
          providerLabel: 'DeepSeek',
        ),
      ];
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => pickModel(ctx, profiles, null),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tap(t, find.text('打开'));
      expect(find.byType(ProviderIcon), findsNWidgets(2));
      await tap(t, find.text('全部服务商'));
      for (final p in profiles) {
        final tile = find.widgetWithText(ListTile, p.service);
        expect(
          find.descendant(
            of: tile,
            matching: p == profiles.first
                ? find.byType(Image)
                : find.byIcon(Icons.tune_rounded),
          ),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets('all light and dark brand assets ship with the application', (
    t,
  ) async {
    for (final brightness in Brightness.values) {
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Row(
            children: [
              for (final p in ProviderPreset.values) ProviderIcon(p.url),
            ],
          ),
        ),
      );
      await t.pumpAndSettle();
      final images = t.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(ProviderPreset.values.length));
      for (final img in images) {
        final asset = (img.image as ResizeImage).imageProvider as AssetImage;
        expect(
          (await rootBundle.load(asset.assetName)).lengthInBytes,
          greaterThan(0),
        );
      }
    }
  });
}
