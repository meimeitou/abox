part of 'workspace.dart';

const _layoutChannel = MethodChannel('abox/share');

extension _Desktop on _WorkspaceState {
  double panelLeft(Size screen) => folded && tab == 0
      ? 0.0
      : leftWidth.clamp(
          218.0,
          screen.width < 1080
              ? 236.0
              : screen.width < 1350
              ? 244.0
              : 310.0,
        );
  double panelRight(Size screen) =>
      rightWidth.clamp(292.0, (screen.width * .282).clamp(318.0, 464.0));
  bool splitPreview(Size screen) =>
      wide &&
      tab == 0 &&
      screen.width >= 1170 &&
      screen.width - panelLeft(screen) - panelRight(screen) >= 494;

  Future<File> _windowsLayout() async =>
      File('${await Lan.dataDirectory()}/workspace-layout.json');
  Future<void> restoreLayout() async {
    try {
      final data = Platform.isWindows
          ? jsonDecode(await (await _windowsLayout()).readAsString())
          : await _layoutChannel.invokeMapMethod<String, dynamic>(
              'workspaceLayout',
            );
      if (!mounted || data is! Map<String, dynamic>) return;
      double dimension(String field, double fallback) {
        final n = data[field];
        return n is num && n.isFinite ? n.toDouble() : fallback;
      }

      leftWidth = dimension('left', 248);
      rightWidth = dimension('right', 396);
      folded = data['folded'] == true;
      hideRight = data['hidden'] == true;
      redraw();
    } on FileSystemException {
      return;
    } on FormatException {
      return;
    } on MissingPluginException {
      return;
    }
  }

  Future<void> saveLayout() async {
    if (libraryPath.isEmpty) return;
    final layout = {
      'left': leftWidth,
      'right': rightWidth,
      'folded': folded,
      'hidden': hideRight,
    };
    if (Platform.isMacOS) {
      await _layoutChannel.invokeMethod('workspaceLayout', layout);
    } else if (Platform.isWindows) {
      try {
        final file = await _windowsLayout();
        await file.parent.create(recursive: true);
        await file.writeAsString(jsonEncode(layout));
      } on FileSystemException {
        return;
      }
    }
  }

