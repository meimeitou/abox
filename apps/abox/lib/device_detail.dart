part of 'workspace.dart';

IconData _deviceIcon(Peer p) => switch (p.info?.platform) {
  'Linux' => Icons.dns_outlined,
  'macOS' => Icons.laptop_mac,
  'Android' => Icons.phone_android,
  'iOS' => Icons.phone_iphone,
  _ => Icons.devices_outlined,
};

enum _Section {
  management('管理'),
  permissions('权限'),
  sync('同步'),
  info('设备信息');

  const _Section(this.label);
  final String label;
}

// Keyed by the paired public key. A transfer, grant or clipboard request
// must never follow a change in the device list's ranking.
class _DeviceDetail extends StatefulWidget {
  const _DeviceDetail({
    super.key,
    required this.peer,
    required this.startFiles,
    required this.workspace,
    required this.book,
    required this.rename,
    required this.assistant,
    required this.center,
  });
  final Peer peer;
  final bool startFiles;
  final Workspace workspace;
  final Conversations book;
  final VoidCallback rename, assistant, center;

  @override
  State<_DeviceDetail> createState() => _DeviceDetailState();
}

class _DeviceDetailState extends State<_DeviceDetail> {
  bool get linux =>
      p.info?.platform == 'Linux' &&
      p.connected &&
      workspace.directories != null;
  _Section section = _Section.permissions;
  bool showPolicies = false;
  late bool browse = widget.startFiles;
  bool local = false;
  Peer get p => widget.peer;
  Workspace get workspace => widget.workspace;
  ClipboardController? get clips => workspace.clips;
  ToolRegistry get tools => widget.book.tools;
  ToolCenter get permissions => ToolCenter(widget.book, () => workspace.peers);
  ColorScheme get colors => Theme.of(context).colorScheme;
  TextTheme get type => Theme.of(context).textTheme;
  bool get pending => clips?.peer == p.id && clips!.pending;

