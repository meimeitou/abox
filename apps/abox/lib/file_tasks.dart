part of 'directories.dart';

// The protocol has a fixed dependency order, independent of prompt order.
const _fileOps = [
  AgentTool.search,
  AgentTool.content,
  AgentTool.summary,
  AgentTool.sort,
  AgentTool.duplicates,
  AgentTool.read,
  AgentTool.collect,
  AgentTool.organize,
  AgentTool.mkdir,
  AgentTool.copy,
  AgentTool.rename,
  AgentTool.move,
  AgentTool.trash,
];
final taskNames = Map<String, String>.unmodifiable({
  for (final op in _fileOps) op.name: op.title,
});

String taskProblem(Object e) => e is String ? e : '操作失败，请检查目录权限、空间和连接';
bool _digest(dynamic s) => s is String && _objectId.hasMatch(s);
String _hash(String s) => sha256.convert(utf8.encode(s)).toString();
bool _component(String s) =>
    visibleName(s) && s == s.trim() && s != '.' && s != '..';
bool _relative(String s) =>
    s.split('/').length <= 32 && s.split('/').every(_component);

// Canonical dependency order. A plan can only refer to native, selected roots.
// User-supplied names never come from the model.
class TaskPlan {
  TaskPlan(
    this.steps,
    this.keyword,
    this.folder,
    this.prefix, [
    this.term = '',
  ]);
  final List<String> steps;
  final String keyword, folder, prefix, term;
  bool has(String op) => steps.contains(op);
  bool get writes => steps
      .map(AgentTool.from)
      .any((op) => op.mutates && op != AgentTool.mkdir);
  bool get needsDir => has('mkdir');
  String get label => steps.map((v) => taskNames[v]).join(' → ');
  Entry get wire => {
    'steps': steps,
    'keyword': keyword,
    'folder': folder,
    'prefix': prefix,
    if (term.isNotEmpty) 'term': term,
  };
  // Constrain the vocabulary when the user explicitly asks for operations
  // frequently conflated by small tool-calling models. Never add a write.
  static final _rename = RegExp(r'改名|重命名|rename', caseSensitive: false);
  static final _move = RegExp(r'移动|移到|移至|\bmove\b', caseSensitive: false);
  static final _copy = RegExp(r'复制|拷贝|\bcopy\b', caseSensitive: false);
  static final _trash = RegExp(
    r'回收站|删除|\btrash\b|\bdelete\b',
    caseSensitive: false,
  );
  static String prompt(String text) {
    final hints = <String>[
      if (_rename.hasMatch(text) &&
          _move.hasMatch(text) &&
          !_copy.hasMatch(text) &&
          !_trash.hasMatch(text))
        '改名后移动请规划 search、rename、move，由执行器建立目录。禁止附加 copy 或 trash。',
      if (RegExp(r'预览|读取文本').hasMatch(text)) '文本预览需要 search 和 read 两步。',
    ];
    if (hints.isEmpty) return text;
    return "${hints.join()}用户原话如下\n$text";
  }

