part of 'conversations.dart';

/// Acknowledged push over a separate, authenticated Iroh stream. A slow
/// subscriber holds at most one pending snapshot, not a queue of tokens.
class _Publisher {
  _Publisher(this.host, this.peer, this.id, this.row);
  final ExecutionLocation host;
  final String peer, id;
  final Json row;
  bool dirty = false, sending = false;
  String previous = '', session = '';
  int seq = 0;
  void changed() {
    row['seq'] = (row['seq'] ?? 0) + 1;
    dirty = true;
    if (!sending) unawaited(_flush());
  }

  Future<void> _flush() async {
    sending = true;
    try {
      while (dirty && !host.book._closed) {
        dirty = false;
        final p = host.mesh.online[peer];
        final String resource = row['resource'];
        final profile = host.mesh.profile(resource);
        if (p == null ||
            profile == null ||
            !host.allowed(peer, resource) ||
            host.mesh.stamp(resource, profile) != row['stamp'] ||
            host._runs['$peer/$id'] != row) {
          return;
        }
        final Json data = host._result(row);
        final Json run = data['run'];
        final String full = run['text'];
        final bool delta =
            session == p.session && seq > 0 && full.startsWith(previous);
        if (delta) run['text'] = full.substring(previous.length);
        final ack = await host.mesh.call(p, {
          'op': 'runEvent',
          'resource': resource,
          'run': id,
          'base': delta ? seq : 0,
          'data': data,
        });
        if (ack['ack'] != data['seq']) {
          seq = 0;
          continue;
        }
        seq = data['seq'];
        previous = full;
        session = p.session;
      }
    } catch (_) {
      // The client has a snapshot watchdog for a dropped event or receipt.
      seq = 0;
    } finally {
      sending = false;
    }
  }
}

class _Subscription {
  _Subscription(this.executor, this.id, this.resource);
  final String executor, id, resource;
  int seq = 0;
  String text = '';
  Json? pending;
  Completer<void>? signal;
  void wake() {
    final s = signal;
    if (s != null && !s.isCompleted) s.complete();
  }

  Future<void> wait(Duration delay) async {
    if (pending != null) return;
    final s = signal = Completer<void>();
    try {
      await s.future.timeout(delay, onTimeout: () {});
    } finally {
      signal = null;
    }
  }

  Json? take() {
    final r = pending;
    pending = null;
    return r;
  }

  Json event(String from, Json q) {
    if (executor != from || id != q['run'] || resource != q['resource']) {
      return {};
    }
    final Json data = q['data'];
    final int n = data['seq'];
    if (n <= seq) return {'ack': seq};
    if (q['base'] != 0 && q['base'] != seq) return {};
    final Json run = data['run'];
    final String next = (q['base'] == 0 ? '' : text) + (run['text'] as String);
    if (next.length > 180000 ||
        run['status'] is! String ||
        run['chunks'] is! int ||
        data['busy'] is! bool) {
      return {};
    }
    text = next;
    seq = n;
    pending = {
      ...data,
      'run': {...run, 'text': text},
    };
    wake();
    return {'ack': seq};
  }
}

class DeviceCapabilities {
  DeviceCapabilities(
    this.session,
    this.revision,
    this.operations,
    this.apps, [
    this.services = const [],
    this.load = 'idle',
  ]);
  final List<Json> services;
  final String load;
  final String session;
  final int revision;
  final Set<String> operations, apps;
  final expires = DateTime.now().add(const Duration(seconds: 60));
  bool get stale => DateTime.now().isAfter(expires);
}

extension CapabilityDiscovery on ExecutionLocation {
  DeviceCapabilities? capabilities(String id) {
    final item = _caps[id];
    if (item == null ||
        item.stale ||
        item.session != mesh.online[id]?.session) {
      return null;
    }
    return item;
  }

  void announce(Peer peer) {
    final id = peer.id;
    final tools = book.tools;
    final all = tools.allGranted(id, peer.session);
    final ops = [
      if (book.profiles.any(readyModel) &&
          (all ||
              (mesh.grants[id]?.any((key) => mesh.profile(key) != null) ??
                  false)))
        'execute',
      if (all &&
          tools.permitsAgent(ToolSpec.folders, id) &&
          !Platform.isWindows)
        'files',
      if (all && tools.permitsAgent(ToolSpec.tasks, id)) 'transfer',
      if (openPolicy(id) != 'deny' &&
          tools.permitsAgent(ToolSpec.tasks, id)) ...[
        'openFile',
        'openLink',
        if (sharesApp(id)) 'openApp',
      ],
    ];
    final services = book.services.listings(id);
    final signature =
        '${peer.session}/$ops/${openPolicy(id)}/$load/${jsonEncode(services)}';
    final sent = _advertised[id];
    final now = DateTime.now();
    if (sent != null && sent.$1 == signature && sent.$2.isAfter(now)) return;
    _advertised[id] = (signature, now.add(const Duration(seconds: 30)));
    final rev = ++_version;
    unawaited(
      mesh
          .call(peer, {
            'op': 'capabilities',
            'version': 1,
            'revision': rev,
            'operations': ops,
            'services': services,
            'load': load,
            'apps': ops.contains('openApp') ? localApps : [],
          })
          .then<void>(
            (_) {},
            onError: (Object _) {
              if (mesh.online[id]?.session == peer.session &&
                  _advertised[id]?.$1 == signature) {
                _advertised[id] = (
                  signature,
                  now.add(const Duration(seconds: 3)),
                );
              }
            },
          ),
    );
  }

  Json updateCapabilities(String id, Json q) {
    final old = _caps[id], session = mesh.online[id]!.session;
    final int revision = q['revision'];
    if (old != null && old.session == session && revision <= old.revision) {
      return {};
    }
    if (q['version'] != 1) {
      _caps[id] = DeviceCapabilities(session, revision, {}, {});
      mesh.changed();
      return {'unsupported': true};
    }
    final ops = Set<String>.from(q['operations']),
        apps = Set<String>.from(q['apps']);
    if (ops.length > 24 || apps.length > 16 || apps.any((x) => x.length > 40)) {
      throw '无效能力';
    }
    final services = List<Json>.from(q['services'] ?? []);
    final String state = q['load'] ?? 'idle';
    if (!{'idle', 'busy', 'limited'}.contains(state) ||
        services.length > 16 ||
        services.map((v) => v['id']).toSet().length != services.length ||
        services.any(
          (v) =>
              v.length != 3 ||
              v['id'] is! String ||
              !AgentSettings.ident.hasMatch(v['id']) ||
              !{'model', 'knowledge', 'web'}.contains(v['kind']) ||
              v['label'] is! String ||
              v['label'].isEmpty ||
              v['label'].length > 100,
        )) {
      throw '无效服务';
    }
    _caps[id] = DeviceCapabilities(
      session,
      revision,
      ops,
      apps,
      services,
      state,
    );
    if (old == null ||
        old.load != state ||
        jsonEncode(old.services) != jsonEncode(services) ||
        !setEquals(old.operations, ops) ||
        !setEquals(old.apps, apps)) {
      mesh.changed();
    }
    return {};
  }
}
