part of 'task_pages.dart';

class FileTasksPage extends StatefulWidget {
  const FileTasksPage(this.engine, this.peers, {super.key});
  final FileTasks engine;
  final List<Peer> peers;
  @override
  State<FileTasksPage> createState() => _FileTasksPageState();
}

class _FileTasksPageState extends State<FileTasksPage> {
  FileTasks get engine => widget.engine;
  final question = TextEditingController();
  final folder = TextEditingController(text: '整理');
  final prefix = TextEditingController(text: '归档-');
  late final selected = widget.peers.map((p) => p.id).toSet();
  String? error;
  bool planning = false;
  @override
  void initState() {
    super.initState();
    engine.tick();
  }

  @override
  void dispose() {
    question.dispose();
    folder.dispose();
    prefix.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() fn) async {
    setState(() => error = null);
    try {
      await fn();
    } catch (e) {
      if (mounted) setState(() => error = taskProblem(e));
    }
  }

  Future<bool> ask(String title, String detail) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          scrollable: true,
          content: Text(detail),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认'),
            ),
          ],
        ),
      ) ==
      true;
  Future<void> plan() async {
    FocusScope.of(context).unfocus();
    setState(() => planning = true);
    try {
      final job = await engine.preview(
        question.text.trim(),
        selected.toList(),
        folder.text.trim(),
        prefix.text.trim(),
      );
      if (!mounted) return;
      final picked = await reviewPlan(context, job);
      if (picked != null && mounted) {
        setState(() => planning = false);
        await engine.confirm(job, picked.rows, picked.skip);
      }
    } finally {
      if (mounted) setState(() => planning = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('多步骤任务')),
    body: AnimatedBuilder(
      animation: engine,
      builder: (ctx, _) {
        final host = engine.host;
        final peers = engine.closed ? <Peer>[] : engine.service.online;
        final history = host.log.values.where(
          (v) => v['root'] == host.root?['plan'],
        );
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 80),
              children: [
                if (engine.failure != null || error != null)
                  Text(
                    error ?? engine.failure!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                if (engine.loading) const LinearProgressIndicator(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_special_outlined),
                  title: Text(host.root?['name'] ?? '本机任务目录'),
                  subtitle: const Text('单独授权读写。建立本地快照，请选择小型专用目录。'),
                  trailing: host.root == null
                      ? TextButton(
                          onPressed: engine.loading
                              ? null
                              : () => run(host.pick),
                          child: const Text('授权任务目录'),
                        )
                      : TextButton(
                          onPressed: () => run(() async {
                            if (await ask(
                              '撤销目录？',
                              '会停止访问，之前的恢复记录将不可操作，请先恢复需要的文件。',
                            )) {
                              await host.forget();
                            }
                          }),
                          child: const Text('撤销目录'),
                        ),
                ),
                for (final scope in {
                  ...engine.book.tools.taskPolicies,
                  ...engine.book.tools.taskSessions,
                })
                  ListTile(
                    title: Text(taskScopeLabel(scope)),
                    subtitle: Text(
                      engine.book.tools.taskPolicies.contains(scope)
                          ? '始终允许此范围'
                          : '本次连接允许',
                    ),
                    trailing: TextButton(
                      key: ValueKey('revoke-$scope'),
                      onPressed: () =>
                          setState(() => engine.book.tools.forgetScope(scope)),
                      child: const Text('撤销'),
                    ),
                  ),
                if (history.any((item) => (item['changes'] as Map).isNotEmpty))
                  ExpansionTile(
                    key: const ValueKey('history'),
                    title: const Text('操作历史与回收站'),
                    children: [
                      for (final item in history)
                        for (final change in (item['changes'] as Map).values)
                          ListTile(
                            title: Text(change['path']),
                            subtitle: Text(
                              '${DeviceNames.text(item["peer"])} → ${change["to"] == "" ? "回收站" : change["to"]}',
                            ),
                            trailing: change['state'] == 'restored'
                                ? const Text('已恢复')
                                : TextButton(
                                    onPressed: () => run(() async {
                                      if (await ask(
                                        '恢复原文件？',
                                        '${change["path"]}\n恢复原位置，撤销对应的新副本。冲突时保留现有文件。',
                                      )) {
                                        await host.restore(item, change);
                                      }
                                    }),
                                    child: const Text('恢复原件'),
                                  ),
                          ),
                    ],
                  ),
                const Divider(),
                Text('选择来源设备', style: Theme.of(ctx).textTheme.titleMedium),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final p in peers)
                      FilterChip(
                        key: ValueKey('source-${p.label}'),
                        label: Text(p.displayName),
                        selected: selected.contains(p.id),
                        onSelected: (on) => setState(() {
                          if (on) {
                            selected.add(p.id);
                          } else {
                            selected.remove(p.id);
                          }
                        }),
                      ),
                  ],
                ),
                if (peers.isEmpty) const Text('请先连接已配对的设备。'),
                const SizedBox(height: 12),
                TextField(
                  controller: question,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: '任务指令',
                    hintText: '查找报告，查重后下载并按类型整理',
                  ),
                ),
                ExpansionTile(
                  title: const Text('写入选项'),
                  subtitle: Text(
                    '目标子目录 · ${folder.text}　改名前缀 · ${prefix.text}',
                  ),
                  children: [
                    TextField(
                      controller: folder,
                      decoration: const InputDecoration(labelText: '目标子目录'),
                    ),
                    TextField(
                      controller: prefix,
                      decoration: const InputDecoration(labelText: '改名前缀'),
                    ),
                  ],
                ),
                const Text('模型只接收指令。先获取清单，再一次确认所选文件和全部步骤。删除仅移至来源回收站。'),
                const SizedBox(height: 12),
                FilledButton.icon(
                  icon: const Icon(Icons.account_tree_outlined),
                  onPressed: planning
                      ? engine.pause
                      : engine.busy || engine.loading
                      ? null
                      : () => run(plan),
                  label: Text(planning ? '停止规划' : '生成计划'),
                ),
                if (planning) const LinearProgressIndicator(),
                const SizedBox(height: 18),
                if (engine.jobs.isNotEmpty)
                  Text('任务记录', style: Theme.of(ctx).textTheme.titleMedium),
                for (final j in engine.jobs)
                  KeyedSubtree(
                    key: ValueKey(j['id']),
                    child: TaskTile(engine, j),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

Future<({List<Entry> rows, bool skip})?> reviewPlan(
  BuildContext context,
  Entry job,
) async {
  final p = TaskPlan.parse(job['plan']);
  final rows = List<Entry>.from(job['rows']);
  final chosen = rows.toSet();
  if (job['target'] == null &&
      p.has('collect') &&
      p.steps.every(const {'search', 'collect'}.contains)) {
    final confirm = await pickerPanel<bool>(
      null,
      context,
      '确认下载',
      StatefulBuilder(
        builder: (ctx, refresh) {
          final sources = chosen
              .map((r) => DeviceNames.text(r['peer']))
              .toSet();
          final bytes = chosen.fold<int>(
            0,
            (sum, r) => sum + (r['size'] as int),
          );
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (job['agentSteps'] case final String label)
                  Text(label, style: Theme.of(ctx).textTheme.bodySmall),
                Text(
                  chosen.isEmpty ? '请选择文件' : '${sources.join('、')} → 本机收件箱',
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                Text('已选 ${chosen.length} 个文件 · ${sizeText(bytes)}'),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(ctx).height * .36,
                  ),
                  child: ListView.builder(
                    primary: false,
                    shrinkWrap: true,
                    itemCount: rows.length,
                    itemBuilder: (_, i) {
                      final r = rows[i];
                      return CheckboxListTile(
                        value: chosen.contains(r),
                        contentPadding: EdgeInsets.zero,
                        title: Text(r['path']),
                        subtitle: Text(
                          '${DeviceNames.text(r["peer"])} · ${sizeText(r["size"])}',
                        ),
                        onChanged: (v) => refresh(() {
                          if (v == true) {
                            chosen.add(r);
                          } else {
                            chosen.remove(r);
                          }
                        }),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '仅确认本次下载，完成后将校验文件。',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: chosen.isEmpty
                      ? null
                      : () => Navigator.pop(ctx, true),
                  child: Text('下载 ${chosen.length} 份'),
                ),
              ],
            ),
          );
        },
      ),
    );
    return confirm == true ? (rows: chosen.toList(), skip: true) : null;
  }
  var skip = true;
  final confirm = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, refresh) {
        final picked = chosen.toList();
        final actions = taskActions(
          p,
          picked,
          List<String>.from(job['peers']),
          skipDuplicates: skip,
        );
        final bytes = actions
            .where((a) => a['op'] == 'collect')
            .fold<int>(0, (n, a) => n + (a['row']['size'] as int));
        final copies = picked.where((r) => r['duplicate'] == true).length;
        return AlertDialog(
          title: const Text('确认完整计划'),
          content: SizedBox(
            width: 570,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: rows.length + 1,
              itemBuilder: (_, i) {
                if (i == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        job['agentSteps'] ??
                            (job['target'] == null
                                ? p.label
                                : p.label.replaceAll('下载并校验', '直传并校验')),
                        style: Theme.of(ctx).textTheme.titleMedium,
                      ),
                      if (job['target'] != null)
                        Text(
                          '来源直接发送至 ${DeviceNames.text(job["target"])} · 本机仅协调',
                          style: TextStyle(
                            color: Theme.of(ctx).colorScheme.primary,
                          ),
                        ),
                      Text(
                        '来源 · ${(job["peers"] as List).map((v) => DeviceNames.text(v)).join("、")}',
                      ),
                      Text(
                        '已选 ${picked.length} / ${rows.length} 项 · 下载 ${sizeText(bytes)}',
                      ),
                      if (p.has('duplicates')) Text('内容相同的额外副本 · $copies'),
                      if (p.needsDir) Text('在每个来源创建或复用子目录 · ${p.folder}'),
                      if (p.has('summary')) const Text('在来源端提取文本要点，摘要保存在本机。'),
                      if (p.has('read'))
                        const Text('每个文本最多读取 4 KiB，预览保存在本机任务记录。'),
                      if (p.writes)
                        Text(
                          p.has('trash')
                              ? '勾选原件将移入来源回收站，需来源端确认。'
                              : '将在来源目录写入，遇同名冲突停止。',
                          style: TextStyle(
                            color: Theme.of(ctx).colorScheme.error,
                          ),
                        ),
                      if (p.has('duplicates') && p.has('collect'))
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('下载时跳过重复副本'),
                          value: skip,
                          onChanged: (v) => refresh(() => skip = v == true),
                        ),
                      const Divider(),
                    ],
                  );
                }
                final r = rows[i - 1];
                return CheckboxListTile(
                  value: chosen.contains(r),
                  contentPadding: EdgeInsets.zero,
                  title: Text(r['path']),
                  subtitle: Text(
                    '${DeviceNames.text(r["peer"])} · ${sizeText(r["size"])}${p.writes ? " → ${p.has("trash") ? "回收站" : p.target(r["path"])}" : ""}',
                  ),
                  onChanged: (v) => refresh(() {
                    if (v == true) {
                      chosen.add(r);
                    } else {
                      chosen.remove(r);
                    }
                  }),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('返回修改'),
            ),
            FilledButton(
              onPressed: picked.isEmpty && (!p.needsDir || rows.isNotEmpty)
                  ? null
                  : () => Navigator.pop(ctx, true),
              child: Text(
                job['target'] != null
                    ? '发送 ${actions.where((a) => a['op'] == 'collect').length} 份'
                    : p.has('trash')
                    ? '移入回收站 ${picked.length} 份'
                    : p.has('sort') || p.has('move')
                    ? '移动 ${picked.length} 份'
                    : p.has('copy')
                    ? '复制 ${picked.length} 份'
                    : p.has('rename')
                    ? '改名 ${picked.length} 份'
                    : p.needsDir
                    ? '创建目录'
                    : p.has('collect')
                    ? '下载 ${actions.where((a) => a['op'] == 'collect').length} 份'
                    : '执行计划',
              ),
            ),
          ],
        );
      },
    ),
  );

  return confirm == true ? (rows: chosen.toList(), skip: skip) : null;
}

