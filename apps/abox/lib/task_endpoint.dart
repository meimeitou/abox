part of 'directories.dart';

class _TaskLease {
  _TaskLease(this.peer, this.session, this.revision, [this.flow, this.plan]);
  final String? flow;
  final TaskPlan? plan;
  final String peer, session;
  final (int, int) revision;
  final age = Stopwatch()..start();
  bool trashApproved = false;
  bool shared = false;
}

class TaskEndpoint {
  TaskEndpoint(this.engine) : log = {}, _leases = {};
  // A read-only view for one RPC. It never replaces the automation or write root.
  TaskEndpoint._shared(TaskEndpoint host, this.root)
    : engine = host.engine,
      log = host.log,
      _leases = host._leases;
  bool get _shared => root?['folders'] != null;
  static bool _downloadName(String? name) => const {
    '下载',
    '下载目录',
    '下载文件夹',
    'downloads',
    'download',
  }.contains(name?.toLowerCase());
  static Future<Entry?> _sharedScope(bool downloadsOnly) async {
    final grants = await folderRows()
      ..sort((a, b) => (a['id'] as String).compareTo(b['id']));
    if (grants.isEmpty) return null;
    if (downloadsOnly) {
      grants.removeWhere((e) => !_downloadName(e['name']));
      if (grants.length != 1) throw '请在来源端共享一个明确的下载目录';
    }
    final names = <String>{};
    for (final g in grants) {
      final name = g['name'] is String && _component(g['name'])
          ? g['name'] as String
          : '目录';
      var label = name;
      for (var n = 2; !names.add(label.toLowerCase()); n++) {
        label = '$name ($n)';
      }
      g['label'] = label;
    }
    final plan = _hash(
      jsonEncode([
        for (final g in grants) [g['id'], g['label']],
      ]),
    ).substring(0, 32);
    return {
      'downloadsOnly': downloadsOnly,
      'folders': grants,
      'grant': grants.first['id'],
      'plan': plan,
      'name': grants.map((g) => g['label']).join('、'),
    };
  }

  Future<TaskEndpoint> _source(Entry q, String job) async {
    if (log[job]?['shared'] == true) {
      final scope = await _sharedScope(log[job]?['downloadsOnly'] == true);
      if (scope == null || scope['plan'] != log[job]!['root']) {
        throw FileTasks.revokedFolder;
      }
      return TaskEndpoint._shared(this, scope);
    }
    if (q['op'] == 'open' &&
        q['browse'] == true &&
        q['flow'] == null &&
        log[job] == null) {
      final plan = TaskPlan.parse(q['plan']);
      if (!plan.writes && !plan.needsDir) {
        final scope = await _sharedScope(q['downloadsOnly'] == true);
        if (scope != null) return TaskEndpoint._shared(this, scope);
      }
    }
    return this;
  }

  Future<void> _checkScope() async {
    if (_shared &&
        (await _sharedScope(root!['downloadsOnly'] == true))?['plan'] !=
            root!['plan']) {
      throw '共享目录已变更，请重新搜索';
    }
  }

  final FileTasks engine;
  DirectoryService get service => engine.service;
  ToolRegistry get tools => engine.book.tools;
  static const spec = ToolSpec.tasks;
  Entry? root;
  final Map<String, Entry> log;
  final Map<String, _TaskLease> _leases;
  final tickets =
      <
        String,
        ({String id, String key, _TaskLease lease, String peer, String session})
      >{};
  late final incoming = _IncomingTasks(this);
  bool writing = false;
  Entry get args => {
    'root': root!['grant'],
    'plan': root!['plan'],
    if (_shared) 'shared': true,
  };
  bool _valid(_TaskLease l) =>
      (root != null || l.shared) &&
      !engine.closed &&
      l.age.elapsed.inMinutes < 30 &&
      engine.enabled(l.peer) &&
      (l.flow == null ||
          engine.automation.permitted(l.peer, l.flow!, l.plan!)) &&
      tools.fileRevision(l.peer) == l.revision &&
      engine.live(l.peer)?.session == l.session;
  void expire() {
    _leases.removeWhere((_, l) => !_valid(l));
    tickets.removeWhere((_, r) => !_valid(r.lease) || _leases[r.id] != r.lease);
  }