  factory TaskPlan.parse(Entry v, {String? question}) {
    final ops = List<String>.from(v['steps']);
    final String key = v['keyword'], folder = v['folder'], prefix = v['prefix'];
    FileIntent.parse({'action': 'search', 'keyword': key}, question: question);
    if (ops.isEmpty ||
        ops.toSet().length != ops.length ||
        !ops.every(taskNames.containsKey) ||
        !_component(folder) ||
        !_component(prefix) ||
        utf8.encode(prefix).length > 100) {
      throw '任务步骤或名称不安全';
    }
    final String term = v['term'] ?? '';
    if (ops.any(['content', 'summary', 'sort'].contains)) {
      if (ops.where((o) => o != 'search').length != 1 ||
          ops.contains('content') != term.isNotEmpty ||
          term.trim() != term ||
          term.length > 100 ||
          term.contains(RegExp(r'[\x00-\x1f]'))) {
        throw '独立任务参数无效';
      }
    } else if (term.isNotEmpty) {
      throw '检索词无效';
    }
    if (question != null) {
      if (ops.contains('sort') &&
          (!RegExp('按类型整理|分类整理|按类型归档').hasMatch(question) ||
              RegExp('不要|禁止|只读|别动|取消|不移动').hasMatch(question))) {
        throw '请明确要求按类型整理';
      }
      if (ops.contains('trash') && !_trash.hasMatch(question) ||
          ops.contains('move') && !_move.hasMatch(question) ||
          ops.contains('rename') && !_rename.hasMatch(question)) {
        throw '模型提出了未明确要求的移动、改名或删除，请重新描述操作';
      }
      if (ops.contains('copy') &&
          ops.contains('move') &&
          _move.hasMatch(question) &&
          !_copy.hasMatch(question)) {
        ops.remove('copy');
      }
      if (ops.contains('copy') && !_copy.hasMatch(question) ||
          ops.any(['move', 'rename', 'trash', 'copy', 'mkdir'].contains) &&
              RegExp(
                r'只读|只搜索|不要(?:删除|改名|移动|复制)|禁止修改|read.only',
                caseSensitive: false,
              ).hasMatch(question)) {
        throw '当前指令与写入步骤不一致，请重新规划';
      }
      if (ops.any(['sort', 'move', 'rename', 'trash', 'copy'].contains) &&
          key.isEmpty &&
          !RegExp(
            r'所有|全部|全选|\ball\b',
            caseSensitive: false,
          ).hasMatch(question)) {
        throw '修改文件需要明确的文件名关键词，或明确指定全部文件';
      }
    }
    if (ops.contains('trash') &&
            ops.any(['copy', 'rename', 'move', 'mkdir'].contains) ||
        ops.contains('copy') && ops.contains('move')) {
      throw '请将互斥的修改拆分为两个任务';
    }
    if (ops.contains('organize') && !ops.contains('collect')) {
      ops.add('collect');
    }
    if (ops.any(['copy', 'move'].contains) && !ops.contains('mkdir')) {
      ops.add('mkdir');
    }
    if (!ops.contains('search')) ops.add('search');
    return TaskPlan(
      [
        for (final k in taskNames.keys)
          if (ops.contains(k)) k,
      ],
      key,
      folder,
      prefix,
      term,
    );
  }
  String target(String path) {
    if (has('trash')) return '';
    final parts = path.split('/');
    if (has('rename')) parts[parts.length - 1] = prefix + parts.last;
    if (has('copy') || has('move')) parts.insert(0, folder);
    if (has('sort')) {
      final ext = parts.last.split('.').last.toLowerCase();
      parts.insertAll(0, [
        folder,
        parts.last.contains('.') && RegExp(r'^[a-z0-9]{1,12}$').hasMatch(ext)
            ? ext.toUpperCase()
            : '其他',
      ]);
    }
    final result = parts.join('/');
    if (!_relative(result) || result == path) throw '目标名称无效或过长';
    return result;
  }
}

bool _validTaskRow(Entry r) =>
    r['path'] is String &&
    _relative(r['path']) &&
    _digest(r['hash']) &&
    r['size'] is int &&
    r['size'] >= 0 &&
    r['size'] <= 16 << 30;
String _fingerprint(Entry r) =>
    _hash(jsonEncode([r['path'], r['size'], r['hash']]));

List<Entry> taskActions(
  TaskPlan plan,
  List<Entry> rows,
  List<String> peers, {
  bool skipDuplicates = true,
}) {
  final seen = <String>{};
  final work = <Entry>[];
  for (final r in rows) {
    if (!_validTaskRow(r) || !peers.contains(r['peer'])) throw '文件清单异常';
    final duplicate = !seen.add(r['hash']);
    r['duplicate'] = duplicate && plan.has('duplicates');
    if (plan.has('summary')) work.add({'op': 'summary', 'row': r});
    if (plan.has('read')) work.add({'op': 'read', 'row': r});
    if (plan.has('collect') && !(skipDuplicates && r['duplicate'])) {
      work.add({'op': 'collect', 'row': r});
    }
  }
  if (plan.needsDir) {
    for (final peer in peers) {
      work.add({'op': 'mkdir', 'peer': peer});
    }
  }
  if (plan.has('sort')) {
    for (final id in peers) {
      final set = rows.where((r) => r['peer'] == id).toList();
      final batch = set.length > 1000 ? 500 : 50;
      for (int i = 0; i < set.length; i += batch) {
        work.add({
          'op': 'sort',
          'peer': id,
          'keys': set.skip(i).take(batch).map(_fingerprint).toList(),
        });
      }
    }
  } else if (plan.writes) {
    for (final r in rows) {
      work.add({'op': 'change', 'row': r, 'to': plan.target(r['path'])});
    }
  }
  return work;
}

