part of 'conversations.dart';

/// A device is identified by its Iroh identity, never by a mutable display name.
class ExecutionLocation {
  ExecutionLocation(this.book);
  final Conversations book;
  AgentMesh get mesh => book.agents.mesh;
  String local = '';
  String get self => local.isEmpty ? book.agents.site : local;
  final _runs = <String, Json>{};
  final _caps = <String, DeviceCapabilities>{};
  final _advertised = <String, (String, DateTime)>{};
  int _version = 0;
  _Subscription? _watch;
  final actions = <String, Json>{};
  final policies = <String, String>{};
  final _appPeers = <String>{};
  Future<bool?> Function(Json, bool Function())? dispatchOpen;
  final _checking = <String>{};
  Future<void> Function(Json)? recoverFile;
  DateTime _nextCheck = DateTime(0);
  final _ports = <String, AgentPort>{};
  final _pending = <String>{};
  final _cancel = <String>{};
  bool get hosting => _pending.isNotEmpty;
  Future<String?> Function(String, String, Json?, void Function())? tools;
  AgentPort Function()? portFactory;
  String? _outbound;
  bool cancel() {
    final id = _outbound;
    if (id == null) return false;
    _cancel.add(id);
    _watch?.wake();
    return true;
  }

  void identify(String id) {
    if (local == id) return;
    local = id;
    for (final t in book.topics) {
      if (t.execution == book.agents.site) t.execution = id;
      if (t.creator == book.agents.site) t.creator = id;
    }
  }

  Json encode() => {
    'local': local,
    'runs': _runs,
    'opens': actions,
    'policies': policies,
    'services': book.services._published,
    'appPeers': _appPeers.toList(),
  };
  void restore(Json? data) {
    if (data == null) return;
    _appPeers.addAll(List<String>.from(data['appPeers'] ?? []));
    book.services._published.addAll(
      Map<String, Json>.from(data['services'] ?? {}),
    );
    policies.addAll(Map<String, String>.from(data['policies'] ?? {}));
    actions.addAll(Map<String, Json>.from(data['opens'] ?? {}));
    for (final r in actions.values) {
      if (r['state'] == 'dispatching') r['state'] = 'unknown';
      if (r['state'] == 'sending') {
        r['state'] = r['path'] is List ? 'paused' : 'interrupted';
      }
      if (r['state'] == 'checking' && r['submitted'] != true) {
        r['state'] = 'interrupted';
      }
    }
    local = data['local'] ?? '';
    for (final e in (data['runs'] as Json).entries) {
      final Json row = e.value;
      // No replay after a crash between a side effect and its acknowledgement.
      if (row['busy'] == true) {
        final job = _actionFor(e.key);
        if (job != null) {
          row['recovering'] = true;
          _reconcile(row, job);
        } else {
          row.addAll({
            'busy': false,
            'status': 'error',
            'error': '执行端已重启，请核对任务记录',
          });
        }
      }
      _runs[e.key] = row;
    }
  }

  Json? _actionFor(String token) {
    final step = sha256.convert(utf8.encode(token)).toString();
    return actions.values
        .where((j) => j['incoming'] == false && j['step'] == step)
        .singleOrNull;
  }

  // A restored run only observes its original step, never re-runs the prompt.
  void _reconcile(Json row, Json job) {
    final done = RemoteActions.terminal.contains(job['state']);
    final text = RemoteActions.outcome(job);
    if (row['text'] == text && row['busy'] == !done) return;
    row.addAll({
      'busy': !done,
      'status': done ? 'complete' : 'streaming',
      'text': text,
      'summary': text,
      'seq': (row['seq'] ?? 0) + 1,
    });
  }