  Future<void> pick() async {
    if (root != null || writing) return;
    final grant = await folders.invokeMapMethod<String, dynamic>('syncPick');
    if (grant == null) return;
    final Entry item = {
      'kind': 'root',
      'id': 'root',
      'grant': grant['id'],
      'name': grant['name'],
      'plan': _nonce(),
    };
    try {
      await engine.save(item);
      root = item;
      engine.changed();
    } catch (_) {
      await folders.invokeMethod('syncForget', {'root': grant['id']});
      rethrow;
    }
  }

  Future<void> forget() async {
    if (root == null || writing) throw '有操作进行中';
    final id = root!['grant'];
    _leases.clear();
    tickets.clear();
    tools.set(
      spec,
      '',
      tools.access(spec) == Access.deny ? Access.deny : Access.ask,
    );
    await folders.invokeMethod('syncForget', {'root': id});
    for (final key in tools.scopes(root!['plan']).toList()) {
      tools.forgetScope(key);
    }
    final previous = root!['plan'];
    root = null;
    await (await engine.database).delete(
      'journal',
      where: 'id=?',
      whereArgs: ['root'],
    );
    final auto = engine.automation;
    for (final grant in auto.permits.values.toList()) {
      if (grant['root'] == previous && auto.valid(grant)) {
        await auto.revoke(grant, notify: false);
      }
    }
    engine.changed();
  }

  Future<List<Entry>> scan([TaskPlan? plan]) async {
    if (_shared) {
      if (plan == null || plan.writes || plan.needsDir) throw '共享目录只允许读取';
      final grants = root!['folders'] as List<Entry>;
      final rows = <Entry>[];
      for (final g in grants) {
        final list = await folders.invokeListMethod<dynamic>('syncScan', {
          ...args,
          'root': g['id'],
          'includeModified': true,
          'keyword': plan.keyword,
          'metadataOnly': !plan.steps.any(
            const {'content', 'summary', 'collect', 'read'}.contains,
          ),
        });
        if (list == null) throw '共享目录不可用';
        for (final value in list) {
          final e = Entry.from(value);
          if (e['hash'] == 'dir') continue;
          if (grants.length > 1) e['path'] = '${g["label"]}/${e["path"]}';
          rows.add(e);
        }
      }
      return rows;
    }
    final list = await folders.invokeListMethod<dynamic>('syncScan', {
      ...args,
      'includeModified': true,
    });
    if (list == null) throw '目录已不可用';
    return list.map((e) => Entry.from(e)).toList();
  }

  Future<void> apply(String path, String expected, String hash) async {
    if (_shared) throw '共享目录只允许读取';
    if (!_relative(path)) throw '非法路径';
    if (await folders.invokeMethod<bool>('syncApply', {
          ...args,
          'path': path.split('/'),
          'expected': expected,
          'hash': hash,
        }) !=
        true) {
      throw '系统未完成写入';
    }
  }

  File blob(String hash) {
    if (!_digest(hash)) throw '摘要错误';
    return File('${service.lan.path}/sync/${root!["plan"]}/objects/$hash');
  }

  Future<void> verifyBlob(String hash) async {
    if ((await sha256.bind(blob(hash).openRead()).first).toString() != hash) {
      throw '恢复副本已损坏，保留原件';
    }
  }

  Future<Access> review(
    String peer,
    String detail,
    bool Function() check, {
    bool once = false,
    String? limited,
    String? acceptLabel,
    bool ongoing = false,
    bool changes = false,
  }) async {
    if (service.asking || !service.context.mounted || !check()) throw '审批不可用';
    service.asking = true;
    try {
      final expiry = Stopwatch()..start();
      final choice = await reviewTool(
        service.context,
        peer,
        () => expiry.elapsed.inSeconds < 60 && check(),
        detail,
        once ? null : spec,
        limited,
        acceptLabel,
        ongoing,
        changes,
      );
      if (choice == null || expiry.elapsed.inSeconds >= 60 || !check()) {
        throw '已拒绝或授权失效';
      }
      return choice;
    } finally {
      service.asking = false;
    }
  }

