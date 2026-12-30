import 'package:abox/conversations.dart';
import 'package:abox/directories.dart';
import 'package:abox/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('compound hints do not widen the keyword or change search prompts', () {
    const q = '请下载并按类型整理 P20 文件';
    expect(FileIntent.planningPrompt(q), contains('organize'));
    for (final s in ['搜索 P20', '接收 P20，不要按类型整理']) {
      expect(FileIntent.planningPrompt(s), s);
    }
    expect(
      () => FileIntent.parse(
        const FileIntent(FileAction.collect, 'organize').wire,
        question: q,
      ),
      throwsA(isA<String>()),
    );
  });
  test('resolve filing preference without upgrading read-only operations', () {
    FileAction plan(FileAction op, String text) =>
        FileIntent.parse(FileIntent(op, 'P20').wire, question: text).action;
    const q = '请下载并按类型整理文件名包含 P20 的文件。';
    expect(plan(FileAction.collect, q), FileAction.organize);
    expect(plan(FileAction.search, q), FileAction.search);
    expect(plan(FileAction.organize, '接收 P20，不要按类型整理'), FileAction.collect);
  });
  test(
    'disconnect discards single approval even if the session ID is reused',
    () {
      final t = ToolRegistry(() {})..sync({'p': 's'});
      final r = t.fileRevision('p');
      t.sync({});
      t.sync({'p': 's'});
      expect(t.fileRevision('p'), isNot(r));
    },
  );
  test('plans are closed and keywords must be literal prompt text', () {
    for (final a in FileAction.values) {
      final plan = FileIntent(a, '资料');
      expect(FileIntent.parse(plan.wire, question: '检查资料').action, a);
    }
    for (final q in [
      {'action': 'delete', 'keyword': ''},
      {'action': 'collect', 'keyword': '../'},
      {'action': 'organize', 'keyword': '其他'},
      {'action': 'collect', 'keyword': '', 'peer': 'p'},
      {'action': 'search', 'keyword': '*'},
      {'action': 'search', 'keyword': 42},
    ]) {
      expect(
        () => FileIntent.parse(q, question: '检查资料'),
        throwsA(isA<String>()),
      );
    }
  });
  const peer = 'p', epoch = 's';
  const w = ToolSpec.workspace;
  late ToolRegistry tools;
  setUp(() {
    tools = ToolRegistry(() {})..sync({peer: epoch});
  });
  FilePermit permit(FileAction a, {bool once = false}) => FilePermit(
    peer,
    epoch,
    a,
    {'name': 'x', 'size': 6},
    tools.fileRevision(peer),
    once,
  );
  final hash = {
    'action': 'workspace_hash',
    'query': '6',
    'path': ['x'],
  };
  final pull = {...hash, 'action': 'workspace_pull'};
  test('one operation cannot be upgraded to a download or rebound', () {
    final p = permit(FileAction.duplicates, once: true);
    expect(p.permits(tools, peer, epoch, hash), true);
    expect(p.permits(tools, peer, epoch, pull), false);
    expect(p.permits(tools, 'other', epoch, hash), false);
    expect(p.permits(tools, peer, 'new', hash), false);
    expect(
      p.permits(tools, peer, epoch, {
        ...hash,
        'path': ['x', 'x'],
      }),
      false,
    );
    expect(p.permits(tools, peer, epoch, {...hash, 'query': '7'}), false);
    expect(
      permit(FileAction.search, once: true).permits(tools, peer, epoch, hash),
      false,
    );
    tools.set(w, peer, Access.deny);
    tools.set(w, peer, Access.ask);
    expect(p.permits(tools, peer, epoch, hash), false);
  });
  test('all tools grant is scoped to live connection and revocable', () {
    tools.grantAll(peer, epoch, true);
    expect(tools.authorized(w, peer, epoch), true);
    final p = permit(FileAction.organize);
    expect(p.permits(tools, peer, epoch, pull), true);
    tools.grantAll(peer, epoch, false);
    expect(p.permits(tools, peer, epoch, pull), false);
    tools.grantAll(peer, epoch, true);
    expect(p.permits(tools, peer, epoch, pull), false);
    tools.sync({peer: 'second'});
    expect(tools.authorized(w, peer, 'second'), false);
    expect(tools.grantSession(w, peer, epoch), false);
  });
  test('blocking any file capability overrides bulk grant', () {
    for (final spec in [ToolSpec.files, ToolSpec.folders, w]) {
      tools.set(spec, '', Access.deny);
      tools.grantAll(peer, epoch, true);
      expect(tools.fileToolsEnabled(peer), false);
      expect(
        permit(FileAction.collect).permits(tools, peer, epoch, pull),
        false,
      );
      tools.set(spec, '', Access.ask);
    }
  });
}
