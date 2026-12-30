import 'package:abox/agent_runtime.dart';
import 'package:abox/tool_registry.dart';
import 'package:abox/directories.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final registry = ToolRegistry(() {});
  AgentPlan parse(
    List<String> steps, {
    String q = '在手机找周报',
    String keyword = '周报',
    int limit = 0,
    bool remote = false,
    Map<String, dynamic> extra = const {},
  }) => AgentPlan.validate(
    {'steps': steps, 'keyword': keyword, 'limit': limit, ...extra},
    q,
    AgentPlan.offered(registry, remote: remote),
    remote: remote,
  );
  AgentRoute route(String q, {bool can = true, bool hasList = false}) =>
      routeAgent(
        q,
        workflow: false,
        hasList: hasList,
        canPlan: can,
        scoped: false,
      );

  test('planning is opt-in for compound device tasks and disabled for private payloads', () {
    expect(route('先看看 @abcd 的状态，再按大小列出周报文件'), AgentRoute.plan);
    expect(route('@abcd 设备信息'), AgentRoute.devices);
    expect(route('怎么查看手机的空间'), AgentRoute.chat);
    expect(route('把「周报」复制到安卓剪贴板'), AgentRoute.clipboard);
    expect(route('先看 @abcd 的情况，然后列出文件', can: false), isNot(AgentRoute.plan));
    expect(route('不要给手机发文件'), isNot(AgentRoute.plan));
    expect(route('把第一份发给iPhone', hasList: true), AgentRoute.files);
    expect(route('普通对话'), AgentRoute.chat);
    expect(
      AgentPlan.prompt(
        '@abcd 搜索周报',
        AgentPlan.offered(registry, remote: false),
      ),
      isNot(contains('@abcd')),
    );
    expect(
      () => AgentPlan.prompt('手机 API_KEY=private', []),
      throwsA(isA<String>()),
    );
  });
  test(
    'planner repairs only an invalid draft once before any execution',
    () async {
      final tools = AgentPlan.offered(registry, remote: false);
      const q = '检索 P34Sample 文件，去重后挑出最大的两份';
      var calls = 0;
      var revoked = false;
      Future<AgentPlan> request(
        List<String> names, {
        bool fail = false,
        bool cancel = false,
      }) => AgentPlan.request(
        q,
        tools,
        remote: false,
        guard: () {
          if (revoked) throw '已撤权';
        },
        ask: (prompt) async {
          calls++;
          if (fail) throw '网络错误';
          if (cancel) revoked = true;
          return {
            'steps': calls == 1 ? names : ['search', 'unique', 'largest'],
            'keyword': 'P34Sample',
            'limit': 2,
          };
        },
      );
      expect((await request(['search', 'largest', 'unique'])).steps, [
        AgentTool.search,
        AgentTool.unique,
        AgentTool.largest,
      ]);
      expect(calls, 2);
      for (final ops in <List<String>>[
        [],
        ['shell'],
        ['trash'],
      ]) {
        calls = 0;
        await expectLater(request(ops), throwsA(isA<String>()));
        expect(calls, 1);
      }
      calls = 0;
      await expectLater(request(['search'], fail: true), throwsA('网络错误'));
      expect(calls, 1);
      calls = 0;
      await expectLater(request(['search'], cancel: true), throwsA('已撤权'));
      expect(calls, 1);
      calls = 0;
      await expectLater(
        AgentPlan.request(
          q,
          tools,
          remote: false,
          guard: () {},
          ask: (p) async {
            calls++;
            throw const FormatException();
          },
        ),
        throwsFormatException,
      );
      expect(calls, 2);
    },
  );

  test('proposal never selects paths, peers or an unsupported effect', () {
    for (final ops in <List<String>>[
      [],
      ['shell'],
      ['trash'],
      ['search', 'move'],
      ['clipboard'],
      ['workflow'],
      ['search', 'forward'],
      ['search', 'collect', 'search'],
      ['search', 'organize'],
      ['search', 'largest', 'oldest'],
      ['search', 'roots'],
      ['search', 'unique', 'duplicates'],
      ['largest'],
      ['search', 'collect', 'info'],
    ]) {
      expect(() => parse(ops), throwsA(isA<String>()), reason: ops.toString());
    }
    expect(
      () => parse(['search'], extra: {'peer': 'secret'}),
      throwsA(isA<String>()),
    );
    expect(() => parse(['search'], keyword: 'other'), throwsA(isA<String>()));
    expect(
      () => parse(['search'], q: '找../dir', keyword: '../dir'),
      throwsA(isA<String>()),
    );
    expect(() => parse(['search'], limit: 1001), throwsA(isA<String>()));
    expect(
      () => parse(['search', 'collect'], remote: true),
      throwsA(isA<String>()),
    );
    expect(
      () => parse(['search', 'forward'], q: '不要发周报', remote: true),
      throwsA(isA<String>()),
    );
  });
  test('manifest selection uses verified rows, then compiles to the shared transfer protocol', () {
    final p = parse(
      ['info', 'roots', 'search', 'unique', 'largest', 'forward'],
      q: '先看手机状态和授权目录，再把周报去重后最大的两份发给iPhone',
      limit: 2,
      remote: true,
    );
    final rows = [
      for (final i in [2, 5, 5, 8])
        <String, dynamic>{
          'path': '周报$i.txt',
          'peer': 'phone',
          'size': i,
          'hash': 'abc$i',
        },
    ];
    expect(p.select(rows).map((v) => v['size']), [8, 5]);
    expect(rows.first['size'], 2);
    expect(p.instruction.steps, ['search', 'collect']);
    expect(p.instruction.keyword, '周报');
    expect(
      () => parse(['search', 'newest']).select(rows),
      throwsA(isA<String>()),
    );
    expect(
      () => parse(['search', 'unique']).select([
        {'path': 'f'},
      ]),
      throwsA(isA<String>()),
    );
    expect(
      parse(['search', 'oldest'], limit: 1).select([
        {'modified': 7},
        {'modified': 1},
      ]).single['modified'],
      1,
    );
  });
  test('registry enforces explicit denials and invalidates session grants', () {
    final a = 'a' * 64, b = 'b' * 64;
    final t = ToolRegistry(() {})..sync({a: 'epoch', b: 'session'});
    bool allowed() => t.ordinaryTask(
      a,
      'epoch',
      shared: false,
      scoped: true,
      excerpts: false,
      target: b,
      targetSession: 'session',
    );
    expect(allowed(), isTrue);
    t.set(ToolSpec.tasks, b, Access.deny);
    expect(allowed(), isFalse);
    t.set(ToolSpec.folders, '', Access.deny);
    expect(AgentPlan.offered(t, remote: false), [AgentTool.info]);
    t.sync({});
    expect(allowed(), isFalse);
    expect(
      t.ordinaryTask(a, 'epoch', shared: true, scoped: true, excerpts: false),
      isFalse,
    );
  });
  test('inferred side effects always require review, local exact copies keep fast path', () {
    bool review(String name, {bool inferred = false}) => registry.needsReview(
      ['search', name],
      exact: true,
      trustedSingle: true,
      inferred: inferred,
    );
    expect(review('collect'), isFalse);
    expect(review('collect', inferred: true), isTrue);
    for (final name in [
      'copy',
      'rename',
      'move',
      'mkdir',
      'organize',
      'sort',
      'trash',
    ]) {
      expect(review(name), isTrue);
    }
    for (final entry in taskNames.entries) {
      expect(AgentTool.from(entry.key).title, entry.value);
    }
  });

  test(
    'literal name, requested destination and old scope cannot be widened',
    () {
      expect(
        () => parse(['search'], q: '查文件名包含 周报 的文件', keyword: ''),
        throwsA(isA<String>()),
      );
      expect(() => parse(['search', 'collect']), throwsA(isA<String>()));
      expect(
        () => parse(['search', 'collect', 'organize'], q: '把周报下载到本机'),
        throwsA(isA<String>()),
      );
      expect(parse(['search', 'collect'], q: '把周报保存到本机').collects, isTrue);
      expect(
        FileTasks.scopeExpired({'error': FileTasks.revokedFolder}),
        isTrue,
      );
      expect(FileTasks.scopeExpired({'error': '设备离线'}), isFalse);
    },
  );
}
