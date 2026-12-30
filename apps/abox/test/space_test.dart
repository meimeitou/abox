import 'dart:io';
import 'dart:convert';

import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:abox/space_index.dart';
import 'package:abox/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  test('information, stars and classifications survive restart', () async {
    final dir = await Directory.systemTemp.createTemp('abox-p11-');
    addTearDown(() => dir.delete(recursive: true));
    Future<Conversations> open() async {
      final b = Conversations(
        file: File('${dir.path}/conversations.sqlite3'),
        factory: databaseFactoryFfi,
      );
      await b.load();
      expect(b.warning, isNull);
      return b;
    }

    final first = await open();
    first.info.add('Hello 世界');
    first.info.favorite(first.info.items.first);
    first.tools.set(ToolSpec.space, 'device', Access.deny);
    await first.save();
    first.dispose();
    final second = await open();
    final item = second.info.items.single;
    expect(item.star, isTrue);
    expect(item.category, '');
    second.info.classify({item.id}, '项目');
    second.info.add('Hello 世界');
    await second.save();
    second.dispose();
    final third = await open();
    expect(third.info.items.single.matches('项目 hello', '收藏'), true);
    expect(third.info.categories, ['项目']);
    expect(third.tools.access(ToolSpec.space, 'device'), Access.deny);
    third.dispose();
  });
  test('remote projection protects unstarred and blocked clipboard history and sensitive text', () {
    final info = Information(() async {});
    info.add('P11 secret', clip: true);
    info.add('P11 public', clip: true, peer: 'private-peer');
    info.favorite(info.items.first);
    info.add('P11 验证码');
    info.add('https://example.org/P11');
    final page = spacePage(info, {'query': 'p11', 'root': 'all'}, clips: true);
    expect(validSpacePage(page), true);
    expect(page['rows'].length, 2);
    expect(jsonEncode(page), isNot(contains('private-peer')));
    expect(jsonEncode(page), isNot(contains('secret')));
    expect(
      spacePage(info, {'query': '', 'root': 'clips'}, clips: false)['rows'],
      isEmpty,
    );
    expect(validSpaceTerm('', '全部'), false);
    expect(validSpaceTerm('token=foo', '全部'), false);
    expect(validSpaceTerm('x' * 257, '文本'), false);
    expect(info.items.where((i) => i.matches('p11', '剪贴板')).length, 2);
  });
  test('paged search has bounded pages, independent of activity', () {
    final info = Information(() async {});
    for (int i = 0; i < 38; i++) {
      info.add('Plan $i');
    }
    final q = {'root': 'notes', 'query': 'PLAN'};
    final page = spacePage(info, q, clips: false);
    expect(page['more'], true);
    expect(page['rows'].length, 30);
    final next = spacePage(info, {...q, 'offset': 30}, clips: false);
    expect(next['rows'].length, 8);
    expect(next['more'], false);
    expect(validSpacePage({'rows': [], 'more': true}), false);
  });
  test('only the selected incoming receipt can be retrieved and deletion revokes it', () {
    final info = Information(() async {});
    Transfer sample(bool incoming) => Transfer({
      'id': (incoming ? 'a' : 'b') * 64,
      'name': 'plan.txt',
      'peer': 'origin',
      'incoming': incoming,
      'size': 8,
      'done': 8,
      'status': 'complete',
    });
    info.transfers([sample(true), sample(false)]);
    final page = spacePage(info, {'query': '', 'root': 'files'}, clips: true);
    expect(validSpacePage(page), true);
    expect(page['rows'].length, 1);
    final req = {
      'action': 'space_file',
      'root': 'a' * 64,
      'path': ['plan.txt'],
      'query': '8',
    };
    expect(canRetrieve(info, req), true);
    expect(canRetrieve(info, {...req, 'root': 'b' * 64}), false);
    expect(canRetrieve(info, {...req, 'query': '7'}), false);
    expect(canRetrieve(info, {...req, 'action': 'space_tree'}), false);
    expect(
      canRetrieve(info, {
        ...req,
        'path': ['../plan.txt'],
      }),
      false,
    );
    page['rows'][0]['body'] = '../other';
    expect(validSpacePage(page), false);
    info.remove({'a' * 64});
    expect(canRetrieve(info, req), false);
  });
  test(
    'search and download use distinct grants that cannot move to a new session',
    () {
      final tools = ToolRegistry(() {})..sync({'a': '1'});
      expect(tools.grantSession(ToolSpec.space, 'a', '1'), true);
      expect(tools.authorized(ToolSpec.retrieve, 'a', '1'), false);
      expect(tools.authorized(ToolSpec.clipboard, 'a', '1'), false);
      tools.sync({'a': '2'});
      expect(tools.authorized(ToolSpec.space, 'a', '2'), false);
      tools.set(ToolSpec.retrieve, 'a', Access.deny);
      tools.grantAll('a', '2', true);
      expect(tools.authorized(ToolSpec.retrieve, 'a', '2'), false);
    },
  );
}
