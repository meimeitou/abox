part of 'conversations.dart';

typedef AgentRequest = Future<Json> Function(Peer, Json);

const agentSyncNotice =
    '双方将同步智能体、提示词、模型和供应商密钥。对方可独立使用密钥，修改和删除会同步到其他已开启的设备。关闭后保留已收到的配置和密钥。';

enum ConfigSyncStatus {
  off,
  offline,
  waiting,
  checking,
  pending,
  conflict,
  remoteConflict,
  failed,
  synced,
}

class AgentMesh {
  AgentMesh(this.book, this.settings);
  final Conversations book;
  final AgentSettings settings;
  AgentRequest? transport;
  final online = <String, Peer>{};
  final _polling = <String>{};
  final _next = <String, DateTime>{};
  final _seen = <String, Json>{};
  final _waiting = <String>{};
  final _remoteConflict = <String>{};
  final _failures = <String, String>{};
  final _manual = <String>{};
  final _invite = <String>{};
  final _asked = <String>{};
  final _refused = <String>{};
  Future<bool> Function(String peer, bool Function() valid)? reviewSync;

  bool busy(String id) => _manual.contains(id);
  String? error(String id) => _failures[id];
  bool get enabled =>
      !book.loading && !book.storageUnavailable && !book._closed;
  ConfigSyncStatus status(String id) {
    if (!settings.peers.contains(id)) return ConfigSyncStatus.off;
    if (!online.containsKey(id)) return ConfigSyncStatus.offline;
    if (busy(id)) return ConfigSyncStatus.checking;
    if (_failures.containsKey(id)) return ConfigSyncStatus.failed;
    if (_waiting.contains(id)) return ConfigSyncStatus.waiting;
    final seen = _seen[id];
    if (seen == null) return ConfigSyncStatus.checking;
    if (settings.conflicts.keys.any(seen.containsKey)) {
      return ConfigSyncStatus.conflict;
    }
    if (!mapEquals(seen, settings.index)) return ConfigSyncStatus.pending;
    return _remoteConflict.contains(id)
        ? ConfigSyncStatus.remoteConflict
        : ConfigSyncStatus.synced;
  }

  void _reset(String id) {
    _generation[id] = (_generation[id] ?? 0) + 1;
    _next.remove(id);
    _seen.remove(id);
    _remoteConflict.remove(id);
    _waiting.remove(id);
    _failures.remove(id);
    _invite.remove(id);
    _manual.remove(id);
  }

  final discovered = <String, List<Json>>{};
  // Grants bind a session, a specific resource and its current configuration.
  // Only the sync opt-in survives a reconnect.
  final grants = <String, Set<String>>{};
  final _hosts = <String, _Hosted>{};
  final _generation = <String, int>{};
  void changed() {
    if (!book._closed) book.refreshAgents();
  }

  void connections(List<Peer> peers, AgentRequest send) {
    transport = send;
    final live = {
      for (final p in peers)
        if (p.connected && p.trusted && p.session.isNotEmpty) p.id: p,
    };
    for (final p in online.values.toList()) {
      if (live[p.id]?.session != p.session) disconnect(p.id);
    }
    online.addAll(live);
    if (book.loading || book.storageUnavailable) return;
    final now = DateTime.now();
    for (final p in live.values) {
      if (!settings.peers.contains(p.id) ||
          (_next[p.id]?.isAfter(now) ?? false)) {
        continue;
      }
      unawaited(refresh(p.id));
    }
    for (final e in _hosts.entries.toList()) {
      if (now.difference(e.value.touched).inSeconds > 20) _stop(e.key);
    }
  }

  void disconnect(String id) {
    online.remove(id);
    book.execution._caps.remove(id);
    book.execution._advertised.remove(id);
    book.execution._watch?.wake();
    grants.remove(id);
    discovered.remove(id);
    _reset(id);
    _asked.remove(id);
    _refused.remove(id);
    _stop(id);
  }

  void stop() {
    for (final id in online.keys.toList()) {
      disconnect(id);
    }
    transport = null;
  }

  void _stop(String peer) {
    _hosts.remove(peer)?.close();
  }

