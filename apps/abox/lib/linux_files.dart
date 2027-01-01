part of 'file_manager.dart';

extension _LinuxFiles on _FileManagerState {
  bool get linuxRoot => peer?.info?.platform == 'Linux' && root != null;
  bool get manageRoot => linuxRoot && root?['access'] == 'manage';
  bool get writeRoot => manageRoot || linuxRoot && root?['access'] == 'write';

  Future<Entry> linuxOp(
    String op,
    List relative, [
    Entry fields = const {},
  ]) async {
    final result = await ask(
      'linux_files',
      relative,
      query: jsonEncode({'op': op, ...fields}),
    );
    if (result['error'] != null) throw '请检查目录授权和文件名，已有文件不会被覆盖';
    return result;
  }

  Future<Entry> imagePreview(Entry item) async {
    final int size = item['size'];
    if (size <= 0 || size > 16 << 20) throw '图片超过预览范围，请下载后查看';
    final data = BytesBuilder(copy: false);
    while (data.length < size) {
      final r = await linuxOp('preview', item['path'], {'offset': data.length});
      final chunk = base64Decode(r['bytes']);
      if (r['size'] != size ||
          chunk.isEmpty ||
          chunk.length + data.length > size) {
        throw '图片已更新，请刷新';
      }
      data.add(chunk);
    }
    return previewImage(data.takeBytes());
  }

  Future<void> pdf(Entry item) async {
    final p = peer!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('下载并预览 PDF？'),
        content: Text('${item["name"]} · ${sizeText(item["size"])}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('打开'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || p.session != peer?.session) return;
    final t = Transfer((await ask('download', item['path']))['transfer']);
    if (!mounted ||
        !t.incoming ||
        t.peer != p.id ||
        t.status != 'complete' ||
        t.name != item['name'] ||
        t.directory ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(t.id)) {
      throw '文件校验失败';
    }
    final opened = Platform.isWindows
        ? await windowsOpen('file', '', t, rpc!.lan.path, () => mounted)
        : await Lan.openDocument(t);
    if (opened != true) throw '已下载，请在收件箱中打开';
  }

  Future<void> uploadFiles() async {
    final p = peer!;
    final service = rpc!;
    final files = await Lan.pickBatch('pickFiles');
    final pending = {
      for (final f in files)
        if (RegExp(r'^[0-9a-f]{32}$').hasMatch(f['token']))
          f['token'] as String,
    };
    try {
      for (final file in files) {
        final String name = file['name'], token = file['token'];
        if (!mounted ||
            !pending.contains(token) ||
            !visibleName(name) ||
            p.session != peer?.session ||
            !service.online.any(
              (v) => v.id == p.id && v.session == p.session,
            )) {
          throw '上传已停止';
        }
        if (!service.lan.send(p.id, token, name)) throw '上传失败';
        pending.remove(token);
        final start = Stopwatch()..start();
        while (mounted &&
            service.online.any((v) => v.id == p.id && v.session == p.session)) {
          final t = service.lan
              .read()
              .transfers
              .where((x) => !x.incoming && x.peer == p.id && x.token == token)
              .firstOrNull;
          if (t != null && !t.active) {
            if (t.status != 'complete') throw '上传失败，请查看传输任务';
            await linuxOp('upload', path, {
              'digest': t.digest,
              'name': t.name,
              'size': t.size,
              'to': [...path, name],
            });
            break;
          }
          if (t == null && start.elapsed.inSeconds > 20) throw '传输未启动';
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
        if (!mounted ||
            !service.online.any(
              (v) => v.id == p.id && v.session == p.session,
            )) {
          throw '连接已断开，请检查收件箱';
        }
      }
    } finally {
      for (final token in pending) {
        final f = File('${service.lan.path}/outbox/$token');
        if (await f.exists()) await f.delete();
      }
    }
  }

  Future<void> linuxAction(String action, [Entry? item]) async {
    if (busy) return;
    final original = peer?.session;
    final current = root;
    var changed = false;
    await run(() async {
      if (action == 'stats') {
        final r = await linuxOp('stats', path);
        if (!mounted) return;
        final examples = (r['examples'] as List)
            .map((e) => e.map((p) => p.join('/')).join(' = '))
            .join('\n');
        await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            scrollable: true,
            title: const Text('空间与重复文件'),
            content: Text(
              '${r["files"]} 个文件 · ${sizeText(r["size"])}\n${r["duplicates"]} 个重复副本 · ${sizeText(r["duplicateBytes"])}\n$examples${r["truncated"] == true ? "\n仅显示已检查的部分" : ""}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('关闭'),
              ),
            ],
          ),
        );
        return;
      }
      if (action == 'upload') {
        await uploadFiles();
        changed = true;
        return;
      }
      if (action == 'bin') {
        final r = await linuxOp('bin', []);
        if (!mounted) return;
        final id = await showDialog<String>(
          context: context,
          builder: (c) => SimpleDialog(
            title: const Text('恢复到原位置'),
            children: [
              if (r['rows'].isEmpty) const ListTile(title: Text('回收站为空')),
              for (final row in r['rows'])
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(c, row['id']),
                  child: Text(row['path'].join('/')),
                ),
            ],
          ),
        );
        if (id == null ||
            !mounted ||
            original != peer?.session ||
            current != root) {
          return;
        }
        await linuxOp('restore', [], {'id': id});
        changed = true;
        return;
      }
      final title = const {
        'mkdir': '新建文件夹',
        'copyFile': '复制到',
        'move': '移动或重命名',
        'trash': '移入回收站',
      }[action]!;
      String value = item == null ? '' : fileKey(item);
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: action == 'trash'
              ? Text(value)
              : TextFormField(
                  initialValue: value,
                  autofocus: true,
                  onChanged: (v) => value = v,
                  decoration: InputDecoration(
                    labelText: item == null ? '文件夹名称' : '相对于共享目录的目标路径，含文件名',
                  ),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(action == 'trash' ? '移入回收站' : '确定'),
            ),
          ],
        ),
      );
      if (yes != true ||
          !mounted ||
          original != peer?.session ||
          current != root) {
        return;
      }
      final to = value.trim().split('/');
      if (!to.every(visibleName)) throw '请输入有效的目标名称';
      await linuxOp(
        action == 'copyFile' ? 'copy' : action,
        item?['path'] ?? [...path, ...to],
        ifTarget(action, to),
      );
      changed = true;
    });
    if (changed && mounted && original == peer?.session && current == root) {
      await browse();
    }
  }

  Entry ifTarget(String op, List<String> to) =>
      op == 'copyFile' || op == 'move' ? {'to': to} : {};
  List<PopupMenuEntry<String>> changes() => [
    if (writeRoot) const PopupMenuItem(value: 'copyFile', child: Text('复制到…')),
    if (manageRoot) ...[
      const PopupMenuItem(value: 'move', child: Text('移动或重命名')),
      const PopupMenuItem(value: 'trash', child: Text('移入回收站')),
    ],
  ];
  Widget linuxMenu() => PopupMenuButton<String>(
    key: const ValueKey('linux-files-menu'),
    enabled: !busy,
    tooltip: '目录操作',
    onSelected: (v) => linuxAction(v),
    itemBuilder: (_) => [
      if (writeRoot) ...[
        const PopupMenuItem(value: 'mkdir', child: Text('新建文件夹')),
        const PopupMenuItem(value: 'upload', child: Text('上传文件')),
      ],
      const PopupMenuItem(value: 'stats', child: Text('空间与重复文件')),
      if (manageRoot) const PopupMenuItem(value: 'bin', child: Text('回收站')),
    ],
  );
}
