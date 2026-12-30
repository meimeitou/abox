part of 'directories.dart';

class SyncCenter extends StatefulWidget {
  const SyncCenter(this.sync, {this.peerId, super.key});

  /// A scoped panel has no device chooser or app-wide startup settings.
  final String? peerId;
  final FolderSync sync;
  @override
  State<SyncCenter> createState() => _SyncCenterState();
}

class _SyncCenterState extends State<SyncCenter> {
  FolderSync get sync => widget.sync;
  bool selecting = false;
  String? message;
  Future<bool> confirm(String title, String prompt, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(prompt)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> handle(Future<void> Function() fn) async {
    setState(() {
      selecting = true;
      message = null;
    });
    try {
      await fn();
    } catch (e) {
      message = e is String ? e : '操作失败，请检查目录权限并避免重复选择或嵌套目录';
    } finally {
      if (mounted) setState(() => selecting = false);
    }
  }

  Future<void> setup(Peer peer) async {
    final offers = await sync.offers(peer);
    if (!mounted ||
        !sync.peers.any((p) => p.id == peer.id && p.session == peer.session)) {
      throw '设备连接已变化，请重新选择';
    }
    final choice = await showDialog<Entry>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(peer.displayName),
        children: [
          for (final o in offers)
            ListTile(
              leading: const Icon(Icons.folder_shared_outlined),
              title: Text('加入 · ${o['name']}'),
              subtitle: Text(o['backup'] ? '接收单向备份' : '双向同步'),
              onTap: () => Navigator.pop(ctx, o),
            ),
          for (final backup in [false, true])
            ListTile(
              leading: Icon(backup ? Icons.backup_outlined : Icons.sync),
              title: Text(backup ? '新建单向备份' : '新建双向同步'),
              subtitle: Text(backup ? '仅本机发送，源端删除不影响备份' : '两端文件自动更新，删除需确认'),
              onTap: () => Navigator.pop(ctx, {'backup': backup}),
            ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    final bool backup = choice['backup'], join = choice['id'] != null;
    final detail = backup
        ? (join ? '本机只接收备份。本机改动不会发回，源端删除的文件仍保留。' : '只发送本机文件，对端无法修改此目录。')
        : '双方均可读取此目录并写入新文件或更新已有文件。删除或同时修改会提示处理。';
    if (await confirm(
      join ? '加入 ${choice['name']}' : '授权 ${peer.displayName}',
      '$detail\n\n将持续授权给 ${peer.cardName}，包含所选目录下的非隐藏子目录和文件。会占用本地快照空间，跨网时可能消耗流量。启用时会在系统允许的范围内后台运行，可随时暂停或移除。',
      '选择目录',
    )) {
      if (!mounted ||
          !sync.peers.any(
            (p) => p.id == peer.id && p.session == peer.session,
          )) {
        throw '设备连接已变化，请重试';
      }
      await sync.add(peer, backup, join ? choice : null);
    }
  }

  String describe(Entry e) => switch (e['hash']) {
    '' => '已删除',
    'dir' => '目录',
    _ => '${sizeText(e['size'])} · ${e['hash'].substring(0, 8)}',
  };
  Future<void> resolve(SyncPlan p, Entry remote) async {
    final local = p.rows[remote['path']]!;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('处理冲突'),
        content: SingleChildScrollView(
          child: Text(
            '${remote['path']}\n本机 · ${describe(local)}\n对端 · ${describe(remote)}\n\n${p.backup ? '仅影响本机备份。' : '选择的版本将同步到另一端。'}',
          ),
        ),
        actions: [
          for (final option in [
            '保留本机',
            if (local['hash'] != 'dir' && remote['hash'] != 'dir')
              remote['hash'] == '' ? '确认删除' : '使用对端',
            if (_objectId.hasMatch(local['hash']) &&
                _objectId.hasMatch(remote['hash']))
              '保留两份',
          ])
            TextButton(
              onPressed: () => Navigator.pop(ctx, option),
              child: Text(option),
            ),
        ],
      ),
    );
    if (choice != null) await sync.run(p, conflict: remote, choice: choice);
  }

  Future<void> history(SyncPlan p) async {
    final versions = p.history.toList();
    final v = await showDialog<Entry>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('版本历史'),
        content: SizedBox(
          width: 460,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: versions.length,
            itemBuilder: (_, i) {
              final row = versions[i];
              return ListTile(
                title: Text(row['path']),
                subtitle: Text(
                  '${DateTime.fromMillisecondsSinceEpoch(row['time']).toString().split('.').first}\n${describe(row)}',
                ),
                trailing: const Icon(Icons.restore),
                onTap: () => Navigator.pop(ctx, row),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (v != null &&
        mounted &&
        await confirm(
          '恢复此版本？',
          '${v['path']}\n${describe(v)}\n当前版本会存入历史。${p.backup && !p.host ? '仅恢复本机文件。' : '新版本将自动同步。'}',
          '恢复版本',
        )) {
      await sync.run(p, restore: v);
    }
  }

  Widget panel(SyncPlan p) {
    final stats = p.config['stats'];
    final blocked = p.blockedBy(sync.conditions);
    final enabled = blocked == null && !selecting && !p.busy && !p.paused;
    final online = sync.peers.any((peer) => peer.id == p.peer);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.folder_outlined),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    p.name,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: '同步条件',
                  icon: const Icon(Icons.tune),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (ctx) => ListenableBuilder(
                      listenable: sync,
                      builder: (_, child) => AlertDialog(
                        title: const Text('同步条件'),
                        content: SizedBox(
                          width: 360,
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SwitchListTile(
                                  title: const Text('仅 Wi-Fi'),
                                  subtitle: const Text('按系统当前默认网络判断'),
                                  value: p.config['wifiOnly'] == true,
                                  onChanged: (v) =>
                                      sync.policy(p, 'wifiOnly', v),
                                ),
                                SwitchListTile(
                                  title: const Text('低电量暂停'),
                                  subtitle: Text(
                                    Platform.isMacOS
                                        ? '开启低电量模式时暂停'
                                        : '电量不高于 20% 且未充电，或开启省电模式',
                                  ),
                                  value: p.config['savePower'] == true,
                                  onChanged: (v) =>
                                      sync.policy(p, 'savePower', v),
                                ),
                              ],
                            ),
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('完成'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '移除任务',
                  onPressed: selecting || p.busy
                      ? null
                      : () => handle(() async {
                          if (await confirm(
                            '移除 ${p.name}？',
                            '撤销本机授权并删除此任务的本机版本历史。两端目录内的文件都会保留。',
                            '确认移除',
                          )) {
                            await sync.remove(p);
                          }
                        }),
                  icon: const Icon(Icons.more_horiz),
                ),
              ],
            ),
            Text(
              widget.peerId == null
                  ? '${p.mode} · ${p.config['label']}'
                  : p.mode,
            ),
            const SizedBox(height: 8),
            Text(
              p.paused
                  ? '已暂停'
                  : blocked ??
                        (online && p.status.startsWith('设备离线')
                            ? '已重连 · 等待检查'
                            : p.status),
              style: TextStyle(color: Theme.of(context).colorScheme.primary),
            ),
            if (p.busy) const LinearProgressIndicator(),
            Text(
              '${p.rows.values.where((e) => _objectId.hasMatch(e['hash'])).length} 个文件 · ${online ? '在线' : '离线'}',
            ),
            if (p.savedBytes > 0) Text('历史版本去重 · 节省 ${sizeText(p.savedBytes)}'),
            if (p.config['last'] != null) Text(p.config['last']),
            if (stats != null && stats['blocks'] > 0)
              Text(
                '传输 ${stats["requested"]} / ${stats["blocks"]} 块 · 复用 ${sizeText(stats["reused"])}',
              ),
            if (p.host &&
                p.config['joined'] != true &&
                p.config['last'] == null)
              const Text('请在对端打开文件夹同步，选择本机并加入。'),
            for (final v in p.conflicts.values.take(10))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.warning_amber_rounded),
                title: Text(v['path']),
                subtitle: Text(v['hash'] == '' ? '对端已删除' : '版本冲突'),
                trailing: TextButton(
                  onPressed: enabled ? () => handle(() => resolve(p, v)) : null,
                  child: const Text('处理'),
                ),
              ),
            Wrap(
              spacing: 6,
              children: [
                TextButton(
                  onPressed: enabled ? () => sync.run(p) : null,
                  child: const Text('立即同步'),
                ),
                TextButton(
                  onPressed: selecting
                      ? null
                      : () => handle(() async => sync.pause(p, !p.paused)),
                  child: Text(p.paused ? '继续同步' : '暂停'),
                ),
                TextButton(
                  onPressed: enabled && p.history.isNotEmpty
                      ? () => handle(() => history(p))
                      : null,
                  child: Text('版本历史 (${p.history.length})'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.peerId;
    final panelBody = ListenableBuilder(
      listenable: sync,
      builder: (_, child) {
        if (sync.closed || sync.error != null) {
          return Center(child: Text(sync.error ?? '连接已关闭，请返回重试'));
        }
        final peers = sync.peers;

        final plans = sync.plans.values
            .where((p) => id == null || p.peer == id)
            .toList();
        final target = peers.where((p) => p.id == id).firstOrNull;
        final items = <Widget>[
          if (id != null) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    '同步任务 (${plans.length})',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                TextButton.icon(
                  onPressed: selecting || target == null
                      ? null
                      : () => handle(() => setup(target)),
                  icon: const Icon(Icons.add),
                  label: const Text('新建或加入'),
                ),
              ],
            ),
            if (target == null)
              Text(
                sync.allowed(id) ? '设备离线，重连后自动继续' : '请在权限中检查跨设备文件、授权目录和自动接收文件',
              ),
            if (plans.isEmpty && target != null)
              const Text('与这台设备同步文件夹，或将本机文件单向备份到对方。'),
          ] else ...[
            Text('新建或加入', style: Theme.of(context).textTheme.titleMedium),
            if (peers.isEmpty) const Text('请先连接已配对设备，并允许文件和目录访问。'),
            Wrap(
              spacing: 8,
              children: [
                for (final peer in peers)
                  OutlinedButton.icon(
                    onPressed: selecting
                        ? null
                        : () => handle(() => setup(peer)),
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(peer.displayName),
                  ),
              ],
            ),
          ],
          if (selecting) const LinearProgressIndicator(),
          if (message != null)
            Text(
              message!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const SizedBox(height: 16),
          if (!sync.backgroundReady) const Text('后台服务不可用，保持应用在前台以继续同步'),
          for (final p in plans) panel(p),
          if (id == null) ...[
            if (Platform.isMacOS && sync.login != null)
              SwitchListTile(
                title: const Text('登录时启动 ABox'),
                subtitle: const Text('有同步任务时关闭窗口会留在菜单栏'),
                value: sync.login!,
                onChanged: (v) => handle(() async {
                  await sync.loginSetting(v);
                  if (sync.login != v) throw '请在系统设置中检查登录项权限';
                }),
              ),
            const SizedBox(height: 12),
            const Text(
              '自动监听变化，每 20 秒补查一次。大文件按 1 MiB 分块传输。本机保留最近 10 个旧版本。系统挂起期间，回到前台后继续。',
            ),
          ],
        ];
        if (id != null) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: items,
          );
        }
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(padding: const EdgeInsets.all(16), children: items),
          ),
        );
      },
    );
    if (id != null) return panelBody;
    return Scaffold(
      appBar: AppBar(title: const Text('文件夹同步')),
      body: SafeArea(child: panelBody),
    );
  }
}