class TaskTile extends StatelessWidget {
  const TaskTile(this.engine, this.j, {this.inline = false, super.key});
  final bool inline;
  final FileTasks engine;
  final Entry j;
  Widget _file(Entry r) => Text(
    '${DeviceNames.text(r["peer"])} · ${r["path"]} · ${sizeText(r["size"])}${r["duplicate"] == true ? " · 内容重复" : ""}',
  );
  @override
  Widget build(BuildContext context) {
    Future<void> run(Future<void> Function() fn) async {
      try {
        await fn();
      } catch (e) {
        if (context.mounted) {
          showAppNotice(context, taskProblem(e));
        }
      }
    }

    Future<bool> ask(String title, String detail) async =>
        await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            scrollable: true,
            content: Text(detail),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('确认'),
              ),
            ],
          ),
        ) ==
        true;
    final plan = TaskPlan.parse(j['plan']);
    final int total = j['actions'].length, index = j['index'];
    final current = engine.active == j['id'];
    final finished = ['已撤销', '已完成', '已取消'].contains(j['state']);
    if (inline &&
        !finished &&
        total > 0 &&
        j['target'] == null &&
        (j['actions'] as List).every((a) => a['op'] == 'collect')) {
      return _DownloadCard(engine, j, current, () async {
        if (await ask('取消任务？', '已接收的文件将保留。')) {
          await run(() => engine.cancel(j));
        }
      }, () => run(() => engine.execute(j)));
    }
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExpansionTile(
            title: Text(
              inline
                  ? (j['target'] == null
                        ? plan.label
                        : plan.label.replaceAll('下载并校验', '直传并校验'))
                  : DeviceNames.present(j['question'], mentions: true),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              total == 0
                  ? '${j["state"]} · ${j["rows"].length} 项'
                  : '${j["state"]} · $index / $total · ${j["rows"].length} 项',
            ),
            initiallyExpanded: inline && total == 0 && j["rows"].length <= 6,
            childrenPadding: const EdgeInsets.all(16),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!inline) Text(j['agentSteps'] ?? plan.label),
              if (plan.has('duplicates'))
                Text(
                  '额外副本 · ${(j["rows"] as List).where((r) => r["duplicate"] == true).length}',
                ),
              for (final r in (j['rows'] as List).take(20)) _file(r),
              if (j['rows'].length > 20)
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: Text('全部 ${j["rows"].length} 项'),
                      content: SizedBox(
                        width: 560,
                        height: 420,
                        child: ListView.builder(
                          itemCount: j['rows'].length,
                          itemBuilder: (_, i) =>
                              ListTile(title: _file(j['rows'][i])),
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('关闭'),
                        ),
                      ],
                    ),
                  ),
                  child: const Text('查看完整清单'),
                ),
              const Divider(),
              for (final line in j['results']) SelectableText(line),
            ],
          ),
          if (current &&
              total > 0 &&
              index < total &&
              j['actions'][index]['op'] == 'collect' &&
              j['target'] == null)
            _LiveDownload(engine, j['actions'][index]['row']),
          if (inline &&
              finished &&
              j['state'] == '已完成' &&
              j['peers'].length == 1 &&
              !plan.needsDir &&
              j['target'] == null &&
              (plan.has('sort') || plan.has('collect') || plan.has('summary')))
            TextButton.icon(
              onPressed: () => openAutomation(
                context,
                engine,
                draft:
                    '创建自动化 仅手动 ${plan.has("sort")
                        ? "按类型整理"
                        : plan.has("summary")
                        ? "提取摘要"
                        : "备份"} @${shortId(j["peers"].first)} 文件名包含 ${plan.keyword}',
              ),
              icon: const Icon(Icons.repeat),
              label: const Text('创建同类自动化'),
            ),
          if (plan.has('sort') && total > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Text(
                '已处理 ${(j["actions"] as List).take(index).fold<int>(0, (n, a) => n + (a["keys"] as List).length)} / ${j["rows"].length} 个文件',
              ),
            ),
          if (j['progress'] != null)
            Padding(
              padding: const EdgeInsets.all(10),
              child: Text(j['progress']),
            ),
          if (total > 0)
            LinearProgressIndicator(
              value: (index + (j['fraction'] as double? ?? 0)) / total,
            ),
          if (j['error'] != null)
            Padding(padding: const EdgeInsets.all(12), child: Text(j['error'])),
          if (plan.writes && j['state'] == '已完成')
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                icon: const Icon(Icons.undo),
                label: const Text('撤销更改'),
                onPressed: engine.busy
                    ? null
                    : () => run(() async {
                        if (await ask(
                          '撤销这次文件操作？',
                          '向来源端申请还原原件，移除本次生成的副本。已修改的文件不会被覆盖。',
                        )) {
                          await engine.undoJob(j);
                        }
                      }),
              ),
            ),
          if (!finished)
            Wrap(
              alignment: WrapAlignment.end,
              children: [
                if (current)
                  TextButton(
                    onPressed: engine.pause,
                    child: const Text('暂停任务'),
                  ),
                if (!current) ...[
                  TextButton(
                    onPressed: () => run(() async {
                      if (await ask('取消任务？', '已完成的步骤会保留，可在来源端撤销文件更改。')) {
                        await engine.cancel(j);
                      }
                    }),
                    child: const Text('取消任务'),
                  ),
                  if (!FileTasks.scopeExpired(j))
                    FilledButton.tonal(
                      onPressed: engine.busy
                          ? null
                          : () => run(() => engine.execute(j)),
                      child: const Text('继续执行'),
                    ),
                ],
              ],
            ),
        ],
      ),
    );
  }
}

