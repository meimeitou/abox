part of 'task_pages.dart';

Future<void> openAutomation(
  BuildContext context,
  FileTasks engine, {
  int tab = 0,
  String draft = '',
  Entry? template,
}) async {
  await Navigator.push(
    context,
    settingsEditor<void>(
      context,
      width: tab == 4 ? 640 : 800,
      builder: (_) => AutomationPage(engine, tab, draft, template: template),
    ),
  );
}

class AutomationPage extends StatefulWidget {
  const AutomationPage(
    this.engine,
    this.tab,
    this.draft, {
    super.key,
    this.template,
    this.embedded = false,
  });
  final bool embedded;
  final Entry? template;
  final FileTasks engine;
  final int tab;
  final String draft;
  @override
  State<AutomationPage> createState() => _AutomationPageState();
}

class _AutomationPageState extends State<AutomationPage> {
  static const names = ['自动化', '会话同步', '长期记忆', '协同', '消息', '技能', '编排'];
  FileTasks get engine => widget.engine;
  Automation get auto => engine.automation;
  ConversationReplica get replica => engine.book.replica;
  late int tab = widget.tab;
  int skillTab = 0;
  void chooseSkillTab(int value) => setState(() => skillTab = value);
  String? pending;
  bool showCompleted = false;
  void toggleCompleted() => setState(() => showCompleted = !showCompleted);
  @override
  void initState() {
    super.initState();
    if (widget.template != null || widget.draft.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          if (widget.template != null) {
            edit('', old: widget.template, duplicate: true);
          } else if (tab == 5) {
            final matches = List<Entry>.from(auto.settings['skills'] ?? [])
                .where((e) => e['name'] == widget.draft);
            if (matches.length == 1) {
              edit('', old: matches.single, duplicate: true);
            } else {
              message('请从列表选择技能');
            }
          } else if (tab == 2) {
            note(text: widget.draft);
          } else {
            edit(widget.draft);
          }
        }
      });
    }
  }

  void message(String s) {
    if (mounted) {
      showAppNotice(context, s);
    }
  }

  Future<void> perform(String name, Future<void> Function() action) async {
    if (pending != null) return;
    setState(() => pending = name);
    try {
      await action();
    } catch (e) {
      message(taskProblem(e));
    } finally {
      if (mounted) setState(() => pending = null);
    }
  }

  Future<bool> confirm(String title, String details, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          scrollable: true,
          content: Text(details),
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
  Future<void> note({String? id, String text = ''}) async {
    var use = replica.modelMemory.contains(id);
    final topic = engine.book.current.id;
    var scoped = replica.memoryTopics[id] == topic;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, redraw) => AlertDialog(
          title: const Text('保存长期记忆'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: text,
                maxLength: 300,
                maxLines: 3,
                decoration: const InputDecoration(hintText: '例如，优先用中文回答'),
                onChanged: (v) => text = v,
              ),
              const Text('会同步给已启用会话同步的设备。请勿记录口令、令牌或隐私信息。'),
              if (use)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('本机仅在当前话题使用'),
                  value: scoped,
                  onChanged: (v) => redraw(() => scoped = v),
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: use,
                onChanged: (v) => redraw(() => use = v == true),
                title: const Text('用于本机普通对话'),
                subtitle: const Text('允许向当前及以后选择的模型提供此记忆。其他设备需另行选择。'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存记忆'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) {
      try {
        replica.remember(
          text,
          id: id,
          provide: use,
          onlyTopic: use && scoped ? topic : null,
        );
      } catch (e) {
        message(taskProblem(e));
      }
    }
  }

  final command = TextEditingController();
  @override
  void dispose() {
    commandFocus.dispose();
    command.dispose();
    super.dispose();
  }

  void compose() {
    setState(() => tab = 0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) FocusScope.of(context).requestFocus(commandFocus);
    });
  }

  final commandFocus = FocusNode();
  Future<void> edit(String q, {Entry? old, bool duplicate = false}) async {
    final peers = engine.service.online;
    FlowSpec initial;
    try {
      initial = old == null ? FlowSpec.parse(q) : FlowSpec.read(old['spec']);
    } catch (e) {
      message(taskProblem(e));
      return;
    }
    final target = RegExp(r'(?:备份|保存|收集|下载|发送)(?:到|至)|发给').firstMatch(q);
    if (old == null && target != null) {
      final name = q.substring(target.end).split(RegExp('[，,。；]')).first.trim();
      final local =
          RegExp(r'^(?:本机|本地|当前设备|这里)$').hasMatch(name) ||
          Platform.isMacOS &&
              RegExp(
                r'^(?:mac(?:book)?|这台电脑)$',
                caseSensitive: false,
              ).hasMatch(name) ||
          Platform.isIOS &&
              RegExp(
                r'^(?:iphone|这台手机)$',
                caseSensitive: false,
              ).hasMatch(name) ||
          Platform.isAndroid &&
              RegExp(
                r'^(?:android|安卓|这台手机)$',
                caseSensitive: false,
              ).hasMatch(name);
      if (!local) {
        message('自动化只支持收集到本机，请在接收设备上创建');
        return;
      }
    }
    final choice = choosePeers(
      target == null ? q : q.substring(0, target.start),
      engine.service.lan.read().peers,
      preferred: replica.preferred,
    );
    final missing =
        old == null && choice.named && !choice.options.any((p) => p.connected);
    String? peer =
        old?['peer'] ??
        (choice.options.length == 1 ? choice.options.first.id : null);
    if (!peers.any((p) => p.id == peer)) peer = null;
    var action = initial.action,
        trigger = initial.trigger,
        keyword = initial.keyword,
        minute = initial.minute,
        days = initial.days;
    var pipeline = initial.pipeline;
    bool shared = !duplicate && old?['share'] == true;
    bool editing = old != null && !duplicate;
    String? issue;
    bool planning = false;
    final ok = await Navigator.push<String>(
      context,
      settingsEditor(
        context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, redraw) {
            final spec = FlowSpec(
              action,
              keyword,
              trigger,
              minute,
              days,
              pipeline,
            );
            Future<void> propose() async {
              redraw(() {
                planning = true;
                issue = null;
              });
              try {
                final result = await auto.planWithModel(q);
                if (ctx.mounted) {
                  redraw(() {
                    if (pipeline.scope != null) throw '引用清单不能由模型修改范围';
                    pipeline = result.pipeline;
                    keyword = result.keyword;
                    trigger = result.trigger;
                    minute = result.minute;
                    action = result.action;
                  });
                }
              } catch (e) {
                if (ctx.mounted) redraw(() => issue = taskProblem(e));
              } finally {
                if (ctx.mounted) redraw(() => planning = false);
              }
            }

            Widget select(
              String label,
              String? current,
              Map<String, String> options,
              ValueChanged<String> set,
            ) => phoneLayout(ctx) && label == '来源 · 对方的任务目录'
                ? PickField<String>(
                    label,
                    current ?? '',
                    options,
                    (v) => redraw(() => set(v)),
                  )
                : DropdownButtonFormField<String>(
                    key: ValueKey('$label-$current'),
                    initialValue: current,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: label),
                    items: [
                      for (final e in options.entries)
                        DropdownMenuItem(
                          value: e.key,
                          child: Text(e.value, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) redraw(() => set(v));
                    },
                  );
            return SettingsForm(
              title: const Text('确认自动化范围'),
              content: SizedBox(
                width: 440,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (q.isNotEmpty) ...[
                      Text(DeviceNames.present(q, mentions: true)),
                      if (editing && !planning)
                        TextButton.icon(
                          key: const ValueKey('ai-proposal'),
                          onPressed: propose,
                          icon: const Icon(Icons.auto_awesome),
                          label: const Text('将描述发给当前模型规划'),
                        ),
                      if (planning) const LinearProgressIndicator(),
                      if (issue != null)
                        Text(
                          issue!,
                          style: TextStyle(
                            color: Theme.of(ctx).colorScheme.error,
                          ),
                        ),
                    ],
                    if (peers.isEmpty) const Text("未连接来源设备，可先编辑并保存为技能。"),
                    if (missing)
                      Text(
                        '指定来源离线或未配对，请连接原设备或手动更改来源。',
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                        ),
                      ),
                    Text(
                      '${spec.when} · 授权 $days 天',
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                    Text(
                      pipeline.ai ? 'AI 建议 · 请逐项核对' : flowActions[action]!,
                      style: Theme.of(ctx).textTheme.titleSmall,
                    ),
                    if (pipeline.scope != null)
                      if (pipeline.allowNewPaths)
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('改为处理目录新增文件'),
                          subtitle: Text(
                            pipeline.newPaths
                                ? '排除原清单，按文件名规则匹配新增路径'
                                : '仅处理原清单中 ${pipeline.baseline.length} 份文件的更新',
                          ),
                          value: pipeline.newPaths,
                          onChanged: planning
                              ? null
                              : (v) => redraw(
                                  () => pipeline = Pipeline.read({
                                    ...pipeline.wire,
                                    'newPaths': v,
                                  }),
                                ),
                        )
                      else
                        const Text('范围限定为本次选中的文件'),
                    Text(pipeline.stages(spec).join(' → ')),
                    if (editing)
                      Wrap(
                        children: [
                          TextButton.icon(
                            onPressed: planning
                                ? null
                                : () async {
                                    final result = await graph(spec);
                                    if (result != null && ctx.mounted) {
                                      redraw(() => pipeline = result);
                                    }
                                  },
                            icon: const Icon(Icons.account_tree_outlined),
                            label: const Text('编辑步骤'),
                          ),
                          TextButton(
                            onPressed: planning || issue != null
                                ? null
                                : () => saveSkill(spec),
                            child: const Text('保存为技能'),
                          ),
                        ],
                      ),
                    select('来源设备', peer, {
                      for (final p in peers) p.id: p.cardName,
                    }, (v) => peer = v),
                    TextButton.icon(
                      onPressed: planning
                          ? null
                          : () => redraw(() => editing = !editing),
                      icon: Icon(editing ? Icons.expand_less : Icons.tune),
                      label: Text(editing ? '收起设置' : '修改步骤、条件与时间'),
                    ),
                    if (editing) ...[
                      if (action == 'sort')
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('扩展整理至 10000 项'),
                          value: pipeline.large,
                          onChanged: (v) => redraw(
                            () => pipeline = Pipeline.read({
                              ...pipeline.wire,
                              'large': v,
                              'limit': 1000,
                            }),
                          ),
                        ),
                      const SizedBox(height: 10),
                      select('操作', action, flowActions, (v) {
                        action = v;
                        if (v != 'sort') {
                          pipeline = Pipeline.read({
                            ...pipeline.wire,
                            'large': false,
                          });
                        }
                        if (!['collect', 'organize'].contains(v)) {
                          pipeline = Pipeline.read({
                            ...pipeline.wire,
                            'unique': false,
                          });
                        }
                      }),
                      TextFormField(
                        key: ValueKey('key-${pipeline.ai}'),
                        initialValue: keyword,
                        maxLength: 80,
                        onChanged: (v) => redraw(() => keyword = v.trim()),
                        decoration: const InputDecoration(
                          labelText: '文件名包含',
                          hintText: '留空匹配全部',
                        ),
                      ),
                      ExpansionTile(
                        title: const Text('筛选与运行条件'),
                        tilePadding: EdgeInsets.zero,
                        children: [
                          for (final field in [
                            ('ext', '扩展名，如 pdf'),
                            ('minBytes', '最小字节数'),
                            if (!pipeline.large) ('limit', '每批最多 1 至 1000 项'),
                          ])
                            TextFormField(
                              key: ValueKey('${field.$1}-${pipeline.ai}'),
                              initialValue: pipeline.wire[field.$1].toString(),
                              decoration: InputDecoration(labelText: field.$2),
                              onChanged: (v) {
                                final d = pipeline.wire;
                                d[field.$1] = field.$1 == 'ext'
                                    ? v.trim().toLowerCase()
                                    : int.tryParse(v) ?? -1;
                                try {
                                  final next = Pipeline.read(d);
                                  redraw(() {
                                    pipeline = next;
                                    issue = null;
                                  });
                                } catch (e) {
                                  redraw(() => issue = taskProblem(e));
                                }
                              },
                            ),
                          for (final b in [
                            ('wifi', '执行设备连接 Wi-Fi'),
                            ('powered', '执行设备接通电源'),
                            ('savePower', '避开低电量或节电模式'),
                            ('photos', '仅照片格式'),
                            ('direct', '仅直连时运行'),
                            ('review', '每批复核'),
                            if (['collect', 'organize'].contains(action))
                              ('unique', '跳过重复内容'),
                          ])
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(b.$2),
                              value: pipeline.wire[b.$1] == true,
                              onChanged: (v) => redraw(
                                () => pipeline = Pipeline.read({
                                  ...pipeline.wire,
                                  b.$1: v,
                                }),
                              ),
                            ),
                        ],
                      ),
                      select('触发条件', trigger, flowTriggers, (v) {
                        trigger = v;
                        pipeline = Pipeline.read({...pipeline.wire, 'day': 1});
                      }),
                      if (['weekly', 'monthly'].contains(trigger))
                        select(
                          trigger == 'weekly' ? '星期' : '日期',
                          pipeline.day.toString(),
                          {
                            for (
                              var day = 1;
                              day <= (trigger == 'weekly' ? 7 : 31);
                              day++
                            )
                              '$day': trigger == 'weekly'
                                  ? '星期${"一二三四五六日"[day - 1]}'
                                  : '每月 $day 日',
                          },
                          (v) => pipeline = Pipeline.read({
                            ...pipeline.wire,
                            'day': int.parse(v),
                          }),
                        ),
                      if (['daily', 'weekly', 'monthly'].contains(trigger))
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
                              redraw(() => minute = t.hour * 60 + t.minute);
                            }
                          },
                          child: Text(spec.when),
                        ),
                      select('独立授权期限', days.toString(), {
                        '1': '1 天',
                        '7': '7 天',
                        '30': '30 天',
                      }, (v) => days = int.parse(v)),
                    ],
                    const SizedBox(height: 12),
                    Text(switch (action) {
                      'sort' => '会移动来源原件至整理/扩展名。可从任务记录撤销。',
                      'collect' || 'organize' => '保留来源原件。备份会写入本机收件箱。',
                      'summary' => '读取匹配文档的摘录，不修改来源文件。',
                      _ => '仅读取匹配清单和文件摘要，不移动或下载原件。',
                    }),
                    Text(
                      spec.timed
                          ? '双方在线且应用可运行时执行。若今天已到计划时间，授权后会立即补跑。${trigger == 'monthly' && pipeline.day > 28 ? '当月没有该日期则跳过。' : ''}'
                          : '运行时，来源和执行设备都需在线且应用可运行。',
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: shared,
                      title: const Text('共享定义和执行记录'),
                      subtitle: const Text('允许会话同步设备查看关键词和计划并请求控制。'),
                      onChanged: (v) => redraw(() => shared = v),
                    ),
                    if (issue != null) Text(issue!),
                    TextButton(
                      onPressed: planning || peer == null || issue != null
                          ? null
                          : () async {
                              redraw(() => planning = true);
                              try {
                                final rows = await auto.previewScope(
                                  peer!,
                                  FlowSpec.read(spec.wire),
                                );
                                if (ctx.mounted) {
                                  await confirm(
                                    '只读试运行 · 最多 10 项',
                                    rows.isEmpty
                                        ? '没有匹配项'
                                        : rows.map((r) => r['path']).join('\n'),
                                    '知道了',
                                  );
                                }
                              } catch (e) {
                                if (ctx.mounted) message(taskProblem(e));
                              } finally {
                                if (ctx.mounted) redraw(() => planning = false);
                              }
                            },
                      child: const Text('只读试运行'),
                    ),
                    if (peer != null && hub.candidates(peer!).isNotEmpty)
                      TextButton(
                        key: const ValueKey('delegate'),
                        onPressed: planning || issue != null
                            ? null
                            : () => Navigator.pop(ctx, 'delegate'),
                        child: const Text('委托其他设备执行'),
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
                  onPressed: peer == null || planning || issue != null
                      ? null
                      : () => Navigator.pop(ctx, 'create'),
                  child: const Text('授权并启用'),
                ),
              ],
            );
          },
        ),
      ),
    );
    if (!mounted || ok == null || peer == null) return;
    if (ok == 'delegate') {
      await delegate(
        peer!,
        FlowSpec(action, keyword, trigger, minute, days, pipeline),
        prior: duplicate ? null : old,
      );
      return;
    }
    await perform('等待来源设备批准', () async {
      final spec = FlowSpec.read(
        FlowSpec(action, keyword, trigger, minute, days, pipeline).wire,
      );
      final created = await auto.create(
        peer!,
        spec,
        replacing: duplicate ? null : old,
        share: shared,
      );
      if (mounted && widget.embedded && tab == 0) {
        SettingsScope.of(context)?.pick(created['id']);
      }
      if (mounted && command.text.trim() == q) command.clear();
    });
  }

  Widget flow(Entry f) {
    final spec = FlowSpec.read(f['spec']);
    final valid = auto.valid(f);
    final history = auto.history(f).toList();
    final latest = history.firstOrNull;
    final running =
        auto.locks.contains(f['id']) ||
        latest != null && latest['state'] == '执行中';
    final state = !valid
        ? (f['revoked'] == true ? '已撤销' : '已过期')
        : !f['enabled'] || auto.paused
        ? '已停用'
        : engine.live(f['peer']) == null
        ? '等待设备上线'
        : running
        ? '执行中'
        : f['status'];
    final source =
        engine.live(f['peer'])?.cardName ?? DeviceNames.text(f['peer']);
    final controls = <Widget>[
      if (f['original'] != null) const Text('备用执行端 · 主设备离线 8 秒后由来源核实未完成的任务'),
      if (valid && f['origin'] != null)
        Text('由 ${DeviceNames.text(f["origin"])} 委托'),
      if (valid)
        Wrap(
          spacing: 8,
          children: [
            if (spec.portable && f['origin'] == null && !running)
              TextButton(
                onPressed: () => perform('正在配置故障接管', () async {
                  final peers = hub.candidates(f['peer']);
                  if (peers.isEmpty) throw '需要一台与来源连接的协作设备';
                  final worker = peers.first;
                  if (await confirm(
                    '推荐 ${worker.cardName} 为备用设备',
                    spec.backup
                        ? '主设备离线时，来源会撤销本端执行权，并把本次所选文件重新备份到备用设备。已收文件不会从本机删除。需要两端批准。'
                        : '主设备离线时，来源会将未完成的任务交给备用端，并撤销本端执行权。需要备用端和来源分别批准。',
                    '设置备用',
                  )) {
                    await hub.send(
                      worker.id,
                      f['peer'],
                      spec,
                      original: f['id'],
                    );
                  }
                }),
                child: const Text('故障接管'),
              ),
            if (f['origin'] == null)
              TextButton(
                onPressed: running
                    ? null
                    : () => delegate(f['peer'], spec, prior: f),
                child: const Text('移交执行'),
              ),
            TextButton(
              onPressed: () => perform('撤销授权', () => auto.retire(f)),
              child: const Text('撤销授权'),
            ),
          ],
        ),
      Wrap(
        children: [
          TextButton(
            onPressed: () => edit('', old: f, duplicate: true),
            child: const Text('复制为新工作流'),
          ),
          if (valid && auto.flows[f['previous']] != null)
            TextButton(
              onPressed: () => edit(
                '',
                old: {...f, 'spec': auto.flows[f['previous']]!['spec']},
              ),
              child: const Text('还原上版配置'),
            ),
        ],
      ),
    ];
    final content = <Widget>[
      SettingsHeading(
        spec.label,
        '执行设备 · 本机  /  $state',
        flowIcon(spec),
        actions: [
          if (!valid && !running)
            TextButton(
              onPressed: () => perform('移除工作流', () => auto.archive(f)),
              child: const Text('移除工作流'),
            ),
          if (valid && f['origin'] == null)
            OutlinedButton.icon(
              onPressed: running ? null : () => edit('', old: f),
              icon: const Icon(Icons.edit_outlined, size: 17),
              label: const Text('编辑'),
            ),
          if (valid && f['original'] == null)
            FilledButton.icon(
              onPressed: running || engine.busy || !auto.canRun(f['id'])
                  ? null
                  : () => perform('执行中', () => auto.run(f)),
              icon: const Icon(Icons.play_arrow_outlined, size: 18),
              label: const Text('运行一次'),
            ),
        ],
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        secondary: const Icon(Icons.schedule),
        title: Text(spec.trigger == 'manual' ? '启用工作流' : '自动运行'),
        subtitle: Text('${spec.when}${auto.paused ? " · 本机已暂停全部工作流" : ""}'),
        value: f['enabled'] == true && valid,
        onChanged: valid ? (_) => auto.toggle(f) : null,
      ),
      const Divider(),
      ...stages(spec, source: source, root: f['rootName']),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        leading: const Icon(Icons.shield_outlined),
        title: const Text('目录授权与管理'),
        subtitle: Text(
          '$source · ${f["rootName"]} · ${valid ? "${DateTime.fromMillisecondsSinceEpoch(f['expires']).toString().split(' ').first} 到期" : state}',
        ),
        children: controls,
      ),
      const SizedBox(height: 18),
      Text(
        '最近运行 · ${history.length}',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      if (latest == null) const ListTile(title: Text('暂无运行记录')),
      for (final j in history.take(12))
        TaskTile(engine, j, key: ValueKey(j['id'])),
    ];
    if (widget.embedded) return SettingsDetail(children: content);
    return Card(
      child: ExpansionTile(
        key: PageStorageKey(f['id']),
        leading: Icon(flowIcon(spec)),
        title: Text(spec.label),
        subtitle: Text('${spec.when} · $state · $source'),
        childrenPadding: const EdgeInsets.all(12),
        children: content,
      ),
    );
  }

  List<Widget> workflows({ValueChanged<String>? onTemplate}) {
    final creating = onTemplate != null;
    void submit() {
      final q = command.text.trim();
      if (q.isEmpty || pending != null) return;
      commandFocus.unfocus();
      if (onTemplate != null) {
        onTemplate(q);
      } else {
        edit(q);
      }
    }

    return [
      TextField(
        key: const ValueKey('workflow-command'),
        controller: command,
        focusNode: commandFocus,
        minLines: 1,
        maxLines: 3,
        maxLength: 500,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => submit(),
        decoration: InputDecoration(
          hintText: '例如，每周五备份电脑上的 PDF',
          counterText: '',
          filled: true,
          suffixIcon: TextButton(
            onPressed: pending == null ? submit : null,
            child: const Text('生成工作流'),
          ),
        ),
      ),
      if (!creating && auto.flows.isEmpty)
        Wrap(
          spacing: 6,
          children: [
            for (final sample in const {
              '照片备份': '每天晚上八点 Wi-Fi 下充电时备份照片，跳过重复内容',
              '文档查重': '每周五 18:00 查重 PDF',
              '按类型整理': '仅手动 按类型整理文件名包含 示例 的文件，每批复核',
            }.entries)
              ActionChip(
                label: Text(sample.key),
                onPressed: pending != null
                    ? null
                    : () {
                        command.text = sample.value;
                        command.selection = TextSelection.collapsed(
                          offset: command.text.length,
                        );
                        commandFocus.requestFocus();
                      },
              ),
          ],
        ),
      if (!creating) ...[
        ...flowControls(),
        for (final f in auto.flows.values.toList().reversed)
          if (f['archived'] != true) flow(f),
      ],
      const Divider(),
      const ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('从模板开始'),
        subtitle: Text('选择模板后可修改触发条件和操作'),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (final item in const [
            ('连接时备份', '设备上线时自动备份'),
            ('按类型整理', '每天 22:00 按类型整理全部文件'),
            ('新增文件备份', '目录变化时备份文件'),
            ('查重报告', '每小时检查重复文件'),
            ('每天摘要', '每天 09:00 生成文档摘要'),
            ('每周备份照片', '每周日 20:00 在 Wi-Fi 下备份照片，跳过重复内容'),
            ('每月查重', '每月1日 09:00 检查重复文件'),
            ('分类收件', '设备连接时备份并分类'),
            ('新增清单', '每天 08:00 列出新增文件'),
            ('手动备份', '手动备份文件'),
          ])
            ActionChip(
              label: Text(item.$1),
              onPressed: () =>
                  onTemplate == null ? edit(item.$2) : onTemplate(item.$2),
            ),
        ],
      ),
      if (!creating) ...flowGrants(),
    ];
  }

  List<Widget> flowControls() => [
    SwitchListTile(
      title: const Text('允许自动运行'),
      subtitle: const Text('暂停会停止本机工作流。目录变化每分钟检查一次。'),
      value: !auto.paused,
      onChanged: (_) => auto.toggleAll(),
    ),
    if (auto.inspections.length >= 2)
      TextButton.icon(
        icon: const Icon(Icons.playlist_play),
        label: Text('并发检查 · ${auto.inspections.length} 项'),
        onPressed: pending != null
            ? null
            : () => perform('正在并发检查', () async {
                final list = auto.inspections;
                if (!await confirm(
                  '并发执行清单与查重？',
                  list.map((f) => FlowSpec.read(f['spec']).label).join('\n'),
                  '开始检查',
                )) {
                  return;
                }
                final count = await auto.inspectMany(list);
                message('检查完成 · $count / ${list.length}');
              }),
      ),
  ];
  List<Widget> flowGrants() => [
    ExpansionTile(
      title: const Text('自动同步剪贴板'),
      tilePadding: EdgeInsets.zero,
      subtitle: const Text('双方允许后，在本次连接中同步新复制的普通文本'),
      children: [
        if (engine.service.online.isEmpty) const Text('请先连接已配对设备'),
        for (final p in engine.service.online)
          ListTile(
            title: Text(p.cardName),
            subtitle: Text(
              p.clipboard == 'block'
                  ? '已禁止访问'
                  : engine.book.tools.access(ToolSpec.clipboard, p.id).label,
            ),
            enabled:
                p.clipboard != 'block' &&
                engine.book.tools.access(ToolSpec.clipboard) != Access.deny,
            trailing: const Icon(Icons.chevron_right),
            onTap: () => ToolCenter(
              engine.book,
              () => engine.service.online,
            ).configure(context, ToolSpec.clipboard, p),
          ),
      ],
    ),
    const Divider(),
    const ListTile(title: Text('本机授出的独立权限')),
    if (auto.permits.isEmpty) const Text('暂无自动化授权'),
    for (final g in auto.permits.values.toList().reversed)
      ListTile(
        title: Text(FlowSpec.read(g['spec']).label),
        subtitle: Text(
          '${DeviceNames.text(g["peer"])} · ${g["rootName"] ?? "任务目录"} · ${DateTime.fromMillisecondsSinceEpoch(g["expires"]).toLocal().toString().split(".").first} 到期',
        ),
        trailing: auto.valid(g)
            ? TextButton(
                key: ValueKey('revoke-flow-${g["flow"]}'),
                onPressed: () => perform('撤销中', () => auto.revoke(g)),
                child: const Text('撤销'),
              )
            : const Text('已失效'),
      ),
  ];
  List<Widget> sync() => [
    SwitchListTile(
      title: const Text('允许自动同步'),
      value: !replica.paused,
      onChanged: (v) {
        replica.paused = !v;
        engine.book.save();
      },
    ),
    const Text(syncNotice),
    const SizedBox(height: 14),
    for (final id in {
      ...engine.service.online.map((p) => p.id),
      ...replica.peers.keys,
    })
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(engine.live(id)?.cardName ?? DeviceNames.text(id)),
        subtitle: Text(
          engine.live(id) == null
              ? "离线"
              : replica.paused
              ? "已暂停"
              : engine.collaboration.status[id] ?? "等待同步",
        ),
        trailing: replica.peers.containsKey(id)
            ? TextButton(
                onPressed: () => engine.collaboration.unlink(id),
                child: const Text('断开同步'),
              )
            : TextButton(
                key: ValueKey('link-${shortId(id)}'),
                onPressed: () =>
                    perform('等待对方确认', () => engine.collaboration.link(id)),
                child: const Text('开启同步'),
              ),
      ),
    for (final p in engine.service.online.where(
      (p) => engine.collaboration.allowed(p.id),
    )) ...[
      SwitchListTile(
        title: Text('与 ${p.cardName} 接续草稿'),
        subtitle: const Text('双方开启后共享当前会话未发送的普通短文本，断线即关闭'),
        value: hub.sharing.containsKey(p.id),
        onChanged: (v) => setState(() {
          if (v) {
            hub.sharing[p.id] = engine.book.current.id;
          } else {
            hub.sharing.remove(p.id);
            hub.drafts.remove(p.id);
          }
        }),
      ),
      if (hub.drafts[p.id] case final String draft)
        ListTile(
          title: Text(draft, maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: TextButton(
            onPressed: () {
              if (hub.drafts[p.id] != draft ||
                  !engine.collaboration.allowed(p.id) ||
                  engine.live(p.id) == null) {
                return;
              }
              hub.sharing.remove(p.id);
              hub.drafts.remove(p.id);
              engine.book.create();
              engine.book.current.localDraft = true;
              engine.book.current.draft = draft;
              engine.book.save();
              Navigator.pop(context);
            },
            child: const Text('接续到新对话'),
          ),
        ),
    ],
    const Divider(),
    const ListTile(
      title: Text('其他设备的任务'),
      subtitle: Text('任务留在原设备执行。控制请求需执行端批准。'),
    ),
    for (final group in engine.collaboration.remote.values)
      for (final row in group)
        RemoteTaskCard(
          engine,
          row,
          key: ValueKey('${row["owner"]}/${row["watch"]}'),
        ),
    const Divider(),
    for (final t in engine.book.topics.where(replica.archived))
      ListTile(
        title: Text(t.title),
        trailing: TextButton(
          onPressed: () => replica.touch(t, archive: false),
          child: const Text('取消归档'),
        ),
      ),
  ];
  List<Widget> notes() => [
    FilledButton.icon(
      onPressed: () => note(),
      icon: const Icon(Icons.add),
      label: const Text('新建长期记忆'),
    ),
    const Padding(
      padding: EdgeInsets.symmetric(vertical: 16),
      child: Text('按相关性从本机已授权记忆中选择最多 8 条用于普通短对话。收到其他设备的修改后需重新同意。记忆不授予任何操作权限。'),
    ),
    for (final e in replica.memory.entries.where(
      (e) => e.value['removed'] != true,
    ))
      ListTile(
        title: Text(e.value['value']),
        subtitle: Text(
          replica.modelMemory.contains(e.key)
              ? replica.memoryTopics.containsKey(e.key)
                    ? '仅指定话题使用'
                    : '已允许本机模型使用'
              : '仅保存',
        ),
        onTap: () => note(id: e.key, text: e.value['value']),
        trailing: IconButton(
          tooltip: '删除记忆',
          onPressed: () async {
            if (await confirm('删除长期记忆？', '删除操作将同步到关联设备。', '删除')) {
              replica.forget(e.key);
            }
          },
          icon: const Icon(Icons.delete_outline),
        ),
      ),
  ];
  @override
  Widget build(BuildContext context) => widget.embedded
      ? settingsContent()
      : Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            centerTitle: false,
            title: Text(
              tab == 4
                  ? '消息中心'
                  : [0, 1, 6].contains(tab)
                  ? '自动化与协作'
                  : names[tab],
            ),
            actions: [
              if (widget.tab != 4)
                PopupMenuButton<int>(
                  tooltip: '更多管理',
                  onSelected: (i) => setState(() => tab = i),
                  itemBuilder: (_) => [
                    for (final i in [5, 4, 3, 2])
                      PopupMenuItem(value: i, child: Text(names[i])),
                  ],
                ),
              const CloseButton(),
            ],
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 740),
                child: ListenableBuilder(
                  listenable: Listenable.merge([engine, engine.book]),
                  builder: (_, child) => Column(
                    children: [
                      if (widget.tab != 4)
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final e in [
                                0,
                                6,
                                1,
                              ].map((i) => (i, names[i])))
                                Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: ChoiceChip(
                                    label: Text(e.$2),
                                    selected: tab == e.$1,
                                    onSelected: (_) =>
                                        setState(() => tab = e.$1),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      if (pending != null) ...[
                        const LinearProgressIndicator(),
                        Text(pending!),
                      ],
                      Expanded(
                        child: ListView(
                          key: ValueKey(tab),
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                          children: switch (tab) {
                            0 => workflows(),
                            3 => distributed(),
                            4 => messages(),
                            5 => skills(),
                            6 => chains(),
                            1 => sync(),
                            _ => notes(),
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
}