  Future<Entry> open(
    String peer,
    String session,
    String id,
    Entry q,
    bool Function() pending,
  ) async {
    final plan = TaskPlan.parse(q['plan']);
    final grant = root!['plan'];
    if (_shared && (plan.writes || plan.needsDir || q['flow'] != null)) {
      throw '共享目录只允许读取';
    }
    if (q['downloadsOnly'] == true && !_downloadName(root!['name'])) {
      throw '授权目录不是下载目录，请重新选择';
    }
    if (q['scope'] != null && q['scope'] != grant) {
      throw FileTasks.changedFolder;
    }
    final String? target = q['target'];
    if (target != null &&
        (!ToolRegistry.deviceKey(target) ||
            target == peer ||
            !plan.has('collect') ||
            plan.writes ||
            plan.needsDir ||
            plan.has('read') ||
            plan.has('summary') ||
            plan.has('content') ||
            !engine.enabled(target))) {
      throw '无权直传到此设备';
    }
    if (target != null && engine.live(target) == null) {
      // The controller can reconnect before the source. Do not retry
      // permission denials or any transfer that has already started.
      if (!service.lan.read().peers.any((p) => p.id == target && p.trusted)) {
        throw '来源与接收设备尚未配对';
      }
      for (var i = 0; i < 16 && engine.live(target) == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (!pending() || root?['plan'] != grant || !engine.enabled(target)) {
          throw '连接或权限已变化';
        }
      }
      if (engine.live(target) == null) throw '来源尚未连上接收设备';
    }
    final String? flow = q['flow'];
    if (flow != null &&
        (target != null ||
            !_taskId.hasMatch(flow) ||
            !engine.automation.permitted(peer, flow, plan))) {
      throw '工作流授权失效';
    }
    if (flow != null) {
      final g = engine.automation.permits['permit/$peer/$flow']!;
      if (g['primary'] != null &&
          (g['checkpoint'] == null || id != '$peer/${g["checkpoint"]}')) {
        throw '仅允许接管原任务';
      }
    }
    final previous = log[id];
    if (previous != null &&
        (previous['root'] != grant ||
            previous['target'] != target ||
            previous['flow'] != flow ||
            jsonEncode(previous['plan']) != jsonEncode(plan.wire))) {
      throw '授权目录或指令已变化';
    }
    if (previous == null && q['resume'] == true) throw '原始清单已失效';
    final existing = _leases[id];
    if (existing == null || !_valid(existing)) {
      final operation = plan.has('content')
          ? 'content'
          : plan.has('summary')
          ? 'summary'
          : target != null
          ? 'forward'
          : plan.has('collect')
          ? 'collect'
          : plan.has('read')
          ? 'read'
          : 'search';
      final key = 'scope/$grant/$operation/${target ?? '-'}/$peer';
      final scoped =
          !plan.writes &&
          !plan.needsDir &&
          !(plan.has('collect') && plan.has('read'));
      final recipient = target == null ? null : engine.live(target);
      final ordinary = tools.ordinaryTask(
        peer,
        session,
        shared: _shared,
        scoped: scoped,
        excerpts: plan.has('summary') || plan.has('content'),
        target: target,
        targetSession: recipient?.session,
      );
      if (flow == null &&
          !ordinary &&
          !(scoped && tools.permits(key)) &&
          (target != null ||
              plan.writes ||
              plan.needsDir ||
              plan.has('summary') ||
              plan.has('content') ||
              !tools.authorized(spec, peer, session))) {
        final revision = tools.fileRevision(peer);
        bool waiting() =>
            pending() &&
            root?['plan'] == grant &&
            tools.access(spec, peer) != Access.deny &&
            revision == tools.fileRevision(peer);
        final decision = await review(
          peer,
          '${target == null ? '' : '直接发送至 ${DeviceNames.text(target)}，控制端不接收文件。\n'}目录 · ${root!["name"]}\n${plan.label}\n文件名 · ${plan.keyword.isEmpty ? "全部" : plan.keyword}\n${plan.needsDir ? "目标子目录 · ${plan.folder}" : ""} ${plan.has("rename") ? "文件名前缀 · ${plan.prefix}" : ""}\n允许一次覆盖此计划内的全部匹配项，最多 1000 个文件。${plan.has('content') ? '\n正文含「${plan.term}」的文本将返回命中片段。' : ''}${plan.has('summary') ? '\n对方将获得文本摘要，并可在单独确认后将摘录提交给模型。' : ''}${plan.has('sort') ? '\n移动至 ${plan.folder}/扩展名/原路径，保留撤销记录。' : ''}',
          once: !scoped,
          changes: plan.writes,
          waiting,
          limited: scoped
              ? '允许一次仅覆盖本任务。连接或长期授权将允许该请求方在此目录对任意匹配文件执行相同操作${target == null ? '' : '，仅限上述目标'}，可在任务目录页撤销。'
              : null,
        );
        if (scoped &&
            (decision == Access.session || decision == Access.always)) {
          tools.remember(key, decision == Access.always);
        } else if (decision == Access.session &&
            !tools.grantSession(spec, peer, session)) {
          throw '连接已失效';
        }
      }
      _leases[id] = _TaskLease(
        peer,
        session,
        tools.fileRevision(peer),
        flow,
        plan,
      )..shared = _shared;
    }
    final lease = _leases[id]!;
    if (previous == null) {
      final pipeline = flow == null
          ? null
          : FlowSpec.read(
              engine.automation.permits['permit/$peer/$flow']!['spec'],
            ).pipeline;
      final list = plan.needsDir && !plan.writes ? <Entry>[] : await scan(plan);
      final rows = <Entry>[];
      final taken = plan.writes
          ? list.map((r) => (r['path'] as String).toLowerCase()).toSet()
          : <String>{};
      var processed = 0;
      for (final row in list) {
        final String path = row['path'];
        if (row['hash'] == 'dir' ||
            !path
                .split('/')
                .last
                .toLowerCase()
                .contains(plan.keyword.toLowerCase())) {
          continue;
        }
        if (!_validTaskRow(row)) throw '文件名无效或超限';
        if (pipeline != null && !pipeline.matches(row)) continue;
        if ((plan.has('sort') || plan.has('copy') || plan.has('move')) &&
            path.startsWith('${plan.folder}/')) {
          continue;
        }
        if (plan.writes && !plan.has('trash')) {
          final dest = plan.target(path);
          if (!taken.add(dest.toLowerCase())) {
            throw '目标已存在 · $dest';
          }
        }
        if (plan.has('content') || plan.has('summary')) {
          if (!textDocument(path) || row['size'] > 2 << 20) continue;
          if (plan.has('content')) {
            if (!pending() || !_valid(lease)) throw '授权失效';
            processed += row['size'] as int;
            if (processed > 128 << 20) {
              throw '本次正文搜索超过 128 MiB，请用文件名缩小范围';
            }
            final snippet = matchingExcerpt(await document(row), plan.term);
            if (snippet == null) continue;
            row['excerpt'] = snippet;
          }
        }
        rows.add(row);
        final limit = pipeline?.large == true ? 10000 : 1000;
        if (rows.length > limit) throw '超过 $limit 个文件，请缩小范围';
      }

      if (!pending() || !_valid(lease) || grant != root?['plan']) throw '授权失效';
      final Entry item = {
        'kind': 'source',
        if (q['downloadsOnly'] == true) 'downloadsOnly': true,
        if (_shared) 'shared': true,
        'flow': ?flow,
        'target': ?target,
        'id': id,
        'root': grant,
        'peer': peer,
        'plan': plan.wire,
        'stamp': _nonce(),
        'rows': rows,
        'changes': <String, dynamic>{},
      };
      await engine.save(item);
      log[id] = item;
      if (flow != null && plan.has('sort')) {
        final p = engine.automation.permits['permit/$peer/$flow']!;
        p['activeSort'] = id;
        await engine.save(p);
      }
    }
    if (!pending() || !_valid(lease)) throw '连接已改变';
    final item = log[id]!;
    engine.book.audit(spec, peer, '${plan.label} · ${item["rows"].length} 项');
    final reply = manifestPage(item, 0);
    reply['scope'] = grant;
    reply['folder'] = root!['name'];
    if (_shared) reply['shared'] = true;
    if (flow != null &&
        engine.automation.permits.values.any(
          (p) =>
              p['primary'] == peer &&
              p['original'] == flow &&
              engine.automation.valid(p),
        )) {
      reply['checkpoint'] = true;
    }
    return reply;
  }