// The task journal is authoritative after an automatic retry or process exit.
// Repair the corresponding tool turns without sending another model message.
bool reconcileFileTurns(Iterable<Topic> topics, Iterable<Entry> jobs) {
  final terminal = <String, String>{
    for (final j in jobs)
      if (j['kind'] == 'job' && ['已完成', '已撤销', '已取消'].contains(j['state']))
        j['id']: j['state'] == '已取消' ? 'cancelled' : 'complete',
  };
  if (terminal.isEmpty) return false;
  var updated = false;
  for (final topic in topics) {
    for (final turn in topic.all) {
      if (turn.toolName != ToolSpec.tasks.id) continue;
      final status = terminal[turn.result?['job']];
      if (status == null ||
          turn.active ||
          (turn.status == status &&
              turn.error == null &&
              turn.tool == status)) {
        continue;
      }
      turn
        ..status = status
        ..tool = status
        ..error = null
        ..answer = '';
      updated = true;
    }
  }
  return updated;
}

// Android CursorWindow cannot hold the complete manifest of a large job.
// Slice bytes, not characters, and decode only after reassembling the UTF-8.
Future<List<Entry>> readTaskJournal(sql.DatabaseExecutor db) async {
  const chunk = 512 * 1024;
  final rows = await db.rawQuery(
    'SELECT id, length(CAST(body AS BLOB)) AS size, '
    'CASE WHEN length(CAST(body AS BLOB)) <= $chunk THEN body END AS body '
    'FROM journal ORDER BY rowid DESC',
  );
  final items = <Entry>[];
  for (final row in rows) {
    String? body = row['body'] as String?;
    if (body == null) {
      final size = row['size'] as int;
      final bytes = BytesBuilder(copy: false);
      while (bytes.length < size) {
        final part = await db.rawQuery(
          'SELECT substr(CAST(body AS BLOB), ?, ?) AS data FROM journal WHERE id = ?',
          [bytes.length + 1, chunk, row['id']],
        );
        final data = part.single['data'] as List<int>;
        if (data.isEmpty) throw const FormatException('任务记录不完整');
        bytes.add(data);
      }
      body = utf8.decode(bytes.takeBytes());
    }
    items.add(jsonDecode(body) as Entry);
  }
  return items;
}

class FileTasks extends ChangeNotifier {
  FileTasks(this.service);
  final DirectoryService service;
  late final host = TaskEndpoint(this);
  late final collaboration = Collaboration(this);
  late final automation = Automation(this);
  late final dispatch = Dispatch(this);
  Conversations get book => service.book;
  late final Future<sql.Database> database = _open();
  final jobs = <Entry>[];
  bool loading = true;
  final _lane = TaskLane();
  bool get busy => _lane.busy;
  Future<T> _run<T>(Future<T> Function() action) {
    if (closed || _backgroundSuspended) throw '任务已暂停';
    return _lane.run(action).whenComplete(changed);
  }

  // A preview authorizes only the exact set of sessions that produced it.
  // The checks never enter a journal or become permanent grants.
  final _reviews = Expando<bool Function()>();
  bool Function() _reviewGuard(Iterable<String> participants) {
    final versions = {
      for (final id in participants)
        id: (live(id)?.session, book.tools.fileRevision(id)),
    };
    return () =>
        !closed &&
        !_backgroundSuspended &&
        versions.entries.every((entry) {
          final id = entry.key;
          final session = live(id)?.session;
          return session != null &&
              session.isNotEmpty &&
              enabled(id) &&
              (session, book.tools.fileRevision(id)) == entry.value;
        });
  }

  String? failure;
  String? active;
  String? _cancelling;
  bool halted = false;
  bool _backgroundSuspended = false;
  bool _interrupted = false;
  void suspendBackground() {
    _backgroundSuspended = true;
    if (active != null && !halted) {
      _interrupted = true;
      abort?.call();
    }
  }

  void resumeBackground() => _backgroundSuspended = false;
  void Function()? abort;
  FilePlanRun? planner;
  bool get closed => service.closed;
  Peer? live(String id) => service.online.where((p) => p.id == id).firstOrNull;
  bool enabled(String peer) => book.tools.permitsAgent(ToolSpec.tasks, peer);
  void changed() {
    if (!closed) notifyListeners();
  }