class _LiveDownload extends StatelessWidget {
  const _LiveDownload(this.engine, this.row);
  final FileTasks engine;
  final Entry row;
  @override
  Widget build(BuildContext context) => StreamBuilder<int>(
    stream: Stream.periodic(const Duration(milliseconds: 600), (i) => i),
    builder: (_, snapshot) {
      if (engine.closed) return const SizedBox.shrink();
      final name = row['path'].split('/').last;
      final t = engine.service.lan
          .read()
          .transfers
          .where(
            (t) =>
                t.incoming &&
                t.peer == row['peer'] &&
                t.size == row['size'] &&
                t.name == name &&
                t.status == 'transferring',
          )
          .firstOrNull;
      final speed = t?.bytesPerSecond ?? 0;
      return ListTile(
        title: Text(name, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          t == null
              ? '正在准备或校验文件'
              : '${sizeText(t.done)} / ${sizeText(t.size)} · ${sizeText(speed)}/s${speed > 0 ? " · 约 ${((t.size - t.done) / speed).ceil()} 秒" : ""}',
        ),
      );
    },
  );
}

class _DownloadCard extends StatelessWidget {
  const _DownloadCard(
    this.engine,
    this.job,
    this.running,
    this.cancel,
    this.resume,
  );
  final Entry job;
  final FileTasks engine;
  final bool running;
  final VoidCallback cancel, resume;
  @override
  Widget build(BuildContext context) {
    final actions = List<Entry>.from(job['actions']);
    final index = job['index'] as int;
    final rows = actions.map((a) => a['row'] as Entry).toList();
    int sum(Iterable<Entry> list) =>
        list.fold(0, (a, b) => a + (b['size'] as int));
    final total = sum(rows), base = sum(rows.take(index));
    final colors = Theme.of(context).colorScheme;
    final short = phoneLayout(context);
    final current = rows.elementAtOrNull(index);
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StreamBuilder<int>(
            stream: running
                ? Stream.periodic(const Duration(milliseconds: 500), (i) => i)
                : null,
            builder: (_, snapshot) {
              Transfer? t;
              if (running && !engine.closed && current != null) {
                final name = current['path'].split('/').last;
                final matches = engine.service.lan
                    .read()
                    .transfers
                    .where(
                      (t) =>
                          t.incoming &&
                          t.peer == current['peer'] &&
                          t.name == name &&
                          t.size == current['size'] &&
                          ['transferring', 'verifying'].contains(t.status),
                    )
                    .toList();
                if (matches.length == 1) t = matches.single;
              }
              final done = base + (t?.done ?? 0);
              final progress =
                  (total == 0 ? index / actions.length : done / total).clamp(
                    0.0,
                    1.0,
                  );
              return Container(
                color: colors.primaryContainer.withValues(alpha: .48),
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${running ? "正在接收" : job["state"]} · ${actions.length} 个文件',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        Text(
                          '${(progress * 100).floor()}%',
                          style: TextStyle(
                            color: colors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    LinearProgressIndicator(
                      borderRadius: BorderRadius.circular(8),
                      minHeight: 7,
                      value: progress,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${sizeText(done)} / ${sizeText(total)}${t == null ? "" : " · ${sizeText(t.bytesPerSecond)}/s"}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              );
            },
          ),
          ExpansionTile(
            initiallyExpanded: !short && rows.length <= 4,
            shape: const Border(),
            leading: Icon(Icons.file_download_outlined, color: colors.primary),
            title: Text(
              '已完成 $index / ${rows.length} 项',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            subtitle: current == null
                ? null
                : Text(
                    current['path'],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 190),
                child: ListView.builder(
                  primary: false,
                  shrinkWrap: true,
                  itemCount: rows.length,
                  itemBuilder: (_, i) => ListTile(
                    dense: true,
                    leading: Icon(
                      i < index
                          ? Icons.check_circle_outline
                          : Icons.description_outlined,
                    ),
                    title: Text(rows[i]['path']),
                    trailing: Text(sizeText(rows[i]['size'])),
                  ),
                ),
              ),
            ],
          ),
          if (job['error'] != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(job['error']),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Wrap(
              spacing: 8,
              children: [
                if (running)
                  FilledButton.tonalIcon(
                    onPressed: engine.pause,
                    icon: const Icon(Icons.pause, size: 16),
                    label: const Text('暂停'),
                  )
                else if (!FileTasks.scopeExpired(job))
                  FilledButton(
                    onPressed: engine.busy ? null : resume,
                    child: const Text('继续'),
                  ),
                TextButton(onPressed: cancel, child: const Text('取消')),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class RemoteTaskCard extends StatefulWidget {
  const RemoteTaskCard(this.engine, this.data, {super.key});
  final FileTasks engine;
  final Entry data;
  @override
  State<RemoteTaskCard> createState() => _RemoteTaskState();
}

class _RemoteTaskState extends State<RemoteTaskCard> {
  Timer? timer;
  String? issue;
  bool checking = false;
  Entry get data => widget.data;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (issue == null && !['已撤销', '已完成', '已取消'].contains(data['state'])) {
        refresh();
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> refresh([String? command]) async {
    if (checking) return;
    setState(() => checking = true);
    try {
      final r = await widget.engine.chatRpc(data['owner'], {
        'op': command == null ? 'watch' : 'control',
        'id': data['watch'],
        'command': command,
        'link': widget.engine.book.replica.peers[data['owner']],
      });
      if (!mounted) return;
      data['state'] = r['state'];
      data['progress'] = r['progress'] ?? '${r["index"]} / ${r["total"]}';
      issue = null;
    } catch (e) {
      issue = taskProblem(e);
    } finally {
      if (mounted) setState(() => checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => Card(
    child: Column(
      children: [
        ListTile(
          title: Text(
            '${data["label"] ?? "执行端"} · ${DeviceNames.text(data["owner"])}',
          ),
          subtitle: Text(
            issue ?? '${data["state"]} · ${data["progress"] ?? "等待刷新"}',
          ),
          trailing: IconButton(
            tooltip: '刷新任务状态',
            onPressed: checking ? null : () => refresh(),
            icon: const Icon(Icons.refresh),
          ),
        ),
        if (['需复核', '等待重连', '已暂停'].contains(data['state']))
          TextButton(
            onPressed: checking ? null : () => refresh('resume'),
            child: const Text('请求继续'),
          ),
        if (data['state'] == '已完成' && data['undo'] == true)
          TextButton(
            onPressed: checking ? null : () => refresh('undo'),
            child: const Text('请求撤销'),
          ),
        if (['执行中', '等待重连', '需复核', '已暂停'].contains(data['state']))
          TextButton(
            onPressed: checking
                ? null
                : () => refresh(data['state'] == '执行中' ? 'pause' : 'cancel'),
            child: Text(data['state'] == '执行中' ? '请求暂停' : '请求取消任务'),
          ),
      ],
    ),
  );
}
