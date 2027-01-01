part of 'directories.dart';

const syncNotice =
    '双方将持续交换普通问答、会话来源、执行设备、操作摘要、标题、分支、归档与删除状态，以及主动保存的长期记忆。内容也会同步到各自批准的其他设备。共享本机能力和在线设备短标识。技能与工作流需单独开启。对方可查看最近任务状态，远程控制仍需逐次确认。不会同步工具原文、附件、模型密钥和临时对话。停用后已接收的副本会保留。';

class Collaboration {
  Collaboration(this.engine);
  final FileTasks engine;
  ConversationReplica get data => engine.book.replica;
  Map<String, (String, int)> get positions => data.positions;
  final status = <String, String>{};
  final remote = <String, List<Entry>>{};
  final _busy = <String>{};
  final _backlog = <String>{};
  final _linking = <String, String>{};
  DateTime next = DateTime(0);
  int _first = 0;
  Timer? _resume;
  bool allowed(String id) =>
      !engine.closed &&
      !data.paused &&
      engine.enabled(id) &&
      engine.book.tools.access(ToolSpec.notes, id) != Access.deny &&
      data.peers.containsKey(id);
  void tick() {
    if (engine.closed) return;
    final now = DateTime.now();
    final poll = !now.isBefore(next);
    if (!poll &&
        (_backlog.isEmpty ||
            engine.book.active != null ||
            engine.book.powerLimited ||
            engine.book.memoryLimited)) {
      return;
    }
    if (poll) next = now.add(const Duration(seconds: 2));
    // A download can occupy one RPC slot for minutes. Rotate the first
    // peer so the same device doesn't consume the only remaining slot.
    final ids = data.peers.keys.toList();
    if (ids.isEmpty) return;
    final start = _first % ids.length;
    _first = (start + 1) % ids.length;
    for (var i = 0; i < ids.length; i++) {
      final id = ids[(start + i) % ids.length];
      if (!poll && !_backlog.contains(id)) continue;
      if (!allowed(id) || engine.live(id) == null) {
        _backlog.remove(id);
        engine.dispatch.sharing.remove(id);
        engine.dispatch.drafts.remove(id);
        status.remove(id);
        if (remote.remove(id) != null) scheduleMicrotask(engine.changed);
        continue;
      }
      // Leave room for foreground RPCs and transfer recovery.
      if (engine.service.inFlight < min(2, engine.book.backgroundLanes) &&
          _busy.add(id)) {
        _backlog.remove(id);
        unawaited(_pull(id));
      }
    }
  }

  Future<void> link(String peer) async {
    if (data.paused) throw '请先允许自动同步';
    final id = _nonce();
    if (_linking.containsKey(peer)) throw '正在请求同步';
    _linking[peer] = id;
    try {
      final r = await engine.chatRpc(peer, {'op': 'link', 'id': id});
      if (r['done'] != true) throw '接续未获批准';
      data.peers[peer] = id;
      positions.remove(peer);
      engine.book.audit(ToolSpec.notes, peer, '已启用自动同步');
      await engine.book.save();
      next = DateTime(0);
    } finally {
      _linking.remove(peer);
    }
  }

  void unlink(String id) {
    _backlog.remove(id);
    engine.dispatch.forget(id);
    data.unlink(id);
    remote.remove(id);
    status.remove(id);
    engine.changed();
  }