  Future<sql.Database> _open() async {
    final db = await sql.openDatabase(
      '${service.lan.path}/file-tasks.sqlite3',
      singleInstance: false,
      version: 1,
      onCreate: (d, v) => d.execute(
        'CREATE TABLE journal (id TEXT PRIMARY KEY, body TEXT NOT NULL)',
      ),
    );
    final list = await readTaskJournal(db);
    for (final item in list) {
      if (item['kind'] == 'dispatch') {
        dispatch.state.addAll(item);
      } else if (item['kind'] == 'flow' ||
          item['kind'] == 'permit' ||
          item['kind'] == 'automationSettings') {
        automation.load(item);
      } else if (item['kind'] == 'job') {
        if (item['state'] == '执行中') item['state'] = '等待重连';
        jobs.add(item);
      } else if (item['kind'] == 'root') {
        host.root = item;
      } else if (item['kind'] == 'source') {
        host.log[item['id']] = item;
      }
    }
    for (final j in jobs) {
      if (automation.closeRevoked(j)) {
        await db.update(
          'journal',
          {'body': jsonEncode(j)},
          where: 'id = ?',
          whereArgs: [j['id']],
        );
      }
    }
    for (final flow in automation.flows.values) {
      final job = automation.history(flow).firstOrNull;
      if (job != null &&
          ((flow['last'] ?? 0) <= job['created'] ||
              flow['lastJob'] == job['id'])) {
        automation.reconcile(job);
      }
    }
    if (!closed && reconcileFileTurns(book.topics, jobs)) {
      await book.save();
    }
    loading = false;
    changed();
    return db;
  }

  Future<void> save(Entry item) async {
    if (item['kind'] == 'job') automation.closeRevoked(item);
    await (await database).insert('journal', {
      'id': item['id'],
      'body': jsonEncode(item),
    }, conflictAlgorithm: sql.ConflictAlgorithm.replace);
    if (item['kind'] == 'job' && !closed) await dispatch.record(item);
    if (item['kind'] == 'job' && item['flow'] != null) {
      automation.reconcile(item);
    }
    if (!closed && reconcileFileTurns(book.topics, [item])) {
      await book.save();
    }
    changed();
  }

  bool started = false;
  DateTime next = DateTime(0);
  String _sessions = '';
  void tick([List<Peer>? peers]) {
    if (peers != null) {
      final sessions = peers
          .where((p) => p.connected && p.trusted)
          .map((p) => p.id + p.session)
          .join();
      if (sessions != _sessions) {
        _sessions = sessions;
        scheduleMicrotask(changed);
      }
    }
    if (closed || book.loading || book.storageUnavailable) return;
    if (!started) {
      started = true;
      unawaited(
        database.then<void>((_) {}).catchError((_) {
          failure = '无法打开任务记录';
          changed();
        }),
      );
    }
    host.incoming.expire();
    if (_backgroundSuspended) return;
    if (!loading) {
      collaboration.tick();
      dispatch.suggest();
      automation.tick();
    }
    if (loading ||
        busy ||
        automation.runningChain ||
        DateTime.now().isBefore(next)) {
      return;
    }
    next = DateTime.now().add(const Duration(seconds: 2));
    host.expire();
    final job = jobs
        .where(
          (j) =>
              j['state'] == '等待重连' &&
              !scopeExpired(j) &&
              (j['flow'] == null ||
                  automation.canRun(j['flow']) && _workflowBlock(j) == null) &&
              (j['target'] == null || live(j['target']) != null) &&
              (j['peers'] as List).every((id) => live(id) != null),
        )
        .firstOrNull;
    if (job != null) unawaited(execute(job));
  }

  void stop() {
    host.incoming.stop();
    halted = true;
    abort?.call();
    planner?.cancel();
    if (started) unawaited(database.then((d) => d.close()).catchError((_) {}));
  }

  void pause() {
    halted = true;
    abort?.call();
    planner?.cancel();
  }

  Future<Entry> rpc(String id, Entry query, {bool file = false}) async {
    if (halted || closed) throw '已暂停';
    final peer = live(id);
    if (peer == null) throw '设备离线';
    if (!enabled(id)) throw '权限已撤销';
    final revision = book.tools.fileRevision(id);
    final data = file
        ? query
        : {
            'action': 'task_rpc',
            'root': '',
            'path': <String>[],
            'query': jsonEncode(query),
          };
    try {
      final response = await service.request(
        peer,
        data,
        onCancel: (cancel) {
          abort = cancel;
        },
      );
      if (closed ||
          !enabled(id) ||
          book.tools.fileRevision(id) != revision ||
          live(id)?.session != peer.session) {
        throw '权限或连接已改变';
      }
      return response;
    } finally {
      abort = null;
    }
  }

