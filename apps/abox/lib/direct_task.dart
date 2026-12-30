part of 'directories.dart';

// The coordinator never opens the file. The receiver redeems a single-use
// ticket on its own authenticated connection to the source.
Future<String> _digestFile(String path) => Isolate.run(
  () async =>
      localFileDigest(path) ??
      (await sha256.bind(File(path).openRead()).first).toString(),
);

class _Pull {
  _Pull(this.item, this.valid);
  final Entry item;
  final bool Function() valid;
  final clock = Stopwatch()..start();
  void Function()? abort;
  bool cancelled = false;
  void cancel() {
    cancelled = true;
    abort?.call();
  }

  void check() {
    if (cancelled || !valid()) throw '连接或授权已失效';
  }
}

class _IncomingTasks {
  _IncomingTasks(this.host);
  final TaskEndpoint host;
  FileTasks get engine => host.engine;
  ToolRegistry get tools => host.tools;
  final folderPulls = <String, _Pull>{};
  final running = <String, _Pull>{};
  final approvals = <String, Set<String>>{};
  void stop() {
    for (final p in running.values.followedBy(folderPulls.values)) {
      p.cancel();
    }
  }

  void expire() {
    folderPulls.removeWhere((_, p) {
      if (p.item['state'] != '传输中') return p.clock.elapsed.inSeconds > 60;
      if (p.clock.elapsed.inSeconds > 20 || !p.valid()) p.cancel();
      return false;
    });
    for (final p in running.values.toList()) {
      if (p.clock.elapsed.inSeconds > 20 || !p.valid()) p.cancel();
    }
    if (approvals.length > 128) approvals.clear();
  }

  List<Transfer> matches(Entry r) => host.service.lan
      .read()
      .transfers
      .where(
        (t) =>
            t.incoming &&
            t.peer == r['source'] &&
            t.name == r['name'] &&
            t.size == r['size'] &&
            !t.directory,
      )
      .toList();
  Future<Entry> handle(
    String controller,
    String session,
    Entry q,
    bool Function() pending,
  ) async {
    final String source = q['source'], key = q['key'];
    if (!ToolRegistry.deviceKey(source) ||
        source == controller ||
        !_digest(key)) {
      throw '直传标识无效';
    }
    final id = 'pull/$controller/${q["id"]}/$source/$key';
    final active = running[id];
    if (active != null) {
      active.clock.reset();
      if (q['op'] == 'halt') {
        active.cancel();
        return {'state': '已暂停'};
      }
      final row = active.item;
      if (row['verifying'] == true) {
        return {'state': '传输中', 'verifying': true, 'bytes': row['size']};
      }
      final t = matches(row).where((t) => t.active).firstOrNull;
      return {
        'state': '传输中',
        'bytes': t?.done ?? 0,
        'speed': t?.bytesPerSecond ?? 0,
      };
    }
    final db = await engine.database;
    final saved = (await db.query(
      'journal',
      where: 'id=?',
      whereArgs: [id],
    )).firstOrNull;
    final Entry? last = saved == null
        ? null
        : jsonDecode(saved['body'] as String);
    if (last?['state'] == '已完成') return last!;
    if (q['op'] != 'deliver') return last ?? {'error': '直传任务不存在'};
    final p = engine.live(source);
    final cr = tools.fileRevision(controller), sr = tools.fileRevision(source);
    bool valid() =>
        !engine.closed &&
        engine.live(controller)?.session == session &&
        p != null &&
        engine.live(source)?.session == p.session &&
        engine.enabled(controller) &&
        engine.enabled(source) &&
        cr == tools.fileRevision(controller) &&
        sr == tools.fileRevision(source) &&
        tools.access(ToolSpec.receive, source) != Access.deny &&
        tools.access(ToolSpec.receive, controller) != Access.deny;
    if (!valid() || p == null) throw '来源未连接或收件权限已关闭';
    final Entry row = q['row'];
    if (!_validTaskRow(row) ||
        _fingerprint(row) != key ||
        row['peer'] != source ||
        !_taskId.hasMatch(q['ticket'])) {
      throw '直传文件信息无效';
    }
    final String name = row['path'].split('/').last;
    final scope = 'scope/inbox/receive/$source/$controller';
    final auth = '$scope/$session/${p.session}/$cr/$sr/${q["id"]}';
    final automatic =
        tools.automatic(source, p.session, internet: p.path != 'lan') &&
        tools.automatic(
          controller,
          session,
          internet: engine.live(controller)?.path != 'lan',
        );
    if (!automatic &&
        !tools.permits(scope) &&
        approvals[auth]?.contains(key) != true) {
      final rows = List<Entry>.from(q['batch']);
      if (rows.isEmpty ||
          rows.length > 200 ||
          rows.any((r) => !_validTaskRow(r) || r['peer'] != source)) {
        throw '清单异常';
      }
      final keys = rows.map(_fingerprint).toSet();
      if (!keys.contains(key)) throw '文件不在本次任务中';
      final total = rows.fold<int>(0, (s, r) => s + (r['size'] as int));
      final choice = await host.review(
        controller,
        '从 ${DeviceNames.text(source)} 直接接收 ${rows.length} 项 · ${sizeText(total)} 到本机收件箱\n${rows.map((r) => r["path"]).join("\n")}',
        () => pending() && valid(),
        limited: '允许一次仅接收本清单。连接或长期授权允许此控制方从上述来源发起其他收件，可在任务目录页撤销。',
      );
      if (!valid() || !pending()) throw '收件授权失效';
      if (choice == Access.ask) {
        approvals[auth] = keys;
      } else {
        tools.remember(scope, choice == Access.always);
      }
    }
    if (!pending() || !valid() || running.length + activeFolders >= 3) {
      throw '收件繁忙或请求已过期';
    }
    final Entry record = {
      'id': id,
      'kind': 'pull',
      'state': '传输中',
      'name': name,
      'source': source,
      'size': row['size'],
      'hash': row['hash'],
    };
    record['before'] =
        last?['before'] ??
        matches(record)
            .where((t) => t.status == 'complete')
            .map((t) => t.id)
            .toList();
    await engine.save(record);
    final pull = running[id] = _Pull(record, valid);
    unawaited(receive(p, pull, q['ticket'], controller));
    return {'state': '传输中'};
  }

