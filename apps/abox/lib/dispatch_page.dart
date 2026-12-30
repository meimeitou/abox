part of 'task_pages.dart';

extension _DispatchPage on _AutomationPageState {
  Dispatch get hub => engine.dispatch;
  Future<void> delegate(String source, FlowSpec spec, {Entry? prior}) async {
    final peers = hub.candidates(source);
    if (peers.isEmpty) {
      message('需要第三台已开启会话同步且与来源在线的设备。请检查设备连接。');
      return;
    }
    final worker = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('选择接管设备'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${spec.label} · ${spec.when}\n按忙闲、平台、延迟和连接路径推荐。备份保存在接管端。接管端会独立运行，并共享执行状态。',
            ),
            if (prior != null)
              const Text('先撤销原工作流授权，再申请新授权。接管失败时原计划保持停用。已完成的文件不随计划迁移。'),
            for (final p in peers)
              ListTile(
                key: ValueKey('worker-${p.label}'),
                contentPadding: EdgeInsets.zero,
                title: Text(p.cardName),
                subtitle: Text(
                  '${p.status} · ${hub.capabilities[p.id]?["busy"] == true ? "忙碌" : "空闲"}',
                ),
                trailing: p == peers.first ? const Text('推荐') : null,
                onTap: () => Navigator.pop(ctx, p.id),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, peers.first.id),
            child: const Text('使用推荐设备'),
          ),
        ],
      ),
    );
    if (worker == null || !mounted) return;
    await perform('等待接管端和来源确认', () async {
      await hub.send(worker, source, spec, prior: prior);
      message('已由 ${DeviceNames.text(worker)} 接管。可在协同页查看。');
    });
  }

  List<Widget> distributed() => [
    const ListTile(
      title: Text('设备能力'),
      subtitle: Text('已授权会话同步的在线设备。接管后，由接管端独立调度。'),
    ),
    for (final p in engine.service.online.where(
      (p) => engine.collaboration.allowed(p.id),
    ))
      ListTile(
        leading: Icon(
          p.info?.platform == 'macOS' ? Icons.computer : Icons.phone_android,
        ),
        title: Text(p.cardName),
        subtitle: Text(
          '${p.status}\n${hub.capabilities[p.id] == null ? "等待上报" : [if (hub.capabilities[p.id]!["root"] == true) "任务目录", if (hub.capabilities[p.id]!["models"] == true) "已配置模型", hub.capabilities[p.id]!["busy"] == true ? "执行中" : "空闲"].join(" · ")}',
        ),
      ),
    for (final entry in hub.sent.values)
      ListTile(
        title: Text('待确认委托 · ${DeviceNames.text(entry["worker"])}'),
        subtitle: Text(FlowSpec.read(entry['spec']).label),
        trailing: TextButton(
          onPressed: () => perform('重新核对接管状态', () => hub.deliver(entry)),
          child: const Text('同一请求重试'),
        ),
      ),
    const Divider(),
    const ListTile(
      title: Text('其他设备上的工作流'),
      subtitle: Text('仅同步主动共享或委托的工作流。控制需执行端确认，离线快照不会触发执行。'),
    ),
    for (final owner in hub.copies.keys.cast<String>().where(
      (p) => replica.peers.containsKey(p),
    ))
      for (final f in hub.copies[owner])
        Card(
          child: ExpansionTile(
            title: Text(FlowSpec.read(f['spec']).label),
            subtitle: Text(
              '${DeviceNames.resolve(f["source"])} → ${DeviceNames.text(owner)} · v${f["version"]}\n${engine.live(owner) == null ? "离线 · " : ""}${f["status"]} · ${FlowSpec.read(f["spec"]).when}',
            ),
            childrenPadding: const EdgeInsets.all(12),
            children: [
              Text(
                FlowSpec.read(f['spec']).pipeline
                    .stages(FlowSpec.read(f['spec']))
                    .join(' → '),
              ),
              for (final j in f['history'])
                ListTile(
                  title: Text('${j["state"]} · ${j["count"]} 项'),
                  subtitle: Text(
                    DateTime.fromMillisecondsSinceEpoch(j['time'])
                        .toString()
                        .split('.')
                        .first,
                  ),
                ),
              if (engine.live(owner) != null &&
                  engine.collaboration.allowed(owner))
                Wrap(
                  children: [
                    for (final entry in [
                      if (f['enabled']) ('run', '请求运行'),
                      if (f['enabled'])
                        ('pause', '请求停用')
                      else
                        ('enable', '请求启用'),
                    ])
                      TextButton(
                        onPressed: () => perform(
                          '等待执行设备批准',
                          () => hub.request(owner, f, entry.$1),
                        ),
                        child: Text(entry.$2),
                      ),
                  ],
                ),
            ],
          ),
        ),
  ];
  List<Widget> messages() {
    final today = DateTime.now();
    final recent = engine.jobs
        .where(
          (j) =>
              j['created'] >=
              DateTime(
                today.year,
                today.month,
                today.day,
              ).millisecondsSinceEpoch,
        )
        .toList();
    final complete = recent.where((j) => j['state'] == '已完成').length;
    final waiting = engine.jobs
        .where((j) => ['已暂停', '等待重连', '需复核'].contains(j['state']))
        .toList();
    bool completed(dynamic n) => n['title'].toString().endsWith('· 已完成');
    final successes = hub.inbox.where(completed).length;
    final count = <String, int>{};
    for (final j
        in engine.jobs
            .where((j) => j['flow'] == null && j['state'] == '已完成')
            .take(20)) {
      final k = TaskPlan.parse(j['plan']).label;
      count[k] = (count[k] ?? 0) + 1;
    }
    return [
      Card(
        child: ListTile(
          leading: const Icon(Icons.insights),
          title: const Text('今日简报'),
          subtitle: Text(
            '本机新建 ${recent.length} 项 · 已完成 $complete 项\n${waiting.length} 项待处理 · ${hub.unread} 条未读',
          ),
          trailing: TextButton(
            onPressed: () async {
              for (final n in hub.inbox) {
                n['read'] = true;
              }
              await hub.flush();
            },
            child: const Text('全部已读'),
          ),
        ),
      ),
      SwitchListTile(
        title: const Text('系统通知'),
        subtitle: const Text('开启时申请系统通知权限。任务提醒不显示文件名。'),
        value: hub.state['system'] == true,
        onChanged: (v) async {
          if (v && !await hub.native('Permission')) {
            message('请在系统允许通知后再次开启');
            return;
          }
          hub.state['system'] = v;
          if (!v) await hub.native('Clear');
          await hub.flush();
          if (v) await hub.notifyIfNeeded();
        },
      ),
      SwitchListTile(
        title: const Text('主动提醒'),
        subtitle: const Text('授权将于一天内到期，或设备已上线且任务需要复核时提醒'),
        value: hub.state['suggestions'] != false,
        onChanged: (v) async {
          hub.state['suggestions'] = v;
          await hub.flush();
        },
      ),
      if (hub.state['system'] == true)
        SwitchListTile(
          title: const Text('静默完成通知'),
          subtitle: const Text('完成记录仍保留在消息中心，异常和授权提醒照常发送'),
          value: hub.state['exceptionsOnly'] != false,
          onChanged: (v) async {
            hub.state['exceptionsOnly'] = v;
            await hub.flush();
          },
        ),
      if (hub.state['system'] == true)
        SwitchListTile(
          title: const Text('夜间免打扰 · 22:00–08:00'),
          value: hub.state['night'] == true,
          onChanged: (v) async {
            hub.state['night'] = v;
            await hub.flush();
          },
        ),
      for (final j in waiting.take(5)) TaskTile(engine, j),
      if (hub.state['suggestions'] != false)
        for (final e in count.entries.where((e) => e.value >= 3).take(3))
          ListTile(
            title: Text('已执行 ${e.key} · ${e.value} 次'),
            subtitle: const Text('建议设置为自动化'),
            trailing: TextButton(onPressed: compose, child: const Text('创建')),
          ),
      if (hub.inbox.isEmpty)
        const ListTile(
          title: Text('暂无消息'),
          subtitle: Text('任务完成、异常和权限变更会出现在这里。'),
        ),
      if (successes > 2)
        ListTile(
          title: Text('$successes 条完成消息'),
          trailing: Icon(showCompleted ? Icons.expand_less : Icons.expand_more),
          onTap: toggleCompleted,
        ),
      for (final n in hub.inbox)
        if (showCompleted || successes <= 2 || !completed(n))
          ListTile(
            leading: Icon(
              n['read'] == true
                  ? Icons.notifications_none
                  : Icons.notifications_active_outlined,
            ),
            title: Text(n['title']),
            subtitle: Text(
              '${DeviceNames.present(n["body"])}\n${DateTime.fromMillisecondsSinceEpoch(n["time"]).toString().split(".").first}',
            ),
            onTap: () async {
              n['read'] = true;
              await hub.flush();
              if (!mounted) return;
              final j = engine.jobs
                  .where((item) => item['id'] == n['job'])
                  .firstOrNull;
              if (j != null) {
                await showDialog<void>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    scrollable: true,
                    content: SizedBox(width: 460, child: TaskTile(engine, j)),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('关闭'),
                      ),
                    ],
                  ),
                );
              }
            },
          ),
    ];
  }
}
