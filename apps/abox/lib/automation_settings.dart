part of 'task_pages.dart';

extension _AutomationSettings on _AutomationPageState {
  IconData flowIcon(FlowSpec spec) => switch (spec.action) {
    'sort' => Icons.folder_open_outlined,
    'duplicates' => Icons.copy_outlined,
    'summary' => Icons.article_outlined,
    'search' => Icons.manage_search_outlined,
    'organize' => Icons.snippet_folder_outlined,
    _ => Icons.archive_outlined,
  };

  List<Widget> stages(FlowSpec spec, {String? source, String? root}) {
    final pipe = spec.pipeline;
    final steps = [
      (Icons.devices_outlined, source ?? '选择设备', root ?? '授权目录'),
      (
        Icons.filter_alt_outlined,
        '筛选文件',
        [
          if (spec.keyword.isNotEmpty) spec.keyword,
          if (pipe.photos) '照片',
          if (pipe.ext.isNotEmpty) '.${pipe.ext}',
          if (pipe.rules.isNotEmpty) '${pipe.rules.length} 条规则',
          if (pipe.minBytes > 0) '大小限制',
        ].join(' · '),
      ),
      (
        flowIcon(spec),
        flowActions[spec.action]!,
        spec.action == 'sort'
            ? '在来源设备整理'
            : spec.backup
            ? '本机收件箱'
            : '生成报告',
      ),
    ];
    return [
      const SizedBox(height: 16),
      Text('执行步骤', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 14),
      LayoutBuilder(
        builder: (context, b) {
          final wide = b.maxWidth >= 540;
          Widget item(int j) {
            final (icon, name, value) = steps[j];
            final text = value.isEmpty ? '全部文件' : value;
            final badge = SettingIcon(icon, color: [1, 0, 2][j], size: 35);
            final title = Text(
              name,
              style: const TextStyle(fontWeight: FontWeight.w600),
            );
            final hint = Text(
              text,
              style: Theme.of(context).textTheme.bodySmall,
            );
            return Container(
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
              ),
              child: wide
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        badge,
                        const SizedBox(height: 10),
                        title,
                        hint,
                      ],
                    )
                  : Row(
                      children: [
                        badge,
                        const SizedBox(width: 12),
                        Expanded(child: title),
                        Flexible(child: hint),
                      ],
                    ),
            );
          }

          if (!wide) {
            return Column(
              children: [
                for (int j = 0; j < 3; j++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: item(j),
                  ),
              ],
            );
          }
          return Row(
            children: [
              for (int j = 0; j < 3; j++) ...[
                if (j != 0)
                  const Padding(
                    padding: EdgeInsets.all(6),
                    child: Icon(Icons.arrow_forward, size: 17),
                  ),
                Expanded(child: item(j)),
              ],
            ],
          );
        },
      ),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('完整执行计划'),
        children: [
          for (final (i, step) in pipe.stages(spec).indexed)
            ListTile(dense: true, leading: Text('${i + 1}'), title: Text(step)),
        ],
      ),
    ];
  }

  Widget skillLibrary() {
    final byName = <String, List<Entry>>{};
    for (final e in savedSkills) {
      (byName[e['name']] ??= []).add(e);
    }
    final catalog = <String, AssistantSkill>{
      for (final e in byName.entries)
        'skill:${e.key}': AssistantSkill.read(e.value.first),
      for (final e in flowActions.entries)
        'template:${e.key}': AssistantSkill(
          e.value,
          FlowSpec(e.key, '', 'manual', 540, 7),
          1,
        ),
    };
    final remote = sharedCards();
    return SettingsBrowser(
      title: '可用技能',
      search: '搜索技能',
      empty: '从模板创建技能',
      create: TextButton.icon(
        onPressed: () => saveSkill(
          const FlowSpec('sort', '', 'manual', 540, 7),
          creating: true,
        ),
        icon: const Icon(Icons.add, size: 17),
        label: const Text('新建技能'),
      ),
      items: [
        for (final (j, e) in catalog.entries.indexed)
          SettingItem(
            e.key,
            e.value.name,
            e.key.startsWith('template:')
                ? '内置模板'
                : '${flowActions[e.value.spec.action]} · v${e.value.version}',
            flowIcon(e.value.spec),
            color: j,
          ),
      ],
      footer: [
        ListTile(
          leading: const Icon(Icons.file_download_outlined),
          title: const Text('导入技能'),
          onTap: () => saveSkill(null),
        ),
        if (remote.isNotEmpty)
          ExpansionTile(title: const Text('其他设备共享'), children: remote),
      ],
      onSelect: (_) => chooseSkillTab(0),
      detail: (id) {
        final skill = catalog[id]!;
        final spec = skill.spec;
        final builtin = id.startsWith('template:');
        final versions = builtin ? <Entry>[] : byName[skill.name]!;
        void use() => edit('', old: skill.wire, duplicate: true);
        return SettingsDetail(
          children: [
            SettingsHeading(
              skill.name,
              builtin ? '内置模板 · 使用时选择设备与授权范围' : '我的技能 · v${skill.version}',
              flowIcon(spec),
              color: catalog.keys.toList().indexOf(id),
              actions: [
                FilledButton.icon(
                  onPressed: use,
                  icon: const Icon(Icons.play_arrow_outlined, size: 18),
                  label: const Text('使用技能'),
                ),
              ],
            ),
            if (!builtin)
              SettingsTabs(const ['技能详情', '版本历史'], skillTab, chooseSkillTab),
            if (!builtin && skillTab == 1) ...[
              for (final entry in versions)
                skillCard(AssistantSkill.read(entry), entry),
            ] else ...[
              ...stages(spec),
              const SizedBox(height: 18),
              Text('使用方式', style: Theme.of(context).textTheme.titleMedium),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.account_tree_outlined),
                title: const Text('创建工作流'),
                subtitle: const Text('指定来源设备、触发条件和授权期限。'),
                trailing: const Icon(Icons.chevron_right),
                onTap: use,
              ),
              const Divider(height: 1),
              if (builtin)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.add_box_outlined),
                  title: const Text('保存到我的技能'),
                  subtitle: const Text('只保存步骤，不复制设备权限。'),
                  onTap: () => saveSkill(spec),
                )
              else ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.chat_bubble_outline),
                  title: const Text('在对话中使用'),
                  subtitle: SelectableText('运行技能 ${skill.name}'),
                ),
                skillActions(skill, versions.first),
              ],
            ],
          ],
        );
      },
    );
  }

  Widget flowLibrary() {
    final flows = auto.flows.values
        .where((f) => f['archived'] != true)
        .toList()
        .reversed
        .toList();

    return SettingsBrowser(
      title: '我的工作流',
      search: '搜索工作流或设备',
      empty: '暂无工作流，点击新建工作流选择模板。',
      create: TextButton.icon(
        onPressed: () async {
          final q = await Navigator.push<String>(
            context,
            settingsEditor(
              context,
              builder: (ctx) => SettingsForm(
                title: const Text('新建工作流'),
                content: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: workflows(onTemplate: (q) => Navigator.pop(ctx, q)),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消'),
                  ),
                ],
              ),
            ),
          );
          if (mounted && q != null) await edit(q);
        },
        icon: const Icon(Icons.add, size: 17),
        label: const Text('新建工作流'),
      ),
      items: [for (final f in flows) flowItem(f)],
      footer: [
        ...flowControls(),
        ExpansionTile(title: const Text('管理自动化授权'), children: flowGrants()),
        ListTile(
          leading: const Icon(Icons.account_tree_outlined),
          title: const Text('多步骤编排'),
          onTap: () => Navigator.push<void>(
            context,
            settingsEditor(
              context,
              width: 800,
              builder: (_) => AutomationPage(engine, 6, ''),
            ),
          ),
        ),
      ],
      detail: (id) => flow(auto.flows[id]!),
    );
  }

  SettingItem flowItem(Entry f) {
    final spec = FlowSpec.read(f['spec']);
    final peer =
        engine.live(f['peer'])?.cardName ?? DeviceNames.text(f['peer']);
    final status = !auto.valid(f)
        ? f['revoked'] == true
              ? '已撤销'
              : '已过期'
        : !f['enabled'] || auto.paused
        ? '已暂停'
        : spec.when;
    return SettingItem(
      f['id'],
      spec.label,
      '$status · $peer',
      flowIcon(spec),
      search: f['rootName'] ?? '',
    );
  }

  Widget settingsContent() => ListenableBuilder(
    listenable: Listenable.merge([engine, engine.book]),
    builder: (context, _) => Column(
      children: [
        if (pending != null) ...[
          const LinearProgressIndicator(),
          Text(pending!),
        ],
        Expanded(
          child: switch (tab) {
            5 => skillLibrary(),
            0 => flowLibrary(),
            _ => SettingsDetail(children: messages()),
          },
        ),
      ],
    ),
  );
}