  Widget splitter(bool left) {
    if (left && folded && tab == 0) return const VerticalDivider(width: 1);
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
              292.0,
              (width - (folded ? 66 : leftWidth) - 500).clamp(292.0, 464.0),
            );
          }
          redraw();
        },
        onHorizontalDragEnd: (_) => saveLayout(),
        onDoubleTap: () {
          if (left) {
            leftWidth = 248;
          } else {
            rightWidth = 396;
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

  Widget desktopBar(double width) {
    final tasks = widget.directories?.tasks;
    final small = width < 1160;
    final active = tab == 1 || tab == 2 || tab == 5 ? 4 : tab;
    final size = MediaQuery.sizeOf(context);
    return Material(
      color: colors.surface,
      child: Container(
        height: size.height < 890 ? 54 : 62,
        padding: const EdgeInsets.only(right: 16),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: colors.outlineVariant)),
        ),
        child: Row(
          children: [
            SizedBox(
              width: small ? 170 : 234,
              child: Row(
                children: [
                  const SizedBox(width: 21),
                  Image.asset('assets/logo.png', width: 27),
                  const SizedBox(width: 9),
                  const Text(
                    'ABox',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
            for (final n in _WorkspaceState.mainTabs)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: small ? 2 : 8),
                child: Tooltip(
                  message: n == 6 ? '任务' : _WorkspaceState.labels[n],
                  child: InkWell(
                    onTap: () => go(n),
                    child: Container(
                      width: small ? 76 : 86,
                      height: double.infinity,
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            width: 3,
                            color: active == n
                                ? colors.primary
                                : Colors.transparent,
                          ),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Badge(
                            isLabelVisible:
                                n == 6 &&
                                (hasOpenRequest ||
                                    waiting ||
                                    widget.inbox?.jobs.isNotEmpty == true ||
                                    widget.transfers.any((t) => t.active)),
                            child: Icon(
                              _WorkspaceState.glyphs[n],
                              size: 19,
                              color: active == n
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            n == 6 ? '任务' : _WorkspaceState.labels[n],
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: active == n
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: active == n
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            const Spacer(),
            Tooltip(
              message: '搜索全部',
              child: SizedBox(
                width: small ? 180 : width * .18,
                height: 34,
                child: TextButton(
                  onPressed: findItems,
                  style: TextButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    backgroundColor: colors.surfaceContainerLow,
                    foregroundColor: colors.onSurfaceVariant,
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.search, size: 18),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text('搜索全部', style: TextStyle(fontSize: 13)),
                      ),
                      Text(
                        Platform.isMacOS ? '⌘ K' : 'Ctrl K',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            if (tasks != null)
              ListenableBuilder(
                listenable: tasks,
                builder: (_, _) => IconButton(
                  tooltip: '消息中心',
                  onPressed: () => openAutomation(context, tasks, tab: 4),
                  icon: Badge(
                    isLabelVisible: tasks.dispatch.attention > 0,
                    child: const Icon(Icons.notifications_none, size: 20),
                  ),
                ),
              ),
            themeButton(),
            const SizedBox(height: 18, child: VerticalDivider(width: 18)),
            IconButton(
              tooltip: '设置',
              onPressed: desktopSettings,
              icon: const Icon(Icons.tune, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  Widget desktopNav() {
    Widget link(String label, IconData icon, VoidCallback run) => Tooltip(
      message: label,
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        leading: Icon(icon, size: 19),
        title: Text(label, style: const TextStyle(fontSize: 14)),
        onTap: run,
      ),
    );
    final tasks = widget.directories?.tasks;
    final online = book.info.ranked(
      widget.peers.where((p) => p.connected && p.trusted),
    );
    final height = MediaQuery.sizeOf(context).height;
    return Material(
      color: colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 17, 13, 0),
        child: Column(
          children: [
            if (tab == 0) ...[
              Tooltip(
                message: '新建对话',
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    backgroundColor: colors.surface,
                    foregroundColor: colors.onSurface,
                    side: BorderSide(color: colors.outlineVariant),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  onPressed: book.loading ? null : () => create(),
                  child: Row(
                    children: [
                      const Icon(Icons.add, size: 18),
                      const SizedBox(width: 8),
                      const Text('新建对话'),
                      const Spacer(),
                      Text(
                        Platform.isMacOS ? '⌘ N' : 'Ctrl N',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(child: topicList()),
              const Divider(height: 12),
              Row(
                children: [
                  const SizedBox(width: 10),
                  Text(
                    '在线设备  ${online.length}',
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '管理设备',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => go(4),
                    icon: const Icon(Icons.chevron_right, size: 17),
                  ),
                ],
              ),
              if (online.isEmpty)
                link('连接设备', Icons.add, () => go(4))
              else
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: (height * .26).clamp(105, 280),
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    children: [for (final p in online) deviceRow(p)],
                  ),
                ),
            ] else
              Expanded(
                child: switch (tab) {
                  1 => ListView(children: [...peerList()]),
                  4 => ListView(children: [devicePanel()]),
                  _ => ListView(
                    children: [
                      link('收件箱', Icons.inbox_outlined, () => go(5)),
                      link('活动记录', Icons.history, () => go(2)),
                      if (tasks != null)
                        link(
                          '自动化',
                          Icons.auto_awesome_motion_outlined,
                          () => openAutomation(context, tasks),
                        ),
                      link('权限审批中心', Icons.verified_user_outlined, center),
                    ],
                  ),
                },
              ),
            const Divider(height: 14),
            local(),
            const SizedBox(height: 5),
          ],
        ),
      ),
    );
  }

  Widget deviceRow(Peer p) => DropCard(
    peer: p,
    child: DragTarget<ResultFile>(
      onWillAcceptWithDetails: (d) => canSendResult(d.data, p),
      onAcceptWithDetails: (d) => sendResult(d.data, p),
      builder: (_, hover, _) => GestureDetector(
        onSecondaryTapDown: (e) => peerMenu(p, e.globalPosition),
        child: _DeviceShortcuts(
          selected: current.target == p.id,
          key: ValueKey(p.id),
          tile: ListTile(
            key: ValueKey('target-${p.id}'),
            dense: true,
            minTileHeight: 42,
            minLeadingWidth: 18,
            selected: current.target == p.id || hover.isNotEmpty,
            selectedTileColor: colors.primaryContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
            contentPadding: const EdgeInsets.symmetric(horizontal: 10),
            horizontalTitleGap: 11,
            leading: Badge(
              backgroundColor: const Color(0xff29b187),
              alignment: Alignment.bottomRight,
              child: Icon(_deviceIcon(p), size: 19),
            ),
            title: Row(
              children: [
                Expanded(
                  child: Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13.5),
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  p.suffix,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            onTap: () => setTarget(p.id),
          ),
          actions: Row(
            children: [
              for (final (text, run) in <(String, VoidCallback?)>[
                ('发送', widget.busy ? null : () => widget.onSend(p)),
                (
                  '文件',
                  widget.directories == null
                      ? null
                      : () => openPeer(p, files: true),
                ),
                (
                  '剪贴板',
                  widget.clips == null || widget.clips!.pending
                      ? null
                      : () => widget.clips!.fetch(p.id),
                ),
              ])
                Expanded(
                  child: TextButton(
                    onPressed: run,
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 30),
                    ),
                    child: Text(text, style: const TextStyle(fontSize: 12)),
                  ),
                ),
              if (widget.onRename != null)
                IconButton(
                  tooltip: '修改设备备注',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.edit_outlined, size: 15),
                  onPressed: () => rename(p),
                ),
            ],
          ),
        ),
      ),
    ),
  );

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
          for (final row
              in book.execution.actions.values
                  .toList()
                  .reversed
                  .where((r) => !RemoteActions.terminal.contains(r['state']))
                  .take(2))
            RemoteActionTile(book.execution, row),
          if (waiting || jobs.isNotEmpty || live.isNotEmpty) ...[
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

          if (waiting || jobs.isNotEmpty || live.isNotEmpty)
            const Divider(height: 30)
          else if (engine != null)
            ListenableBuilder(
              listenable: engine,
              builder: (_, _) =>
                  engine.active != null || engine.dispatch.attention > 0
                  ? const Divider(height: 30)
                  : const SizedBox.shrink(),
            ),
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
    required this.selected,
    required this.tile,
    required this.actions,
  });
  final bool selected;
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
        children: [
          widget.tile,
          if (widget.selected || hover || focused) widget.actions,
        ],
      ),
    ),
  );
}