  Future<Entry> openSource(Entry j, String peer) async {
    final r = await rpc(peer, {
      'op': 'open',
      if (j['browse'] == true) 'browse': true,
      if (j['downloadsOnly'] == true) 'downloadsOnly': true,
      'scope': ?j['scopes']?[peer],
      'target': ?j['target'],
      'id': j['id'],
      'plan': j['plan'],
      'resume': j['state'] != '草稿',
      'flow': ?j['flow'],
    });
    if (r['stamp'] is! String ||
        r['rows'] is! List ||
        (r['rows'] as List).length > 1000) {
      throw '无效清单';
    }
    final rows = List<Entry>.from(r['rows']);
    final flow = automation.flows[j['flow']];
    final cap = flow != null && FlowSpec.read(flow['spec']).pipeline.large
        ? 10000
        : 1000;
    while (r['more'] == true) {
      final page = await rpc(peer, {
        'op': 'page',
        'id': j['id'],
        'offset': rows.length,
        'stamp': r['stamp'],
      });
      final next = List<Entry>.from(page['rows']);
      if (next.isEmpty || rows.length + next.length > cap) throw '无效清单页';
      rows.addAll(next);
      r['more'] = page['more'];
    }
    r['rows'] = rows;
    return r;
  }

  Future<Entry> preview(
    String question,
    List<String> peers,
    String folder,
    String prefix, {
    Topic? owner,
    String? fixedKeyword,
    String? instruction,
    List<String>? expectedSteps,
    bool fromCard = false,
    FileInstruction? local,
    Map? previousScopes,
    bool downloadsOnly = false,
    String? destination,
    String? operation,
    String? term,
  }) async {
    if (busy || book.active != null && book.active != owner) throw '请等待当前任务完成';
    if (peers.isEmpty || question.trim().isEmpty) throw '请选择设备并填写指令';
    final profile = book.selected;

    final route = book.current.route;
    if (route != null && route['peer'] == null && route['tools'] != true) {
      throw '请先为智能体启用设备工具';
    }
    return _run(() async {
      final valid = _reviewGuard([...peers, ?destination]);
      halted = false;
      changed();
      try {
        await database;
        // Explicit local commands must not upload the search term or allow a
        // model to append unrelated actions to the operation being approved.
        final Entry proposal;
        if (operation != null) {
          if (!['sort', 'content', 'summary'].contains(operation) ||
              destination != null) {
            throw '不支持的组合任务';
          }
          proposal = {
            'steps': ['search', operation],
            'keyword': '',
          };
        } else if (local != null) {
          proposal = {'steps': local.steps, 'keyword': local.keyword};
        } else if (fromCard) {
          // Card actions refer to a specific previously verified result set.
          // Do not turn this fixed choice back into an open-ended model plan.
          if (expectedSteps == null ||
              fixedKeyword == null ||
              !expectedSteps.every(
                const {'search', 'read', 'collect', 'organize'}.contains,
              )) {
            throw '文件操作已变化，请重新选择';
          }
          proposal = {'steps': expectedSteps, 'keyword': fixedKeyword};
        } else {
          if (profile == null) throw '这条复杂指令需要支持工具的模型，请选择模型或拆分操作';
          planner = FilePlanRun(book, []);
          proposal = await planner!.modelPlan(
            profile,
            book.current.modelRoute,
            task: TaskPlan.prompt(instruction ?? question),
          );
          if ((proposal['steps'] as List).any(
            ['sort', 'content', 'summary'].contains,
          )) {
            throw '请直接指定正文搜索、摘要或整理操作';
          }
        }
        if (halted || closed) throw '规划已取消';
        final plan = TaskPlan.parse(
          {
            ...proposal,

            'term': ?term,
            'keyword': ?fixedKeyword,
            'folder': local?.folder ?? folder,
            'prefix': prefix,
          },
          question: fixedKeyword == null ? question : '$question $fixedKeyword',
        );
        if (expectedSteps != null &&
            (expectedSteps.length != plan.steps.length ||
                !plan.steps.every(expectedSteps.contains))) {
          throw '模型计划与指令不符，请重新描述';
        }
        if (plan.needsDir &&
            !plan.writes &&
            local == null &&
            !RegExp('新建|创建|mkdir').hasMatch(question)) {
          throw '请明确指定要新建的目录';
        }
        final scopes = <String, String>{
          if (previousScopes != null)
            ...Map<String, String>.from(previousScopes),
        };
        final folders = <String, String>{};
        final rows = <Entry>[];
        final stamps = <String, String>{};
        final Entry j = {
          'kind': 'job',
          'target': ?destination,
          'id': _nonce(),
          'question': question,
          'plan': plan.wire,
          'peers': peers,
          'state': '草稿',
          'rows': rows,
          if (owner != null && !plan.writes && !plan.needsDir) 'browse': true,
          if (downloadsOnly) 'downloadsOnly': true,
          'scopes': scopes,
          'folders': folders,
          'stamps': stamps,
          'index': 0,
          'results': <String>[],
          'created': DateTime.now().millisecondsSinceEpoch,
        };
        for (final id in peers) {
          final r = await openSource(j, id);
          if (previousScopes != null && previousScopes[id] != r['scope']) {
            throw '授权目录已变化，请重新搜索';
          }
          if (r['scope'] is String) scopes[id] = r['scope'];
          if (r['folder'] is String) folders[id] = r['folder'];
          if (r['shared'] == true) j['shared'] = true;
          stamps[id] = r['stamp'];
          for (final row in List<Entry>.from(r['rows'])) {
            if (!_validTaskRow(row)) throw '文件信息不完整';
            rows.add({
              'peer': id,
              'path': row['path'],
              'hash': row['hash'],
              'size': row['size'],
              if (row['excerpt'] is String && plan.has('content'))
                'excerpt': row['excerpt'],
              if (row['modified'] is int) 'modified': row['modified'],
            });
          }
        }
        if (rows.isEmpty && !plan.needsDir) throw '未找到匹配文件';
        taskActions(plan, rows, peers);
        if (!valid()) throw '授权或连接已变化，请重新搜索';
        _reviews[j] = valid;
        return j;
      } finally {
        planner = null;
      }
    });
  }

