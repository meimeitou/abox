part of 'directories.dart';

// Only independent inspections can bypass the single writer. Each request
// retains its own grant, session and result journal. Three of four transport
// slots can be used by inspections, leaving room for control and replication.
extension FlowPool on Automation {
  List<Entry> get inspections => flows.values
      .where((f) {
        final spec = FlowSpec.read(f['spec']);
        return canRun(f['id']) &&
            ['search', 'duplicates'].contains(spec.action) &&
            !spec.pipeline.review &&
            f['original'] == null &&
            !locks.contains(f['id']) &&
            engine.live(f['peer']) != null;
      })
      .take(50)
      .toList();

  Future<int> inspectMany(List<Entry> list, {String? node}) async {
    if (runningChain && node == null ||
        list.isEmpty ||
        list.length > 50 ||
        engine.busy ||
        locks.isNotEmpty) {
      throw '请稍后重试';
    }
    final eligible = node == null
        ? inspections
        : flows.values.where(
            (f) =>
                canRun(f['id']) &&
                f['original'] == null &&
                engine.live(f['peer']) != null,
          );
    if (list.toSet().length != list.length ||
        list.any((f) => !eligible.contains(f))) {
      throw '工作流范围已改变';
    }
    final queue = list.toList();
    var successful = 0;
    for (final f in list) {
      locks.add(f['id']);
      f['status'] = '排队中';
    }
    engine.changed();
    Future<void> worker(int lane) async {
      while (queue.isNotEmpty && !engine.closed) {
        // Finish accepted requests. Under pressure let the first worker drain
        // the remainder rather than cancelling and replaying a remote action.
        if (lane >= engine.book.backgroundLanes) return;
        final f = queue.removeAt(0);
        try {
          f['status'] = '检查中';
          engine.changed();
          await inspect(f, node: node);
          successful++;
        } catch (e) {
          if (valid(f)) {
            f['status'] = taskProblem(e);
            engine.dispatch.log(_nonce(), '并发检查未完成', f['status']);
            await engine.dispatch.flush();
          }
        } finally {
          if (!engine.closed) await engine.save(f);
        }
      }
    }

    try {
      await Future.wait(List.generate(min(3, list.length), worker));
      return successful;
    } finally {
      for (final f in list) {
        locks.remove(f['id']);
      }
      engine.changed();
    }
  }

  Future<void> inspect(Entry f, {String? node}) async {
    final String peer = f['peer'], key = f['id'];
    final spec = FlowSpec.read(f['spec']);
    if (!['search', 'duplicates'].contains(spec.action) ||
        spec.pipeline.review) {
      throw '仅允许清单和查重';
    }
    final block = spec.pipeline.conditional
        ? spec.pipeline.blocked(engine.service.sync.workflowConditions)
        : null;
    if (block != null) throw block;
    final session = engine.live(peer)?.session;
    final revision = engine.book.tools.fileRevision(peer);
    void check() {
      if (engine.closed ||
          !canRun(key) ||
          session == null ||
          engine.live(peer)?.session != session ||
          engine.book.tools.fileRevision(peer) != revision ||
          !engine.enabled(peer)) {
        throw '权限或连接变更';
      }
      if (spec.pipeline.direct &&
          [null, 'relay'].contains(engine.live(peer)?.path)) {
        throw '仅允许直连';
      }
    }

    check();
    final id = _nonce(), started = now;
    var reply = await engine.chatRpc(peer, {
      'op': 'open',
      'id': id,
      'flow': key,
      'plan': spec.plan.wire,
    });
    final stamp = reply['stamp'];
    final items = <Entry>[];
    while (true) {
      check();
      final page = List<Entry>.from(reply['rows']);
      if (stamp != reply['stamp'] ||
          items.length + page.length > 1000 ||
          page.any((r) => !_validTaskRow(r) || !spec.pipeline.matches(r))) {
        throw '清单不正确';
      }
      items.addAll(page);
      if (reply['more'] != true) break;
      if (page.isEmpty) throw '分页无效';
      reply = await engine.chatRpc(peer, {
        'op': 'page',
        'offset': items.length,
        'stamp': stamp,
        'id': id,
      });
    }
    final past = {
      if (spec.action == 'search')
        for (final j in history(f))
          if (j['state'] == '已完成')
            for (final r in j['rows']) _fingerprint(r),
    };
    final rows = <Entry>[
      for (final r
          in items
              .where((r) => !past.contains(_fingerprint(r)))
              .take(spec.pipeline.limit))
        {...r, 'peer': peer},
    ];
    if (rows.isEmpty) {
      f['status'] = '没有新增文件，已跳过';
      return;
    }
    final job = <String, dynamic>{
      'kind': 'job',
      'id': id,
      'created': started,
      'node': ?node,
      'plan': spec.plan.wire,
      'peers': [peer],
      'question': spec.label,
      'state': '已完成',
      'rows': rows,
      'stamps': {peer: stamp},
      'flow': key,
      'index': 0,
      'actions': taskActions(spec.plan, rows, [peer]),
      'results': <String>[],
    };
    check();
    await engine.save(job);
    engine.jobs.insert(0, job);
    f['status'] = '已完成 · ${rows.length} 项';
    f['last'] = now;
  }
}
