part of 'task_pages.dart';

extension _ChainEditor on _AutomationPageState {
  String describeNode(Entry n) => [
    for (final id in n['ids'])
      if (auto.flows[id] != null)
        '${FlowSpec.read(auto.flows[id]!['spec']).label} · ${DeviceNames.text(auto.flows[id]!['peer'])}'
      else
        '已移除',
  ].join('\n');
  String diagram(List nodes) => [
    for (final (i, n) in nodes.indexed)
      '${i + 1} · ${gates[n["gate"]]}\n${describeNode(n)}',
  ].join('\n↓\n');
  Future<void> composer({Entry? copy}) async {
    final choices = auto.choices;
    if (choices.isEmpty) {
      message('请先创建并授权一个无需逐批复核的工作流');
      return;
    }
    final nodes = <Entry>[
      for (final n in copy?['nodes'] ?? []) {...n as Entry},
    ];
    String name = copy?['name'] ?? '我的编排';
    var daily = false, minute = 540;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          final wide = MediaQuery.sizeOf(ctx).width >= 800;
          Future<void> add() async {
            final ids = <String>{};
            final accepted = await showDialog<bool>(
              context: ctx,
              builder: (d) => StatefulBuilder(
                builder: (d, refresh) => AlertDialog(
                  scrollable: true,
                  title: const Text('选择工作流'),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('同时选择多个清单或查重流程可并行检查。写入节点请单独添加。'),
                      for (final f in choices)
                        CheckboxListTile(
                          title: Text(FlowSpec.read(f['spec']).label),
                          subtitle: Text(
                            '${DeviceNames.text(f["peer"])} / ${f["rootName"]}',
                          ),
                          value: ids.contains(f['id']),
                          onChanged: (v) => refresh(() {
                            if (v == true) {
                              ids.add(f['id']);
                            } else {
                              ids.remove(f['id']);
                            }
                          }),
                        ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(d),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: ids.isEmpty
                          ? null
                          : () => Navigator.pop(d, true),
                      child: const Text('加入编排'),
                    ),
                  ],
                ),
              ),
            );
            if (accepted != true || !ctx.mounted) return;
            final n = <String, dynamic>{'ids': ids.toList(), 'gate': 'always'};
            try {
              auto.resolveNode(n);
            } catch (e) {
              message(taskProblem(e));
              return;
            }
            set(() => nodes.add(n));
          }