  // A source may be shared by multiple planners. Serialize access to its
  // snapshot, then recheck the original connection, root and permissions.
  Future<void> _tail = Future.value();
  int _queued = 0;
  Future<void> serve(Entry e) async {
    final String peer = e['peer'];
    if (_queued >= 8) {
      if (!engine.closed) {
        service.lan.clip({
          'op': 'serve',
          'id': e['id'],
          'result': {'error': '任务目录正忙，请重试'},
        });
      }
      return;
    }
    final revision = tools.fileRevision(peer);
    final grant = root?['plan'];
    final prior = _tail;
    final ready = Completer<void>();
    _tail = ready.future;
    _queued++;
    try {
      await prior;
      if (engine.closed) return;
      if (revision != tools.fileRevision(peer) || grant != root?['plan']) {
        service.lan.clip({
          'op': 'serve',
          'id': e['id'],
          'result': {'error': '权限或目录已改变，请重新发起'},
        });
        return;
      }
      await _serve(e);
    } finally {
      _queued--;
      ready.complete();
    }
  }

  Future<void> _serve(Entry e) async {
    final String peer = e['peer'], session = e['session'], id = e['id'];
    final Entry request = e['request'];
    final lan = service.lan;
    bool pending() =>
        !engine.closed &&
        engine.live(peer)?.session == session &&
        engine.enabled(peer) &&
        lan.clip({'op': 'pending', 'id': id});
    Entry reply;
    File? staged;
    if (writing) {
      if (pending()) {
        lan.clip({
          'op': 'serve',
          'id': id,
          'result': {'error': '任务目录正忙，请重试'},
        });
      }
      return;
    }
    writing = true;
    try {
      await engine.database;
      if (!pending()) throw '文件任务已停用';

      final fetch = request['action'] == 'task_fetch';
      final ticket = fetch ? tickets.remove(request['root']) : null;
      final Entry q = fetch
          ? {'op': 'send', 'key': ticket?.key}
          : jsonDecode(request['query']);
      if (!fetch && (!_taskId.hasMatch(q['id']) || q['op'] == 'send')) {
        throw '无效请求';
      }
      final job = fetch ? ticket?.id ?? '' : '$peer/${q["id"]}';
      final source = await _source(q, job);
      if (!pending()) throw '连接或权限已改变';
      if (['link', 'replica'].contains(q['op'])) {
        reply = await engine.collaboration.serve(peer, q, pending);
      } else if ([
        'authorizeFlow',
        'previewFlow',
        'dropFlow',
        'flowStatus',
        'flowRevoked',
      ].contains(q['op'])) {
        reply = await engine.automation.request(peer, q, pending);
      } else if (q['op'] == 'claimSort') {
        reply = await engine.automation.claim(peer, q, pending);
      } else if (['takeover', 'manageFlow'].contains(q['op'])) {
        reply = await engine.dispatch.serve(peer, q, pending);
      } else if (['handoff', 'watch', 'control'].contains(q['op'])) {
        reply = await engine.handleConversation(peer, q, pending);
      } else if (['deliver', 'track', 'halt'].contains(q['op'])) {
        reply = await incoming.handle(peer, session, q, pending);
      } else if ([
        'folderPull',
        'folderTrack',
        'folderCancel',
      ].contains(q['op'])) {
        reply = await incoming.folderRequest(peer, session, q, pending);
      } else if (source.root == null) {
        throw q['browse'] == true ? '请先在来源设备的文件管理中授权共享目录' : '请先在来源设备授权可读写的任务目录';
      } else if (q['op'] == 'undo') {
        reply = await undo(job, peer, q, pending);
      } else if (q['op'] == 'open') {
        reply = await source.open(peer, session, job, q, pending);
      } else {
        final l = _leases[job];
        final item = log[job];
        if (l == null ||
            item == null ||
            (fetch
                ? (ticket?.peer != peer || ticket?.session != session)
                : l.peer != peer) ||
            !_valid(l) ||
            item['root'] != source.root!['plan']) {
          throw '任务许可已失效';
        }
        void check() {
          if (!pending() ||
              !_valid(l) ||
              _leases[job] != l ||
              item['target'] != null && !engine.enabled(item['target'])) {
            throw '授权已撤销';
          }
        }

        final plan = TaskPlan.parse(item['plan']);
        final row = q['key'] == null
            ? null
            : List<Entry>.from(item['rows'])
                  .where((r) => _fingerprint(r) == q['key'])
                  .firstOrNull;
        if (q['op'] == 'checkpoint' &&
            l.flow != null &&
            item['stamp'] == q['stamp']) {
          check();
          final grant = engine.automation.permits['permit/$peer/${l.flow}']!;
          final spec = FlowSpec.read(grant['spec']);
          final selected = List<int>.from(q['selection']);
          if (grant['primary'] != null ||
              !spec.portable ||
              item['retired'] == true ||
              selected.isEmpty ||
              selected.length > spec.pipeline.capacity ||
              selected.any((i) => i < 0 || i >= item['rows'].length) ||
              selected.toSet().length != selected.length ||
              item['selection'] != null &&
                  jsonEncode(item['selection']) != jsonEncode(selected)) {
            throw '接管清单无效';
          }
          item['selection'] = selected;
          item.remove('paused');
          await engine.save(item);
          check();
          grant['activeSort'] = job;
          await engine.save(grant);
          reply = {'done': true};
        } else if (q['op'] == 'releaseCheckpoint' &&
            l.flow != null &&
            item['stamp'] == q['stamp']) {
          check();
          item[q['pause'] == true ? 'paused' : 'retired'] = true;
          await engine.save(item);
          reply = {'done': true};
        } else if (q['op'] == 'page' && q['stamp'] == item['stamp']) {
          reply = manifestPage(item, q['offset']);
        } else if (q['op'] == 'sort' && plan.has('sort')) {
          reply = await sortBatch(
            item,
            plan,
            List<String>.from(q['keys']),
            check,
          );
        } else if (q['op'] == 'mkdir' && plan.needsDir) {
          final existing = (await scan())
              .where((r) => r['path'] == plan.folder)
              .firstOrNull;
          check();
          if (existing == null) {
            await apply(plan.folder, '', 'dir');
          } else if (existing['hash'] != 'dir') {
            throw '目录与文件重名';
          }
          reply = {'done': true, 'message': '目录已就绪 · ${plan.folder}'};
        } else if (row == null) {
          throw '文件不在已批准清单内';
        } else if (q['op'] == 'change' && plan.writes && !plan.has('sort')) {
          if (plan.has('trash') && !l.trashApproved) {
            await review(
              peer,
              '允许将下列匹配项移到可恢复的回收站？\n${(item["rows"] as List).map((r) => r["path"]).join("\n")}',
              () => pending() && _valid(l),
              once: true,
              changes: true,
            );
            l.trashApproved = true;
          }
          await change(item, row, plan, check);
          reply = {
            'done': true,
            'message':
                '${row["path"]} → ${plan.has("trash") ? "回收站" : plan.target(row["path"])}',
          };
        } else if (q['op'] == 'summary' && plan.has('summary')) {
          final value = await source.document(row);
          check();
          reply = {
            'done': true,
            'message': '${row["path"]}\n${documentBrief(value)}',
          };
        } else if (q['op'] == 'read' && plan.has('read')) {
          if (RegExp(
            r'\.(png|jpe?g|webp|gif)$',
            caseSensitive: false,
          ).hasMatch(row['path'])) {
            if (row['size'] > 16 << 20) throw '图片超过 16 MiB，请下载后查看';
            final preview = await previewFile(
              source.blob(row['hash']),
              row['path'],
            );
            check();
            reply = {'done': true, 'message': '图片缩略图', ...preview};
          } else {
            if (!RegExp(
              r'\.(txt|md|csv|json|log)$',
              caseSensitive: false,
            ).hasMatch(row['path'])) {
              throw '只支持文本预览';
            }
            final bytes = await source
                .blob(row['hash'])
                .openRead(0, min(4096, row['size'] as int))
                .expand((b) => b)
                .toList();
            check();
            reply = {
              'done': true,
              'message':
                  '${row["path"]}\n${utf8.decode(bytes, allowMalformed: true)}',
            };
          }
        } else if (q['op'] == 'validate' && item['target'] != null) {
          check();
          reply = {'valid': true};
        } else if (q['op'] == 'fetch' && plan.has('collect')) {
          if (tickets.length > 128) throw '过多待传输文件';
          final key = _nonce();
          final String recipient = item['target'] ?? peer;
          final other = engine.live(recipient);
          if (other == null || !engine.enabled(recipient)) throw '目标已离线或权限已撤销';
          tickets[key] = (
            id: job,
            key: q['key'] as String,
            lease: l,
            peer: recipient,
            session: other.session,
          );
          reply = {'ticket': key};
        } else if (fetch &&
            ticket?.lease == l &&
            plan.has('collect') &&
            FilePermit.listEqualsName(
              request['path'],
              row['path'].split('/').last,
            ) &&
            request['query'] == row['size'].toString()) {
          final key = _nonce();
          staged = File('${lan.path}/outbox/$key');
          await staged.parent.create(recursive: true);
          await source.blob(row['hash']).copy(staged.path);
          check();
          reply = {'token': key};
        } else {
          throw '越权请求';
        }
        check();
      }
      if (source._shared) {
        await source._checkScope();
        final active = _leases[job];
        if (active == null || !_valid(active) || !pending()) throw '连接或权限已改变';
      }
    } catch (error) {
      reply = {'error': taskProblem(error)};
      if (!engine.closed) {
        engine.book.audit(spec, peer, '任务拒绝 · ${reply["error"]}');
      }
    } finally {
      writing = false;
      engine.changed();
    }
    final sent =
        !engine.closed && lan.clip({'op': 'serve', 'id': id, 'result': reply});
    if (staged != null && (!sent || reply['token'] == null)) {
      try {
        await staged.delete();
      } on FileSystemException {
        /* closed */
      }
    }
  }

