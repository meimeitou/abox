import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:abox/space_index.dart';
import 'package:abox/workspace.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('term matching includes mutable labels, origin and favorite, while keeping local photos private', () {
    final info = Information(() async {});
    info.add('Mixed Case 设计', peer: 'p');
    final i = info.items.first;
    final term = ItemQuery('mixed   资料', '收藏');
    expect(info.search(term), isEmpty);
    info.classify({i.id}, '资料');
    info.favorite(i);
    expect(info.search(term, device: 'local'), isEmpty);
    expect(info.search(term, device: 'p'), [i]);
    info.classify({i.id}, '');
    expect(info.search(term), isEmpty);
    info.items.add(
      SharedItem(
        'image-01',
        'photo.png',
        '图片',
        '',
        1,
        file: Transfer({
          'id': 'image-01',
          'peer': '',
          'name': 'photo.png',
          'size': 42,
          'done': 42,
          'status': 'complete',
          'incoming': true,
        }),
      ),
    );
    expect(info.search(ItemQuery('PHOTO', '文件')).single.localImage, isTrue);
    expect(
      spacePage(info, {
        'root': 'images',
        'query': 'photo',
      }, clips: true)['rows'],
      isEmpty,
    );
  });
  test(
    'ten thousand items include last entry and broad, empty and multiple terms',
    () {
      final info = Information(() async {});
      for (var n = 0; n < 10000; n++) {
        info.items.add(
          SharedItem('id$n', 'P16 数据 $n', '文本', '', n, category: '标签${n % 10}'),
        );
      }
      expect(info.search(ItemQuery('9999', '全部')).single.id, 'id9999');
      expect(info.search(ItemQuery('数据 标签3', '文本')), hasLength(1000));
      expect(info.search(ItemQuery('p16', '全部')), hasLength(10000));
      expect(info.search(ItemQuery('不存在', '全部')), isEmpty);
    },
  );
  for (final size in [
    const Size(320, 720),
    const Size(740, 340),
    const Size(1280, 760),
  ]) {
    testWidgets('quick record, favorites and global shortcut $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final book = Conversations();
      addTearDown(book.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Workspace(
            coreStatus: 'ok',
            onTheme: (_) {},
            peers: const [],
            running: false,
            busy: false,
            localId: '',
            onSend: (_) {},
            onPair: (_) {},
            conversations: book,
            transfers: const [],
            transferTile: (_) => const SizedBox.shrink(),
            connectionSettings: const [],
            clips: null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f.first);
        await tester.pumpAndSettle();
        await tester.tap(f.first);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('设备'));
      await tap(find.text('快速记录'));
      await tester.enterText(find.byType(TextFormField), 'ABox notes');
      await tap(find.text('保存信息'));
      expect(book.info.items.single.body, 'ABox notes');
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expect(find.text('全局搜索'), findsOneWidget);
      final field = find.byKey(const ValueKey('信息搜索'));
      final conversation = book.current;
      conversation.title = '查找旅行资料';
      conversation.append(
        Turn('请查找登山照片', '')
          ..answer = '山顶的松树'
          ..status = 'complete',
      );
      await tester.enterText(field, '松树');
      await tester.pumpAndSettle();
      expect(find.textContaining('对话 · '), findsOneWidget);
      await tester.enterText(field, 'notes abox');
      await tester.pumpAndSettle();
      expect(find.text('本机 · 1'), findsOneWidget);
      await tap(find.byTooltip('收藏'));
      expect(book.info.items.single.star, isTrue);
      await tester.enterText(field, 'nothing');
      await tester.pumpAndSettle();
      expect(find.text('本机 · 0'), findsOneWidget);
      await tap(find.byTooltip('返回'));
      await tap(find.text('收藏'));
      expect(find.text('本机 · 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