  void invalidate(String id) {
    book.services.invalidate(id);
    for (final e in grants.entries) {
      final ids = e.value
          .where(
            (v) =>
                v == id ||
                (id.startsWith('m:') &&
                    settings.body(v)?['model'] == id.substring(2)),
          )
          .toList();
      for (final target in ids) {
        grant(e.key, target, false, notify: false);
      }
    }
  }

  void grant(String peer, String id, bool allow, {bool notify = true}) {
    if (!online.containsKey(peer)) return;
    final set = grants.putIfAbsent(peer, () => {});
    if (allow) {
      final p = profile(id);
      if (p == null ||
          settings.body(id) == null ||
          settings.body('m:${p.id}') == null) {
        return;
      }
      set.add(id);
    } else {
      set.remove(id);
      if (_hosts[peer]?.resource == id) _stop(peer);
    }
    if (notify) changed();
  }

  void sync(String peer, bool on, {bool invite = true}) {
    _reset(peer);
    if (on) {
      settings.syncOff.remove(peer);
      settings.peers.add(peer);
      _refused.remove(peer);
      if (invite) _invite.add(peer);
      unawaited(refresh(peer, manual: true));
    } else {
      settings.peers.remove(peer);
      settings.syncOff.add(peer);
    }
    book.save();
  }

  // The catalogue request never blocks on UI and discloses no records before approval.
  Future<void> _review(String id, String session) async {
    final generation = _generation[id];
    bool valid() =>
        enabled &&
        online[id]?.session == session &&
        generation == _generation[id] &&
        !settings.peers.contains(id);
    try {
      final approved = await reviewSync!(id, valid);
      if (!valid()) return;
      if (approved) {
        sync(id, true, invite: false);
      } else {
        _refused.add(id);
      }
    } catch (_) {
      if (valid()) _refused.add(id);
    }
  }

  Future<Json> call(Peer peer, Json msg) async {
    final send = transport;
    bool valid() =>
        send != null &&
        online[peer.id]?.session == peer.session &&
        !book._closed;
    if (!valid()) throw '设备离线或连接已变更';
    final payload = jsonEncode(msg);
    if (utf8.encode(payload).length > 128 * 1024) throw '请求过长，请缩短上下文';
    final r = await send!(peer, {
      'action': 'agent_rpc',
      'root': '',
      'path': <String>[],
      'query': payload,
    });
    if (!valid()) throw '连接已变更';
    if (r['v'] != 1) throw '对端版本不兼容';
    return r;
  }

  Future<void> refresh(String id, {bool manual = false}) async {
    final peer = online[id];
    if (peer == null || !enabled || !_polling.add(id)) return;
    if (manual) {
      _manual.add(id);
      changed();
    }
    final gen = _generation[id];
    final sync = settings.peers.contains(id);
    _next[id] = DateTime.now().add(const Duration(seconds: 5));
    bool valid() =>
        enabled &&
        online[id]?.session == peer.session &&
        gen == _generation[id];
    try {
      final r = await call(peer, {
        'op': 'catalog',
        'sync': sync,
        if (sync && _invite.contains(id)) 'invite': true,
        if (manual && sync) 'check': true,
      });
      if (!valid()) return;
      final offers = List<Json>.from(r['offers']);
      for (final offer in offers) {
        if (offer['id'] is! String ||
            offer['label'] is! String ||
            offer['rev'] is! String ||
            offer['model'] is! String) {
          throw const FormatException();
        }
      }
      discovered[id] = offers;
      _invite.remove(id);
      _failures.remove(id);
      if (sync && r['index'] == null) {
        _seen.remove(id);
        _waiting.add(id);
        if (r['declined'] == true) _failures[id] = '对方未同意，请在对方设备手动开启';
        return;
      }
      if (sync && r['index'] != null) {
        final index = Json.from(r['index']);
        if (index.length > 512 || index.values.any((v) => v is! String)) {
          throw const FormatException();
        }
        _waiting.remove(id);
        final fresh = settings.defaultAgent.isEmpty && settings.agents.isEmpty;
        var rejected = 0;
        // Restore services before their models, irrespective of insertion order.
        final entries = [
          ...index.entries.where((e) => e.key.startsWith('p:')),
          ...index.entries.where((e) => !e.key.startsWith('p:')),
        ];
        for (final e in entries) {
          if (settings.version(e.key) == e.value ||
              settings.conflicts[e.key]?.any((v) => v['rev'] == e.value) ==
                  true) {
            continue;
          }
          final row = await call(peer, {'op': 'get', 'id': e.key});
          if (!valid() || !settings.peers.contains(id)) return;
          try {
            final record = row['record'];
            if (record is! Json || record['rev'] != e.value) {
              throw const FormatException();
            }
            if (settings.merge(e.key, record, apiKey: row['apiKey'])) {
              await book.save();
            }
          } on FormatException {
            rejected++;
          } on TypeError {
            rejected++;
          }
          if (!valid()) return;
        }
        final preferred = r['defaultAgent'];
        if (fresh &&
            settings.defaultAgent.isEmpty &&
            preferred is String &&
            settings.agents.contains(preferred) &&
            settings.version(preferred) == index[preferred] &&
            profile(preferred) != null) {
          settings.defaultAgent = preferred;
          await book.save();
          if (!valid()) return;
        }
        _seen[id] = index;
        if (r['unresolved'] == true) {
          _remoteConflict.add(id);
        } else {
          _remoteConflict.remove(id);
        }
        if (book.warning != null) {
          _failures[id] = '本机保存失败，请检查存储空间';
        } else if (rejected > 0) {
          _failures[id] = '有 $rejected 项不兼容，请核对模型和服务地址';
        }
      }
    } catch (_) {
      if (valid()) {
        discovered.remove(id);
        _failures[id] = '同步失败，将自动重试';
      }
    } finally {
      _polling.remove(id);
      _manual.remove(id);
      changed();
    }
  }