  Future<void> confirm(
    Entry j,
    List<Entry> selected,
    bool skipDuplicates, {
    void Function()? onCommitted,
  }) async {
    if (busy) throw '已有运行中的任务';
    await _run(
      () => _confirm(j, selected, skipDuplicates, onCommitted: onCommitted),
    );
  }

  Future<void> _confirm(
    Entry j,
    List<Entry> selected,
    bool skipDuplicates, {
    void Function()? onCommitted,
  }) async {
    if (j['state'] != '草稿' ||
        closed ||
        _backgroundSuspended ||
        jobs.any((item) => item['id'] == j['id'])) {
      throw '任务状态已改变';
    }
    final valid =
        _reviews[j] ??
        _reviewGuard([
          ...List<String>.from(j['peers']),
          if (j['target'] != null) j['target'] as String,
        ]);
    if (!valid()) throw '授权或连接已变化，请重新搜索';
    final plan = TaskPlan.parse(j['plan']);
    j['actions'] = taskActions(
      plan,
      selected,
      List<String>.from(j['peers']),
      skipDuplicates: skipDuplicates,
    );
    j['rows'] = selected;
    j['state'] = j['flow'] == null || j['review'] == true ? '已暂停' : '等待重连';
    await save(j);
    jobs.insert(0, j);
    if (!valid() ||
        halted ||
        (j['flow'] != null && !automation.canRun(j['flow']))) {
      if (!['已撤销', '已取消'].contains(j['state'])) {
        j['state'] = '需复核';
        j['stopCode'] = 'approvalChanged';
        j['error'] = '授权或连接已变化，请重新搜索';
        if (!closed) await save(j);
      }
      throw '授权或连接已变化，请重新搜索';
    }
    onCommitted?.call();
    if (j['review'] != true) await _execute(j);
  }