  void forget(String peer) {
    _appPeers.remove(peer);
    policies.remove(peer);
    book.services._published.removeWhere((_, v) => v['peer'] == peer);
    for (final t in book.topics) {
      t.lastChoice = null;
    }
    for (final job in actions.values) {
      if (job['peer'] == peer || job['from'] == peer) {
        if (!RemoteActions.terminal.contains(job['state'])) {
          job['state'] = 'revoked';
        }
      }
    }
    actions.removeWhere((_, r) => r['peer'] == peer || r['from'] == peer);
    for (final key
        in _runs.keys.where((k) => k.startsWith('$peer/')).toList()) {
      _runs.remove(key)?['busy'] = false;
      _ports[key]?.agent({'action': 'cancel'});
    }
  }

  void close() {
    _watch?.wake();
    for (final p in _ports.values.whereType<NativeAgent>()) {
      p.close();
    }
    _ports.clear();
  }

  bool remote(Topic t) =>
      t.execution.isNotEmpty &&
      t.execution != self &&
      t.execution != book.agents.site;
  String name(String? id, [String? snapshot]) {
    if (id == null || id.isEmpty || id == self || id == book.agents.site) {
      return '本机';
    }
    final live = mesh.online[id];
    if (live != null && (live.modelName.isNotEmpty || live.alias != null)) {
      return live.cardName;
    }
    final label = DeviceNames.text(id);
    return label.startsWith('设备 ·') &&
            snapshot != null &&
            snapshot.isNotEmpty &&
            snapshot != '本机'
        ? '$snapshot · ${DeviceNames.suffix(id)}'
        : label;
  }

  void bind(Topic t) {
    final id = t.agentId;
    if (id == null || t.route?['peer'] != null) return;
    final agent = book.agents.body(id);
    if (agent != null && t.route == null) {
      t.route = {...agent, 'id': id, 'profile': agent['model']};
      if (book.find(t.profileId) == null) t.profileId = agent['model'];
    }
  }

  void configure(Topic t) {
    if (t.route?['peer'] != null) return;
    t.agentId = t.route?['id'];
    t.agentName = t.route?['label'];
    if (t.messages.isEmpty && !t.explicitExecutor) {
      t.execution = t.route?['executor'] ?? '';
    }
    t.remoteModel = null;
    t.remoteLabel = remote(t) ? book.find(t.profileId)?.model : null;
  }

  void select(Topic t, String id, {Json? offer}) {
    if (t.busy || book.active == t) throw '等待当前回答结束后再切换';
    t.execution = id.isEmpty ? self : id;
    t.explicitExecutor = true;
    t.automatic = false;
    t.lastChoice = null;
    t.sharedModel = null;
    t.remoteModel = offer?['id'];
    t.remoteLabel = offer?['model'];
    if (offer != null) {
      final key = offer['id'] as String;
      t.agentId = key.startsWith('a:') ? key : null;
      t.agentName = t.agentId == null ? null : offer['label'];
      t.route = t.agentId == null
          ? null
          : {
              ...?book.agents.body(key),
              'id': key,
              'label': offer['label'],
              'tools': offer['tools'] == true,
            };
    } else if (!remote(t)) {
      t.route = null;
      bind(t);
      if (t.route == null) {
        t.agentId = null;
        t.agentName = null;
      }
      t.profileId =
          t.route?['model'] ?? (book.find(t.profileId)?.id ?? book.defaultId);
    }
    t.target = '';
    t.filePeers = [];
    t.autoTools = true;
    if (t.messages.isNotEmpty) book.replica.touch(t);
    book.save();
  }

  void stamp(Topic t, Turn m) {
    if (t.creator.isEmpty) {
      t.creator = self;
      t.creatorName = DeviceNames.localName;
    }
    if (t.execution.isEmpty) t.execution = self;
    t.agentId ??= t.route?['id'];
    m.origin = {
      'creator': t.creator,
      'createdName': t.creatorName,
      'sender': self,
      'senderName': DeviceNames.localName,
      'executor': t.execution,
      'executorName':
          mesh.online[t.execution]?.name ??
          (remote(t) ? '' : DeviceNames.localName),
      'agent': ?t.agentId,
      'agentName': ?t.agentName,
      'model':
          ?t.remoteModel ?? (t.profileId.isEmpty ? null : 'm:${t.profileId}'),
      'modelName':
          ?t.sharedModel?['label'] ??
          t.remoteLabel ??
          book.find(t.profileId)?.model,
      if (t.sharedModel != null) 'modelPeer': t.sharedModel!['peer'],
    };
  }

