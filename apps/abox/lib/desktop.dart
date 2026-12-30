part of 'workspace.dart';

const _layoutChannel = MethodChannel('abox/share');

extension _Desktop on _WorkspaceState {
  Future<void> restoreLayout() async {
    try {
      final data = await _layoutChannel.invokeMapMethod<String, dynamic>(
        'workspaceLayout',
      );
      if (!mounted || data == null) return;
      leftWidth = (data['left'] as num?)?.toDouble() ?? 248;
      rightWidth = (data['right'] as num?)?.toDouble() ?? 300;
      folded = data['folded'] == true;
      hideRight = data['hidden'] == true;
      redraw();
    } on MissingPluginException {
      return;
    }
  }

  Future<void> saveLayout() async {
    if (Platform.isMacOS && libraryPath.isNotEmpty) {
      await _layoutChannel.invokeMethod('workspaceLayout', {
        'left': leftWidth,
        'right': rightWidth,
        'folded': folded,
        'hidden': hideRight,
      });
    }
  }

  Widget splitter(bool left) {
    if (left && folded) return const VerticalDivider(width: 1);
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (d) {
          final width = MediaQuery.sizeOf(context).width;
          final delta = d.delta.dx;
          if (left) {
            leftWidth = (leftWidth + delta).clamp(
              218.0,
              width < 1080 ? 242.0 : 310.0,
            );
          } else {
            rightWidth = (rightWidth - delta).clamp(
              268.0,
              (width - (folded ? 66 : leftWidth) - 500).clamp(268.0, 370.0),
            );
          }
          redraw();
        },
        onHorizontalDragEnd: (_) => saveLayout(),
        onDoubleTap: () {
          if (left) {
            leftWidth = 248;
          } else {
            rightWidth = 300;
          }
          redraw();
          saveLayout();
        },
        child: const VerticalDivider(width: 7, thickness: 1),
      ),
    );
  }

  Widget storagePage() => StorageCenter(
    widget.inbox,
    () async =>
        (await receipts('${await Lan.dataDirectory()}/lan/inbox'))
            .fold<int>(0, (n, r) => n + r.t.size),
    embedded: true,
  );
  Future<void> desktopSettings([int? start]) async {
    if (settingsOpen) return;
    settingsOpen = true;
    final launch = await Navigator.push<Object>(
      context,
      MaterialPageRoute(builder: (_) => _SettingsPage(this, start)),
    );
    settingsOpen = false;
    if (mounted && launch == true) go(0);
    if (mounted && launch is int) go(launch);
  }

  void openRecent(Transfer file) {
    final root = widget.lan?.path;
    if (root == null ||
        !file.incoming ||
        file.status != 'complete' ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(file.id)) {
      go(5);
      return;
    }
    final path = '$root/inbox/${file.id}.${file.suffix}';
    if (file.directory) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => FolderView(path, file.name)),
      );
    } else {
      showLocal(context, path, file.name, receipt: file);
    }
  }

  Widget desktopNav() {
    Widget link(
      String label,
      IconData icon,
      VoidCallback run, {
      bool active = false,
      Widget? end,
    }) => Tooltip(
      message: label,
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        dense: true,
        minTileHeight: 43,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        selected: active,
        selectedTileColor: colors.primaryContainer,
        leading: Icon(icon, size: 20),
        title: Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        trailing: end,
        onTap: run,
      ),
    );
    final tasks = widget.directories?.tasks;
    return Material(
      color: colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Column(
          children: [
            SizedBox(
              height: 70,
              child: Row(
                children: [
                  const SizedBox(width: 10),
                  Image.asset('assets/logo.png', width: 28),
                  const SizedBox(width: 10),
                  const Text(
                    'ABox',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '新建对话',
                    onPressed: book.loading ? null : () => create(),
                    icon: const Icon(Icons.edit_square, size: 20),
                  ),
                ],
              ),
            ),
            Material(
              color: colors.surface,
              borderRadius: BorderRadius.circular(10),
              child: link(
                '搜索全部',
                Icons.search,
                findItems,
                active: tab == 7,
                end: Text(
                  Platform.isMacOS ? '⌘ K' : 'Ctrl K',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
            const SizedBox(height: 12),
            for (final n in _WorkspaceState.mainTabs)
              link(
                n == 6 ? '任务' : _WorkspaceState.labels[n],
                _WorkspaceState.glyphs[n],
                () => go(n),
                active: n == tab || n == 4 && [1, 2, 5].contains(tab),
                end:
                    n == 6 && (waiting || widget.inbox?.jobs.isNotEmpty == true)
                    ? const Badge()
                    : null,
              ),
            const Divider(height: 24),
            Expanded(
              child: switch (tab) {
                0 => topicList(),
                4 => ListView(children: [devicePanel()]),
                1 => ListView(children: [...peerList()]),
                _ => ListView(
                  children: [
                    link(
                      '收件箱',
                      Icons.inbox_outlined,
                      () => go(5),
                      active: tab == 5,
                    ),
                    link('活动记录', Icons.history, () => go(2), active: tab == 2),
                    if (tasks != null) ...[
                      link(
                        '自动化',
                        Icons.auto_awesome_motion_outlined,
                        () => openAutomation(context, tasks),
                      ),
                      link(
                        '消息中心',
                        Icons.notifications_none,
                        () => openAutomation(context, tasks, tab: 4),
                      ),
                    ],
                    link('权限审批中心', Icons.verified_user_outlined, center),
                  ],
                ),
              },
            ),
            const Divider(),

            link('设置', Icons.tune, desktopSettings, active: tab == 3),
            local(),
          ],
        ),
      ),
    );
  }

  Future<void> peerMenu(Peer p, Offset position) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & Size.zero,
        Offset.zero & MediaQuery.sizeOf(context),
      ),
      items: [
        const PopupMenuItem(value: 'detail', child: Text('设备详情')),
        if (widget.onRename != null)
          const PopupMenuItem(value: 'rename', child: Text('修改设备备注')),
        if (!widget.busy)
          const PopupMenuItem(value: 'send', child: Text('发送文件')),
        if (widget.clips != null && !widget.clips!.pending)
          const PopupMenuItem(value: 'clip', child: Text('获取剪贴板')),
        if (widget.directories != null)
          const PopupMenuItem(value: 'files', child: Text('浏览文件')),
        if (Platform.isMacOS && widget.inbox != null)
          const PopupMenuItem(value: 'paste', child: Text('粘贴访达文件并发送…')),
        const PopupMenuItem(value: 'assistant', child: Text('让助手操作')),
      ],
    );
    if (!mounted ||
        action == null ||
        !widget.peers.any(
          (v) =>
              v.id == p.id &&
              v.trusted &&
              v.connected &&
              v.session == p.session,
        )) {
      return;
    }
    if (action == 'rename') await rename(p);
    if (action == 'send' && !widget.busy) widget.onSend(p);
    if (action == 'clip') widget.clips?.fetch(p.id);
    if (action == 'detail') openPeer(p);
    if (action == 'files') openPeer(p, files: true);
    if (action == 'assistant') create(p);
    if (action == 'paste') {
      final valid = await _layoutChannel.invokeMethod<bool>('pasteFiles', {
        'target': p.id,
        'label': p.cardName,
      });
      if (mounted && valid != true) notice('请先在访达中复制 1 至 20 个文件或文件夹');
    }
  }

  Widget inspector() {
    final online = book.info.ranked(
      widget.peers.where((p) => p.connected && p.trusted),
    );
    final q = widget.inbox;
    final jobs =
        q?.jobs
            .where((j) => j.rows.isNotEmpty && j.state != 'removed')
            .toList() ??
        <FileBatch>[];
    final live = widget.transfers.where(
      (t) => t.active && !jobs.any((j) => j.transfer?.id == t.id),
    );
    final recent = book.info.items
        .where(
          (v) =>
              v.file != null && !v.removed && !v.outgoing && v.peer.isNotEmpty,
        )
        .take(5);
    String stamp(int ms) {
      final d = DateTime.fromMillisecondsSinceEpoch(ms);
      return DateUtils.isSameDay(d, DateTime.now())
          ? TimeOfDay.fromDateTime(d).format(context)
          : '${d.month}/${d.day}';
    }

    Widget group(String name, int page) => Row(
      children: [
        Expanded(
          child: Text(name, style: Theme.of(context).textTheme.titleMedium),
        ),
        TextButton(onPressed: () => go(page), child: const Text('全部')),
      ],
    );
    Widget note(String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Text(text, style: Theme.of(context).textTheme.bodySmall),
    );
    final engine = widget.directories?.tasks;
    return Material(
      color: Color.alphaBlend(
        colors.surfaceContainerLow.withValues(alpha: .5),
        colors.surface,
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(18, 15, 18, 24),
        children: [
          group('在线设备 · ${online.length}', 4),
          for (final p in online)
            DropCard(
              peer: p,
              child: GestureDetector(
                onSecondaryTapDown: (e) => peerMenu(p, e.globalPosition),
                child: Column(
                  children: [
                    _DeviceShortcuts(
                      key: ValueKey(p.id),
                      tile: ListTile(
                        key: ValueKey('target-${p.id}'),
                        selected: current.target == p.id,
                        selectedTileColor: colors.primaryContainer,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        horizontalTitleGap: 11,
                        leading: Badge(
                          backgroundColor: colors.primary,
                          alignment: Alignment.bottomRight,
                          child: Container(
                            width: 36,
                            height: 42,
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(_deviceIcon(p), size: 22),
                          ),
                        ),
                        title: DeviceLabel(
                          p.cardName,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          [
                            if (p.info != null)
                              '${p.info!.platform} ${p.info!.system}',
                            switch (p.path) {
                              'relay' => '中继',
                              'lan' => '局域网',
                              'internet' || 'direct' => '直连',
                              _ => '在线',
                            },
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        trailing: widget.onRename == null
                            ? null
                            : IconButton(
                                tooltip: '修改设备备注',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.edit_square, size: 16),
                                onPressed: () => rename(p),
                              ),
                        onTap: () => setTarget(p.id),
                      ),
                      actions: Row(
                        children: [
                          for (final (label, icon, action)
                              in <(String, IconData, VoidCallback?)>[
                                (
                                  '发送',
                                  Icons.send_outlined,
                                  widget.busy ? null : () => widget.onSend(p),
                                ),
                                (
                                  '文件',
                                  Icons.folder_open_outlined,
                                  widget.directories == null
                                      ? null
                                      : () => openPeer(p, files: true),
                                ),
                                (
                                  '剪贴板',
                                  Icons.content_copy,
                                  widget.clips == null || widget.clips!.pending
                                      ? null
                                      : () => widget.clips!.fetch(p.id),
                                ),
                              ])
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                ),
                                child: TextButton(
                                  onPressed: action,
                                  style: TextButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                    minimumSize: const Size(0, 34),
                                    backgroundColor: colors.surfaceContainer,
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(icon, size: 14),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          label,
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (widget.clips?.peer == p.id &&
                        widget.clips!.status.isNotEmpty)
                      note(widget.clips!.status),
                    const SizedBox(height: 6),
                  ],
                ),
              ),
            ),
          if (online.isEmpty)
            OutlinedButton.icon(
              onPressed: () => go(4),
              icon: const Icon(Icons.add),
              label: const Text('连接设备'),
            ),
          if (waiting || jobs.isNotEmpty || live.isNotEmpty) ...[
            const Divider(height: 30),
            group('当前任务', 6),
          ],
          if (waiting)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('有文件等待接收'),
              onTap: showTransfer,
            ),
          if (engine != null)
            ListenableBuilder(
              listenable: engine,
              builder: (_, child) => Column(
                children: [
                  if (!waiting &&
                      jobs.isEmpty &&
                      live.isEmpty &&
                      (engine.active != null ||
                          engine.dispatch.attention > 0)) ...[
                    const Divider(height: 30),
                    group('当前任务', 6),
                  ],
                  if (engine.active != null)
                    ListTile(title: const Text('智能体任务进行中'), onTap: () => go(6)),
                  if (engine.dispatch.attention > 0)
                    ListTile(
                      title: Text('消息中心 · ${engine.dispatch.attention}'),
                      onTap: () => openAutomation(context, engine, tab: 4),
                    ),
                ],
              ),
            ),
          for (final j in jobs.take(4))
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${j.rows.first["name"]}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          tooltip: j.state == 'queued' ? '暂停发送' : '继续发送',
                          onPressed:
                              j.state != 'queued' && q!.running.contains(j)
                              ? null
                              : () => q!.change(
                                  j,
                                  j.state == 'queued' ? 'paused' : 'queued',
                                ),
                          icon: Icon(
                            j.state == 'queued'
                                ? Icons.pause
                                : Icons.play_arrow,
                          ),
                        ),
                      ],
                    ),
                    LinearProgressIndicator(value: j.fraction),
                    note(
                      '${j.state == "paused"
                          ? "已暂停"
                          : j.state == "failed"
                          ? "失败"
                          : j.transfer == null
                          ? "排队中"
                          : transferRate(j.transfer!)} · ${j.progress}',
                    ),
                  ],
                ),
              ),
            ),
          for (final t in live.take(3))
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(t.name, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${sizeText(t.done)} / ${sizeText(t.size)} · ${transferRate(t)}',
              ),
              onTap: () => go(6),
            ),

          const Divider(height: 30),
          group('最近接收', 5),
          for (final v in recent)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  v.file!.directory
                      ? Icons.folder_outlined
                      : v.file!.name.toLowerCase().endsWith('.pdf')
                      ? Icons.picture_as_pdf_outlined
                      : Icons.insert_drive_file_outlined,
                  color: colors.primary,
                  size: 19,
                ),
              ),
              horizontalTitleGap: 12,
              subtitle: Text(
                '${DeviceNames.text(v.peer)} · ${stamp(v.time)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              title: Text(
                v.file!.name,
                style: const TextStyle(fontSize: 14),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => openRecent(v.file!),
            ),
          if (recent.isEmpty) note('收到的文件会显示在这里'),
        ],
      ),
    );
  }
}

class _DeviceShortcuts extends StatefulWidget {
  const _DeviceShortcuts({
    super.key,
    required this.tile,
    required this.actions,
  });
  final Widget tile, actions;
  @override
  State<_DeviceShortcuts> createState() => _DeviceShortcutsState();
}

class _DeviceShortcutsState extends State<_DeviceShortcuts> {
  bool hover = false, focused = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => hover = true),
    onExit: (_) => setState(() => hover = false),
    child: Focus(
      canRequestFocus: false,
      onFocusChange: (v) {
        if (mounted) setState(() => focused = v);
      },
      child: Column(
        children: [widget.tile, if (hover || focused) widget.actions],
      ),
    ),
  );
}