  Future<String> download(Entry job, Entry row, TaskPlan plan) async {
    final String id = row['peer'], name = row['path'].split('/').last;
    final key = _fingerprint(row);
    final tools = book.tools;
    void guard() {
      if (!enabled(id) || tools.access(ToolSpec.receive, id) == Access.deny) {
        throw '未允许收件';
      }
      if (halted || closed) throw '已暂停';
    }

    guard();
    List<Transfer> received() => service.lan
        .read()
        .transfers
        .where(
          (t) =>
              t.incoming &&
              t.status == 'complete' &&
              t.peer == id &&
              t.name == name &&
              t.size == row['size'] &&
              !t.directory,
        )
        .toList();
    Transfer? transfer;
    if (job['receiving'] == key) {
      for (final t in received()) {
        if ((job['before'] as List).contains(t.id)) continue;
        final f = File('${service.lan.path}/inbox/${t.id}.data');
        if (await f.exists() && await _digestFile(f.path) == row['hash']) {
          transfer = t;
          break;
        }
      }
    } else {
      job['receiving'] = key;
      job['before'] = received().map((t) => t.id).toList();
      await save(job);
    }
    if (transfer == null) {
      final r = await rpc(id, {'op': 'fetch', 'id': job['id'], 'key': key});
      guard();
      final response = await rpc(id, {
        'action': 'task_fetch',
        'root': r['ticket'],
        'path': [name],
        'query': row['size'].toString(),
      }, file: true);
      transfer = Transfer(response['transfer']);
    }
    final t = transfer;
    if (!t.incoming ||
        t.directory ||
        t.status != 'complete' ||
        t.name != name ||
        t.peer != id ||
        t.size != row['size'] ||
        t.done != t.size ||
        !_digest(t.id)) {
      throw '收件信息不匹配';
    }
    final file = File('${service.lan.path}/inbox/${t.id}.data');
    if (await _digestFile(file.path) != row['hash']) {
      throw '文件摘要与清单不一致';
    }
    guard();
    book.info.transfers([t]);
    final Entry action = job['actions'][job['index']];
    action['receipt'] = t.id;
    final previous = row['replaceReceipt'];
    if (previous is String && t.id != previous) {
      await ReceiptVersions.replace('${service.lan.path}/inbox', {
        previous: t.id,
      });
      (job['replacements'] ??= <String, dynamic>{})[previous] = t.id;
    }
    var summary = '已校验 $name';
    if (plan.has('organize')) {
      final item = book.info.receipts[t.id];
      if (item == null) throw '尚未登记收件';
      final category = archiveOf(item.kind, name);
      book.info.classify({t.id}, category);
      summary += ' · $category';
    }
    job.remove('receiving');
    job.remove('before');
    return summary;
  }

  static bool scopeExpired(Entry job) =>
      const {'scopeChanged', 'approvalChanged'}.contains(job['stopCode']) ||
      job['error'] == revokedFolder ||
      job['error'] == changedFolder;
  static const revokedFolder = '原共享目录已变更，请重新搜索';
  static const changedFolder = '授权目录已变化，请重新搜索';

  String? _workflowBlock(Entry j) {
    final flow = automation.flows[j['flow']];
    if (flow == null) return null;
    final pipeline = FlowSpec.read(flow['spec']).pipeline;
    if (pipeline.direct && [null, 'relay'].contains(live(flow['peer'])?.path)) {
      return '仅允许直连，请稍后继续';
    }
    return pipeline.conditional
        ? pipeline.blocked(service.sync.workflowConditions)
        : null;
  }

  Future<void> execute(Entry j) async {
    if (scopeExpired(j) || _backgroundSuspended) return;
    if (busy || closed || ['已撤销', '已完成', '已取消'].contains(j['state'])) return;
    await _run(() => _execute(j));
  }

