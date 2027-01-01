part of 'directories.dart';

Future<String> _hashFile(String path) => Isolate.run(
  () async => (await sha256.bind(File(path).openRead()).first).toString(),
);

Future<Transfer?> verifiedInbox(String root, Entry job) async {
  final dir = Directory('$root/inbox');
  if (!await dir.exists()) return null;
  await for (final file in dir.list(followLinks: false)) {
    if (file is! File ||
        !RegExp(r'^[a-f0-9]{64}\.json$').hasMatch(file.uri.pathSegments.last)) {
      continue;
    }
    try {
      final t = Transfer(jsonDecode(await file.readAsString()));
      if (!t.incoming ||
          t.directory ||
          t.status != 'complete' ||
          t.peer != job['peer'] ||
          t.name != job['value'] ||
          '${t.id}.json' != file.uri.pathSegments.last ||
          !RemoteActions.validFile(t.name)) {
        continue;
      }
      final path = '$root/inbox/${t.id}.data';
      if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.file ||
          await File(path).length() != t.size) {
        continue;
      }
      if (await _hashFile(path) == job['digest']) return t;
    } catch (_) {
      continue;
    }
  }
  return null;
}

class OpenInstruction {
  OpenInstruction(this.kind, this.value, this.target);
  final String kind, value, target;
  static OpenInstruction? parse(String input) {
    final text = input.trim();
    if (forbidsAction(text) ||
        text.contains('\n') ||
        text.contains('别打开') ||
        text.contains('不打开')) {
      return null;
    }
    final delivery = RegExp(r'^把执行端上的(.+?)发送到 @([0-9a-f]{64})$')
        .firstMatch(text);
    if (delivery != null &&
        RemoteActions.validFile(delivery[1]!) &&
        !delivery[1]!.contains('@')) {
      return OpenInstruction('delivery', delivery[1]!, '@${delivery[2]}');
    }
    final file = RegExp(
      r'^(?:请|帮我|请帮我)?(?:把|将)?(.+?)(?:发送|发|传送|传)(?:到|给)\s*(.+?)\s*[，,]?\s*(?:并|并且|然后|再)打开(?:它)?[。！!]?$',
    ).firstMatch(text);
    if (file != null) {
      final raw = file[1]!
          .replaceFirst(RegExp(r'^文件名(?:为|是)'), '')
          .replaceFirst(RegExp(r'^(?:执行端|本机)上的?'), '')
          .replaceFirst(RegExp(r'(?:这张原图|这张图|原图|这个文件)$'), '')
          .trim();
      final name = raw.replaceAll(RegExp(r'^[「“《]|[」”》]$'), '');
      if (name.isEmpty || !visibleName(name) || name.contains('@')) return null;
      return OpenInstruction('file', name, file[2]!.trim());
    }
    final open = RegExp(
      r'^(?:请帮我|帮我|请)?(?:在|让)?\s*(.*?)\s*打开\s*(?:网页|应用)?\s*(计算器|地图|https://\S+)$',
    ).firstMatch(text);
    if (open == null) return null;
    final value = open[2]!;
    final url = RemoteActions.https(value);
    if (value.startsWith('https') && url == null) return null;
    return OpenInstruction(
      url == null ? 'app' : 'link',
      url ?? value,
      open[1]!.replaceFirst(RegExp(r'上$'), '').trim(),
    );
  }

  Peer? resolve(List<Peer> peers, String scope) {
    if (target.isEmpty) return peers.where((p) => p.id == scope).singleOrNull;
    if (target.split('@').length > 2) return null;
    final x = choosePeers(target, peers);
    return x.named ? x.options.singleOrNull : null;
  }
}

extension OpenTools on DirectoryService {
  Future<bool?> dispatchOpen(Entry row, bool Function() live) async {
    bool ready() =>
        !closed &&
        live() &&
        (Platform.isWindows
            ? windowsForeground()
            : WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed);
    if (!ready()) return null;
    final String kind = row['kind'], value = row['value'];
    final t = kind == 'file' ? await verifiedInbox(lan.path, row) : null;
    if (!ready()) return null;
    if (kind == 'file' && t == null) return false;
    if (Platform.isWindows) return windowsOpen(kind, value, t, lan.path, ready);
    if (t != null) return await Lan.openDocument(t) ?? false;
    return await folders.invokeMethod<bool>(
          kind == 'link' ? 'openLink' : 'openApp',
          value,
        ) ??
        false;
  }