  Future<Entry> serve(String peer, Entry q, bool Function() pending) async {
    bool valid() =>
        pending() &&
        engine.book.tools.access(ToolSpec.notes, peer) != Access.deny;
    if (!valid()) throw '已关闭信息共享';
    if (data.paused && q['op'] == 'link') throw '已暂停自动同步';
    if (q['op'] == 'link') {
      await engine.host.review(
        peer,
        '开启会话自动同步？\n$syncNotice',
        valid,
        once: true,
        acceptLabel: '开启同步',
      );
      data.peers[peer] = q['id'];
      positions.remove(peer);
      engine.book.audit(ToolSpec.notes, peer, '批准会话同步');
      await engine.book.save();
      return {'done': true};
    }
    // A paused peer keeps its cursor. A removed relationship must not
    // keep polling and generating rejected requests on every device tick.
    // The acceptor may start its first pull before the link reply arrives.
    // Never expose records during this handshake or mark it revoked.
    if (_linking[peer] == q['id']) return {'paused': true};
    if (data.peers[peer] != q['id']) return {'revoked': true};
    if (!allowed(peer)) return {'paused': true};
    final page = data.page(q['epoch'], q['offset']);
    // Include job state once per batch, even if there is still a backlog.
    if (q['eventsOnly'] == true && page['more'] == true) return page;
    return {
      ...page,
      ...engine.dispatch.snapshot(peer),
      'jobs': [
        for (final j in engine.jobs.take(20))
          {
            'watch': j['id'],
            'undo': TaskPlan.parse(j['plan']).writes,
            'state': j['state'],
            'label': TaskPlan.parse(j['plan']).label,
            'progress':
                j['progress'] ?? '${j["index"]} / ${j["actions"].length}',
          },
      ],
    };
  }

  Future<void> _pull(String id) async {
    final token = data.peers[id], session = engine.live(id)?.session;
    bool valid() =>
        allowed(id) &&
        data.peers[id] == token &&
        engine.live(id)?.session == session;
    final buffer = <Entry>[];
    var offset = positions[id]?.$2 ?? 0;
    String? epoch = positions[id]?.$1;
    try {
      // Limit memory to one batch. If there is a backlog, continue after
      // committing it, while still yielding to foreground work and other peers.
      final pages = engine.book.replicaPages;
      for (int n = 0; n < pages; n++) {
        final r = await engine.chatRpc(id, {
          'op': 'replica',
          'id': token,
          'epoch': epoch,
          'offset': offset,
          if (n + 1 < pages) 'eventsOnly': true,
        });
        if (!valid()) return;
        if (r['revoked'] == true) {
          unlink(id);
          return;
        }
        if (r['paused'] == true) {
          status[id] = '对方已暂停';
          remote.remove(id);
          return;
        }
        if (r['epoch'] != epoch || r['from'] != offset) {
          if (r['from'] != 0) throw '索引已变化';
          offset = 0;
          buffer.clear();
        }
        epoch = r['epoch'];
        final items = ConversationReplica.unpack(r);
        buffer.addAll(items);
        offset += items.length;
        if (r['more'] == true && n + 1 < pages && engine.book.active == null) {
          continue;
        }
        if (engine.book.active != null && buffer.isNotEmpty) return;
        if (buffer.isNotEmpty) {
          await data.receivePage(buffer);
          if (engine.book.warning != null) throw '本地保存失败';
        }
        if (!valid()) return;
        final tasks = List<Entry>.from(r['jobs'])
            .where(
              (j) =>
                  j['watch'] is String &&
                  _taskId.hasMatch(j['watch']) &&
                  j['label'] is String &&
                  j['state'] is String,
            )
            .map((j) => <String, dynamic>{...j, 'owner': id})
            .toList();
        await engine.dispatch.receive(id, r);
        if (!valid()) return;
        remote[id] = tasks;
        data.checkpoint(id, epoch!, offset, last: r['more'] != true);
        status[id] = '已同步 · $offset 条事件';
        if (r['more'] == true &&
            items.isNotEmpty &&
            engine.book.active == null &&
            !engine.book.powerLimited &&
            !engine.book.memoryLimited) {
          // Only this peer needs to catch up. Don't advance the global poll
          // timer or repeatedly wake devices that are already up to date.
          _backlog.add(id);
          // The device poll is a second apart. Yield a frame after each
          // committed batch, then recheck permissions and available lanes.
          _resume ??= Timer(const Duration(milliseconds: 20), () {
            _resume = null;
            if (_backlog.isNotEmpty &&
                !engine.book.storageUnavailable &&
                engine.book.warning == null) {
              tick();
            }
          });
        }
        break;
      }
    } catch (e) {
      if (valid()) {
        remote.remove(id);
        status[id] = taskProblem(e);
      }
    } finally {
      _busy.remove(id);
      engine.changed();
    }
  }
}
