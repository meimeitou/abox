import 'package:abox/assist_router.dart';
import 'package:abox/conversations.dart';
import 'package:abox/directories.dart';
import 'package:abox/lan.dart';
import 'package:abox/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('recovered journal repairs only the linked failed tool turn', () {
    final t = Topic();
    final turn = Turn('transfer', '')
      ..toolName = ToolSpec.tasks.id
      ..status = 'error'
      ..tool = 'error'
      ..error = 'offline'
      ..result = {'job': 'abc'};
    t.append(turn);
    final other = Turn('unrelated', '')..status = 'error';
    t.append(other);
    final jobs = <Entry>[
      {'kind': 'job', 'id': 'abc', 'state': '已完成'},
    ];
    expect(reconcileFileTurns([t], jobs), isTrue);
    expect(turn.status, 'complete');
    expect(turn.error, isNull);
    expect(other.status, 'error');
    expect(t.history(), isEmpty);
    expect(reconcileFileTurns([t], jobs), isFalse);
  });
  test('Aliases stay local and explicit device mentions outrank nicknames', () {
    final p = Peer({
      'id': 'a' * 64,
      'trusted': true,
      'connected': true,
      'nearby': true,
      'code': 'n',
    })..alias = '办公电脑、书房';
    final q = Peer({
      'id': 'b' * 64,
      'trusted': true,
      'connected': true,
      'nearby': true,
      'code': 'n',
    })..alias = '书房';
    expect(p.cardName, '办公电脑 · AAAA');
    expect(choosePeers('搜索书房的文件', [p, q]).ask, isTrue);
    expect(choosePeers('搜索 @${p.label} 正文包含 书房', [p, q]).options, [p]);
    expect(choosePeers('办公电脑在线吗', [p, q]).options, [p]);
  });
  test('referenced sizes and recency never mutate the list', () {
    final rows = <FileMatch>[
      {'size': 3, 'modified': 9},
      {'size': 9, 'modified': 6},
      {'size': 4, 'modified': 1},
    ];
    expect(referencedRows('最大的两个发给手机', rows), [rows[1], rows[2]]);
    expect(referencedRows('最新的一个', rows), [rows[0]]);
    expect(rows[0]['size'], 3);
    expect(classifyAsk('把最大的两个发到手机', hasList: true), AskKind.files);
    expect(classifyAsk('搜索正文包含 青禾 的文件'), AskKind.files);
    expect(classifyAsk('总结第一个文件', hasList: true), AskKind.files);
  });
  test(
    'handoff excludes credentials, tools, unfinished and out-of-window turns',
    () {
      final t = Topic();
      for (int i = 0; i < 24; i++) {
        t.append(
          Turn('q$i', '')
            ..answer = 'a$i'
            ..status = 'complete',
        );
      }
      t.append(
        Turn('file', '')
          ..tool = 'complete'
          ..answer = 'private'
          ..status = 'complete',
      );
      t.append(
        Turn('test', '')
          ..answer = 'token=test'
          ..status = 'complete',
      );
      t.append(Turn('waiting', ''));
      final pairs = conversationPairs(t);
      expect(pairs.length, 19);
      expect(pairs.first.first, 'q5');
      expect(pairs.last.last, 'a23');
      expect(
        commonPairs(pairs, [
          pairs.first,
          ['other', 'other'],
        ]),
        1,
      );
    },
  );
  test('1000 files page and batch without lost keys', () {
    final items = List<Entry>.generate(
      1000,
      (i) => {'peer': 'm', 'path': 'demo/$i.md', 'size': i, 'hash': 'a' * 64},
    );
    final item = {'rows': items, 'stamp': 'x'};
    final loaded = <Entry>[];
    for (;;) {
      final page = manifestPage(item, loaded.length);
      loaded.addAll(page['rows']);
      if (!page['more']) break;
    }
    expect(loaded, items);
    final plan = TaskPlan.parse({
      'steps': ['sort'],
      'keyword': 'demo',
      'folder': '整理',
      'prefix': 'x',
    }, question: '按类型整理 demo');
    expect(plan.target(items.first['path']), '整理/MD/demo/0.md');
    final ops = taskActions(plan, items, ['m']);
    expect(ops.length, 20);
    expect(ops.expand((v) => v['keys'] as List).toSet().length, 1000);
    expect(
      () => TaskPlan.parse(plan.wire, question: '不要按类型整理 demo'),
      throwsA(isA<String>()),
    );
    expect(
      () => TaskPlan.parse({
        ...plan.wire,
        'steps': ['sort', 'collect'],
      }),
      throwsA(isA<String>()),
    );
    expect(() => manifestPage(item, -1), throwsA(isA<String>()));
  });
  test('literal content matches and local extraction preserve key facts', () {
    expect(matchingExcerpt('project A.B', 'a.b'), contains('A.B'));
    expect(matchingExcerpt('project AxB', 'a.b'), isNull);
    expect(documentBrief('标题。介绍。第二段。第四段。金额 800 元。'), contains('800'));
    expect(textDocument('file.PDF'), isTrue);
    expect(textDocument('file.zip'), isFalse);
    final tools = ToolRegistry(() {});
    final peer = 'a' * 64;
    final key = 'scope/${"b" * 32}/content/-/$peer';
    tools.remember(key, true);
    expect(tools.permits(key), isTrue);
    expect(tools.permits(key.replaceFirst('content', 'summary')), isFalse);
    tools.forgetScope(key);
    expect(tools.permits(key), isFalse);
  });
}
