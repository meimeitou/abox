part of 'directories.dart';

Entry manifestPage(Entry item, int offset) {
  final List rows = item['rows'];
  if (offset < 0 || offset > rows.length) throw '清单位置无效';
  final page = <Entry>[];
  var bytes = 0;
  for (final row in rows.skip(offset)) {
    bytes += utf8.encode(jsonEncode(row)).length + 1;
    if (bytes > 270000 || page.length == 200) break;
    page.add(row);
  }
  if (page.isEmpty && offset < rows.length) throw '单项过大';
  return {
    'stamp': item['stamp'],
    'rows': page,
    'more': offset + page.length < rows.length,
  };
}

extension TaskBatch on TaskEndpoint {
  Future<Map<String, String>> manifest() async => {
    for (final r in await scan()) r['path']: r['hash'],
  };

  // Only copy into new paths. Persist the verified destinations before removing
  // originals, then use the native compare-and-delete for each file.
  Future<Entry> sortBatch(
    Entry item,
    TaskPlan plan,
    List<String> keys,
    void Function() check,
  ) async {
    if (keys.isEmpty ||
        keys.length > ((item['rows'] as List).length > 1000 ? 500 : 50) ||
        keys.toSet().length != keys.length) {
      throw '批次不合法';
    }
    final byKey = {for (final r in item['rows']) _fingerprint(r): r};
    final Map changes = item['changes'];
    final before = await manifest();
    final pending = <Entry>[];
    for (final key in keys) {
      check();
      final r = byKey[key];
      if (r == null) throw '文件不在已批准清单内';
      final String path = r['path'], hash = r['hash'], to = plan.target(path);
      final Entry? old = changes[key];
      if (old?['state'] == 'complete') continue;
      if (old?['state'] == 'restored') throw '已撤销，不能重复执行';
      if (old?['state'] == 'removing' &&
          before[path] == null &&
          before[to] == hash) {
        old!['state'] = 'complete';
        continue;
      }
      if (before[path] != hash) throw '原文件已变化 · $path';
      if (before.containsKey(to) &&
          (before[to] != hash || old == null || old['state'] == 'prepared')) {
        throw '目标冲突 · $to';
      }
      final Entry entry =
          old ??
          {
            'path': path,
            'hash': hash,
            'to': to,
            'state': 'prepared',
            'copy': false,
          };
      changes[key] = entry;
      pending.add(entry);
    }
    await engine.save(item);
    try {
      for (final c in pending) {
        check();
        if (!before.containsKey(c['to'])) {
          await apply(c['to'], '', c['hash']);
          c['state'] = 'created';
        }
      }
      final after = await manifest();
      for (final c in pending) {
        if (after[c['to']] != c['hash']) throw '目标校验失败，保留原件';
        c['state'] = 'removing';
      }
      await engine.save(item);
      for (final c in pending) {
        check();
        await apply(c['path'], c['hash'], '');
        c['state'] = 'complete';
      }
    } finally {
      await engine.save(item);
    }
    return {'done': true, 'message': '已按类型整理 ${keys.length} 项'};
  }

  Future<Entry> undo(
    String job,
    String peer,
    Entry q,
    bool Function() pending,
  ) async {
    final item = this.log[job];
    if (item == null ||
        item['moved'] == true ||
        item['peer'] != peer ||
        item['root'] != root?['plan'] ||
        item['stamp'] != q['stamp']) {
      throw '原任务或目录已失效';
    }
    final Map changes = item['changes'];
    if (changes.isEmpty) throw '没有可撤销操作';
    final todo = changes.values
        .cast<Entry>()
        .where((v) => v['state'] != 'restored')
        .toList();
    final rev = tools.fileRevision(peer);
    bool valid() =>
        pending() &&
        rev == tools.fileRevision(peer) &&
        root?['plan'] == item['root'];
    if (todo.isNotEmpty) {
      await review(
        peer,
        '撤销「${TaskPlan.parse(item['plan']).label}」的 ${todo.length} 项更改？\n目录 · ${root!['name']}\n${todo.take(6).map((c) => c['path']).join('\n')}\n还原原件，移除对应副本。遇到冲突停止。',
        valid,
        once: true,
      );
      _leases.remove(job);
      for (var start = 0; start < todo.length; start += 2500) {
        await restoreBatch(item, todo.skip(start).take(2500).toList(), valid);
      }
    }
    return {'done': true};
  }

  Future<void> restoreBatch(
    Entry item,
    List<Entry> todo,
    bool Function() valid,
  ) async {
    void check() {
      if (!valid()) throw '撤销中断，已恢复部分会保留';
    }

    final before = await manifest();
    for (final c in todo) {
      check();
      final String path = c['path'], to = c['to'], hash = c['hash'];
      if (before.containsKey(path) && before[path] != hash ||
          to.isNotEmpty && before.containsKey(to) && before[to] != hash) {
        throw '文件已变化，未覆盖 · $path';
      }
      if (!before.containsKey(path)) {
        await verifyBlob(hash);
        check();
        await apply(path, '', hash);
      }
    }
    final after = await manifest();
    try {
      for (final c in todo) {
        check();
        if (after[c['path']] != c['hash']) throw '原件恢复校验失败';
        if (c['to'] != '' &&
            before.containsKey(c['to']) &&
            c['state'] != 'prepared') {
          await apply(c['to'], c['hash'], '');
        }
        c['state'] = 'restored';
      }
    } finally {
      await engine.save(item);
    }
    engine.book.audit(TaskEndpoint.spec, item['peer'], '已撤销 ${todo.length} 项');
  }
}

extension UndoTasks on FileTasks {
  Future<void> undoJob(Entry j) async {
    if (busy || j['state'] != '已完成' || !TaskPlan.parse(j['plan']).writes) {
      throw '当前任务不可撤销';
    }
    await _run(() async {
      halted = false;
      changed();
      for (final peer in (j['rows'] as List).map((r) => r['peer']).toSet()) {
        if ((j['undonePeers'] as List?)?.contains(peer) == true) continue;
        final r = await rpc(peer, {
          'id': j['id'],
          'op': 'undo',
          'stamp': j['stamps'][peer],
        });
        if (r['done'] != true) throw '撤销未完成';
        (j['undonePeers'] ??= []).add(peer);
        await save(j);
      }
      j['state'] = '已撤销';
      await save(j);
    });
  }
}
