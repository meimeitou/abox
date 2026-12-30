import 'settings_layout.dart';
import 'shared_files.dart';

import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'conversations.dart';
import 'lan.dart';
import 'tool_registry.dart';

String eventLabel(ApprovalRecord event) =>
    '${event.peer.isEmpty ? '本机' : DeviceNames.text(event.peer)} · ${event.outcome}';

class ToolCenter extends StatelessWidget {
  const ToolCenter(this.book, this.peers, {super.key});
  final Conversations book;
  final List<Peer> Function() peers;
  Future<void> configure(BuildContext context, ToolSpec spec, Peer peer) async {
    final result = await showDialog<Access>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('${spec.title} · ${peer.displayName}'),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 8),
            child: Text(
              spec == ToolSpec.receive
                  ? '${spec.disclosure}\n设备 ${DeviceNames.text(peer.id)} · 本次允许在断开时失效。自动接收在重启后仍有效，可改回每次询问或取消配对。开启跨网时，仅局域网策略会询问。所有网络可能消耗蜂窝流量和存储空间。'
                  : '${spec.disclosure}\n本次连接允许会自动批准此设备的对应操作，断开连接后失效。',
            ),
          ),
          for (final access in Access.values)
            if ((!access.persistent || spec == ToolSpec.receive) &&
                (access != Access.session || peer.connected))
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, access),
                child: Text(access.label),
              ),
        ],
      ),
    );
    if (result == null || !context.mounted) return;
    if (result == Access.session &&
        !peers().any(
          (p) =>
              p.id == peer.id &&
              p.session == peer.session &&
              p.trusted &&
              p.connected,
        )) {
      return;
    }
    if (!peers().any((p) => p.trusted && p.id == peer.id)) return;
    if (result.persistent &&
        (!ToolRegistry.deviceKey(peer.id) ||
            book.warning != null ||
            book.tools.access(spec) == Access.deny ||
            book.tools.access(ToolSpec.files, peer.id) == Access.deny)) {
      showAppNotice(context, '请检查设备、文件权限和本地存储');
      return;
    }
    book.tools.set(spec, peer.id, result);
    book.audit(spec, peer.id, '策略 · ${result.label}');
  }

  Widget permission(BuildContext context, Peer p, ToolSpec spec) {
    final tools = book.tools;
    final blocked = spec == ToolSpec.clipboard && p.clipboard == 'block';
    final enabled =
        tools.access(spec) != Access.deny &&
        !blocked &&
        (spec != ToolSpec.receive ||
            tools.access(ToolSpec.files, p.id) != Access.deny);
    final current = tools.access(spec, p.id);
    void choose(Access result) {
      if (!peers().any(
        (v) =>
            v.id == p.id &&
            v.trusted &&
            (result != Access.session ||
                (v.connected && v.session == p.session)),
      )) {
        return;
      }
      tools.set(spec, p.id, result);
      book.audit(spec, p.id, '策略 · ${result.label}');
    }

    final choices = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final e in const {
          Access.ask: '询问',
          Access.session: '允许',
          Access.deny: '禁止',
        }.entries)
          Padding(
            padding: const EdgeInsets.only(left: 3),
            child: ChoiceChip(
              showCheckmark: false,
              label: Text(e.value),
              selected: current == e.key,
              onSelected:
                  !enabled ||
                      e.key == Access.session &&
                          (!p.connected || p.session.isEmpty)
                  ? null
                  : (_) => choose(e.key),
            ),
          ),
      ],
    );
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(spec.title, style: Theme.of(context).textTheme.titleSmall),
        if (spec == ToolSpec.receive)
          TextButton(
            onPressed: enabled ? () => configure(context, spec, p) : null,
            child: Text(current.persistent ? current.label : '长期接收设置'),
          ),
        if (!enabled) const Text('已禁用'),
      ],
    );
    return Padding(
      key: ValueKey('policy-${p.id}-${spec.id}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: LayoutBuilder(
        builder: (context, b) => b.maxWidth < 368
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [label, choices],
              )
            : Row(
                children: [
                  Expanded(child: label),
                  choices,
                ],
              ),
      ),
    );
  }

  List<Widget> devicePolicies(BuildContext context, Peer p) {
    final tools = book.tools;
    final allowed = tools.allGranted(p.id, p.session);
    final online = p.trusted && p.connected && p.session.isNotEmpty;
    return [
      SwitchListTile(
        key: ValueKey('grant-${p.label}'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 6),
        title: const Text('全部允许'),
        subtitle: Text(
          !online
              ? '设备离线，连接后可设置'
              : allowed
              ? '已配对设备可直接操作，保留已禁止的权限'
              : '按下方设置逐项确认，重连后保留此选择',
        ),
        value: allowed,
        onChanged: !online
            ? null
            : (grant) {
                if (!peers().any(
                  (x) =>
                      x.trusted &&
                      x.connected &&
                      x.id == p.id &&
                      x.session == p.session,
                )) {
                  return;
                }
                tools.grantAll(p.id, p.session, grant);
                book.audit(
                  ToolSpec.files,
                  p.id,
                  grant ? '开启全部允许（保留禁止项）' : '关闭全部允许，恢复分项设置',
                );
              },
      ),
      if (allowed)
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
          child: Text(
            '共享目录只读。修改原件、调用模型和定时执行需单独授权。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      if (!allowed) ...[
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('对本机的访问权限'),
        ),
        const Text('允许仅对本次连接有效，禁止会保留到手动更改。', style: TextStyle(fontSize: 12)),
        for (final key in tools.scopes(p.id))
          ListTile(
            title: Text(DeviceNames.present(taskScopeLabel(key))),
            subtitle: Text(
              tools.taskPolicies.contains(key) ? '始终允许此范围' : '本次连接允许',
            ),
            trailing: TextButton(
              onPressed: () => tools.forgetScope(key),
              child: const Text('撤销'),
            ),
          ),
        for (final spec in [
          ToolSpec.files,
          ToolSpec.folders,
          ToolSpec.workspace,
          ToolSpec.tasks,
          ToolSpec.receive,

          ToolSpec.notes,
          ToolSpec.space,
          ToolSpec.retrieve,
          ToolSpec.remote,
        ])
          permission(context, p, spec),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tools = book.tools;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          centerTitle: false,
          title: const Text('权限审批中心'),
          actions: const [CloseButton()],
          bottom: const TabBar(
            tabs: [
              Tab(text: '工具'),

              Tab(text: '审批记录'),
            ],
          ),
        ),
        body: ListenableBuilder(
          listenable: book,
          builder: (context, _) {
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: TabBarView(
                  children: [
                    ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        const Text(
                          '本机可用的工具',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text('关闭后，本地操作或收到的对应请求将被拒绝。共享范围仅限主动添加的文件副本。'),
                        ListTile(
                          leading: const Icon(Icons.folder_open),
                          title: const Text('共享文件'),
                          subtitle: const Text('管理授权目录中的文件副本'),
                          onTap: () => Navigator.push(
                            context,
                            settingsEditor(
                              context,
                              width: 720,
                              builder: (_) => const SharedFiles(),
                            ),
                          ),
                        ),
                        for (final spec in ToolSpec.values) ...[
                          const SizedBox(height: 14),
                          Card(
                            child: SwitchListTile(
                              key: ValueKey('enable-${spec.id}'),
                              title: Text(spec.title),
                              subtitle: Text('${spec.id}\n${spec.disclosure}'),
                              value: tools.access(spec) != Access.deny,
                              onChanged: (on) {
                                tools.set(
                                  spec,
                                  '',
                                  on ? Access.ask : Access.deny,
                                );
                                book.audit(spec, '', on ? '工具已开启' : '工具已关闭');
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                    ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        const Text('仅保留本机最近 500 条记录，不含工具返回内容。'),
                        if (tools.records.isEmpty)
                          const ListTile(title: Text('暂无审批记录')),
                        for (final r in tools.records)
                          ListTile(
                            leading: const Icon(Icons.verified_user_outlined),
                            title: Text(eventLabel(r)),
                            subtitle: Text(
                              '${ToolSpec.byId(r.tool)?.title ?? r.tool} · ${DateTime.fromMillisecondsSinceEpoch(r.time).toString().substring(0, 19)}',
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class ToolCard extends StatelessWidget {
  const ToolCard(this.turn, {super.key});
  final Turn turn;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final tool = ToolSpec.byId(turn.toolName);
    final local = tool == ToolSpec.devices;
    final value = turn.result;
    final devices = (value?['devices'] as List?) ?? [];
    final pending = turn.status == 'approval';
    final ok = value != null && turn.tool == 'approved';
    final transferring = turn.status == "transferring";
    final color = ok || pending || transferring
        ? c.primary
        : c.onSurfaceVariant;
    final status = transferring
        ? "传输中"
        : ok
        ? '已执行'
        : pending
        ? '待审批'
        : turn.status == 'denied'
        ? '已拒绝'
        : turn.status == 'cancelled'
        ? '已取消'
        : turn.tool == 'partial'
        ? '部分完成'
        : turn.active
        ? '处理中'
        : '未完成';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 10),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: c.surfaceContainerLow,
        border: Border.all(color: c.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                transferring
                    ? Icons.download_outlined
                    : ok
                    ? Icons.check_circle_outline
                    : pending
                    ? Icons.hourglass_top
                    : Icons.block_outlined,
                color: color,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  tool == ToolSpec.workspace
                      ? '多设备文件'
                      : local
                      ? '在线设备 · 本机'
                      : '${tool?.title ?? '远程工具'} · ${DeviceNames.text(turn.target)}',
                  style: TextStyle(color: color, fontWeight: FontWeight.w600),
                ),
              ),
              Text(status, style: TextStyle(color: color, fontSize: 12)),
            ],
          ),
          if (!ok && !pending && !transferring && !turn.active)
            Text(turn.toolName, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 5),
          if (tool == ToolSpec.workspace && value != null) ...[
            Text(value['progress'] ?? '正在准备'),
            if (turn.active)
              LinearProgressIndicator(
                value: value['total'] == null
                    ? null
                    : (value['done'] ?? 0) / value['total'],
              ),
            if ((value['rows'] as List?)?.isNotEmpty == true)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('文件明细 · ${value["rows"].length}'),
                children: [
                  for (final row in value['rows'])
                    ListTile(
                      dense: true,
                      title: Text(row['name']),
                      subtitle: Text(
                        '${DeviceNames.resolve(row["peer"])} · ${row["detail"]}',
                      ),
                    ),
                ],
              ),
            for (final issue in value['issues'] ?? [])
              Text(issue, style: TextStyle(color: c.error)),
          ] else if (tool == ToolSpec.files && value != null)
            FileResult(value, turn.active)
          else
            Text(
              value == null
                  ? (pending ? '等待对端审批' : turn.label)
                  : local
                  ? '工具返回 · ${devices.length} 台在线\n${devices.map((s) => DeviceNames.resolve(s)).join("、")}'
                  : "工具返回 · ${value['platform']} · ${value['unix_time']}",
            ),
          if (tool != ToolSpec.files && value != null && turn.target.isNotEmpty)
            Text('仅限本次查询', style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}
