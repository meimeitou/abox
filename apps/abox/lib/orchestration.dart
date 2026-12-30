part of 'directories.dart';

const gates = {'always': '始终执行', 'some': '上一步有结果', 'empty': '上一步无结果'};
bool gateAllows(String gate, int found) => switch (gate) {
  'always' => true,
  'some' => found > 0,
  'empty' => found == 0,
  _ => false,
};

extension ChainEngine on Automation {
  Future<void> addProgram(
    String name,
    List<Entry> nodes, {
    required bool daily,
    required int minute,
  }) async {
    for (final node in nodes) {
      resolveNode(node);
    }
    final program = <String, dynamic>{
      'id': _nonce(),
      'name': name,
      'nodes': nodes,
      'daily': daily,
      'enabled': true,
      'minute': minute,
      'state': '等待触发',
    };
    programs.insert(0, program);
    try {
      await engine.save(settings);
    } catch (_) {
      programs.remove(program);
      rethrow;
    }
  }

  List get programs => settings.putIfAbsent('chains', () => []);
  List<Entry> get choices => flows.values
      .where(
        (f) =>
            valid(f) &&
            f['original'] == null &&
            f['enabled'] == true &&
            !FlowSpec.read(f['spec']).pipeline.review,
      )
      .toList();
  List<Entry> resolveNode(Entry n) {
    final ids = List<String>.from(n['ids']);
    if (ids.isEmpty ||
        ids.length > 20 ||
        ids.toSet().length != ids.length ||
        !gates.containsKey(n['gate'])) {
      throw '节点配置无效';
    }
    final items = <Entry>[];
    for (final id in ids) {
      final f = flows[id];
      if (f == null || !canRun(id) || f['original'] != null) throw '节点授权已失效';
      final spec = FlowSpec.read(f['spec']);
      if (spec.pipeline.review ||
          ids.length > 1 && !['search', 'duplicates'].contains(spec.action)) {
        throw '只允许清单和查重并行';
      }
      items.add(f);
    }
    return items;
  }

  String? dueEvent(Entry c, DateTime time) {
    if (c['daily'] != true ||
        c['enabled'] != true ||
        time.hour * 60 + time.minute < c['minute']) {
      return null;
    }
    final tag = '${time.year}-${time.month}-${time.day}';
    return tag == c['event'] ? null : tag;
  }

  bool startDueChain() {
    for (final Entry c in programs) {
      if (c['state'] == '执行中') {
        c['state'] = '中断待复核';
        engine.changed();
        continue;
      }
      if (['暂停', '中断待复核', '需复核'].contains(c['state'])) continue;
      final event = dueEvent(c, DateTime.now());
      if (event != null) {
        unawaited(
          play(c, event: event).catchError((_) {
            c['state'] = '需复核';
          }),
        );
        return true;
      }
    }
    return false;
  }

  Future<void> play(Entry c, {String? event}) async {
    if (runningChain ||
        engine.busy ||
        locks.isNotEmpty ||
        paused ||
        engine.closed) {
      throw '当前无法运行';
    }
    final nodes = List<Entry>.from(c['nodes']);
    if (nodes.isEmpty || nodes.length > 50) throw '需要 1 至 50 个节点';
    final resume = ['暂停', '中断待复核', '需复核'].contains(c['state']);
    if (event != null && (resume || event == c['event'])) return;
    runningChain = true;
    if (!resume) {
      c['cursor'] = 0;
      c['hits'] = 0;
      c['run'] = _nonce();
      c['trace'] = <String>[];
    }
    if (event != null) c['event'] = event;
    c['state'] = '执行中';
    c.remove('error');
    c.remove('stop');
    try {
      await engine.save(settings);
      while (c['cursor'] < nodes.length) {
        if (engine.closed) return;
        if (paused || c['stop'] == true) {
          c['state'] = '暂停';
          break;
        }
        final int i = c['cursor'];
        final n = nodes[i];
        if (!gateAllows(n['gate'], c['hits'])) {
          c['trace'].add('第 ${i + 1} 步 · 条件未命中');
        } else {
          final items = resolveNode(n);
          final key = '${c["run"]}/$i';
          Entry? prior(Entry f) =>
              history(f).where((j) => j['node'] == key).firstOrNull;
          final pending = <Entry>[];
          for (final f in items) {
            final j = prior(f);
            if (j == null) {
              pending.add(f);
            } else if (j['state'] != '已完成') {
              throw '请在任务中心处理未完成的步骤，或结束此编排';
            }
          }
          if (pending.any((f) => engine.live(f['peer']) == null)) {
            throw '设备离线，重新连接后继续';
          }
          if (items.length > 1 && pending.isNotEmpty) {
            if (await inspectMany(pending, node: key) != pending.length) {
              throw '部分检查失败，已保留完成项';
            }
          } else if (pending.isNotEmpty) {
            final f = pending.single;
            final last = history(f).firstOrNull;
            if (last != null &&
                !['已完成', '已取消', '已撤销'].contains(last['state'])) {
              throw '请先处理同一工作流的未完成任务';
            }
            await run(f, node: key);
          }
          var count = 0;
          for (final f in items) {
            final j = prior(f);
            if (!canRun(f['id']) || j != null && j['state'] != '已完成') {
              throw '步骤未完成或权限已改变';
            }
            count += (j?['rows'] as List?)?.length ?? 0;
          }
          c['hits'] = count;
          c['trace'].add('第 ${i + 1} 步 · ${items.length} 项工作流 · $count 个结果');
        }
        c['cursor'] = i + 1;
        await engine.save(settings);
      }
      if (c['cursor'] == nodes.length) c['state'] = '已完成';
    } catch (e) {
      c['state'] = '需复核';
      c['error'] = taskProblem(e);
    } finally {
      try {
        if (!engine.closed) {
          await engine.save(settings);
          engine.dispatch.log(
            _nonce(),
            '编排 · ${c["state"]}',
            '${c["name"]} · ${c["cursor"]} / ${nodes.length}',
          );
          await engine.dispatch.flush();
        }
      } finally {
        runningChain = false;
        engine.changed();
      }
    }
  }
}