  Future<String> openOnDevice(
    OpenInstruction instruction,
    String from,
    String id,
    String scope,
    void Function() check,
    void Function(String) progress,
  ) async {
    final x = book.execution;
    final String kind = instruction.kind;
    final transfers = kind == 'file' || kind == 'delivery';
    final dest = instruction.resolve(
      book.agents.mesh.online.values.toList(),
      scope,
    );
    if (dest == null) return '请用 @ 指定一台在线的目标设备。';
    final cap = x.capabilities(dest.id);
    if (cap == null ||
        !cap.operations.contains(
          {
            'app': 'openApp',
            'file': 'openFile',
            'link': 'openLink',
            'delivery': 'transfer',
          }[kind],
        )) {
      return '目标设备暂未开放此操作。';
    }
    if (kind == 'app' && !cap.apps.contains(instruction.value)) {
      return '目标设备没有开放这个应用。';
    }
    final revision = book.tools.fileRevision(dest.id);
    final sourceRevision = book.tools.fileRevision(from);
    void guard() {
      check();
      if (closed ||
          book.agents.mesh.online[dest.id]?.session != dest.session ||
          book.tools.fileRevision(dest.id) != revision ||
          book.tools.fileRevision(from) != sourceRevision ||
          (transfers && !book.tools.permitsAgent(ToolSpec.folders, from)) ||
          !book.tools.permitsAgent(ToolSpec.tasks, dest.id) ||
          from != x.self &&
              (!book.tools.allGranted(
                    from,
                    book.agents.mesh.online[from]?.session ?? '',
                  ) ||
                  !book.tools.permitsAgent(ToolSpec.tasks, from))) {
        throw '授权或连接已变更';
      }
    }

    guard();
    Entry job;
    if (transfers) {
      progress('正在查找文件');
      final matches = <Entry>[];
      final roots = await folderRows();
      if (roots.isEmpty) return '请先在执行设备授权文件目录。';
      for (final root in roots) {
        guard();
        final query = {
          'root': root['id'],
          'path': <String>[],
          'action': 'search',
          'query': instruction.value,
        };
        final result = await enumerate(query, () {
          guard();
          return true;
        });
        if (result['truncated'] == true || result['more'] == true) {
          return '搜索结果过多，请指定完整文件名。';
        }
        for (final row in result['rows']) {
          if (row['dir'] == false && RemoteActions.validFile(row['name'])) {
            matches.add({
              'root': root['id'],
              'path': row['path'],
              'name': row['name'],
            });
          }
        }
      }
      final exact = matches
          .where((r) => r['name'] == instruction.value)
          .toList();
      final hit =
          (exact.isEmpty && kind != 'delivery' ? matches : exact).singleOrNull;
      if (hit == null) return '未匹配唯一的图片或 PDF，请指定完整文件名。';
      guard();
      final token = await folders.invokeMethod<String>('folderStage', {
        ...hit,
        'limit': 16 << 30,
      });
      if (token == null || !RegExp(r'^[a-f0-9]{32}$').hasMatch(token)) {
        throw '无法暂存';
      }
      final source = File('${lan.path}/outbox/$token');
      try {
        final hash = await _hashFile(source.path);
        guard();
        job = await x.beginOpen(
          id,
          dest.id,
          from,
          kind,
          hit['name'],
          digest: hash,
        );
        if (job['token'] != null) throw '任务已提交';
        job.addAll({'token': token, 'root': hit['root'], 'path': hit['path']});
        await book.save();
        if (book.warning != null) {
          job['state'] = 'interrupted';
          throw '存储不可用';
        }
        await _deliver(job, guard, progress);
        if (job['state'] == 'paused') {
          progress('传输暂停，等待目标设备重连');
        }
      } finally {
        if (await source.exists()) await source.delete();
      }
    } else {
      job = await x.beginOpen(id, dest.id, from, kind, instruction.value);
    }
    if (job['state'] != 'paused') {
      try {
        guard();
      } catch (_) {
        if (!RemoteActions.terminal.contains(job['state'])) {
          job['state'] = 'interrupted';
          await book.save();
        }
        rethrow;
      }
      await x.sendOpen(job);
    }
    final sent = kind == 'file' ? '已送达 · ' : '';
    if (job['submitted'] == true) progress('$sent等待 ${dest.name} 确认');
    while (!RemoteActions.terminal.contains(job['state'])) {
      try {
        check();
        if (closed) throw '连接已关闭';
      } catch (_) {
        await x.cancelOpen(job);
        rethrow;
      }
      x.tickActions();
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
    return '${dest.cardName} · ${RemoteActions.outcome(job)}';
  }

  /// Re-stage only the exact approved source. Rust checks the existing partial
  /// blocks against this content and reconciles an already committed receipt.
  Future<void> recoverFile(Entry row) async {
    final x = book.execution;
    if (row['state'] != 'paused' || row['submitted'] == true) return;
    final String dest = row['peer'], from = row['from'];
    final p = x.mesh.online[dest];
    if (p == null) return;
    row['state'] = 'sending';
    File? staged;
    void guard() {
      if (closed ||
          row['cancel'] == true ||
          !book.tools.permitsAgent(ToolSpec.folders, from) ||
          !x.actions.containsValue(row) ||
          book.warning != null ||
          p.session != x.mesh.online[dest]?.session ||
          !book.tools.permitsAgent(ToolSpec.tasks, dest) ||
          book.tools.askPeers.contains(dest) ||
          (from != x.self &&
              (book.tools.askPeers.contains(from) ||
                  !book.tools.allGranted(
                    from,
                    x.mesh.online[from]?.session ?? '',
                  ) ||
                  !book.tools.permitsAgent(ToolSpec.tasks, from)))) {
        throw '授权已变更';
      }
    }

    try {
      guard();
      final token = await folders.invokeMethod<String>('folderStage', {
        'root': row['root'],
        'path': row['path'],
        'limit': 16 << 30,
      });
      if (token == null || !RegExp(r'^[a-f0-9]{32}$').hasMatch(token)) {
        throw '文件不可用';
      }
      staged = File('${lan.path}/outbox/$token');
      if (await _hashFile(staged.path) != row['digest']) {
        throw '内容已变化';
      }
      row['token'] = token;
      await book.save();
      await _deliver(row, guard, (_) {});
      if (row['state'] == 'paused') return;
      guard();
      await x.sendOpen(row);
    } catch (_) {
      if (row['state'] == 'sending') row['state'] = 'interrupted';
      if (!book.storageUnavailable) await book.save();
    } finally {
      if (staged != null && await staged.exists()) await staged.delete();
    }
  }

  Future<void> _deliver(
    Entry job,
    void Function() guard,
    void Function(String) progress,
  ) async {
    final String dest = job['peer'];
    int percent = -1;
    String? transferId;
    try {
      final token = job['token'] as String;
      guard();
      if (!lan.send(dest, token, job['value'])) throw '发送失败';
      final clock = Stopwatch()..start();
      while (true) {
        guard();
        final t = lan
            .read()
            .transfers
            .where((t) => !t.incoming && t.token == token && t.peer == dest)
            .firstOrNull;
        if (t != null) {
          transferId = t.id;
          if (t.status == 'complete' || t.status == 'duplicate') return;
          if (!t.active) throw t.label;
          final n = t.size > 0 ? t.done * 100 ~/ t.size : 0;
          if (n != percent) {
            percent = n;
            progress('正在发送 ${t.name} · $n%');
          }
        } else if (clock.elapsed.inSeconds > 15) {
          throw '未能确认传输';
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    } catch (_) {
      if (transferId != null && !closed) lan.answer(transferId, false);
      if (job['cancel'] == true) rethrow;
      final offline =
          closed ||
          !book.agents.mesh.online.containsKey(dest) ||
          !online.any((p) => p.id == dest);
      job['state'] = offline ? 'paused' : 'interrupted';
      await book.save();
      if (!offline) rethrow;
    }
  }
}
