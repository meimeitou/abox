import 'provider_helper.dart';

import 'package:abox/conversations.dart';
import 'package:abox/directories.dart';
import 'package:abox/file_manager.dart';
import 'package:abox/lan.dart';
import 'package:abox/main.dart';
import 'package:abox/result_card.dart';
import 'package:abox/workspace.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Files implements DirectoryService {
  @override
  final book = Conversations();
  @override
  late final tasks = FileTasks(this);
  final peer = Peer({
    'id': 'a' * 64,
    'trusted': true,
    'connected': true,
    'nearby': true,
    'session': 's',
    'code': 'b' * 24,
  });
  @override
  List<Peer> get online => [peer];
  @override
  Future<Entry> request(
    Peer p,
    Entry q, {
    void Function(void Function())? onCancel,
  }) async {
    expect(p.id, peer.id);
    if (q['action'] == 'preview') return {'text': 'Sample text'};
    return {
      'rows': <Entry>[
        for (final n in [3, 1, 2])
          {
            'name': 'sample$n.txt',
            'size': n * 100,
            'dir': false,
            'path': ['sample$n.txt'],
          },
      ],
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('preview identifies the read action by its source row', () {
    final rows = [
      for (final n in [1, 2])
        <String, dynamic>{'peer': 'p', 'path': 'doc$n.png', 'hash': 'h$n'},
    ];
    final f = ResultFile(
      {
        'rows': rows,
        'actions': [
          {'op': 'read', 'row': rows[1]},
        ],
        'images': {'0': 'second'},
      },
      0,
      {},
    );
    expect(f.picture, isNull);
    expect(f.at(1).picture, 'second');
  });
  test(
    'desktop previews reuse an unchanged image and invalidate replaced bytes',
    () {
      final job = <String, dynamic>{
        'rows': [<String, dynamic>{}, <String, dynamic>{}],
        'images': <String, String>{'0': 'AQID', '1': 'BAUG'},
      };
      final result = ResultFile(job, 0, {});
      final image = result.previewImage;
      expect(image, isNotNull);
      expect(result.at(0).previewImage, same(image));
      expect(result.at(1).previewImage, isNot(same(image)));
      job['images']['0'] = 'BwgJ';
      expect(result.previewImage!.bytes, [7, 8, 9]);
      job['images']['0'] = '?';
      expect(result.previewImage, isNull);
      job['images'].clear();
      expect(result.previewImage, isNull);
    },
  );
  testWidgets(
    'desktop shows inline files, switches previews and keeps narrow previews modal',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);
      final service = _Files();
      final book = service.book;
      addTearDown(book.dispose);
      book.execution.identify('f' * 64);
      book.current.append(
        Turn('查找文件', '')
          ..status = 'complete'
          ..tool = 'complete'
          ..toolName = 'file_tasks'
          ..result = {'job': 'sample'},
      );
      service.tasks.jobs.add({
        'id': 'sample',
        'state': '已完成',
        'plan': TaskPlan(['search'], 'sample', '整理', '归档-').wire,
        'actions': [],
        'results': [],
        'rows': [
          for (final i in [0, 1])
            <String, dynamic>{
              'peer': service.peer.id,
              'path': 'docs/sample$i.txt',
              'size': 512,
              'hash': 'b' * 64,
            },
        ],
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Workspace(
            onTheme: (_) {},
            coreStatus: 'ok',
            peers: service.online,
            running: true,
            busy: false,
            localId: book.execution.self,
            clips: null,
            onSend: (_) {},
            onPair: (_) {},
            transfers: const [],
            transferTile: (_) => const SizedBox.shrink(),
            connectionSettings: const [],
            directories: service,
            conversations: book,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> click(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      expect(find.byTooltip('展开辅助栏'), findsOneWidget);
      await click(find.byKey(const ValueKey('execution-device')));
      expect(find.text('对话执行设备'), findsOneWidget);
      // A menu anchored to the header must track its control when the window
      // changes size, including the compact desktop header breakpoint.
      double menuTop() => tester.getTopLeft(find.text('对话执行设备')).dy;
      double buttonBottom() => tester
          .getBottomLeft(find.byKey(const ValueKey('execution-device')))
          .dy;
      final gap = menuTop() - buttonBottom();
      tester.view.physicalSize = const Size(1264, 681);
      await tester.pumpAndSettle();
      expect(menuTop() - buttonBottom(), closeTo(gap, 1));
      await tester.tapAt(const Offset(15, 100));
      tester.view.physicalSize = const Size(1440, 900);
      await tester.pumpAndSettle();
      final result = find.byKey(const ValueKey('pick-sample-0'));
      await click(result);
      expect(find.text('文件预览'), findsOneWidget);
      expect(find.byType(Draggable<ResultFile>), findsWidgets);
      await click(find.byKey(const ValueKey('preview-thumb-1')));
      expect(find.text('sample1.txt'), findsNWidgets(2));
      await click(find.byTooltip('关闭预览'));
      expect(find.text('文件预览'), findsNothing);
      tester.view.physicalSize = const Size(960, 640);
      await tester.pumpAndSettle();
      await click(result);
      expect(find.text('文件预览'), findsOneWidget);
      await click(find.byTooltip('关闭预览'));
      expect(find.text('文件预览'), findsNothing);
      book.current.agentName = '跨设备项目资料整理和文件管理助手' * 4;
      await book.save();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  test('direct file manifests reject traversal, unknown sizes and oversized batches', () {
    Entry item(String name, [int size = 123]) => {
      'path': ['folder', name],
      'size': size,
    };
    expect(validFolderBatch([item('ok.txt')]), isTrue);
    for (final bad in ['..', 'a/b', 'a\\b', '', '.hidden']) {
      expect(validFolderBatch([item(bad)]), isFalse);
    }
    expect(validFolderBatch([item('bad', -1)]), isFalse);
    expect(validFolderBatch(List.filled(101, item('a'))), isFalse);
  });
  testWidgets(
    'desktop conversation menu follows the hovered row without opening it',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      final book = Conversations();
      addTearDown(book.dispose);
      final active = book.current;
      final other = Topic(title: '整理资料');
      book.topics.add(other);
      await tester.pumpWidget(
        MaterialApp(
          home: Workspace(
            coreStatus: 'ok',
            onTheme: (_) {},
            peers: const [],
            running: true,
            busy: false,
            localId: 'f' * 64,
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
      await tester.pumpAndSettle();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer();
      final more = find.byTooltip('话题选项');
      expect(more, findsNothing);
      for (final t in [active, other]) {
        final row = find.byKey(ValueKey('topic-${t.id}'));
        await mouse.moveTo(tester.getCenter(row));
        await tester.pumpAndSettle();
        expect(more, findsOneWidget);
        expect(find.descendant(of: row, matching: more), findsOneWidget);
      }
      final anchor = tester.getRect(more);
      await mouse.moveTo(anchor.center);
      await mouse.down(anchor.center);
      await mouse.up();
      await tester.pumpAndSettle();
      final pin = find.text('置顶话题');
      final rename = tester.getRect(find.text('重命名'));
      expect(rename.top, inInclusiveRange(anchor.bottom, anchor.bottom + 36));
      expect(rename.left - anchor.left, inInclusiveRange(0, 70));
      await mouse.moveTo(tester.getCenter(pin));
      await tester.pumpAndSettle();
      expect(more, findsOneWidget);
      await tester.tap(pin);
      await tester.pumpAndSettle();
      expect(book.current, same(active));
      expect(other.pinned, isTrue);
      expect(active.pinned, isFalse);
      expect(pin, findsNothing);
      await mouse.moveTo(const Offset(600, 120));
      await tester.pumpAndSettle();
      expect(more, findsNothing);
      // A row near the bottom should flip the same menu above its anchor.
      final end = Topic(title: '最后一条');
      book.topics.addAll([
        for (var i = 0; i < 6; i++) Topic(title: '会话 $i'),
        end,
      ]);
      await book.save();
      await tester.pumpAndSettle();
      final lastRow = find.byKey(ValueKey('topic-${end.id}'));
      await tester.ensureVisible(lastRow);
      await tester.pumpAndSettle();
      final lastCenter = tester.getCenter(lastRow);
      await mouse.moveTo(lastCenter);
      await tester.pumpAndSettle();
      final bottomAnchor = tester.getRect(more);
      await tester.tapAt(lastCenter, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(find.text('删除对话')).dy,
        inInclusiveRange(bottomAnchor.top - 36, bottomAnchor.top),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(book.current, same(active));
      expect(pin, findsNothing);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'desktop target selection, alias, menu and local status stay linked',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1120, 740);
      addTearDown(tester.view.reset);
      final book = Conversations();
      addTearDown(book.dispose);
      final files = _Files();
      addTearDown(files.book.dispose);
      final p = files.peer..alias = '工作手机';
      Future<void> tap(Finder f) async {
        await tester.tap(f.first);
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Workspace(
            coreStatus: 'ok',
            onTheme: (_) {},
            peers: [p],
            running: true,
            busy: false,
            localId: 'f' * 64,
            clips: null,
            onSend: (_) {},
            onPair: (_) {},
            onRename: (p, n) {
              p.alias = n;
              book.save();
            },
            conversations: book,
            transfers: const [],
            transferTile: (_) => const SizedBox.shrink(),
            connectionSettings: const [],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无文件传输'), findsNothing);
      expect(find.text('搜索话题'), findsNothing);
      final tile = find.byKey(ValueKey('target-${p.id}'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer();
      await mouse.moveTo(
        tester.getCenter(
          find.descendant(of: tile, matching: find.text(p.name)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byTooltip(p.cardName), findsNothing);
      expect(find.text(p.cardName), findsNothing);
      for (final action in ['发送', '文件', '剪贴板']) {
        expect(find.text(action).hitTestable(), findsOneWidget);
      }
      await mouse.removePointer();
      await tester.pumpAndSettle();
      await tap(tile);
      expect(book.current.target, p.id);
      expect(find.text('工作手机'), findsAtLeastNWidgets(2));
      await tap(find.byTooltip('修改设备备注'));
      await tester.enterText(find.byType(TextFormField).last, '随身手机');
      await tap(find.text('保存'));
      expect(find.text('随身手机'), findsAtLeastNWidgets(2));
      await tap(find.byTooltip('选择目标设备'));
      expect(
        tester.getRect(find.text('管理设备').last).bottom,
        lessThan(tester.getRect(find.byTooltip('选择目标设备')).top),
      );
      expect(find.text('更多选项'), findsNothing);
      await tap(find.text('自动选择'));
      expect(book.current.target, isEmpty);
      await tester.enterText(find.byType(TextField).last, '现在哪些设备在线？');
      await tester.pump();
      await tap(find.byTooltip('发送消息'));
      expect(find.text('随身手机 · AAAA'), findsWidgets);
      p.alias = '很长很长的随身设备名称用于窗口宽度变化时验证';
      book.save();
      await tester.pumpAndSettle();
      expect(find.text(p.cardName), findsWidgets);
      await tap(find.byTooltip('选择目标设备'));
      await tap(find.text(p.name).last);
      expect(book.current.target, p.id);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('desktop permissions close back to the task workbench', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const AboxApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('任务'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('权限审批中心'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byTooltip('任务'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(CloseButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.byTooltip('权限审批中心'), findsOneWidget);
  });

  testWidgets('desktop chat actions stay against their own right edge', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 860);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const AboxApp());
    await tester.pumpAndSettle();
    await addTestModel(tester);
    expect(find.byTooltip('切换当前模型'), findsOneWidget);
    void checkRightEdge(String label) {
      final button = find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == label,
      );
      final row = find.ancestor(of: button, matching: find.byType(Row)).first;
      expect(
        tester.getRect(button).right,
        closeTo(tester.getRect(row).right, 1),
        reason: label,
      );
    }

    for (final (label, toggle) in [
      ('收起辅助栏', '收起辅助栏'),
      ('展开辅助栏', '导航'),
      ('展开辅助栏', '展开辅助栏'),
      ('收起辅助栏', '导航'),
    ]) {
      checkRightEdge(label);
      checkRightEdge('发送消息');
      await tester.tap(find.byTooltip(toggle));
      await tester.pumpAndSettle();
    }
    tester.view.physicalSize = const Size(960, 610);
    await tester.pumpAndSettle();
    checkRightEdge('发送消息');
  });

  testWidgets('desktop folds, resizes and restores the inspector', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const AboxApp());
    await tester.pumpAndSettle();
    expect(find.text('最近接收'), findsOneWidget);
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.text('模型服务'), findsOneWidget);
    expect(find.text('新建智能体'), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    final exit = tester.getRect(find.text('返回应用'));
    expect(exit.right, lessThan(220));
    expect(exit.bottom, lessThan(tester.getTopLeft(find.text('通用')).dy));
    await tester.tap(find.text('模型服务'));
    await tester.pumpAndSettle();
    expect(find.text('本机 OMP'), findsNothing);
    await tester.tap(find.text('新增供应商'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.byKey(const ValueKey('供应商名称')), findsOneWidget);
    expect(find.text('设备与权限'), findsNothing);
    await tester.tap(find.text('工具与审批'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('返回应用'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('收起辅助栏'));
    await tester.pumpAndSettle();
    expect(find.text('最近接收'), findsNothing);
    await tester.tap(find.byTooltip('展开辅助栏'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(960, 610);
    await tester.pumpAndSettle();
    expect(find.text('最近接收'), findsNothing);
    expect(find.byTooltip('发送消息').hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    expect(find.text('最近接收'), findsOneWidget);
  });
  for (final desktop in [true, false]) {
    testWidgets('file selection, preview and toggle desktop=$desktop', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = desktop
          ? const Size(1280, 720)
          : const Size(320, 720);
      addTearDown(tester.view.reset);
      final service = _Files();
      addTearDown(service.book.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FileManager(
              service,
              () {},
              workbench: desktop,
              embedded: desktop,
              initialPeer: service.peer,
              initialRoot: const {'name': '资料', 'id': 'root'},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (desktop) {
        expect(
          tester.getTopLeft(find.text('sample1.txt')).dy,
          lessThan(tester.getTopLeft(find.text('sample3.txt')).dy),
        );
        await tester.tap(find.text('sample1.txt'));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.tap(find.text('sample3.txt'));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        expect(find.text('下载所选（3）'), findsOneWidget);
        await tester.tap(find.text('预览文件'));
        await tester.pumpAndSettle();
        expect(find.text('Sample text'), findsOneWidget);
        await tester.tap(find.text('取消选择'));
        await tester.pumpAndSettle();
        for (final n in [1, 2]) {
          await tester.tap(find.byKey(ValueKey('select-sample$n.txt')));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byTooltip('预览').last);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('sample3.txt'), findsNWidgets(2));
        await tester.tap(find.text('关闭预览'));
        await tester.pumpAndSettle();
        expect(find.text('下载所选（2）'), findsOneWidget);
        expect(find.text('sample1.txt'), findsNWidgets(2));
        expect(find.text('sample2.txt'), findsNWidgets(2));
        expect(find.text('sample3.txt'), findsOneWidget);
        await tester.tap(find.text('取消选择'));
      } else {
        await tester.longPress(find.text('sample1.txt'));
        await tester.pumpAndSettle();
        expect(find.text('下载所选（1）'), findsOneWidget);
        await tester.tap(find.text('sample1.txt'));
        await tester.pump(const Duration(milliseconds: 400));
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('下载所选'), findsNothing);
      await tester.tap(find.byTooltip('网格视图'));
      await tester.pumpAndSettle();
      expect(find.byType(GridView), findsOneWidget);
      await tester.tap(find.byType(Checkbox).first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('下载所选（1）'), findsOneWidget);
      await tester.tap(find.byTooltip('列表视图'));
      await tester.pumpAndSettle();
      expect(find.text('下载所选（1）'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