  Profile? profile(String id) => id.startsWith('a:')
      ? book.find(settings.body(id)?['model'] ?? '')
      : id.startsWith('m:')
      ? book.find(id.substring(2))
      : null;
  String stamp(String id, Profile p) =>
      '${settings.version(id)}.${settings.version("m:${p.id}")}.${settings.version("p:${p.providerId}")}';
  Future<Json> reply(String id, String session, Json q) async {
    bool valid() =>
        online[id]?.trusted == true &&
        online[id]?.connected == true &&
        session.isNotEmpty &&
        online[id]?.session == session &&
        !book._closed &&
        !book.loading &&
        !book.storageUnavailable;
    if (!valid()) throw '设备离线';
    if (q['op'] == 'serviceRead') return book.services.serve(id, session, q);
    if (q['op'] == 'runEvent') return book.execution._watch?.event(id, q) ?? {};
    if (q['op'] == 'capabilities') {
      return book.execution.updateCapabilities(id, q);
    }
    if (q['op'] == 'openReceipt') return book.execution.onReceipt(id, q);
    if (q['op'] == 'openRequest' ||
        q['op'] == 'openStatus' ||
        q['op'] == 'openCancel') {
      return book.execution.receiveOpen(id, q);
    }
    final allowed = grants[id] ?? <String>{};
    final sync = settings.peers.contains(id);
    final String? service = q['op'] == 'start' ? q['service'] : null;
    final binding = service == null ? null : book.services.lookup(id, service);
    if (service != null &&
        (binding?['kind'] != 'model' || q.containsKey('id'))) {
      throw '模型未授权';
    }
    final String key = binding != null
        ? 'm:${binding["resource"]}'
        : q['id'] ?? '';
    final p = profile(key);
    if (const {
      'executors',
      'execute',
      'readRun',
      'stopRun',
    }.contains(q['op'])) {
      return book.execution.receive(id, q);
    }
    switch (q['op']) {
      case 'catalog':
        final requested = q['sync'] == true;
        if (requested && !sync && q['invite'] == true) {
          if (settings.syncOff.contains(id)) {
            _refused.add(id);
          } else if (!_refused.contains(id) &&
              book.tools.allGranted(id, session)) {
            // Only a fresh invitation starts synchronization. Connecting or
            // polling a catalogue never starts a new data stream on its own.
            this.sync(id, true, invite: false);
          } else if (reviewSync != null && _asked.add(id)) {
            unawaited(_review(id, session));
          }
        }
        final sharing = requested && settings.peers.contains(id);
        if (sharing && q['check'] == true) _next.remove(id);
        return {
          if (requested &&
              !sharing &&
              (_refused.contains(id) || settings.syncOff.contains(id)))
            'declined': true,
          if (sharing && settings.conflicts.isNotEmpty) 'unresolved': true,
          if (sharing && settings.defaultAgent.isNotEmpty)
            'defaultAgent': settings.defaultAgent,
          'offers': [
            for (final k in allowed)
              if (profile(k) case final model?)
                {
                  'id': k,
                  'rev': stamp(k, model),
                  'label': settings.body(k)!['label'],
                  'model': model.model,
                  'endpoint': Uri.parse(model.url).host,
                },
          ],
          if (sharing) 'index': settings.index,
        };
      case 'get':
        if (!sync || !settings.records.containsKey(key)) throw '未授权同步';
        final record = settings.records[key]!.first;
        return {
          'record': record,
          if (key.startsWith('p:') && record['body'] != null)
            'apiKey': book._keys[key.substring(2)],
        };
      case 'start':
        bool granted() => service != null
            ? identical(binding, book.services.lookup(id, service))
            : allowed.contains(key) && p != null && stamp(key, p) == q['rev'];
        if (p == null || !granted()) {
          throw '调用未授权或版本已变更';
        }
        if (_hosts.containsKey(id) || _hosts.length >= 3) throw '远端正在处理另一项任务';
        final delegated = key.startsWith('a:');
        final planning = q['workspace'] == true;
        if (planning && delegated && settings.body(key)?['tools'] != true) {
          throw '远端智能体未启用设备工具';
        }
        final String prompt = q['prompt'];
        final String system = delegated
            ? settings.body(key)!['system']
            : q['system'] ?? '';
        final history = List.from(q['history']);
        if (history.length > Topic.remoteHistoryLimit) throw '上下文过长';
        final secret = await book.token(p);
        if (!valid() ||
            !granted() ||
            book.find(p.id) != p ||
            secret == null ||
            _hosts.containsKey(id) ||
            _hosts.length >= 3) {
          throw '模型未配置或授权已撤销';
        }
        final host = _Hosted(
          key,
          service,
          book.execution.portFactory?.call() ?? NativeAgent.open(),
        );
        try {
          final ok = host.port.agent({
            'action': 'start',
            'peer': '',
            'tool': false,
            'prompt': prompt,
            'context': {
              'system': system,
              if (planning) 'workspace': true,
              if (planning && q['workflow'] == true) 'workflow': true,
              'history': history,
              'model': book.modelArgs(p, secret),
            },
          });
          if (!ok) throw '模型请求无效';
          _hosts[id] = host;
          return {'ticket': host.ticket};
        } catch (_) {
          host.close();
          rethrow;
        }
      case 'status':
      case 'cancel':
        final host = _hosts[id];
        if (host == null ||
            host.ticket != q['ticket'] ||
            (host.service == null
                ? !allowed.contains(host.resource)
                : book.services.lookup(id, host.service!) == null)) {
          throw '调用结束或授权已撤销';
        }
        if (q['op'] == 'cancel') {
          _stop(id);
          return {};
        }
        host.touched = DateTime.now();
        final state = host.port.agentState();
        if (state == null || state['busy'] != true) _stop(id);
        if (state == null) throw '远端已停止';
        final Json run = state['run'];
        // Do not expose provider diagnostics, model configuration or tool state.
        return {
          'busy': state['busy'],
          'run': {
            for (final field in [
              'status',
              'text',
              'chunks',
              'first_ms',
              'elapsed_ms',
              'tokens',
              'output_tokens',
            ])
              field: run[field],
            if (run['tool_name'] == ToolSpec.workspace.id) ...{
              'tool_name': ToolSpec.workspace.id,
              'result': run['result'],
            },
            'tool': '',
            'error': run['error'] == null ? null : '远端模型调用失败',
          },
        };
      default:
        throw '未知请求';
    }
  }
}

class _Hosted {
  _Hosted(this.resource, this.service, this.port);
  final String? service;
  final String resource;
  final ticket = _id();
  final AgentPort port;
  DateTime touched = DateTime.now();
  void close() {
    port.agent({'action': 'cancel'});
    if (port is NativeAgent) (port as NativeAgent).close();
  }
}