  // Journal before changing either name. A move commits the new verified
  // file first. Even if the process dies, the original bytes remain pinned.
  Future<void> change(
    Entry item,
    Entry row,
    TaskPlan plan,
    void Function() check,
  ) async {
    final String path = row['path'], hash = row['hash'];
    final key = _fingerprint(row);
    final to = plan.target(path);
    final changes = item['changes'] as Map;
    final Entry? prior = changes[key];
    if (prior?['state'] == 'restored') throw '此操作已撤销，无法重复执行';
    if (prior?['state'] == 'complete') return;
    await verifyBlob(hash);
    final list = await scan();
    Entry? find(String path) =>
        list.where((r) => r['path'] == path).firstOrNull;
    final source = find(path);
    final dest = find(to);
    final copy = plan.has('copy');
    if (source == null &&
        prior?['state'] == 'removing' &&
        (to.isEmpty || dest?['hash'] == hash)) {
      prior!['state'] = 'complete';
      await engine.save(item);
      return;
    }
    if (source?['hash'] != hash) throw '原文件已改变 · $path';
    if (dest != null && (prior == null || dest['hash'] != hash)) {
      throw '目标冲突 · $to';
    }
    final Entry entry =
        prior ??
        {
          'path': path,
          'to': to,
          'hash': hash,
          'copy': copy,
          'state': 'prepared',
        };
    changes[key] = entry;
    await engine.save(item);
    if (to.isNotEmpty && dest == null) {
      check();
      await apply(to, '', hash);
      entry['state'] = 'created';
      await engine.save(item);
    }
    if (!copy) {
      if (to.isNotEmpty &&
          !(await scan()).any((r) => r['path'] == to && r['hash'] == hash)) {
        throw '目标校验未通过，已保留原件';
      }
      entry['state'] = 'removing';
      await engine.save(item);
      check();
      await apply(path, hash, '');
    }
    entry['state'] = 'complete';
    await engine.save(item);
    engine.book.audit(spec, item['peer'], '$path → ${to.isEmpty ? "回收站" : to}');
  }

