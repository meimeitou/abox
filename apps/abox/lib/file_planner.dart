part of 'conversations.dart';

enum FileAction {
  search('搜索'),
  duplicates('查重'),
  collect('批量接收'),
  organize('分类整理');

  const FileAction(this.title);
  final String title;
  bool get downloads => this == collect || this == organize;
}

class FileIntent {
  const FileIntent(this.action, this.keyword);
  final FileAction action;
  final String keyword;
  static final _skipFiling = RegExp(r'(?:不必|不用|不要|无需|不)(?:按类型)?(?:分类|整理|归档)');
  static final _fileByType = RegExp(r'按类型(?:分类|整理|归档)|分类整理');
  static String planningPrompt(String question) {
    if (_skipFiling.hasMatch(question) || !_fileByType.hasMatch(question)) {
      return question;
    }
    // Give the model the mapping for compound requests. Validate keywords
    // against the original user text, never against this hint.
    return '如果用户要求下载并按类型整理，请用 organize 一次完成，包含查找与接收。只读请求仍只查询。用户原话如下\n$question';
  }

  factory FileIntent.parse(Json args, {String? question}) {
    final op = FileAction.values
        .where((v) => v.name == args['action'])
        .firstOrNull;
    final key = args['keyword'];
    if (args.length != 2 ||
        op == null ||
        key is! String ||
        key.trim() != key ||
        utf8.encode(key).length > 160 ||
        RegExp(r'[\\/*?\x00-\x1f\x7f]').hasMatch(key) ||
        question != null && !question.contains(key)) {
      throw '文件操作不明确，请指定文件名关键词';
    }
    // Resolve the local filing option only after the model proposes a download.
    // Never turn a read-only plan into a download.
    if (question != null && op.downloads) {
      if (_skipFiling.hasMatch(question)) {
        return FileIntent(FileAction.collect, key);
      }
      if (_fileByType.hasMatch(question)) {
        return FileIntent(FileAction.organize, key);
      }
    }
    return FileIntent(op, key);
  }
  Json get wire => {'action': action.name, 'keyword': keyword};
  String get label => '${action.title} · ${keyword.isEmpty ? "全部文件" : keyword}';
}

// The model emits only a proposal. Peer selection, approval and execution stay
// on the requesting device; never include names or tool output in the history.
class FilePlanRun {
  FilePlanRun(this.book, this.peers);
  final Conversations book;
  final List<Peer> peers;
  late final turn = book.active!.messages.last;
  final rows = <Json>[];
  final issues = <String>[];
  final _abort = <void Function()>{};
  bool stopped = false;
  void cancel() {
    stopped = true;
    for (final f in _abort.toList()) {
      f();
    }
  }

  void check() {
    if (stopped || book._closed || book.fileRun != this) throw '已取消';
    if (book.tools.access(ToolSpec.workspace) == Access.deny) throw '已停用多设备文件';
  }

  Future<Json> request(
    Future<Json> Function(void Function(void Function())) start,
  ) async {
    check();
    void Function()? cancel;
    try {
      final r = await start((stop) {
        cancel = stop;
        _abort.add(stop);
      });
      check();
      return r;
    } finally {
      _abort.remove(cancel);
    }
  }

  void update(
    String text, {
    String state = 'thinking',
    int? total,
    int done = 0,
  }) {
    check();
    turn.status = state;
    turn.result = {
      'progress': text,
      'rows': rows,
      'issues': issues,
      if (total != null && total > 0) 'total': total,
      'done': done,
    };
    book.refreshAgents();
  }

