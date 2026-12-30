import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:abox/model_services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  testWidgets(
    'create saves a service when listing fails, then manual model addition and removal retain it',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 830);
      addTearDown(t.view.reset);
      final b = Conversations();
      addTearDown(b.dispose);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: ProviderManager(b))));
      Future<void> tap(Finder item) async {
        await t.ensureVisible(item.first);
        await t.tap(item.first);
        await t.pumpAndSettle();
      }

      await tap(find.text('新增供应商'));
      await t.enterText(find.byKey(const ValueKey('供应商名称')), 'Test');
      await t.enterText(find.byKey(const ValueKey('服务地址')), Profile.ompUrl);
      await t.pumpAndSettle();
      expect(find.textContaining('本机回环服务'), findsNothing);
      expect(find.byKey(const ValueKey('API Key')), findsNothing);
      await tap(find.text('保存并拉取模型'));
      expect(b.emptyServices.length, 1);
      expect(b.profiles, isEmpty);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.textContaining('无法拉取模型'), findsOneWidget);
      await tap(
        find.descendant(of: find.byType(Dialog), matching: find.text('手动添加')),
      );
      expect(find.text('手动添加模型'), findsOneWidget);
      expect(find.byType(Dialog), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('manual-id')), 'demo');
      await t.pump();
      await tap(find.text('添加'));
      expect(find.byType(Dialog), findsNothing);
      expect(b.emptyServices, isEmpty);
      expect(b.profiles.single.model, 'demo');
      await tap(find.byTooltip('移除模型'));
      await tap(find.text('确认移除'));
      expect(b.emptyServices.length, 1);
      expect(find.byTooltip('删除供应商'), findsOneWidget);
    },
  );
  test('empty service survives restart, never reuses a key for another host, and deletes the shared credential once', () async {
    final root = await Directory.systemTemp.createTemp('abox-ui10-');
    addTearDown(() => root.delete(recursive: true));
    Future<Conversations> open() async {
      final c = Conversations(
        file: File('${root.path}/conversations.sqlite3'),
        factory: databaseFactoryFfi,
      );
      await c.load();
      expect(c.warning, isNull);
      return c;
    }

    var book = await open();
    final first = ModelService(
      'Demo',
      'https://models.example.org/v1',
      ModelApi.responses,
    );
    await book.saveService(first, 'ui10-demo-key');
    book.dispose();
    book = await open();
    final p = book.emptyServices.values.single;
    expect(book.profiles, isEmpty);
    expect(p.providerApi, ModelApi.responses);
    expect(await book.token(p), 'ui10-demo-key');
    final moved = ModelService(
      'New',
      'https://other.example.org',
      ModelApi.responses,
      id: p.providerId,
    );
    await expectLater(
      book.saveService(moved, '', previous: p),
      throwsStateError,
    );
    expect(book.currentService(p), true);
    final models = [
      for (final id in ['a', 'b'])
        Profile(
          id,
          p.url,
          id,
          providerLabel: p.service,
          providerId: p.providerId,
          providerApi: p.providerApi,
        ),
    ];
    await book.addModels(models, '');
    final agent = book.agents.putAgent('Demo', 'test', models.first.id);
    book.current.messages.add(
      Turn('test', '')
        ..answer = 'done'
        ..status = 'done',
    );
    await book.save();
    expect(book.emptyServices, isEmpty);
    await book.deleteProvider(models.first);
    expect(await book.token(p), isNull);
    book.dispose();
    book = await open();
    expect(book.profiles, isEmpty);
    expect(book.emptyServices, isEmpty);
    expect(book.agents.agents, contains(agent));
    expect(book.find(book.agents.body(agent)!['model']), isNull);
    expect(book.topics.expand((t) => t.messages).single.question, 'test');
    book.dispose();
  });
  testWidgets(
    'editing and removing a service stays inline and shows every affected assistant',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1300, 900);
      addTearDown(t.view.reset);
      final b = Conversations();
      addTearDown(b.dispose);
      final p = Profile(
        'model',
        'https://demo.example.org',
        'id',
        providerLabel: 'Demo',
      );
      b.profiles.add(p);
      b.agents.putAgent('测试助手', 'sample', p.id);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: ProviderManager(b))));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('API Key')), 'demo');
      await t.enterText(
        find.byKey(const ValueKey('服务地址')),
        'https://other.example.org',
      );
      await t.pumpAndSettle();
      expect(
        t
            .widget<TextField>(find.byKey(const ValueKey('API Key')))
            .controller!
            .text,
        isEmpty,
      );
      await t.tap(find.text('保存更改'));
      await t.pumpAndSettle();
      expect(find.text('请重新填写 API Key'), findsOneWidget);
      expect(b.profiles.single.url, p.url);
      await t.tap(find.byTooltip('删除供应商'));
      await t.pumpAndSettle();
      expect(find.text('测试助手'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(b.profiles.single, p);
    },
  );
}
