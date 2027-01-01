import 'package:material_ui/material_ui.dart';

import 'lan.dart';
import 'task_pages.dart';
import 'directories.dart';
import 'share_inbox.dart';
import 'conversations.dart';

class TransferCenter extends StatefulWidget {
  const TransferCenter(
    this.queue,
    this.peers,
    this.transfers,
    this.info,
    this.tile, {
    this.service,
    this.book,
    this.open,
    this.showAutomation = true,
    super.key,
  });
  final DirectoryService? service;
  final Conversations? book;
  final ValueChanged<Topic>? open;
  final ShareInbox? queue;
  final List<Peer> peers;
  final List<Transfer> transfers;
  final Information info;
  final Widget Function(Transfer) tile;
  final bool showAutomation;
  @override
  State<TransferCenter> createState() => _TransferCenterState();
}

class _TransferCenterState extends State<TransferCenter> {
  int section = 0;
  String category = '全部';
  String filter = '全部';
  final expanded = <String>{};
  final paths = <String, Future<List<String>>>{};
  Widget batch(ShareInbox q, FileBatch job) {
    final active = q.running.contains(job);
    final t = active ? job.transfer : null;
    final speed = t?.bytesPerSecond ?? 0;
    final tree = t?.tree;
    final row = job.rows.first;
    final open = expanded.contains(job.id);
    final eta = speed == 0 ? 0 : ((job.total - job.bytes) / speed).ceil();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        q.tile(job, widget.peers),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (row['failure'] != null)
                Text(
                  row['failure'],
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (t != null)
                Text(
                  '${t.label}${speed > 0 ? " · ${sizeText(speed)}/s · 约 $eta 秒" : ""}',
                ),
              if (tree != null)
                Text(
                  '${tree["completed"]}/${tree["count"]} 个文件 · ${tree["current"]}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              if (t != null && t.resumed > 0)
                Text('已复用 ${sizeText(t.resumed)}'),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => setState(() {
                      if (!expanded.add(job.id)) expanded.remove(job.id);
                    }),
                    child: Text(open ? '收起明细' : '展开明细'),
                  ),
                  if (!active && q.jobs.length > 1 && q.jobs.first != job)
                    TextButton(
                      onPressed: () => q.prioritize(job),
                      child: const Text('优先发送'),
                    ),
                ],
              ),
              if (open) ...[
                for (final r in job.rows)
                  Text(
                    '${r["name"]} · ${sizeText(r["size"] ?? 0)}${r["failure"] == null ? "" : " · ${r["failure"]}"}',
                  ),
                if (row['tree'] == true)
                  FutureBuilder<List<String>>(
                    future: paths.putIfAbsent(
                      row['token'],
                      () => treePaths('${job.folder.path}/${row["token"]}'),
                    ),
                    builder: (context, s) {
                      if (s.hasError) return const Text('无法读取目录');
                      if (!s.hasData) return const LinearProgressIndicator();
                      final all = s.data!;
                      if (all.isEmpty) return const Text('空目录');
                      return SizedBox(
                        height: 180,
                        child: ListView.builder(
                          primary: false,
                          itemCount: all.length,
                          itemBuilder: (_, i) => Text(all[i]),
                        ),
                      );
                    },
                  ),
              ],
            ],
          ),
        ),
        const Divider(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    return ListenableBuilder(
      listenable: Listenable.merge([
        service?.sync,
        service?.tasks,
        widget.book,
      ]),
      builder: (_, child) => content(context),
    );
  }

  Widget content(BuildContext context) {
    final q = widget.queue;
    final jobs = [...?q?.jobs];
    final rows = <({String kind, String group, Widget Function() build})>[];
    void add(String group, Widget Function() build, [String kind = '传输']) =>
        rows.add((kind: kind, group: group, build: build));
    final x = widget.book?.execution;
    if (x != null) {
      for (final j in x.actions.values.toList().reversed) {
        final state = j['state'];
        add(
          switch (state) {
            'failed' || 'interrupted' || 'unknown' => '失败',
            'revoked' || 'expired' || 'cancelled' => '已取消',
            'opened' || 'saved' || 'delivered' => '已完成',
            'pending' => '等待中',
            _ => '进行中',
          },
          () => RemoteActionTile(x, j),
          '智能体',
        );
      }
    }
    final service = widget.service;
    if (service != null) {
      final engine = service.tasks;
      for (final job in service.directJobs) {
        add(
          job['state'],
          () => ListTile(
            leading: const Icon(Icons.swap_horiz),
            title: Text(job['route']),
            subtitle: Text(job['detail']),
          ),
        );
      }
      final sync = service.sync;
      for (final topic in widget.book?.topics ?? <Topic>[]) {
        for (final t in topic.taskCandidates) {
          final waiting = t.result?['waiting'] is List;
          if (waiting || t.active && t.result?['job'] == null) {
            add(
              waiting || t.status == 'approval' ? '等待中' : '进行中',
              () => ListTile(
                leading: const Icon(Icons.auto_awesome_outlined),
                title: Text(
                  DeviceNames.present(t.question, mentions: true),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(waiting ? '等待设备 · 返回对话继续' : t.label),
                onTap: () => widget.open?.call(topic),
              ),
              '智能体',
            );
          }
        }
      }
      for (final j in engine.jobs) {
        final state = switch (j['state']) {
          '已完成' || '已撤销' => '已完成',
          '已取消' => '已取消',
          '执行中' => '进行中',
          '需复核' => '失败',
          _ => '等待中',
        };
        add(state, () => TaskTile(engine, j, key: ValueKey(j['id'])), '智能体');
      }
      for (final p in sync.plans.values) {
        final state =
            p.conflicts.isNotEmpty ||
                p.status.contains('失败') ||
                sync.error != null
            ? '失败'
            : p.paused || !p.ready || p.status.contains('离线')
            ? '等待中'
            : p.busy
            ? '进行中'
            : '已完成';
        add(
          state,
          () => ListTile(
            leading: const Icon(Icons.sync),
            title: Text(p.name),
            subtitle: Text(
              p.paused
                  ? '已暂停'
                  : p.conflicts.isNotEmpty
                  ? '有 ${p.conflicts.length} 项冲突'
                  : p.status,
            ),
            trailing: IconButton(
              tooltip: p.paused ? '恢复同步' : '暂停同步',
              onPressed: () => sync.pause(p, !p.paused),
              icon: Icon(p.paused ? Icons.play_arrow : Icons.pause),
            ),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => Scaffold(
                  appBar: AppBar(title: const Text('文件夹同步')),
                  body: SyncCenter(sync, peerId: p.peer),
                ),
              ),
            ),
          ),
          '同步',
        );
      }
    }
    final ids = <String>{
      for (final j in jobs)
        if (j.rows.first['outbox'] != null) j.rows.first['outbox'],
    };
    for (final t in widget.transfers.where(
      (t) => t.active && (t.incoming || !ids.contains(t.token)),
    )) {
      add('进行中', () => widget.tile(t));
    }
    for (final j in jobs) {
      final state = j.state == 'failed'
          ? '失败'
          : q?.running.contains(j) == true
          ? '进行中'
          : '等待中';
      add(state, () => batch(q!, j));
    }
    // Keep only the most recent incoming failure per file. A successful retry supersedes it.
    final latest = <(String, String)>{};
    for (final t in widget.transfers.where((v) => v.incoming)) {
      if (latest.add((t.peer, t.name)) && t.status == 'failed') {
        add(
          '失败',
          () => ListTile(
            leading: const Icon(Icons.error_outline),
            title: Text(t.name),
            subtitle: Text('接收中断 · ${t.label}\n等待发送端重试'),
          ),
        );
      }
    }
    for (final i in widget.info.items.where((i) => i.file != null)) {
      final t = i.file!;
      add(
        '已完成',
        () => ListTile(
          leading: Icon(
            t.directory
                ? Icons.folder_outlined
                : t.incoming
                ? Icons.south_west
                : Icons.north_east,
          ),
          title: Text(i.body, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${t.incoming ? "来自" : "发往"} ${DeviceNames.text(t.peer)} · ${sizeText(t.size)}${t.resumed > 0 ? " · 已复用 ${sizeText(t.resumed)}" : ""}',
          ),
        ),
      );
    }
    const rank = ['进行中', '等待中', '失败', '已完成', '已取消'];
    final ordered = [for (final g in rank) ...rows.where((r) => r.group == g)];
    final active = ordered
        .where((r) => r.group != '已完成' && r.group != '已取消')
        .toList();
    final history = ordered
        .where((r) => r.group == '已完成' || r.group == '已取消')
        .toList();
    final shown = section == 2 ? history : active;
    final visible = shown
        .where(
          (r) =>
              (category == '全部' || category == r.kind) &&
              (filter == '全部' || r.group == filter),
        )
        .toList();
    final failed = jobs.where((j) => j.state == 'failed').toList();
    final paused = jobs
        .where((j) => j.state == 'paused' && q?.running.contains(j) != true)
        .toList();
    final queued = jobs.where((j) => j.state == 'queued').toList();
    Widget action(List<FileBatch> list, String name, String next) => TextButton(
      onPressed: () async {
        for (final j in list) {
          await q!.change(j, next);
        }
      },
      child: Text(name),
    );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 840),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
              child: SegmentedButton<int>(
                expandedInsets: EdgeInsets.zero,
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: 0,
                    label: Text(
                      active.isEmpty ? '进行中' : '进行中 ${active.length}',
                    ),
                  ),
                  if (service != null)
                    const ButtonSegment(value: 1, label: Text('自动化')),
                  const ButtonSegment(value: 2, label: Text('历史记录')),
                ],
                selected: {section == 1 && service == null ? 0 : section},
                onSelectionChanged: (v) => setState(() {
                  section = v.single;
                  category = '全部';
                  filter = '全部';
                }),
              ),
            ),
            if (q?.grant.restricted == true)
              const Padding(
                padding: EdgeInsets.all(8),
                child: Text('后台运行受限，请保持应用在前台以继续传输'),
              ),
            if (section == 1 && service != null)
              Expanded(
                child: AutomationPage(service.tasks, 0, '', embedded: true),
              )
            else ...[
              if (shown.map((e) => e.kind).toSet().length > 1 ||
                  category != '全部')
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final v in ['全部', '智能体', '传输', '同步'])
                        TextButton(
                          onPressed: () => setState(() => category = v),
                          child: Text(
                            '$v ${shown.where((r) => v == "全部" || r.kind == v).length}',
                            style: TextStyle(
                              color: category == v
                                  ? null
                                  : Theme.of(context).colorScheme.outline,
                              fontWeight: category == v
                                  ? FontWeight.bold
                                  : null,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              if (shown.map((e) => e.group).toSet().length > 1 ||
                  filter != '全部')
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      for (final g in [
                        '全部',
                        for (final group in rank)
                          if (shown.any((r) => r.group == group)) group,
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            showCheckmark: false,
                            label: Text(g),
                            selected: g == filter,
                            onSelected: (_) => setState(() => filter = g),
                          ),
                        ),
                    ],
                  ),
                ),
              if (section == 0 && category == '传输' && jobs.isNotEmpty)
                Text(
                  '并发发送 ${q!.running.length}/${ShareInbox.slots} · 接收 ${widget.transfers.where((t) => t.incoming && t.active).length} · 每台最多 2 项',
                ),
              if (section == 0 && category == '传输' && jobs.isNotEmpty)
                Wrap(
                  children: [
                    if (queued.isNotEmpty) action(queued, '全部暂停', 'paused'),
                    if (paused.isNotEmpty) action(paused, '全部继续', 'queued'),
                    if (failed.isNotEmpty) action(failed, '重试全部失败项', 'queued'),
                  ],
                ),
              Expanded(
                child: visible.isEmpty
                    ? Center(child: Text(section == 2 ? '暂无历史记录' : '暂无进行中的任务'))
                    : ListView.builder(
                        key: ValueKey((category, filter)),
                        padding: const EdgeInsets.all(12),
                        itemCount: visible.length,
                        itemBuilder: (_, n) => Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (filter == '全部' &&
                                (n == 0 ||
                                    visible[n].group != visible[n - 1].group))
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  16,
                                  12,
                                  6,
                                ),
                                child: Text(
                                  visible[n].group,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                              ),
                            visible[n].build(),
                          ],
                        ),
                      ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class RemoteActionTile extends StatelessWidget {
  const RemoteActionTile(this.execution, this.job, {super.key});
  final ExecutionLocation execution;
  final Json job;
  @override
  Widget build(BuildContext context) {
    final incoming = job['incoming'] == true;
    final peer = execution.name(job['peer']);
    final file = job['kind'] == 'file';
    final state = job['state'];
    final pending = state == 'pending';
    final connected = execution.mesh.online.containsKey(job['peer']);
    final role = incoming ? '$peer 请求打开' : '目标 · $peer';
    final value = job['value'] as String;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(role, style: Theme.of(context).textTheme.titleSmall),
            if (job['from'] != job['peer'] && job['from'] != execution.self)
              Text(
                '${incoming ? "对方标注的发起端" : "发起"} · ${execution.name(job["from"])}',
              ),
            const SizedBox(height: 6),
            if (job['kind'] == 'link') Text('域名 · ${Uri.parse(value).host}'),
            SelectableText(value),
            const SizedBox(height: 6),
            Text(
              !connected && pending
                  ? '等待设备重新连接'
                  : incoming && pending
                  ? '是否允许在本机打开？'
                  : RemoteActions.labels[state] ?? '处理中',
            ),
            if (!incoming && state == 'unknown' && job['submitted'] == true)
              TextButton(
                onPressed: connected
                    ? () => execution.refreshReceipt(job)
                    : null,
                child: const Text('核对回执'),
              ),
            if (pending && incoming)
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 6,
                children: [
                  TextButton(
                    onPressed: () => execution.decide(job, false),
                    child: Text(file ? '仅保存' : '拒绝'),
                  ),
                  FilledButton(
                    onPressed: connected
                        ? () => execution.decide(job, true)
                        : null,
                    child: const Text('允许一次'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
