part of 'conversations.dart';

/// Only the publisher knows the resource binding. A new grant always gets a
/// new handle, even when the same resource is published again.
class SharedServices {
  SharedServices(this.book);
  final Conversations book;
  AgentMesh get mesh => book.agents.mesh;
  final _published = <String, Json>{};
  final _reading = <String>{};
  Future<Json> Function(Json, String, bool Function())? read;
  Iterable<Json> forPeer(String peer) =>
      _published.values.where((v) => v['peer'] == peer);
  Iterable<Json> available(String kind, {String? peer}) sync* {
    for (final id in mesh.online.keys) {
      if (peer != null && peer != id) continue;
      for (final v
          in book.execution.capabilities(id)?.services ?? const <Json>[]) {
        if (v['kind'] == kind) yield {...v, 'peer': id};
      }
    }
  }

  Json? lookup(String peer, String id) {
    final v = _published[id];
    if (v == null || v['peer'] != peer) return null;
    if (v['kind'] == 'model') {
      final p = book.find(v['resource']);
      if (p == null || v['version'] != mesh.stamp('m:${p.id}', p)) return null;
    } else if (!book.tools.permitsAgent(ToolSpec.folders, peer)) {
      return null;
    }
    return v;
  }

  List<Json> listings(String peer) => [
    for (final v in forPeer(peer))
      if (lookup(peer, v['id']) != null)
        {
          for (final k in ['id', 'kind', 'label']) k: v[k],
        },
  ];
  String publish(
    String peer,
    String kind,
    String resource,
    String label, {
    String? page,
  }) {
    if (!ToolRegistry.deviceKey(peer) ||
        !{'model', 'knowledge', 'web'}.contains(kind) ||
        resource.isEmpty ||
        label.trim().isEmpty ||
        label.length > 100 ||
        RegExp(r'[\x00-\x1f]').hasMatch(label) ||
        (kind == 'web' &&
            (page == null ||
                !RegExp(
                  r'^[^./\\:][^/\\:]*\.html?$',
                  caseSensitive: false,
                ).hasMatch(page)))) {
      throw '请检查服务名称和资源';
    }
    if (forPeer(peer).length >= 16) throw '每台设备最多共享 16 项服务';
    if (forPeer(peer).any(
      (v) =>
          v['kind'] == kind && v['resource'] == resource && v['page'] == page,
    )) {
      throw '已经共享这个资源';
    }
    final p = kind == 'model' ? book.find(resource) : null;
    if (kind == 'model' && p == null) throw '模型不可用';
    final id = _id();
    _published[id] = {
      'id': id,
      'peer': peer,
      'kind': kind,
      'resource': resource,
      'label': label.trim(),
      if (p != null) 'version': mesh.stamp('m:$resource', p),
      'page': ?page,
    };
    _change(peer);
    return id;
  }

  void _change(String peer) {
    book.execution._advertised.remove(peer);
    final p = mesh.online[peer];
    if (p != null) book.execution.announce(p);
    book.save();
  }

  void revoke(String id) {
    final item = _published.remove(id);
    if (item == null) return;
    final String peer = item['peer'];
    if (mesh._hosts[peer]?.service == id) mesh._stop(peer);
    _change(peer);
  }

  void removeRoot(String root) {
    for (final v in _published.values.toList()) {
      if (v["kind"] != "model" && v["resource"] == root) revoke(v["id"]);
    }
  }

  void invalidate(String resource) {
    for (final v in _published.values.toList()) {
      if (v['kind'] == 'model' && 'm:${v["resource"]}' == resource) {
        revoke(v['id']);
      }
    }
  }

  Future<Json> serve(String peer, String session, Json q) async {
    final String id = q['service'];
    final item = lookup(peer, id);
    final String term = q['term'] ?? '';
    if (item == null ||
        read == null ||
        item['kind'] == 'model' ||
        q.keys.any((k) => !{'op', 'service', 'term'}.contains(k)) ||
        (item['kind'] == 'knowledge'
            ? term.trim().isEmpty || term.length > 128
            : q.containsKey('term'))) {
      throw '请求无效或服务已关闭';
    }
    if (_reading.length >= 3 || !_reading.add(peer)) throw '服务忙，请稍后重试';
    final revision = book.tools.fileRevision(peer);
    bool live() =>
        !book._closed &&
        mesh.online[peer]?.session == session &&
        book.tools.fileRevision(peer) == revision &&
        identical(lookup(peer, id), item);
    try {
      final result = await read!(item, term.trim(), live);
      if (!live()) throw '服务已关闭';
      return result;
    } finally {
      _reading.remove(peer);
    }
  }

  Future<Json> fetch(Json service, {String? term}) async {
    final p = mesh.online[service['peer']];
    bool valid() =>
        p != null &&
        available(
          service['kind'],
          peer: p.id,
        ).any((s) => s['id'] == service['id']);
    if (p == null || !valid()) throw '服务不可用';
    final result = await mesh.call(p, {
      'op': 'serviceRead',
      'service': service['id'],
      'term': ?term,
    });
    if (!valid()) throw '服务已关闭';
    return result;
  }

  String title(Json s) => '${s["label"]} · ${book.execution.name(s["peer"])}';
  void useModel(Json? service) {
    final t = book.current;
    if (t.busy || book.active == t || book.execution.remote(t)) {
      throw '请先切换到本机执行';
    }
    if (service != null &&
        !available(
          'model',
          peer: service['peer'],
        ).any((s) => s['id'] == service['id'])) {
      throw '模型服务已关闭';
    }
    t.sharedModel = service;
    t.automatic = false;
    book.save();
  }
}