          return AlertDialog(
            title: const Text('工作流编排'),
            scrollable: true,
            content: SizedBox(
              width: 620,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    initialValue: name,
                    maxLength: 48,
                    onChanged: (v) => name = v.trim(),
                    decoration: const InputDecoration(labelText: '名称'),
                  ),
                  SwitchListTile(
                    value: daily,
                    title: const Text('每天运行'),
                    onChanged: (v) => set(() => daily = v),
                  ),
                  if (daily)
                    TextButton(
                      onPressed: () async {
                        final t = await showTimePicker(
                          context: ctx,
                          initialTime: TimeOfDay(
                            hour: minute ~/ 60,
                            minute: minute % 60,
                          ),
                        );
                        if (t != null && ctx.mounted) {
                          set(() => minute = t.hour * 60 + t.minute);
                        }
                      },
                      child: Text(
                        '每天 ${minute ~/ 60}:${(minute % 60).toString().padLeft(2, "0")} · 错过后补跑',
                      ),
                    ),
                  const Text(
                    '每个节点使用原授权范围独立运行。条件只判断前一步的结果数量，跳过时沿用上次结果。原工作流自身的定时设置仍然有效。',
                  ),
                  for (final (i, n) in nodes.indexed) ...[
                    if (i > 0) const Icon(Icons.arrow_downward, size: 18),
                    DragTarget<int>(
                      onAcceptWithDetails: (d) =>
                          set(() => nodes.insert(i, nodes.removeAt(d.data))),
                      builder: (ctx, hover, _) => Card(
                        color: hover.isEmpty
                            ? null
                            : Theme.of(ctx).colorScheme.secondaryContainer,
                        child: Column(
                          children: [
                            ListTile(
                              leading: wide
                                  ? Draggable<int>(
                                      data: i,
                                      feedback: Material(
                                        child: Text('移动第 ${i + 1} 步'),
                                      ),
                                      child: const Icon(Icons.drag_indicator),
                                    )
                                  : Text('${i + 1}'),
                              title: Text(
                                n['ids'].length > 1
                                    ? '并行检查 · ${n["ids"].length} 项'
                                    : '第 ${i + 1} 步',
                              ),
                              subtitle: Text(describeNode(n)),
                              trailing: IconButton(
                                onPressed: () => set(() => nodes.removeAt(i)),
                                icon: const Icon(Icons.close),
                              ),
                            ),
                            Wrap(
                              children: [
                                if (i > 0)
                                  IconButton(
                                    tooltip: '上移',
                                    onPressed: () => set(
                                      () => nodes.insert(
                                        i - 1,
                                        nodes.removeAt(i),
                                      ),
                                    ),
                                    icon: const Icon(Icons.arrow_upward),
                                  ),
                                for (final g in gates.entries)
                                  ChoiceChip(
                                    label: Text(g.value),
                                    selected: n['gate'] == g.key,
                                    onSelected: (_) =>
                                        set(() => n['gate'] = g.key),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  TextButton.icon(
                    icon: const Icon(Icons.add),
                    onPressed: nodes.length >= 50 ? null : add,
                    label: Text('添加步骤 · ${nodes.length} / 50'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: nodes.isEmpty
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: const Text('核对编排'),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true || !mounted || name.isEmpty) return;
    if (auto.programs.length >= 40) {
      message('最多 40 个编排');
      return;
    }
    final text = diagram(nodes);
    if (!await confirm(daily ? '保存并开启每日执行？' : '保存手动编排？', text, '保存编排')) return;
    await auto.addProgram(name, nodes, daily: daily, minute: minute);
  }

  List<Widget> chains() => [
    FilledButton.icon(
      onPressed: () => composer(),
      icon: const Icon(Icons.account_tree_outlined),
      label: const Text('新建编排'),
    ),
    const ListTile(
      title: Text('组合已授权的工作流'),
      subtitle: Text('支持条件分支、只读并行和串行写入。遇到失败会停在当前步骤，已完成的节点保留。'),
    ),
    for (final Entry c in auto.programs)
      Card(
        child: ExpansionTile(
          title: Text(c['name']),
          subtitle: Text(
            '${c["daily"] ? "每日" : "手动"} · ${c["state"]} · ${c["cursor"] ?? 0} / ${c["nodes"].length}',
          ),
          childrenPadding: const EdgeInsets.all(12),
          children: [
            Text(diagram(c['nodes'])),
            for (final line in c['trace'] ?? []) Text(line),
            if (c['error'] != null) Text(c['error']),
            if (c['state'] == '执行中')
              TextButton(
                onPressed: () {
                  c['stop'] = true;
                  engine.changed();
                },
                child: const Text('本步后暂停'),
              )
            else
              Wrap(
                children: [
                  FilledButton.tonal(
                    onPressed: () => perform('正在执行编排', () async {
                      if (await confirm(
                        '按授权范围执行？',
                        diagram(c['nodes']),
                        '开始执行',
                      )) {
                        await auto.play(c);
                      }
                    }),
                    child: Text(
                      ['等待触发', '已完成'].contains(c['state']) ? '运行编排' : '继续编排',
                    ),
                  ),
                  TextButton(
                    onPressed: () => composer(copy: c),
                    child: const Text('复制编辑'),
                  ),
                  if (c['daily'] == true)
                    TextButton(
                      onPressed: () async {
                        c['enabled'] = !c['enabled'];
                        await engine.save(auto.settings);
                      },
                      child: Text(c['enabled'] ? '关闭定时' : '开启定时'),
                    ),
                  TextButton(
                    onPressed: () async {
                      if (await confirm('移除编排？', '原工作流和任务记录保留。', '移除') &&
                          c['state'] != '执行中') {
                        auto.programs.remove(c);
                        await engine.save(auto.settings);
                      }
                    },
                    child: const Text('移除编排'),
                  ),
                ],
              ),
          ],
        ),
      ),
  ];
}