  Future<void> restore(Entry item, Entry change) async {
    if (writing ||
        root == null ||
        root!['plan'] != item['root'] ||
        change['state'] == 'restored') {
      throw '恢复不可用';
    }
    writing = true;
    try {
      final String path = change['path'],
          to = change['to'],
          hash = change['hash'];
      final rows = await scan();
      Entry? file(String s) => rows.where((r) => r['path'] == s).firstOrNull;
      if (file(path) != null && file(path)!['hash'] != hash) {
        throw '原位置已被占用，未覆盖';
      }
      if (to.isNotEmpty && file(to) != null && file(to)!['hash'] != hash) {
        throw '目标已更改，未覆盖';
      }
      await verifyBlob(hash);
      if (file(path) == null) {
        await apply(path, '', hash);
        if (!(await scan()).any(
          (r) => r['path'] == path && r['hash'] == hash,
        )) {
          throw '恢复校验未通过';
        }
      }
      if (to.isNotEmpty && file(to) != null && change['state'] != 'prepared') {
        await apply(to, hash, '');
      }
      change['state'] = 'restored';
      await engine.save(item);
      _leases.remove(item['id']);
      engine.book.audit(spec, item['peer'], '已恢复 · $path');
    } finally {
      writing = false;
      engine.changed();
    }
  }
}
