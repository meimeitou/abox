part of 'task_pages.dart';

extension _Skills on _AutomationPageState {
  List get savedSkills => auto.settings['skills'] ?? const [];
  Future<void> saveSkill(FlowSpec? spec, {bool creating = false}) async {
    String value = '';
    String? issue;
    final importing = spec == null;
    final ok = await Navigator.push<bool>(
      context,
      settingsEditor(
        context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, redraw) {
            final current = spec;
            return SettingsForm(
              title: Text(
                importing
                    ? '导入技能'
                    : creating
                    ? '新建技能'
                    : '保存为技能',
              ),
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    maxLines: importing ? 5 : 1,
                    maxLength: importing ? 8192 : 60,
                    onChanged: (s) => value = s.trim(),
                    decoration: InputDecoration(
                      labelText: importing ? '粘贴技能 JSON' : '技能名称',
                      helperText: '仅保存步骤。使用时重新选择设备并授权。',
                      errorText: issue,
                    ),
                  ),
                  if (creating && current != null) ...[
                    const SizedBox(height: 18),
                    DropdownButtonFormField<String>(
                      initialValue: current.action,
                      decoration: const InputDecoration(labelText: '操作'),
                      isExpanded: true,
                      items: [
                        for (final e in flowActions.entries)
                          DropdownMenuItem(value: e.key, child: Text(e.value)),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          redraw(
                            () => spec = FlowSpec(
                              v,
                              current.keyword,
                              'manual',
                              540,
                              7,
                              current.pipeline,
                            ),
                          );
                        }
                      },
                    ),
                    TextFormField(
                      maxLength: 80,
                      initialValue: current.keyword,
                      decoration: const InputDecoration(
                        labelText: '文件名包含',
                        hintText: '留空匹配全部',
                      ),
                      onChanged: (s) => redraw(
                        () => spec = FlowSpec(
                          current.action,
                          s.trim(),
                          'manual',
                          540,
                          7,
                          current.pipeline,
                        ),
                      ),
                    ),
                    ...stages(current),
                    TextButton.icon(
                      onPressed: () async {
                        final next = await graph(current);
                        if (next != null && ctx.mounted) {
                          redraw(
                            () => spec = FlowSpec(
                              current.action,
                              current.keyword,
                              'manual',
                              540,
                              7,
                              next,
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.account_tree_outlined),
                      label: const Text('编辑步骤'),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    try {
                      AssistantSkill.read(
                        importing
                            ? jsonDecode(value)
                            : AssistantSkill(value, spec!, 1).wire,
                      );
                      Navigator.pop(ctx, true);
                    } catch (e) {
                      redraw(() => issue = e is String ? e : '无效的技能配置');
                    }
                  },
                  child: const Text('保存'),
                ),
              ],
            );
          },
        ),
      ),
    );
    if (!mounted || ok != true) return;
    try {
      final list = [...savedSkills];
      final name = spec == null
          ? AssistantSkill.read(jsonDecode(value)).name
          : value;
      final last = list.where((e) => e['name'] == name).firstOrNull;
      final skill = AssistantSkill.read({
        'name': name,
        'spec': spec?.wire ?? jsonDecode(value)['spec'],
        'version': (last?['version'] ?? 0) + 1,
      });
      if (list.length >= 100) throw '最多保留 100 个版本，请先删除旧版';
      auto.settings['skills'] = [skill.wire, ...list];
      await engine.save(auto.settings);
      if (mounted && widget.embedded && tab == 5) {
        SettingsScope.of(context)?.pick('skill:$name');
      }
      message('已保存 · $name');
    } catch (e) {
      message(e is String ? e : '无效的技能配置');
    }
  }

  List<Widget> skills() => [
    const ListTile(
      title: Text('技能中心'),
      subtitle: Text('使用模板创建新工作流。每个实例选择来源设备、授权范围和期限，原有权限不会复制。'),
    ),
    if (savedSkills.isNotEmpty) ...[
      const ListTile(
        title: Text('我的技能'),
        subtitle: Text('点播放按钮预览，或说「运行技能」加名称'),
      ),
      for (final entry in savedSkills)
        skillCard(AssistantSkill.read(entry), entry),
      const Divider(),
    ],
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final e in flowActions.entries)
          ActionChip(
            label: Text(e.value),
            onPressed: () => edit(
              '',
              old: {'spec': FlowSpec(e.key, '', 'manual', 540, 7).wire},
              duplicate: true,
            ),
          ),
        ActionChip(label: const Text('自然语言创建'), onPressed: compose),
        ActionChip(label: const Text('导入技能'), onPressed: () => saveSkill(null)),
      ],
    ),
    ...sharedCards(),
    const Divider(),
    if (savedSkills.isEmpty)
      const ListTile(
        title: Text('我的技能'),
        subtitle: Text('在工作流表单中点「保存为技能」，可以反复使用或导出。'),
      ),
  ];
  Widget skillCard(AssistantSkill skill, Entry entry) => Card(
    child: ExpansionTile(
      leading: IconButton(
        tooltip: '使用技能',
        onPressed: () => edit('', old: entry, duplicate: true),
        icon: const Icon(Icons.play_circle_outline),
      ),
      title: Text('${skill.name} · v${skill.version}'),
      subtitle: Text(skill.spec.label),
      children: [
        Text(skill.spec.pipeline.stages(skill.spec).join(' → ')),
        skillActions(skill, entry),
      ],
    ),
  );
  Widget skillActions(AssistantSkill skill, Entry entry) => Wrap(
    children: [
      TextButton(
        onPressed: () => publishSkill(skill),
        child: Text(hub.published(skill) ? '管理同步' : '同步到设备'),
      ),
      TextButton(
        onPressed: () => restoreSkill(skill),
        child: const Text('恢复为新版'),
      ),

      TextButton(
        onPressed: () => showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('导出步骤 · 含关键词'),
            scrollable: true,
            content: SelectableText(jsonEncode(skill.wire)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'),
              ),
            ],
          ),
        ),
        child: const Text('导出'),
      ),
      TextButton(
        onPressed: () async {
          if (await confirm('移除此版本？', '已创建的工作流不受影响。', '删除')) {
            hub.publications.remove(hub.skillId(skill));
            savedSkills.remove(entry);
            await engine.save(auto.settings);
          }
        },
        child: const Text('删除版本'),
      ),
    ],
  );
}