  Future<void> receive(
    Peer source,
    _Pull pull,
    String ticket,
    String controller,
  ) async {
    final r = pull.item;
    final service = host.service;
    try {
      pull.check();
      Transfer? received;
      for (final t in matches(r)) {
        if (t.status != 'complete' ||
            (r['before'] as List).contains(t.id) ||
            !_digest(t.id)) {
          continue;
        }
        final f = File('${service.lan.path}/inbox/${t.id}.data');
        if (await f.exists() && await _digestFile(f.path) == r['hash']) {
          received = t;
          break;
        }
      }
      if (received == null) {
        pull.check();
        final reply = await service.request(source, {
          'action': 'task_fetch',
          'root': ticket,
          'path': [r['name']],
          'query': r['size'].toString(),
        }, onCancel: (fn) => pull.abort = fn);
        received = Transfer(reply['transfer']);
        r['verifying'] = true;
        final t = received;
        if (!t.incoming ||
            t.peer != source.id ||
            t.status != 'complete' ||
            t.directory ||
            !_digest(t.id) ||
            t.size != r['size'] ||
            t.done != t.size ||
            t.name != r['name'] ||
            await _digestFile('${service.lan.path}/inbox/${t.id}.data') !=
                r['hash']) {
          throw '直传文件未通过校验';
        }
      }
      pull.check();
      engine.book.info.transfers([received]);
      r
        ..['state'] = '已完成'
        ..['receipt'] = received.id
        ..['bytes'] = received.size
        ..['resumed'] = received.resumed;
      engine.book.audit(
        ToolSpec.tasks,
        controller,
        '直传校验通过 · ${sizeText(received.size)}',
      );
    } catch (e) {
      r
        ..['state'] = '需复核'
        ..['error'] = taskProblem(e);
    } finally {
      try {
        if (!engine.closed) await engine.save(r);
      } catch (_) {
        engine.failure = '未能保存直传结果';
      }
      running.remove(r['id']);
    }
  }
}

extension DirectTask on FileTasks {
  Future<String> forward(Entry job, Entry row, void Function() check) async {
    final String source = row['peer'], target = job['target'];
    final key = _fingerprint(row);
    final label = '${DeviceNames.text(source)} → ${DeviceNames.text(target)}';
    final Entry track = {
      'op': 'track',
      'id': job['id'],
      'source': source,
      'key': key,
    };
    final batch = [
      for (final op in job['actions'])
        if (op['op'] == 'collect' && op['row']['peer'] == source) op['row'],
    ];
    final permit = await rpc(source, {
      'op': 'fetch',
      'id': job['id'],
      'key': key,
    });
    check();
    var complete = false;
    try {
      var result = await rpc(target, {
        ...track,
        'op': 'deliver',
        'ticket': permit['ticket'],
        'row': row,
        'batch': batch,
      });
      while (true) {
        check();
        if (result['state'] == '已完成') {
          if (result['hash'] != row['hash'] ||
              result['bytes'] != row['size'] ||
              !_digest(result['receipt'])) {
            throw '直传回执无效';
          }
          complete = true;
          job.remove('progress');
          return '$label · 已校验 ${row["path"]} · ${sizeText(row["size"])}';
        }
        if (result['state'] != '传输中') throw '直传中断，请复核后继续';
        final int bytes = result['bytes'] ?? 0, speed = result['speed'] ?? 0;
        job['fraction'] = (bytes / max(1, row['size'] as int))
            .clamp(0, 1)
            .toDouble();
        job['progress'] = result['verifying'] == true
            ? '$label · 正在校验内容'
            : '$label · ${sizeText(bytes)} / ${sizeText(row["size"])} · ${sizeText(speed)}/s';
        changed();
        await Future<void>.delayed(const Duration(milliseconds: 550));
        check();
        final v = await rpc(source, {
          'op': 'validate',
          'id': job['id'],
          'key': key,
        });
        if (v['valid'] != true) throw '来源授权已失效';
        result = await rpc(target, track);
      }
    } finally {
      job.remove('fraction');
      job.remove('progress');
      final peer = live(target);
      if (!complete && peer != null) {
        try {
          await service.request(peer, {
            'action': 'task_rpc',
            'root': '',
            'path': <String>[],
            'query': jsonEncode({...track, 'op': 'halt'}),
          });
        } catch (_) {}
      }
    }
  }
}