  static final ref = RegExp(r'@\[([^\]\n]{1,100})\]\(([a-f0-9]{64})\)');
  static String render(String system) =>
      system.replaceAllMapped(ref, (m) => '@${m[1]}');
  String scoped(String text, Json? agent) {
    if (agent?['tools'] != true || text.contains('@')) return text;
    final refs = ref.allMatches(agent?['system'] ?? '').toList();
    if (refs.isEmpty) return text;
    final hit = refs.where((r) => text.contains(r[1]!)).toList();
    final chosen = hit.isEmpty ? refs : hit;
    if (chosen.length != 1) return text;
    return '@${chosen.single[2]} $text';
  }

  Future<List<Json>> offers(String id) async {
    final peer = mesh.online[id];
    if (peer == null) throw '执行设备离线';
    final result = await mesh.call(peer, {'op': 'executors'});
    return List<Json>.from(result['items']);
  }

  bool allowed(String id, String resource) {
    final peer = mesh.online[id];
    return peer != null &&
        (book.tools.allGranted(id, peer.session) ||
            mesh.grants[id]?.contains(resource) == true);
  }

  Future<Json> receive(String peer, Json q) async {
    if (q['op'] == 'executors') {
      return {
        'items': [
          for (final key in [
            ...book.agents.agents,
            for (final p in book.profiles) 'm:${p.id}',
          ])
            if (allowed(peer, key) &&
                mesh.profile(key) != null &&
                readyModel(mesh.profile(key)!))
              {
                'id': key,
                'model': mesh.profile(key)!.model,
                'label':
                    book.agents.body(key)?['label'] ?? mesh.profile(key)!.label,
                'tools':
                    book.agents.body(key)?['tools'] == true &&
                    book.tools.allGranted(peer, mesh.online[peer]!.session),
                'rev': book.agents.version(key),
                'stamp': mesh.stamp(key, mesh.profile(key)!),
                'load': load,
              },
        ],
      };
    }
    final String id = q['run'];
    if (!ConversationReplica._key.hasMatch(id)) throw '执行标识无效';
    final token = '$peer/$id';
    final String resource = q['resource'];
    final p = mesh.profile(resource);
    if (p == null || !allowed(peer, resource)) return {'denied': true};
    final stamp = mesh.stamp(resource, p);
    if (q['op'] == 'execute' && q['stamp'] != null && q['stamp'] != stamp) {
      return {'denied': true};
    }
    final existing = _runs[token];
    final signature = q['op'] == 'execute'
        ? sha256
              .convert(
                utf8.encode(
                  jsonEncode([
                    q['question'],
                    q['history'],
                    q['target'],
                    q['tools'],
                  ]),
                ),
              )
              .toString()
        : null;
    if (existing != null) {
      if (signature != null && signature != existing['signature'] ||
          existing['resource'] != resource ||
          existing['stamp'] != stamp) {
        return {'denied': true};
      }
      if (existing['recovering'] == true && existing['busy'] == true) {
        final job = _actionFor(token);
        if (job == null) return {'missing': true};
        _reconcile(existing, job);
        if (q['op'] == 'stopRun' && existing['busy'] == true) {
          await cancelOpen(job);
        }
      }
      if (q['op'] == 'stopRun' && existing['busy'] == true) {
        existing.addAll({'busy': false, 'status': 'cancelled'});
        _ports[token]?.agent({'action': 'cancel'});
        await book.save();
      }
      return _result(existing);
    }
    if (q['op'] != 'execute') return {'missing': true};
    if (_pending.length >= 3 || _pending.any((k) => k.startsWith('$peer/'))) {
      return {'error': '执行设备繁忙'};
    }
    final String question = q['question'];
    final String scope = q['target'] ?? '';
    if (scope.isNotEmpty && !ToolRegistry.deviceKey(scope)) throw '目标设备无效';
    final history = List.from(q['history']);
    if (question.isEmpty ||
        question.length > 8192 ||
        history.length > 20 ||
        history.any(
          (v) => v is! List || v.length != 2 || v.any((s) => s is! String),
        )) {
      throw '无效的请求';
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    _runs.removeWhere(
      (k, v) => v['busy'] != true && now - v['time'] > 86400000,
    );
    if (_runs.length >= 256) return {'error': '执行记录已满，请稍后重试'};
    final row = _runs[token] = {
      'signature': signature,
      'seq': 0,
      'resource': resource,
      'stamp': stamp,
      'time': now,
      'busy': true,
      'status': 'starting',
      'text': '',
      'chunks': 0,
    };
    _pending.add(token);
    unawaited(
      _run(token, peer, p, row, question, history, q['tools'] == true, scope),
    );
    return _result(row);
  }

  Json _result(Json row) => {
    'seq': row['seq'] ?? 0,
    'busy': row['busy'],
    'run': {
      for (final k in [
        'status',
        'text',
        'chunks',
        'error',
        'elapsed_ms',
        'tokens',
        'output_tokens',
        'summary',
      ])
        k: row[k],
      'tool': '',
    },
  };

  Future<void> _run(
    String token,
    String peer,
    Profile p,
    Json row,
    String question,
    List history,
    bool useTools,
    String scope,
  ) async {
    final String resource = row['resource'];
    final pub = _Publisher(this, peer, token.split('/').last, row);
    void progress(String message) {
      if (row['busy'] != true) return;
      row.addAll({
        'status': 'streaming',
        'text': message,
        'summary': '跨设备任务',
        'chunks': (row['chunks'] as int) + 1,
      });
      pub.changed();
    }

    final started = Stopwatch()..start();
    final session = mesh.online[peer]!.session;
    final persistent =
        book.tools.allGranted(peer, session) &&
        !book.tools.askPeers.contains(peer);
    void check() {
      if (book._closed ||
          row['busy'] != true ||
          book.warning != null ||
          mesh.stamp(resource, p) != row['stamp'] ||
          started.elapsed.inMinutes >= 15 ||
          (mesh.online.containsKey(peer)
              ? !allowed(peer, resource)
              : !persistent) ||
          persistent && book.tools.askPeers.contains(peer)) {
        throw '已停止';
      }
    }

    try {
      await book.save();
      check();
      final agent = book.agents.body(resource);
      final key = p.local ? 'abox-loopback' : await book.token(p);
      check();
      if (key == null || key.isEmpty) throw '模型未配置';
      if (useTools &&
          agent?['tools'] == true &&
          tools != null &&
          book.tools.allGranted(peer, session)) {
        final result = await tools!(peer, question, {
          ...agent!,
          'scope': scope,
          'run': sha256.convert(utf8.encode(token)).toString(),
          'progress': progress,
        }, check);
        check();
        if (result != null) {
          final job = _actionFor(token);
          row.addAll({
            'text': result,
            'summary': job == null
                ? '设备操作详情仅在发起端显示'
                : RemoteActions.outcome(job),
            'status': 'complete',
            'chunks': 1,
          });
          return;
        }
      }
      final port = _ports[token] = portFactory?.call() ?? NativeAgent.open();
      if (!port.agent(book.chatRequest(p, key, question, history, agent))) {
        throw '无法启动';
      }
      while (true) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        check();
        final state = port.agentState();
        if (state == null) throw '执行中断';
        final Json run = state['run'];
        if (utf8.encode(run['text']).length > 180000) throw '回答过长';
        final changed =
            row['text'] != run['text'] || row['status'] != run['status'];
        for (final k in [
          'status',
          'text',
          'chunks',
          'elapsed_ms',
          'tokens',
          'output_tokens',
        ]) {
          row[k] = run[k];
        }
        if (changed && state['busy'] == true) pub.changed();
        if (state['busy'] != true) {
          if (run['status'] != 'complete') throw '模型未完成';
          break;
        }
      }
    } catch (_) {
      if (row['status'] != 'cancelled') {
        row.addAll({'status': 'error', 'error': '远程执行失败，请检查模型、设备连接和授权'});
      }
    } finally {
      final port = _ports.remove(token);
      if (port is NativeAgent && !book._closed) port.close();
      row['busy'] = false;
      _pending.remove(token);
      if (!book._closed) {
        await book.save();
        pub.changed();
      }
    }
  }