extension _SkillPublishing on _AutomationPageState {
  Future<void> publishSkill(AssistantSkill skill) async {
    final peers = replica.peers.keys
        .where(
          (id) =>
              engine.collaboration.allowed(id) &&
              replica.sharedAutomation.contains(id),
        )
        .toList();
    final key = hub.skillId(skill);
    final selected = Set<String>.from(hub.publications[key] ?? [])
        .intersection(peers.toSet());
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, redraw) => AlertDialog(
          title: Text('同步「${skill.name}」v${skill.version}'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('仅共享本版本名称、关键词和步骤。取消勾选后，对方下次同步将移除共享版，已另存的副本保留。'),
              if (peers.isEmpty) const Text('请在设备详情中开启技能与工作流同步'),
              for (final id in peers)
                CheckboxListTile(
                  title: Text(
                    engine.live(id)?.cardName ?? DeviceNames.text(id),
                  ),
                  subtitle: Text(engine.live(id)?.availability ?? "离线"),
                  value: selected.contains(id),
                  onChanged: (v) => redraw(() {
                    if (v == true) {
                      selected.add(id);
                    } else {
                      selected.remove(id);
                    }
                  }),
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
              child: const Text('确认同步'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final old = hub.publications[key];
    try {
      hub.publications[key] = selected
          .where(
            (id) =>
                engine.collaboration.allowed(id) &&
                replica.sharedAutomation.contains(id),
          )
          .toList();
      for (final p in selected) {
        SkillSync.sanitize(hub.publishedSkills(p));
      }
      await engine.save(auto.settings);
      message('已更新同步范围');
    } catch (_) {
      if (old == null) {
        hub.publications.remove(key);
      } else {
        hub.publications[key] = old;
      }
      message('无法保存。每台设备最多共享 40 个版本，共 48 KB');
    }
  }

  Future<void> restoreSkill(AssistantSkill skill) async {
    if (!await confirm('存为本机新版？', '保留同名版本，不继承授权和同步范围。', '保存')) return;
    final list = [...savedSkills];
    if (list.length >= 100) {
      message('请先移除旧版本');
      return;
    }
    final previous = list.where((s) => s['name'] == skill.name).firstOrNull;
    final copy = AssistantSkill(
      skill.name,
      skill.spec,
      (previous?['version'] ?? 0) + 1,
    );
    auto.settings['skills'] = [copy.wire, ...list];
    await engine.save(auto.settings);
    message('已保存 · v${copy.version}');
  }

  List<Widget> sharedCards() => [
    for (final id in hub.remoteSkills.keys)
      if (engine.collaboration.allowed(id) &&
          replica.sharedAutomation.contains(id))
        for (final item in hub.remoteSkills[id])
          remoteCard(id, AssistantSkill.read(item)),
  ];
  Widget remoteCard(String id, AssistantSkill skill) {
    final conflict = savedSkills.any(
      (s) =>
          s['name'] == skill.name &&
          jsonEncode(s['spec']) != jsonEncode(skill.spec.wire),
    );
    return Card(
      child: ExpansionTile(
        leading: const Icon(Icons.devices),
        title: Text('${skill.name} · v${skill.version}'),
        subtitle: Text(
          '${DeviceNames.text(id)} · ${conflict ? "同名不同内容 · 保留两版" : "共享模板"}',
        ),
        children: [
          Text(skill.spec.pipeline.stages(skill.spec).join(' → ')),
          Wrap(
            children: [
              TextButton(
                onPressed: () => restoreSkill(skill),
                child: const Text('另存本机'),
              ),
              TextButton(
                onPressed: () => edit('', old: skill.wire, duplicate: true),
                child: const Text('使用技能'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
