part of 'directories.dart';

// The controller sends metadata only. The destination requests each item over
// its own authenticated directory session, including normal source approval.
bool validFolderBatch(List files) =>
    files.isNotEmpty &&
    files.length <= 100 &&
    files.every(
      (f) =>
          f is Entry &&
          f['path'] is List &&
          f['path'].isNotEmpty &&
          f['path'].length <= 32 &&
          f['path'].every((s) => s is String && _component(s)) &&
          f['size'] is int &&
          f['size'] >= 0 &&
          f['size'] <= 16 * 1024 * 1024 * 1024,
    );

extension _FolderReceiver on _IncomingTasks {
  int get activeFolders =>
      folderPulls.values.where((p) => p.item['state'] == '传输中').length;
  Future<Entry> folderRequest(
    String controller,
    String session,
    Entry q,
    bool Function() pending,
  ) async {
    final key = '$controller/$session/${q["id"]}';
    final old = folderPulls[key];
    if (q['op'] != 'folderPull') {
      if (old == null) throw '直传已过期';
      if (q['op'] == 'folderCancel') old.cancel();
      old.clock.reset();
      return {...old.item};
    }
    final String source = q['source'], root = q['root'];
    final files = List<Entry>.from(q['files']);
    if (old != null ||
        !ToolRegistry.deviceKey(source) ||
        source == controller ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,96}$').hasMatch(root) ||
        !validFolderBatch(files)) {
      throw '直传清单无效';
    }
    final p = engine.live(source);
    if (p == null) throw '请先让接收端连接来源设备';
    final cr = tools.fileRevision(controller), sr = tools.fileRevision(source);
    bool valid() =>
        !engine.closed &&
        engine.live(controller)?.session == session &&
        engine.live(source)?.session == p.session &&
        engine.enabled(controller) &&
        engine.enabled(source) &&
        cr == tools.fileRevision(controller) &&
        sr == tools.fileRevision(source) &&
        tools.access(ToolSpec.receive, source) != Access.deny &&
        tools.access(ToolSpec.receive, controller) != Access.deny;
    if (!valid()) throw '接收权限已关闭';
    final total = files.fold<int>(0, (n, f) => n + (f['size'] as int));
    if (!tools.permits('scope/inbox/receive/$source/$controller')) {
      await host.review(
        controller,
        '从 ${p.cardName} 直接接收 ${files.length} 项 · ${sizeText(total)} 到本机收件箱\n${files.map((f) => f["path"].join("/")).join("\n")}',
        () => pending() && valid(),
        once: true,
      );
    }
    if (!valid() || !pending() || running.length + activeFolders >= 3) {
      throw '接收繁忙或授权已失效';
    }
    final row = <String, dynamic>{'state': '传输中', 'count': 0};
    final pull = folderPulls[key] = _Pull(row, valid);
    Future<void> receive() async {
      try {
        for (final f in files) {
          pull.check();
          final r = await host.service.request(p, {
            'action': 'download',
            'root': root,
            'path': f['path'],
            'query': '',
            'offset': 0,
          }, onCancel: (abort) => pull.abort = abort);
          pull.abort = null;
          pull.check();
          final t = Transfer(r['transfer']);
          if (t.status != 'complete' ||
              !t.incoming ||
              t.directory ||
              !_digest(t.id) ||
              t.peer != source ||
              t.name != f['path'].last ||
              t.size != f['size']) {
            throw '文件校验失败';
          }
          row['count']++;
        }
        row['state'] = '已完成';
      } catch (e) {
        row['state'] = '失败';
        row['reason'] = pull.cancelled
            ? '已停止'
            : e is String
            ? e
            : '接收失败';
      } finally {
        pull.abort = null;
        pull.clock.reset();
      }
    }

    unawaited(receive());
    return {...row};
  }
}

extension FolderSender on DirectoryService {
  Future<void> sendDirect(
    Peer from,
    Peer to,
    String root,
    List<Entry> selection,
    bool Function() stop,
    void Function(String) update,
  ) async {
    final files = [
      for (final f in selection)
        <String, dynamic>{'path': f['path'], 'size': f['size']},
    ];
    if (!validFolderBatch(files)) throw '直传需要已知文件大小的有效清单';
    final id = _nonce();
    final job = <String, dynamic>{
      'state': '进行中',
      'route': '${from.cardName} → ${to.cardName}',
    };
    directJobs.insert(0, job);
    if (directJobs.length > 30) directJobs.removeLast();
    void report(String msg) {
      job['detail'] = msg;
      tasks.changed();
      update(msg);
    }

    Future<Entry> call(String op) {
      if (tasks.live(to.id)?.session != to.session) throw '接收端连接已改变';
      return request(to, {
        'action': 'task_rpc',
        'root': '',
        'path': <String>[],
        'query': jsonEncode({
          'id': id,
          'op': op,
          if (op == 'folderPull') ...{
            'source': from.id,
            'root': root,
            'files': files,
          },
        }),
      });
    }

    report('等待 ${to.cardName} 确认直传');
    try {
      var r = await call('folderPull');
      while (r['state'] == '传输中') {
        report('设备间直传 · 已接收 ${r["count"]} / ${files.length}');
        await Future<void>.delayed(const Duration(milliseconds: 700));
        r = await call(
          stop() || tasks.live(from.id)?.session != from.session
              ? 'folderCancel'
              : 'folderTrack',
        );
      }
      if (r['state'] != '已完成' || r['count'] != files.length) {
        throw '${r["reason"] ?? "直传失败"} · 已接收 ${r["count"] ?? 0} 项';
      }
      job['state'] = '已完成';
      report('已直传 ${files.length} 项至 ${to.cardName}');
    } catch (e) {
      job['state'] = '失败';
      report(e is String ? e : '无法确认直传结果');
      rethrow;
    }
  }
}