  Future<void> _execute(Entry j) async {
    if (closed ||
        _backgroundSuspended ||
        scopeExpired(j) ||
        ['已撤销', '已完成', '已取消'].contains(j['state'])) {
      return;
    }
    active = j['id'];
    _interrupted = false;
    halted = false;
    final peers = List<String>.from(j['peers']);
    final participants = [
      ...peers,
      if (j['target'] != null) j['target'] as String,
    ];
    final sessions = {for (final id in participants) id: live(id)?.session};
    final revisions = {
      for (final id in participants) id: book.tools.fileRevision(id),
    };
    bool disconnected() => participants.any(
      (id) => sessions[id] == null || live(id)?.session != sessions[id],
    );
    void check() {
      final block = _workflowBlock(j);
      if (block != null) throw block;
      if (j['flow'] != null && !automation.canRun(j['flow'])) {
        throw '自动化已停用或授权到期';
      }
      if (closed || halted) throw '已暂停';
      if (_interrupted || disconnected()) throw '连接中断';
      if (participants.any(
        (id) => !enabled(id) || revisions[id] != book.tools.fileRevision(id),
      )) {
        throw '授权改变，请复核';
      }
    }

    try {
      final plan = TaskPlan.parse(j['plan']);
      final List ops = j['actions'];
      j['state'] = '执行中';
      j.remove('error');
      await save(j);
      check();
      for (final id in peers) {
        final response = await openSource(j, id);
        if (response['stamp'] != j['stamps'][id]) throw '授权目录或任务版本已变化，请重新规划';
        if (response['checkpoint'] == true && j['flow'] != null) {
          final positions = <String, int>{};
          for (final (i, r) in List<Entry>.from(response['rows']).indexed) {
            positions[_fingerprint(r)] = i;
          }
          await rpc(id, {
            'op': 'checkpoint',
            'stamp': response['stamp'],
            'id': j['id'],
            'selection': [
              for (final row in j['rows']) positions[_fingerprint(row)]!,
            ],
          });
          j['armed'] = true;
        }
        check();
      }
      while (j['index'] < ops.length) {
        check();
        final Entry op = ops[j['index']];
        final Entry? row = op['row'];
        final String id = op['peer'] ?? row!['peer'];
        final String result;
        if (op['op'] == 'collect') {
          result = j['target'] == null
              ? await download(j, row!, plan)
              : await forward(j, row!, check);
        } else {
          final r = await rpc(id, {
            'id': j['id'],
            'op': op['op'],
            'keys': ?op['keys'],
            if (row != null) 'key': _fingerprint(row),
          });
          if (r['done'] != true || r['message'] is! String) throw '对端未确认';
          if (op['op'] == 'read' && r['image'] is String) {
            final s = r['image'] as String;
            if (s.length > 350000) throw '图片数据异常';
            final b = base64Decode(s);
            if (b.length < 24 ||
                b.first != 137 ||
                b.buffer.asByteData().getUint32(16) > 240 ||
                b.buffer.asByteData().getUint32(20) > 240) {
              throw '图片格式异常';
            }
            (j['images'] ??= <String, dynamic>{})['${j['index']}'] = s;
          }
          result = r['message'];
        }
        (j['results'] as List).add(
          j['target'] == null ? '${shortId(id)} · $result' : result,
        );
        j['index']++;
        await save(j);
        await Future<void>.delayed(Duration.zero);
      }
      if (j['armed'] == true) {
        await releaseCheckpoint(j);
        check();
      }
      j['state'] = '已完成';
      for (final id in peers) {
        book.audit(ToolSpec.tasks, id, '${plan.label} · 已完成');
      }
    } catch (e) {
      j['state'] = _cancelling == j['id']
          ? '已取消'
          : halted
          ? '已暂停'
          : _interrupted ||
                disconnected() ||
                (j['flow'] != null &&
                    ['请求队列已满', '连接尚未就绪', '设备离线', '连接中断'].contains(e))
          ? '等待重连'
          : '需复核';
      j['error'] = taskProblem(e);
      if (e == revokedFolder ||
          e == changedFolder ||
          e == '授权目录或任务版本已变化，请重新规划') {
        j['stopCode'] = 'scopeChanged';
        if (j['state'] == '等待重连') j['state'] = '需复核';
      }
      if (j['armed'] == true && !closed && j['state'] != '等待重连') {
        try {
          await releaseCheckpoint(j, pause: _cancelling != j['id']);
        } catch (_) {
          j['error'] = '未确认暂停接管，请检查来源端授权';
        }
      }
    } finally {
      try {
        if (!closed) {
          await save(j);
          final flow = automation.flows[j['flow']];
          if (flow != null && !closed) await save(flow);
        }
      } catch (_) {
        failure = '无法保存进度，已停止执行';
      }
      active = null;
      _cancelling = null;
      changed();
    }
  }

  Future<void> releaseCheckpoint(Entry j, {bool pause = false}) async {
    final String id = j['peers'].single;
    final response = await chatRpc(id, {
      'op': 'releaseCheckpoint',
      'id': j['id'],
      'stamp': j['stamps'][id],
      'pause': pause,
    });
    if (response['done'] != true) throw '来源未确认取消接管';
    if (!pause) j.remove('armed');
  }

  Future<void> cancel(Entry j) async {
    if (['已完成', '已取消', '已撤销'].contains(j['state'])) return;
    if (active == j['id']) {
      _cancelling = j['id'];
      pause();
      return;
    }
    if (j['armed'] == true) await releaseCheckpoint(j);
    j['state'] = '已取消';
    await save(j);
  }
}
