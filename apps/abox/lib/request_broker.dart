import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'lan.dart';

typedef RequestData = Map<String, dynamic>;

class _Attempt {
  _Attempt(this.peer, this.revision);
  final Peer peer;
  final (int, int) revision;
  final result = Completer<RequestData>();
  bool accepted = false;
  Timer? timer;
}

/// One broker per native handle. Admission is local, never a delivery receipt.
/// The native queue is bounded; no application write is replayed after acceptance.
class RequestBroker {
  RequestBroker(this.lan, this.revision);
  final Lan lan;
  final (int, int) Function(String) revision;
  final _pending = <String, _Attempt>{};
  final _random = Random.secure();
  bool _closed = false;
  int get length => _pending.length;
  bool get isEmpty => _pending.isEmpty;

  static Duration deadline(RequestData q) {
    final action = q['action'];
    if (action == 'agent_rpc' &&
        const {
          'key',
          'clipPrepare',
          'clipCommit',
        }.contains((jsonDecode(q['query']) as Map)['op'])) {
      return const Duration(seconds: 65);
    }
    return switch (action) {
      'agent_rpc' ||
      'device_info' ||
      'library_index' => const Duration(seconds: 5),
      'download' ||
      'workspace_pull' ||
      'task_fetch' ||
      'space_file' ||
      'space_tree' ||
      'library_file' ||
      'library_blocks' ||
      'library_tree' ||
      'sync_blob' ||
      'sync_delta' => const Duration(minutes: 120),
      _ => const Duration(minutes: 6),
    };
  }

  bool _matches(_Attempt a, Iterable<Peer> peers) =>
      !_closed &&
      revision(a.peer.id) == a.revision &&
      peers.any(
        (p) =>
            p.id == a.peer.id &&
            p.trusted &&
            p.connected &&
            p.session == a.peer.session,
      );

  void reconcile(Iterable<Peer> peers) {
    if (_pending.isEmpty) return;
    for (final id in _pending.keys.toList()) {
      final a = _pending[id];
      if (a != null && !_matches(a, peers)) _abort(id, '权限或连接已改变');
    }
  }

  void _finish(String id, RequestData result) {
    final a = _pending.remove(id);
    if (a == null) return;
    a.timer?.cancel();
    a.result.complete(result);
  }

  void receive(String id, RequestData result) {
    final a = _pending[id];
    if (a == null) return;
    if (!_matches(a, lan.read().peers)) {
      _finish(id, {'error': '权限或连接已改变'});
      return;
    }
    _finish(id, result);
  }

  void _abort(String id, String reason) {
    final a = _pending[id];
    if (a == null) return;
    _finish(id, {'error': reason});
    if (a.accepted) lan.clip({'op': 'abort', 'id': id});
  }

  void close() {
    _closed = true;
    for (final id in _pending.keys.toList()) {
      _abort(id, '连接已关闭');
    }
  }

  Future<RequestData> send(
    Peer p,
    RequestData q, {
    void Function(void Function())? onCancel,
  }) async {
    if (_closed || !p.connected || !p.trusted || p.session.isEmpty) {
      throw '设备离线';
    }
    if (_pending.length >= 64) throw '请求队列已满';
    final timeout = deadline(q);
    final id = List.generate(
      16,
      (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final a = _Attempt(p, revision(p.id));
    final packet = <String, dynamic>{
      'op': 'browse',
      'peer': p.id,
      'session': p.session,
      'id': id,
      'request': q,
    };
    final attempts = switch (q['action']) {
      'task_rpc' || 'task_fetch' => 12,
      _ => 4,
    };
    _pending[id] = a;
    try {
      onCancel?.call(() => _abort(id, '已取消'));
      var count = 0;
      void enqueue() {
        if (a.result.isCompleted) return;
        try {
          if (!_matches(a, lan.read().peers)) {
            _abort(id, '权限或连接已改变');
            return;
          }
          final outcome = lan.submitRequest(packet);
          if (a.result.isCompleted) return;
          switch (outcome) {
            case Admission.accepted:
              a.accepted = true;
            case Admission.busy:
              if (++count >= attempts) {
                _abort(id, '请求队列已满');
              } else {
                a.timer = Timer(Duration(milliseconds: 50 * count), enqueue);
              }
            case Admission.duplicate:
              _abort(id, '请求已存在，请核对结果');
            case Admission.invalid:
              _abort(id, '请求无效');
            case Admission.closed:
              _abort(id, '连接已关闭');
          }
        } catch (_) {
          _abort(id, '连接不可用');
        }
      }

      enqueue();
      final result = await a.result.future.timeout(
        timeout,
        onTimeout: () {
          _abort(id, '请求超时');
          return {'error': '请求超时'};
        },
      );
      if (result['error'] != null) throw result['error'].toString();
      return result;
    } finally {
      _pending.remove(id);
      a.timer?.cancel();
    }
  }
}
