part of 'directories.dart';

class FilePermit {
  FilePermit(
    this.peer,
    this.session,
    this.action,
    this.file,
    this.revision,
    this.once,
  ) : issued = Stopwatch()..start();
  final String peer, session;
  final FileAction action;
  final Entry file;
  final (int, int) revision;
  final bool once;
  final Stopwatch issued;
  bool permits(ToolRegistry tools, String id, String epoch, Entry q) {
    return id == peer &&
        session == epoch &&
        issued.elapsed.inMinutes < 15 &&
        tools.fileRevision(id) == revision &&
        tools.fileToolsEnabled(id) &&
        (once
            ? tools.access(ToolSpec.workspace, id) == Access.ask
            : tools.authorized(ToolSpec.workspace, id, epoch)) &&
        (action.downloads
            ? q['action'] == 'workspace_pull'
            : action == FileAction.duplicates &&
                  q['action'] == 'workspace_hash') &&
        q['query'] == file['size'].toString() &&
        listEqualsName(q['path'], file['name']);
  }

  static bool listEqualsName(dynamic path, String name) =>
      path is List && path.length == 1 && path.single == name;
}

String _handle() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

typedef _Match = ({
  Peer peer,
  String handle,
  String name,
  int size,
  String location,
});

class WorkspaceFiles {
  WorkspaceFiles(this.service);
  final DirectoryService service;
  Conversations get book => service.book;
  static const spec = ToolSpec.workspace;
  final _permits = <String, FilePermit>{};
  void stop() {
    _permits.clear();
    book.fileRun?.cancel();
  }

  void expire(List<Peer> peers) {
    _permits.removeWhere(
      (_, p) =>
          p.issued.elapsed.inMinutes >= 15 ||
          p.revision != book.tools.fileRevision(p.peer) ||
          !peers.any(
            (v) =>
                v.id == p.peer &&
                v.trusted &&
                v.connected &&
                v.session == p.session,
          ),
    );
  }