  @override
  void didUpdateWidget(_DeviceDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!linux && section == _Section.management ||
        linux && section == _Section.sync) {
      section = _Section.permissions;
    }
    if (!p.connected ||
        p.session != oldWidget.peer.session ||
        workspace.directories != oldWidget.workspace.directories ||
        clips != oldWidget.workspace.clips) {
      browse = false;
    }
  }

  Future<void> editRoute() async {
    final id = p.id;
    var direction = p.direction;
    var routes = p.addresses.join('\n');
    String? note;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('直连设置'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.cardName),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final mode in const {
                        'auto': '自动',
                        'dial': '仅主动',
                        'listen': '仅接收',
                      }.entries)
                        ChoiceChip(
                          label: Text(mode.value),
                          selected: direction == mode.key,
                          onSelected: (_) => update(() => direction = mode.key),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(switch (direction) {
                    'dial' => '只向指定地址发起连接。',
                    'listen' => '等待对方发起连接。连接后仍可双向操作。',
                    _ => '合并指定地址和自动发现的地址，启用中继时可自动回退。',
                  }),
                  if (direction != 'listen') ...[
                    const SizedBox(height: 18),
                    TextFormField(
                      initialValue: routes,
                      onChanged: (value) => routes = value,
                      minLines: 2,
                      maxLines: 6,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: '对方地址 · 每行一个',
                        hintText: '192.168.1.8:17890\nmac.local:17890',
                      ),
                    ),
                  ],
                  if (note != null)
                    Text(
                      note!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  const SizedBox(height: 12),
                  const Text('下次建立连接时生效。'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () async {
                try {
                  final list = direction == 'listen'
                      ? p.addresses
                      : directAddresses(routes);
                  if (direction == 'dial' && list.isEmpty) {
                    throw const FormatException('请填写对方地址');
                  }
                  final lan = workspace.lan;
                  if (lan == null ||
                      !lan.direct({
                        'op': 'route',
                        'peer': id,
                        'route': {'direction': direction, 'addresses': list},
                      })) {
                    throw const FormatException('请检查地址和配对状态');
                  }
                  for (
                    var i = 0;
                    i < 30 && ctx.mounted && mounted && workspace.lan == lan;
                    i++
                  ) {
                    await Future<void>.delayed(
                      const Duration(milliseconds: 60),
                    );
                    if (!ctx.mounted || !mounted || workspace.lan != lan) {
                      return;
                    }
                    if (lan.read().peers.any(
                      (v) =>
                          v.id == id &&
                          v.direction == direction &&
                          v.addresses.join('\n') == list.join('\n'),
                    )) {
                      Navigator.pop(ctx);
                      return;
                    }
                  }
                  throw const FormatException('保存失败，请重试');
                } on FormatException catch (e) {
                  if (ctx.mounted) update(() => note = e.message);
                }
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> information() {
    final info = p.info;
    return [
      for (final row in {
        '设备名称': p.modelName,
        '系统版本': info == null ? '待更新' : '${info.platform} ${info.system}',
        '设备短 ID': p.suffix,
        '连接方式': p.status,
        if (p.connected) '连接发起方': p.initiated ? '本机' : p.cardName,
        'ABox 版本': info?.app ?? '待更新',
        if (widget.book.execution.capabilities(p.id) case final caps?)
          '可用操作': [
            if (caps.operations.contains('execute')) '运行助手',
            if (caps.operations.contains('files')) '查询文件',
            if (caps.operations.contains('transfer')) '传输',
            if (caps.operations.contains('openFile')) '打开图片和 PDF',
            if (caps.operations.contains('openLink')) '打开网页',
            ...caps.apps,
          ].join(' · '),
      }.entries)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(row.key),
          subtitle: SelectableText(row.value),
        ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('直连设置'),
        subtitle: Text(
          '${switch (p.direction) {
            'dial' => '仅主动',
            'listen' => '仅接收',
            _ => '自动',
          }} · ${p.addresses.length} 个指定地址',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: workspace.lan == null ? null : editRoute,
      ),
      ExpansionTile(
        title: const Text('完整设备 ID'),
        children: [SelectableText(p.id)],
      ),
      ListTile(
        leading: const Icon(Icons.auto_awesome_outlined),
        title: const Text('让助手操作'),
        onTap: p.connected ? widget.assistant : null,
      ),
      label('最近传输'),
      for (final transfer
          in workspace.transfers.where((t) => t.peer == p.id).take(5))
        workspace.transferTile(transfer),
      const Divider(height: 32),
      label('配对管理'),
      const Text('删除会清除这台设备的配对、备注、同步关系与授权。已收到的文件和历史记录会保留。'),
      TextButton.icon(
        key: ValueKey('delete-${p.id}'),
        style: TextButton.styleFrom(foregroundColor: colors.error),
        icon: const Icon(Icons.delete_outline),
        label: const Text('删除设备'),
        onPressed: () => workspace.onPair(p),
      ),
    ];
  }

  Widget header() {
    final info = p.info;
    return Row(
      children: [
        CircleAvatar(
          radius: 25,
          backgroundColor: colors.primaryContainer,
          child: Icon(
            _deviceIcon(p),
            size: 26,
            color: colors.onPrimaryContainer,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p.cardName,
                style: type.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              if (info != null)
                Text(
                  [if (p.alias != null) info.model, info.summary].join(' · '),
                  style: type.bodySmall,
                ),
              Text(
                p.status,
                style: type.bodySmall?.copyWith(
                  color: p.connected ? colors.primary : colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (workspace.onRename != null)
          IconButton(
            tooltip: '设备备注',
            onPressed: widget.rename,
            icon: const Icon(Icons.edit_outlined, size: 19),
          ),
      ],
    );
  }

  Widget quickActions() {
    Widget action(
      String title,
      IconData icon,
      VoidCallback? run, {
      bool primary = false,
    }) {
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: TextButton(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 11),
              foregroundColor: primary ? colors.onPrimary : colors.primary,
              backgroundColor: run == null
                  ? colors.surfaceContainerHigh
                  : primary
                  ? colors.primary
                  : colors.primaryContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(15),
              ),
            ),
            onPressed: run,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 21),
                const SizedBox(height: 4),
                Text(
                  title,
                  style: const TextStyle(fontSize: 13),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      );
    }

    final c = clips;
    return Row(
      children: [
        if (Platform.isAndroid ||
            Platform.isMacOS ||
            Platform.isIOS ||
            Platform.isWindows)
          action(
            '发送文件',
            Icons.send_outlined,
            workspace.busy ? null : () => workspace.onSend(p),
            primary: true,
          ),
        action(
          '浏览文件',
          Icons.folder_open_outlined,
          workspace.directories != null && p.connected ? openFiles : null,
        ),
        if (linux)
          action(
            '远程管理',
            Icons.tune,
            () => setState(() => section = _Section.management),
          )
        else
          action(
            pending ? '取消获取' : '获取剪贴板',
            pending ? Icons.close : Icons.content_paste,
            c == null || !p.connected || c.pending && !pending
                ? null
                : pending
                ? () => c.cancel()
                : () => c.fetch(p.id),
          ),
      ],
    );
  }

  Widget selector() => DecoratedBox(
    decoration: BoxDecoration(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      children: [
        for (final part in _Section.values.where(
          (v) => linux ? v != _Section.sync : v != _Section.management,
        ))
          Expanded(
            child: Semantics(
              selected: part == section,
              child: TextButton(
                key: ValueKey('detail-${part.name}'),
                style: TextButton.styleFrom(
                  backgroundColor: part == section
                      ? colors.secondaryContainer
                      : null,
                  foregroundColor: part == section
                      ? colors.onSecondaryContainer
                      : colors.onSurfaceVariant,
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: () => setState(() {
                  if (section != part) FocusScope.of(context).unfocus();
                  section = part;
                }),
                child: Text(part.label),
              ),
            ),
          ),
      ],
    ),
  );

  Widget label(String text) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 6),
    child: Text(text, style: type.titleSmall),
  );
  Widget choice(
    String title,
    String subtitle,
    IconData icon,
    VoidCallback? onTap, {
    bool open = false,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 6),
    title: Text(title),
    subtitle: Text(subtitle),
    leading: Icon(icon, color: onTap == null ? null : colors.primary),
    trailing: Icon(open ? Icons.expand_less : Icons.chevron_right),
    enabled: onTap != null,
    onTap: onTap,
  );

  void openFiles() {
    final c = workspace.directories;
    if (c == null || !p.connected) return;
    if (Platform.isAndroid ||
        Platform.isIOS ||
        MediaQuery.sizeOf(context).width < 900) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => FileManager(
            c,
            widget.center,
            initialPeer: p,
            queue: workspace.inbox,
          ),
        ),
      );
    } else {
      setState(() {
        browse = true;
        showPolicies = false;
      });
    }
  }

  bool linking = false;
  List<Widget> synchronization() {
    final c = workspace.directories;
    final book = widget.book;
    final r = book.replica;
    final engine = c?.tasks;
    final id = p.id;
    final linked = r.peers.containsKey(id);
    final epoch = p.session;
    final clip = tools.access(ToolSpec.clipboard, id);
    return [
      label('自动同步'),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('会话记录'),
        subtitle: Text(
          linking
              ? '等待对方确认'
              : r.paused
              ? '自动同步已暂停'
              : engine?.collaboration.status[id] ??
                    (linked
                        ? '已开启，私密会话除外'
                        : '同步普通对话、保存的记忆和任务状态，包含后续修改与删除。私密会话除外。'),
        ),
        value: linked,
        onChanged:
            linking || (!linked && (engine == null || !p.connected || r.paused))
            ? null
            : (v) async {
                if (!v) {
                  if (engine != null) {
                    engine.collaboration.unlink(id);
                  } else {
                    r.unlink(id);
                  }
                  return;
                }
                if (!mounted ||
                    !p.trusted ||
                    !p.connected ||
                    epoch != p.session ||
                    engine == null ||
                    engine.closed) {
                  return;
                }
                setState(() => linking = true);
                try {
                  await engine.collaboration.link(id);
                } catch (_) {
                  if (mounted) {
                    showAppNotice(context, '同步未开启，请检查连接和对端确认');
                  }
                } finally {
                  if (mounted) setState(() => linking = false);
                }
              },
      ),
      AgentCenter(book, peer: p),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('剪贴板'),
        subtitle: const Text('两端开启后自动覆盖剪贴板并保存历史，仅本次连接。'),
        value: p.clipboard != 'block' && clip == Access.session,
        onChanged: !p.connected || p.clipboard == 'block' || clip == Access.deny
            ? null
            : (v) {
                if (!mounted ||
                    p.session != epoch ||
                    !p.trusted ||
                    !p.connected) {
                  return;
                }
                tools.set(
                  ToolSpec.clipboard,
                  id,
                  v ? Access.session : Access.ask,
                );
                book.audit(ToolSpec.clipboard, id, v ? '已开启剪贴板同步' : '已关闭剪贴板同步');
              },
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('技能与工作流'),
        subtitle: Text(linked ? '仅同步主动共享的定义和结果，运行权限需单独设置' : '请先开启会话记录同步'),
        value: linked && r.sharedAutomation.contains(id),
        onChanged: !linked
            ? null
            : (v) {
                if (v) {
                  r.sharedAutomation.add(id);
                } else {
                  r.sharedAutomation.remove(id);
                  engine?.dispatch.copies.remove(id);
                  engine?.dispatch.remoteSkills.remove(id);
                }
                book.save();
              },
      ),
      if (c != null) ...[
        const Divider(height: 28),
        label('文件夹同步'),
        SyncCenter(c.sync, peerId: id),
      ],
      ExpansionTile(title: const Text('最近剪贴板'), children: clipboard()),
    ];
  }

  List<Widget> clipboard() {
    final history = widget.book.info.items
        .where((i) => i.clip && i.peer == p.id)
        .take(6);
    return [
      if (history.isEmpty) const Text('暂无已保存的记录'),
      for (final item in history)
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 6),
          title: Text(item.body, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            DateTime.fromMillisecondsSinceEpoch(item.time)
                .toString()
                .substring(0, 16),
          ),
          trailing: IconButton(
            tooltip: '再次复制',
            icon: const Icon(Icons.copy),
            onPressed: () =>
                copyWithNotice(context, item.body, success: '已复制到本机'),
          ),
        ),
    ];
  }

  List<Widget> policies() {
    final records = tools.records.where((e) => e.peer == p.id).take(3);
    return [
      ...permissions.devicePolicies(context, p),
      if (!tools.allGranted(p.id, p.session)) ...[
        if (clips != null)
          choice(
            '读取剪贴板',
            switch (p.clipboard) {
              'allow' => '解锁时允许普通文本',
              'ask' => '每次询问',
              _ => '已禁止访问',
            },
            Icons.content_paste,
            () => clips!.settings(p),
          ),
      ],
      label('共享范围'),
      ServicePanel(widget.book, p.id),
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('打开文件、网页和应用'),
        subtitle: const Text('已收图片和 PDF 可打开，HTTPS 网页每次核对域名'),
        trailing: DropdownButton<String>(
          value: widget.book.execution.openPolicy(p.id),
          items: const [
            DropdownMenuItem(value: 'ask', child: Text('每次询问')),
            DropdownMenuItem(value: 'images', child: Text('自动打开图片')),
            DropdownMenuItem(value: 'deny', child: Text('关闭')),
          ],
          onChanged: (v) {
            if (v != null) {
              setState(() => widget.book.execution.setOpenPolicy(p.id, v));
            }
          },
        ),
      ),

      if (widget.book.execution.openPolicy(p.id) != 'deny')
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('允许请求启动${widget.book.execution.localApps.single}'),
          subtitle: const Text('每次在本机确认'),
          value: widget.book.execution.sharesApp(p.id),
          onChanged: (v) =>
              setState(() => widget.book.execution.shareApp(p.id, v)),
        ),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('远程对话执行'),
        subtitle: const Text('管理对方在本机执行对话的权限'),
        children: [AgentCenter(widget.book, peer: p, services: true)],
      ),
      if (workspace.directories != null) ...[
        choice(
          '已授权目录',
          '管理所有获准设备可以浏览的本机目录',
          Icons.folder_shared_outlined,
          () => setState(() => local = !local),
          open: local,
        ),
        if (local)
          FileManager(
            workspace.directories!,
            widget.center,
            embedded: true,
            key: const ValueKey('shared-roots'),
          ),
      ],
      if (widget.book.info.library.links.containsKey(p.id))
        ListTile(
          title: const Text('已授权文件索引'),
          trailing: TextButton(
            onPressed: () => widget.book.info.library.revoke(p.id),
            child: const Text('撤销'),
          ),
        ),
      if (records.isNotEmpty) label('最近审批'),
      for (final event in records)
        ListTile(
          dense: true,
          title: Text(
            event.outcome.contains('全部允许')
                ? '设备权限'
                : ToolSpec.byId(event.tool)?.title ?? event.tool,
          ),
          subtitle: Text(event.outcome),
        ),
      TextButton(onPressed: widget.center, child: const Text('权限审批中心')),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = clips;
    if (browse && workspace.directories != null) {
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                TextButton.icon(
                  onPressed: () => setState(() {
                    browse = false;
                    showPolicies = false;
                  }),
                  icon: const Icon(Icons.arrow_back),
                  label: const Text('返回详情'),
                ),
                Expanded(
                  child: Text(
                    p.cardName,
                    overflow: TextOverflow.ellipsis,
                    style: type.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: '设备权限',
                  onPressed: () => setState(() => showPolicies = !showPolicies),
                  icon: const Icon(Icons.lock_outline),
                ),
              ],
            ),
          ),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Offstage(
                  offstage: showPolicies,
                  child: FileManager(
                    workspace.directories!,
                    widget.center,
                    initialPeer: p,
                    queue: workspace.inbox,
                    visible: !showPolicies,
                    workbench: true,
                    embedded: true,
                    key: ValueKey((p.id, p.session)),
                  ),
                ),
                if (showPolicies)
                  ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      TextButton(
                        onPressed: () => setState(() => showPolicies = false),
                        child: const Text('返回文件'),
                      ),
                      ...policies(),
                    ],
                  ),
              ],
            ),
          ),
        ],
      );
    }
    final bottomActions =
        MediaQuery.sizeOf(context).width < 600 &&
        MediaQuery.sizeOf(context).height > 540 &&
        MediaQuery.viewInsetsOf(context).bottom == 0;
    final body = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 748),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header(),
              const SizedBox(height: 14),
              if (!bottomActions) quickActions(),
              if (c != null && c.peer == p.id && c.status.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    c.status,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.primary),
                  ),
                ),
              const SizedBox(height: 16),
              selector(),
              const SizedBox(height: 10),
              ...switch (section) {
                _Section.management => [
                  LinuxManagement(
                    key: ValueKey((p.id, p.session)),
                    request: (body) async {
                      final service = workspace.directories!;
                      final target = p;
                      final result = await service.request(target, {
                        'action': 'linux_admin',
                        'root': '',
                        'path': <String>[],
                        'query': jsonEncode(body),
                      });
                      if (body['op'] == 'rename' &&
                          result['authorized'] == true) {
                        unawaited(service.refreshInfo(target));
                      }
                      return result;
                    },
                  ),
                ],
                _Section.permissions => policies(),
                _Section.sync => synchronization(),
                _Section.info => information(),
              },
            ],
          ),
        ),
      ),
    );
    return Column(
      children: [
        Expanded(child: body),
        if (bottomActions)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
            child: quickActions(),
          ),
      ],
    );
  }
}
