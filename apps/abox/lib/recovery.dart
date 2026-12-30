part of 'directories.dart';

// The original directory is the only arbiter. Move ownership of a journal
// and fence the old permit in a single local SQLite transaction.
extension Recovery on Automation {
  Entry? primaryPermit(String? owner, String? id, FlowSpec spec) {
    if (owner == null ||
        id == null ||
        !_taskId.hasMatch(id) ||
        !spec.portable) {
      return null;
    }
    final p = permits['permit/$owner/$id'];
    return valid(p) &&
            p!['primary'] == null &&
            p['root'] == engine.host.root?['plan'] &&
            engine.enabled(owner) &&
            jsonEncode(FlowSpec.read(p['spec']).wire) == jsonEncode(spec.wire)
        ? p
        : null;
  }

  Future<Entry> claim(String peer, Entry q, bool Function() pending) async {
    final g = permits['permit/$peer/${q["id"]}'];
    if (!valid(g) ||
        g!['primary'] == null ||
        g['root'] != engine.host.root?['plan']) {
      throw '备用授权失效';
    }
    if (g['checkpoint'] != null) return checkpoint(g);
    // Two different backups can race for the same original. Fence at the
    // source before the first await and keep the fence through publication.
    final key = 'claim/${g["primary"]}/${g["original"]}';
    if (!locks.add(key)) return {'waiting': true};
    try {
      return await _claim(peer, g, pending);
    } finally {
      locks.remove(key);
    }
  }

  Future<Entry> _claim(String peer, Entry g, bool Function() pending) async {
    final String owner = g['primary'];
    final p = primaryPermit(owner, g['original'], FlowSpec.read(g['spec']));
    if (p == null) throw '主授权已失效';
    if (engine.live(owner) != null || !pending()) return {'waiting': true};
    final spec = FlowSpec.read(g['spec']);
    final sorting = spec.action == 'sort';
    final key = p['activeSort'];
    final item = engine.host.log[key];
    if (item == null ||
        item['moved'] != null ||
        item['peer'] != owner ||
        item['flow'] != p['flow'] ||
        item['root'] != p['root']) {
      return {'waiting': true};
    }
    final changes = item['changes'] as Map;
    if (item['retired'] == true || item['paused'] == true) {
      return {'waiting': true};
    }
    final selected = item['selection'] as List?;
    if (!sorting && (selected == null || selected.isEmpty)) {
      return {'waiting': true};
    }
    if (sorting &&
        (changes.isEmpty ||
            changes.values.any((v) => v['state'] == 'restored') ||
            changes.values.where((v) => v['state'] == 'complete').length >=
                (selected?.length ?? item['rows'].length))) {
      return {'waiting': true};
    }
    final String id = key.split('/').last;
    final nextId = '$peer/$id';
    if (engine.host.log.containsKey(nextId)) throw '任务编号冲突';
    final next = <String, dynamic>{
      ...item,
      if (selected != null) 'rows': [for (final i in selected) item['rows'][i]],
      'id': nextId,
      'peer': peer,
      'flow': g['flow'],
      'stamp': _nonce(),
    };
    next.remove('selection');
    if (next['rows'].length > spec.pipeline.capacity) return {'waiting': true};
    final db = await engine.database;
    if (!pending() || engine.live(owner) != null || !valid(p) || !valid(g)) {
      return {'waiting': true};
    }
    final old = {...p, 'revoked': true};
    final retired = {...item, 'moved': true};
    final grant = {...g, 'checkpoint': id};
    await db.transaction((tx) async {
      for (final v in [old, retired, grant, next]) {
        await tx.insert('journal', {
          'id': v['id'],
          'body': jsonEncode(v),
        }, conflictAlgorithm: sql.ConflictAlgorithm.replace);
      }
      if (!pending() || !valid(p) || !valid(g) || engine.live(owner) != null) {
        throw '接管条件已改变';
      }
    });
    p['revoked'] = true;
    item['moved'] = true;
    g['checkpoint'] = id;
    engine.host.log[nextId] = next;
    engine.host.expire();
    engine.dispatch.log(
      'claim/$id',
      '已切换执行设备',
      '${DeviceNames.text(owner)} → ${DeviceNames.text(peer)}',
    );
    await engine.dispatch.flush();
    return checkpoint(g);
  }

  Entry checkpoint(Entry g) {
    final j = engine.host.log['${g["peer"]}/${g["checkpoint"]}']!;
    final changes = j['changes'] as Map;
    final count = (j['rows'] as List)
        .takeWhile((r) => changes[_fingerprint(r)]?['state'] == 'complete')
        .length;
    return {'id': g['checkpoint'], 'count': count, 'stamp': j['stamp']};
  }

  Future<void> recover(Entry f) async {
    final id = f['id'] as String;
    if (engine.busy || locks.contains(id)) return;
    await engine._run(() async {
      locks.add(id);
      engine.halted = false;
      try {
        final String peer = f['peer'];
        final validRun = engine._reviewGuard([peer]);
        final r = await engine.chatRpc(peer, {'op': 'claimSort', 'id': id});
        if (r['waiting'] == true) return;
        if (!canRun(id) || engine.closed || engine.halted) return;
        if (engine.jobs.any((j) => j['id'] == r['id'])) return;
        final j = <String, dynamic>{
          'kind': 'job',
          'id': r['id'],
          'state': '接管',
          'flow': id,
          'question': '故障接管',
          'plan': FlowSpec.read(f['spec']).plan.wire,
          'peers': [peer],
          'stamps': {peer: r['stamp']},
          'created': now,
          'index': 0,
          'results': <String>[],
          'rows': <Entry>[],
        };
        final reply = await engine.openSource(j, peer);
        if (reply['stamp'] != r['stamp'] || engine.halted || !canRun(id)) {
          throw '原清单已失效';
        }
        final rows = <Entry>[
          for (final e in reply['rows']) {...e as Entry, 'peer': peer},
        ];
        if (rows.length > FlowSpec.read(f['spec']).pipeline.capacity) {
          throw '超出接管范围';
        }
        final done = r['count'] as int;
        if (done < 0 || done > rows.length) throw '检查点无效';
        final batch = rows.length > 1000 ? 500 : 50;
        j['index'] = done ~/ batch;
        j['resumedItems'] = done;
        j['state'] = '草稿';
        j['results'].add(
          FlowSpec.read(f['spec']).backup ? '更换目的地，重新校验本次备份' : '接管时已完成 $done 项',
        );
        f['status'] = '接管中 · 已完成 $done 项';
        engine.dispatch.log('resume/$id', '已从检查点接管', f['status']);
        await engine.dispatch.flush();
        if (!canRun(id) || !validRun()) throw '接管授权已失效';
        engine._reviews[j] = validRun;
        await engine._confirm(j, rows, false);
      } catch (e) {
        if (!engine.closed) {
          f['status'] = taskProblem(e);
          if (e == '主授权已失效' || e == '备用授权失效') await disable(f);
        }
      } finally {
        locks.remove(id);
      }
    });
  }
}