  void resume() {
    for (final t in book.topics) {
      final m = t.messages.lastOrNull;
      if (m == null ||
          m.status != 'reconnecting' ||
          m.sender != self ||
          m.executor == null ||
          m.executor == self) {
        continue;
      }
      book.active = t;
      unawaited(
        submit(t, m, [], resume: true).whenComplete(() {
          if (book.active == t) book._finish();
        }),
      );
      break;
    }
  }

  Future<void> submit(
    Topic t,
    Turn m,
    List<List<String>> history, {
    bool resume = false,
    String? expectedStamp,
  }) async {
    final id = m.id;
    final executor = m.executor!;
    _outbound = id;
    final clock = Stopwatch()..start();
    var accepted = resume;
    final String key =
        m.origin?['agent'] ??
        m.origin?['model'] ??
        t.agentId ??
        t.remoteModel ??
        'm:${t.profileId}';
    final watch = _watch = _Subscription(executor, id, key);
    final scope = t.target;
    final question = m.question;
    try {
      await book.save();
      if (book.warning != null) throw '保存失败';
      if (!resume &&
          utf8.encode(jsonEncode([question, history])).length > 126 * 1024) {
        throw '上下文过长，请缩短后重试';
      }
      while (!book._closed &&
          book.active == t &&
          clock.elapsed.inMinutes < 15) {
        // A concurrent sync may change the next turn's execution location.
        // Retrying this turn must never disclose it to another peer.
        final peer = mesh.online[executor];
        if (peer == null && !accepted && clock.elapsed.inSeconds < 1) {
          throw '执行设备离线，请重连或切换到本机';
        }
        Json? r = peer != null && !_cancel.contains(id) ? watch.take() : null;
        if (peer != null && r == null) {
          try {
            r = await mesh.call(peer, {
              'op': _cancel.contains(id)
                  ? 'stopRun'
                  : accepted
                  ? 'readRun'
                  : 'execute',
              'run': id,
              'resource': key,
              if (!accepted) ...{
                'stamp': ?expectedStamp,
                'question': question,
                'history': history,
                'tools': t.autoTools && !question.contains('【知识库摘录】'),
                'target': scope,
              },
            });
          } catch (_) {
            if (_cancel.contains(id)) throw '取消未确认，请重连查看';
          }
        }
        if (book._closed || book.active != t) return;
        if (r == null) {
          if (_cancel.contains(id)) throw '取消未确认，请重连查看';
          m.status = 'reconnecting';
        } else {
          if (r['denied'] == true) throw '执行权限已撤销或配置已变更';
          if (r['missing'] == true) throw '执行记录已过期或未收到请求';
          if (r['run'] == null) throw '执行端繁忙或请求无效';
          accepted = true;
          final int seq = r['seq'] ?? 0;
          if (watch.pending != null && watch.seq > seq && r['busy'] == true) {
            continue;
          }
          watch.seq = seq;
          watch.text = r['run']['text'];
          m.update(r['run']);
          m.summary = r['run']['summary'];
          if (r['busy'] != true) return;
        }
        book.refreshAgents();
        if (peer == null) watch.take();
        if (!_cancel.contains(id)) {
          await watch.wait(Duration(milliseconds: r == null ? 1000 : 4000));
        }
      }
      throw '执行超时';
    } catch (e) {
      m.status = 'error';
      m.error = e is String ? e : '无法连接执行设备';
    } finally {
      if (_watch == watch) _watch = null;
      _outbound = null;
      _cancel.remove(id);
    }
  }
}