  Future<Json> modelPlan(
    Profile p,
    Json? route, {
    String? task,
    bool proposal = false,
    bool responseText = false,
  }) async {
    if (responseText && (!proposal || task == null)) throw '需要提供协作问题';
    final prompt = task ?? FileIntent.planningPrompt(turn.question);
    void ensureLive() {
      if (task == null) {
        check();
      } else if (stopped || book._closed) {
        throw '任务已取消';
      }
    }

    final mesh = book.agents.mesh;
    final peer = mesh.online[route?['peer']];
    NativeAgent? local;
    String? ticket;
    try {
      if (route?['peer'] != null) {
        if (peer == null) throw '提供模型的设备离线';
        final ack = await mesh.call(peer, {
          'op': 'start',
          if (!proposal) 'workspace': true,
          if (!proposal && task != null) 'workflow': true,
          if (route!['service'] != null)
            'service': route['service']
          else ...{
            'id': route['id'],
            'rev': route['rev'],
          },
          'prompt': prompt,
          'history': [],
        });
        ticket = ack['ticket'] as String;
      } else {
        final key = await book.token(p);
        ensureLive();
        if (key == null || key.isEmpty) throw '请先配置模型密钥或借用远端模型';
        local = NativeAgent.open();
        if (!local.agent({
          'action': 'start',
          'peer': '',
          'tool': false,
          'prompt': prompt,
          'context': {
            'model': book.modelArgs(p, key),
            if (!proposal) 'workspace': true,
            if (!proposal && task != null) 'workflow': true,
          },
        })) {
          throw '模型启动失败';
        }
      }
      final clock = Stopwatch()..start();
      while (clock.elapsed.inSeconds < 155) {
        ensureLive();
        await Future<void>.delayed(
          Duration(milliseconds: peer == null ? 80 : 180),
        );
        ensureLive();
        final state = peer == null
            ? local!.agentState()!
            : await mesh.call(peer, {'op': 'status', 'ticket': ticket});
        if (state['busy'] == true) continue;
        ticket = null;
        final Json result = state['run'];
        if (task == null) turn.elapsedMs = result['elapsed_ms'] ?? 0;
        if (proposal) {
          if (result['status'] != 'complete') throw result['error'] ?? '生成计划失败';
          if (responseText) {
            final answer = (result['text'] as String).trim();
            if (answer.isEmpty) throw '智能体未返回内容';
            return {'answer': String.fromCharCodes(answer.runes.take(2400))};
          }
          final text = (result['text'] as String)
              .trim()
              .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
              .replaceFirst(RegExp(r'\s*```$'), '');
          final value = jsonDecode(text);
          if (value is! Json) throw '计划格式无效';
          return value;
        }
        if (result['status'] != 'complete' ||
            result['tool_name'] != ToolSpec.workspace.id ||
            result['result'] is! Json) {
          throw result['error'] ?? '模型没有选择文件操作';
        }
        return result['result'];
      }
      throw '规划超时';
    } finally {
      if (peer != null && ticket != null) {
        unawaited(
          mesh
              .call(peer, {'op': 'cancel', 'ticket': ticket})
              .catchError((_) => <String, dynamic>{}),
        );
      }
      local?.agent({'action': 'cancel'});
      local?.close();
    }
  }

  Future<void> start(
    String text,
    Future<String> Function(FilePlanRun, FileIntent) execute,
  ) async {
    final topic = book.current;
    final p = book.selected;
    if (book.active != null ||
        book.loading ||
        p == null ||
        text.trim().isEmpty ||
        peers.isEmpty) {
      return;
    }
    final t = Turn(text.trim(), '')
      ..toolName = ToolSpec.workspace.id
      ..tool = 'pending';
    topic.append(t);
    topic.draft = '';
    book.topics
      ..remove(topic)
      ..insert(0, topic);
    book.active = topic;
    book.fileRun = this;
    try {
      book.save();
      if (topic.route != null &&
          topic.route?['peer'] == null &&
          topic.route?['tools'] != true) {
        throw '该智能体未启用设备工具';
      }
      update('正在识别操作 · ${peers.length} 台设备');
      final intent = FileIntent.parse(
        await modelPlan(p, topic.modelRoute),
        question: turn.question,
      );
      check();
      final summary = await execute(this, intent);
      check();
      t.answer = summary;
      t.tool = issues.isEmpty ? 'approved' : 'partial';
      t.status = 'complete';
    } catch (e) {
      t.error = e is String ? e : '任务失败，请检查授权和连接';
      t.status = stopped
          ? 'cancelled'
          : t.error == '已拒绝'
          ? 'denied'
          : 'error';
      t.tool = stopped ? 'interrupted' : 'failed';
      t.result = {
        'progress': stopped ? '已停止，保留已完成的文件' : t.error,
        'issues': issues,
        'rows': rows,
      };
    } finally {
      book.fileRun = null;
      book._finish();
    }
  }
}