  bool _connected(String peer, String epoch) =>
      !service.closed &&
      service.online.any((p) => p.id == peer && p.session == epoch);
  Future<void> serve(Entry e) async {
    final String peer = e['peer'], session = e['session'], id = e['id'];
    final Entry q = e['request'];
    final tools = book.tools;
    final lan = service.lan;
    bool valid() =>
        _connected(peer, session) &&
        lan.clip({'op': 'pending', 'id': id}) &&
        tools.fileToolsEnabled(peer);
    Entry reply;
    File? staged;
    var label = '多设备文件';
    final scan = q['action'] == 'workspace_scan';
    try {
      if (!valid()) throw '访问已拒绝';
      if (scan) {
        final plan = FileIntent.parse(jsonDecode(q['query']));
        label = plan.label;
        bool once = false;
        if (!tools.authorized(spec, peer, session)) {
          final rev = tools.fileRevision(peer);
          bool pending() =>
              valid() &&
              tools.fileRevision(peer) == rev &&
              tools.access(spec, peer) == Access.ask;
          if (service.asking || !service.context.mounted || !pending()) {
            throw '审批不可用';
          }
          service.asking = true;
          try {
            final choice = await reviewTool(
              service.context,
              peer,
              pending,
              '${plan.label}\n在所有授权目录查找，最多 200 个文件。${plan.action.downloads
                  ? "允许对方批量获取匹配的副本。"
                  : plan.action == FileAction.duplicates
                  ? "仅返回路径、大小和内容摘要。"
                  : "仅返回文件列表。"}',
              spec,
            );
            if (!pending() || choice == null) throw '访问已拒绝';
            once = choice == Access.ask;
            if (!once && !tools.grantSession(spec, peer, session)) {
              throw '授权已失效';
            }
          } finally {
            service.asking = false;
          }
        }
        final rev = tools.fileRevision(peer);
        bool allowed() =>
            valid() &&
            rev == tools.fileRevision(peer) &&
            (once || tools.authorized(spec, peer, session));
        final roots = await folderRows();
        if (roots.isEmpty) throw '没有授权目录';
        final rows = <Json>[];
        final pending = <String, FilePermit>{};
        int bytes = 0;
        bool truncated = false;
        final queue = [
          for (final root in roots) (root: root, path: <String>[]),
        ];
        outer:
        for (int i = 0; i < queue.length; i++) {
          if (!allowed()) throw '授权失效';
          final dir = queue[i];
          final entries = await folderRows({
            'root': dir.root['id'],
            'path': dir.path,
          });
          for (final item in entries) {
            final String name = item['name'];
            if (!visibleName(name)) continue;
            final path = [...dir.path, name];
            if (item['dir'] == true) {
              if (path.length < 32 && queue.length < 200) {
                queue.add((root: dir.root, path: path));
              } else {
                truncated = true;
              }
              continue;
            }
            if (!name.toLowerCase().contains(plan.keyword.toLowerCase())) {
              continue;
            }
            if (item['size'] is! int ||
                item['size'] < 0 ||
                item['size'] > 16 << 30) {
              truncated = true;
              continue;
            }
            final handle = _handle();
            final row = {
              'name': name,
              'size': item['size'],
              'location': [dir.root['name'], ...dir.path].join('/'),
              'handle': handle,
            };
            bytes += utf8.encode(jsonEncode(row)).length;
            if (rows.length >= 200 || bytes > 265000) {
              truncated = true;
              break outer;
            }
            rows.add(row);
            if (plan.action != FileAction.search) {
              pending[handle] = FilePermit(
                peer,
                session,
                plan.action,
                {
                  'root': dir.root['id'],
                  'path': path,
                  'size': item['size'],
                  'name': name,
                },
                rev,
                once,
              );
            }
          }
        }
        final current = await folderRows();
        if (!allowed() ||
            roots.any((r) => !current.any((c) => c['id'] == r['id']))) {
          throw '授权目录已改变';
        }
        _permits.removeWhere((_, v) => v.peer == peer);
        _permits.addAll(pending);
        reply = {'rows': rows, 'truncated': truncated};
        label += ' · ${rows.length} 项 · ${once ? "允许一次" : "连接授权"}';
      } else {
        final permit = _permits[q['root']];
        if (permit == null || !permit.permits(tools, peer, session, q)) {
          throw '文件许可已失效';
        }
        _permits.remove(q['root']);
        final f = permit.file;
        final token = await folders.invokeMethod<String>('folderStage', {
          'root': f['root'],
          'path': f['path'],
          'limit': f['size'],
        });
        if (token == null || !RegExp(r'^[0-9a-f]{32}$').hasMatch(token)) {
          throw '读取文件失败';
        }
        staged = File('${lan.path}/outbox/$token');
        if (await staged.length() != f['size'] ||
            !(await folderRows()).any((r) => r['id'] == f['root']) ||
            !valid() ||
            !permit.permits(tools, peer, session, q)) {
          throw '文件已变化或授权已撤销';
        }
        reply = {'token': token};
      }
    } catch (error) {
      reply = {'error': error is String ? error : '文件操作失败，检查目录权限与空间'};
    }
    final sent =
        !service.closed && lan.clip({'op': 'serve', 'id': id, 'result': reply});
    if (staged != null && (!sent || reply['token'] == null)) {
      try {
        await staged.delete();
      } on FileSystemException {
        /* Native stream already cleaned it up. */
      }
    }
    if (!service.closed && (scan || reply['error'] != null)) {
      book.audit(
        spec,
        peer,
        '$label · ${reply["error"] ?? (sent ? "已应答" : "已断开")}',
      );
    }
  }

  Future<String> execute(FilePlanRun run, FileIntent intent) async {
    final matches = <_Match>[];
    final query = intent.wire;
    final tools = book.tools;
    var scanned = 0;
    final revision = {
      for (final p in run.peers) p.id: tools.fileRevision(p.id),
    };
    bool valid(Peer p) =>
        _connected(p.id, p.session) &&
        tools.fileToolsEnabled(p.id) &&
        revision[p.id] == tools.fileRevision(p.id) &&
        (!intent.action.downloads ||
            tools.access(ToolSpec.receive, p.id) != Access.deny);
    Future<Entry> request(Peer p, Entry data) async {
      if (!valid(p)) throw '连接或授权失效';
      final r = await run.request(
        (bind) => service.request(p, data, onCancel: bind),
      );
      if (!valid(p)) throw '连接或授权失效';
      return r;
    }

    void failure(Peer p, Object e) {
      run.check();
      run.issues.add('${p.cardName} · ${e is String ? e : "请求失败"}');
    }

    run.update(
      '正在请求 ${run.peers.length} 台设备 · ${intent.label}',
      state: 'approval',
    );
    await Future.wait(
      run.peers.map((p) async {
        try {
          final response = await request(p, {
            'action': 'workspace_scan',
            'root': '',
            'path': <String>[],
            'query': jsonEncode(query),
          });
          final rows = List<Json>.from(response['rows']);
          final seen = <String>{};
          if (rows.length > 200 ||
              rows.any(
                (r) =>
                    r['name'] is! String ||
                    !visibleName(r['name']) ||
                    !r['name'].toLowerCase().contains(
                      intent.keyword.toLowerCase(),
                    ) ||
                    r['size'] is! int ||
                    r['size'] < 0 ||
                    r['size'] > 16 << 30 ||
                    r['location'] is! String ||
                    r['location'].length > 8192 ||
                    !RegExp(r'^[a-f0-9]{32}$').hasMatch(r['handle']) ||
                    !seen.add(r['handle']),
              )) {
            throw '清单无效';
          }
          if (response['truncated'] == true) {
            run.issues.add('${p.cardName} · 仅扫描部分目录，请缩小范围');
          }
          matches.addAll(
            rows.map(
              (r) => (
                peer: p,
                handle: r['handle'] as String,
                name: r['name'] as String,
                size: r['size'] as int,
                location: r['location'] as String,
              ),
            ),
          );
          scanned++;
        } catch (e) {
          failure(p, e);
        }
      }),
    );
    run.check();
    if (scanned == 0) throw '没有可访问的设备';
    matches.sort((a, b) => a.name.compareTo(b.name));
    Json display(_Match m, String detail) => {
      'name': m.name,
      'peer': m.peer.label,
      'detail': '$detail · ${sizeText(m.size)} · ${m.location}',
    };
    Future<Entry> use(_Match m, String action) => request(m.peer, {
      'action': action,
      'root': m.handle,
      'path': [m.name],
      'query': m.size.toString(),
    });
    final scope = '${intent.label} · 已扫描 $scanned / ${run.peers.length} 台设备';
    String finish(String summary) {
      final message = run.issues.isEmpty ? summary : '$summary（部分完成）';
      run.update(message);
      for (final p in run.peers) {
        book.audit(spec, p.id, message);
      }
      return message;
    }

    if (matches.isEmpty) return finish('$scope，未找到匹配文件。');
    if (intent.action == FileAction.search) {
      run.rows.addAll(matches.map((m) => display(m, '匹配')));
      return finish('$scope，找到 ${matches.length} 个文件。');
    }
    if (intent.action == FileAction.duplicates) {
      final sizes = <int, int>{};
      for (final m in matches) {
        sizes[m.size] = (sizes[m.size] ?? 0) + 1;
      }
      final candidates = matches.where((m) => sizes[m.size]! > 1).toList();
      final groups = <String, List<_Match>>{};
      for (final (i, m) in candidates.indexed) {
        run.update(
          '核对内容摘要 · ${i + 1} / ${candidates.length}',
          total: candidates.length,
          done: i,
        );
        try {
          final r = await use(m, 'workspace_hash');
          final String hash = r['digest'];
          if (!validDigest(hash)) throw '文件摘要无效';
          groups.putIfAbsent('${m.size}/$hash', () => []).add(m);
        } catch (e) {
          failure(m.peer, e);
        }
      }
      var count = 0, bytes = 0;
      for (final group in groups.values.where((g) => g.length > 1)) {
        count++;
        bytes += group.first.size * (group.length - 1);
        run.rows.addAll(group.map((m) => display(m, '重复组 $count')));
      }
      return finish(
        '$scope，${matches.length} 个候选文件中查到 $count 组重复，冗余 ${sizeText(bytes)}。未删除文件。',
      );
    }
    final (selected, organize) = await _review(run, intent, matches, valid);
    if (selected.isEmpty) throw '已拒绝';
    var success = 0, bytes = 0;
    for (final (i, m) in selected.indexed) {
      run.update(
        '接收 ${i + 1} / ${selected.length} · ${m.name}',
        state: 'transferring',
        total: selected.length,
        done: i,
      );
      try {
        final transfer = Transfer((await use(m, 'workspace_pull'))['transfer']);
        if (!transfer.incoming ||
            transfer.directory ||
            transfer.status != 'complete' ||
            transfer.name != m.name ||
            transfer.size != m.size ||
            transfer.done != m.size ||
            transfer.peer != m.peer.id ||
            !validDigest(transfer.digest)) {
          throw '收件校验未通过';
        }
        book.info.transfers([transfer]);
        var detail = '已接收';
        if (organize) {
          final item = book.info.receipts[transfer.id];
          if (item == null) throw '已接收，分类失败';
          final category = archiveOf(item.kind, m.name);
          book.info.classify({transfer.id}, category);
          detail = '已归类 · $category';
        }
        run.rows.add(display(m, detail));
        success++;
        bytes += m.size;
      } catch (e) {
        failure(m.peer, e);
        run.rows.add(display(m, '未完成'));
      }
    }
    final message =
        '已${organize ? "接收并分类" : "接收"} $success / ${selected.length} 个文件，共 ${sizeText(bytes)}。';
    if (success == 0) throw '没有完成收件，请检查连接和授权';
    return finish(message);
  }

  Future<(List<_Match>, bool)> _review(
    FilePlanRun run,
    FileIntent plan,
    List<_Match> files,
    bool Function(Peer) valid,
  ) async {
    run.update('等待确认 · ${files.length} 个文件', state: 'approval');
    var organize = plan.action == FileAction.organize;
    final selected = files.where((m) => valid(m.peer)).toSet();
    final context = service.context;
    if (!context.mounted || selected.isEmpty) throw '设备已断开';
    ModalRoute<dynamic>? dialog;
    final timer = Timer.periodic(const Duration(milliseconds: 300), (_) {
      final r = dialog;
      if (r != null &&
          r.isActive &&
          (run.stopped || service.closed || !files.any((m) => valid(m.peer)))) {
        r.navigator?.removeRoute(r);
      }
    });
    try {
      final approved = await showDialog<bool>(
        context: context,
        builder: (ctx) {
          dialog = ModalRoute.of(ctx);
          return StatefulBuilder(
            builder: (ctx, redraw) => AlertDialog(
              title: Text(organize ? '接收并按类型整理' : '确认批量接收'),
              content: SizedBox(
                width: 520,
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: files.length + 2,
                  itemBuilder: (_, index) {
                    if (index == 0) {
                      return CheckboxListTile(
                        key: const ValueKey('organize-copies'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('将副本按类型归类'),
                        subtitle: const Text('保存在本机收件箱，保留同名文件和来源原件。'),
                        value: organize,
                        onChanged: (v) => redraw(() => organize = v == true),
                      );
                    }
                    if (index == 1) {
                      return CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '已选 ${selected.length} / ${files.length} · ${sizeText(selected.fold<int>(0, (n, m) => n + m.size))}',
                        ),
                        value: selected.length == files.length,
                        onChanged: (v) => redraw(() {
                          selected.clear();
                          if (v == true) selected.addAll(files);
                        }),
                      );
                    }
                    final m = files[index - 2];
                    return CheckboxListTile(
                      title: Text(m.name),
                      subtitle: Text(
                        '${m.peer.cardName} · ${m.location} · ${sizeText(m.size)}',
                      ),
                      value: selected.contains(m),
                      onChanged: (v) => redraw(() {
                        if (v == true) {
                          selected.add(m);
                        } else {
                          selected.remove(m);
                        }
                      }),
                    );
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: selected.isEmpty
                      ? null
                      : () => Navigator.pop(ctx, true),
                  child: const Text('确认接收'),
                ),
              ],
            ),
          );
        },
      );
      run.check();
      return (approved == true ? selected.toList() : <_Match>[], organize);
    } finally {
      timer.cancel();
    }
  }
}
