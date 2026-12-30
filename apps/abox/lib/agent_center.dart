import 'mobile_picker.dart';
import 'provider_preset.dart';
import 'settings_layout.dart';

import 'agent_history.dart';

import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'chat.dart';
import 'conversations.dart';

import 'lan.dart';

class AgentCenter extends StatefulWidget {
  const AgentCenter(
    this.book, {
    super.key,
    this.peer,
    this.services = false,
    this.openProviders,
  });
  final Peer? peer;
  final bool services;
  final VoidCallback? openProviders;
  final Conversations book;
  @override
  State<AgentCenter> createState() => _Center();
}

class _Center extends State<AgentCenter> {
  Conversations get book => widget.book;
  AgentSettings get settings => book.agents;
  AgentMesh get mesh => settings.mesh;
  int tab = 0;
  void note(String text) {
    if (mounted) {
      showAppNotice(context, text);
    }
  }

  Future<bool> confirm(String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(body)),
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
  void start(Json route) {
    book.useAgent(route);
    Navigator.pop(context, true);
  }

  Future<void> importAgent() async {
    String raw = '';
    final ok = await Navigator.push<bool>(
      context,
      settingsEditor(
        context,
        builder: (ctx) => SettingsForm(
          title: const Text('导入智能体'),
          content: TextField(
            maxLines: 6,
            onChanged: (v) => raw = v,
            decoration: const InputDecoration(hintText: '粘贴 ABox 智能体 JSON'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('预览配置'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || ok != true) return;
    try {
      await editor(null, false, AgentSettings.portable(raw));
    } catch (_) {
      note('配置格式无效');
    }
  }

  Future<void> editor([
    String? id,
    bool duplicate = false,
    Json? template,
  ]) async {
    if (book.profiles.isEmpty) {
      widget.openProviders?.call();
      return;
    }
    final b = id == null ? template : settings.body(id);
    final rev = id == null ? '' : settings.version(id);
    var name = (b?['label'] ?? '').toString() + (duplicate ? ' 副本' : '');
    String system = b?['system'] ?? '', description = b?['description'] ?? '';
    bool tools = b?['tools'] ?? false;
    bool preferred = id != null && !duplicate && settings.defaultAgent == id;
    bool memory = id != null && !settings.memoryOff.contains(id);
    var p = book.find(b?['model'] ?? book.defaultId) ?? book.profiles.first;
    final ok = await Navigator.push<bool>(
      context,
      settingsEditor(
        context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, redraw) => SettingsForm(
            title: Text(id == null || duplicate ? '新建智能体' : '编辑智能体'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  key: const ValueKey('agentName'),
                  initialValue: name,
                  decoration: const InputDecoration(labelText: '智能体名称'),
                  maxLength: 48,
                  onChanged: (v) => redraw(() => name = v),
                ),
                TextFormField(
                  initialValue: description,
                  decoration: const InputDecoration(labelText: '简介（可选）'),
                  maxLength: 140,
                  onChanged: (v) => description = v,
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: ProviderIcon(p.url),
                  title: Text(p.label),
                  subtitle: Text(p.service),
                  trailing: const Icon(Icons.expand_more),
                  onTap: () async {
                    final next = phoneLayout(ctx)
                        ? await pickModel(ctx, book.profiles, p.id)
                        : await sheet<String>(ctx, '选择默认模型', [
                            for (final item in book.profiles)
                              option(
                                item.id,
                                item.label,
                                item.service,
                                Icons.memory,
                              ),
                          ]);
                    if (next != null && ctx.mounted) {
                      redraw(() => p = book.find(next) ?? p);
                    }
                  },
                ),
                TextFormField(
                  initialValue: system,
                  decoration: const InputDecoration(
                    labelText: '系统提示词',
                    hintText: '例如，按主题整理资料，注明来源。',
                  ),
                  minLines: 3,
                  maxLines: 6,
                  maxLength: 2000,
                  onChanged: (v) => system = v,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('允许本机使用设备工具'),
                  subtitle: const Text('需单独授权设备。委托时可规划文件操作。'),
                  value: tools,
                  onChanged: (v) => redraw(() => tools = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('长期记忆'),
                  subtitle: const Text('仅使用本机已授权的记忆'),
                  value: memory,
                  onChanged: (v) => redraw(() => memory = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('设为默认智能体'),
                  subtitle: const Text('用于本机新对话'),
                  value: preferred,
                  onChanged: (v) => redraw(() => preferred = v),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: name.trim().isEmpty
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: const Text('保存智能体'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || ok != true) return;
    if (book.find(p.id) == null ||
        (id != null && settings.version(id) != rev)) {
      note('配置已变化，请重新打开');
      return;
    }
    final saved = settings.putAgent(
      name,
      system,
      p.id,
      id: duplicate ? null : id,
      tools: tools,
      description: description,
    );
    if (preferred) {
      settings.defaultAgent = saved;
    } else if (settings.defaultAgent == saved) {
      settings.defaultAgent = '';
    }
    if (memory) {
      settings.memoryOff.remove(saved);
    } else {
      settings.memoryOff.add(saved);
    }
    await book.save();
    if (mounted) SettingsScope.of(context)?.pick(saved);
  }

  Future<void> manage(String id) async {
    final b = settings.body(id)!;
    final action = await sheet<String>(context, b['label'], [
      if (settings.defaultAgent != id && book.find(b['model']) != null)
        option('default', '设为默认', '新对话使用此智能体', Icons.star_outline),
      option('edit', '编辑智能体', '', Icons.edit_outlined),
      option('export', '导出智能体', '只含配置和提示词，请先检查内容', Icons.ios_share),
      option('copy', '复制智能体', '', Icons.copy),

      option('delete', '删除智能体', '会同步到已启用的设备，可恢复', Icons.delete_outline),
    ]);
    if (!mounted) return;
    if (action == 'default' && settings.body(id) != null) {
      settings.defaultAgent = id;
      await book.save();
      return;
    }
    if (action == 'edit' || action == 'copy') {
      await editor(id, action == 'copy');
      return;
    }
    if (action == 'export') {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('导出智能体'),
          content: SingleChildScrollView(
            child: SelectableText(settings.exportAgent(id)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    }

    if (action == 'delete' &&
        await confirm('删除智能体？', b['label']) &&
        mounted &&
        settings.body(id) == b) {
      settings.edit(id, null);
      await book.save();
    }
  }

  Widget heading(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 20, 12, 6),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
  Future<void> runAgent(String id, Json b, Profile p) async {
    final remotes = {
      for (final e in mesh.discovered.entries)
        for (final o in e.value)
          if (o['id'] == id && mesh.online.containsKey(e.key)) e.key: o,
    };
    if (remotes.isNotEmpty) {
      final choice = phoneLayout(context)
          ? await pickOne<String>(context, '选择运行设备', [
              PickItem('local', '在本机运行', Icons.devices, detail: p.service),
              for (final peer in remotes.keys)
                PickItem(
                  peer,
                  mesh.online[peer]!.cardName,
                  Icons.smart_toy_outlined,
                  detail: '委托已授权的远端智能体',
                  online: true,
                ),
            ])
          : await sheet<String>(context, '选择运行设备', [
              option('local', '在本机运行', p.service, Icons.devices),
              for (final peer in remotes.keys)
                option(
                  peer,
                  mesh.online[peer]!.cardName,
                  '委托已授权的远端智能体',
                  Icons.smart_toy_outlined,
                ),
            ]);
      if (!mounted || choice == null) return;
      if (choice != 'local') {
        await invoke(choice, remotes[choice]!);
        return;
      }
    }
    if (mounted) start({...b, 'id': id, 'profile': p.id});
  }

  Future<void> fromTemplate() async {
    const templates = {
      '自动化助手': '先明确触发条件、执行设备、范围与期限。先建议只读试运行，未收到工具回执不得宣称已执行。',
      '通用助手': '请用中文准确简洁地回答，有不确定之处请说明。',
      '文件管理助手': '先核对设备和授权目录，检查同名文件。只报告工具实际返回的结果。',
      '信息整理助手': '按主题归纳用户提供的资料，标记来源与待确认事项。',
      '文档分析助手': '从提供的文档提取结论和依据，说明缺失的信息。',
    };
    final name = await sheet<String>(context, '从模板创建', [
      for (final e in templates.entries)
        option(e.key, e.key, e.value, Icons.smart_toy_outlined),
    ]);
    if (name != null && mounted) {
      await editor(null, false, {
        'label': name,
        'system': templates[name],
        'tools': name == '文件管理助手',
      });
    }
  }

  Widget agents() {
    final ids = settings.agents.toList();
    if (ids.remove(settings.defaultAgent)) ids.insert(0, settings.defaultAgent);
    return SettingsBrowser(
      title: '我的智能体',
      switchTitle: '选择智能体',
      search: '搜索智能体',
      empty: '新建智能体，或从模板开始',
      items: [
        for (final (j, id) in ids.indexed)
          SettingItem(
            id,
            settings.body(id)!['label'],
            book.find(settings.body(id)!['model'])?.label ?? '需要重新选择模型',
            Icons.smart_toy_outlined,
            color: j,
            tag: settings.conflicts.containsKey(id)
                ? '冲突'
                : settings.defaultAgent == id
                ? '默认'
                : '',
          ),
      ],
      create: TextButton.icon(
        onPressed: () => editor(),
        icon: const Icon(Icons.add, size: 17),
        label: const Text('新建智能体'),
      ),
      footer: [
        ListTile(
          leading: const Icon(Icons.auto_awesome_outlined),
          title: const Text('从模板创建'),
          onTap: fromTemplate,
        ),
        ListTile(
          leading: const Icon(Icons.file_download_outlined),
          title: const Text('导入智能体'),
          onTap: importAgent,
        ),
        ...archivedAgents(book),
      ],
      onSelect: (_) => setState(() => tab = 0),
      detail: (id) {
        final b = settings.body(id)!;
        final p = book.find(b['model']);
        final conflict = settings.conflicts.containsKey(id);
        void change(String key, dynamic value) {
          if (settings.body(id) != b || settings.conflicts.containsKey(id)) {
            return;
          }
          settings.edit(id, {...b, key: value});
          book.save();
        }

        return SettingsDetail(
          children: [
            SettingsHeading(
              b['label'],
              b['description'] ?? '',
              Icons.smart_toy_outlined,
              color: ids.indexOf(id),
              switchId: id,
              actions: [
                FilledButton.icon(
                  onPressed: p == null ? null : () => runAgent(id, b, p),
                  icon: const Icon(Icons.chat_bubble_outline, size: 17),
                  label: const Text('开始对话'),
                ),
                IconButton(
                  tooltip: '管理 ${b["label"]}',
                  onPressed: () => manage(id),
                  icon: const Icon(Icons.more_horiz),
                ),
              ],
            ),
            SettingsTabs(
              ['基本设置', conflict ? '版本历史 · 冲突' : '版本历史'],
              tab,
              (v) => setState(() => tab = v),
            ),
            if (tab == 1)
              VersionHistory(book, id)
            else ...[
              const SizedBox(height: 18),
              if (conflict)
                ListTile(
                  title: const Text('多端同时修改，请选择保留的版本'),
                  trailing: const Icon(Icons.history),
                  onTap: () => setState(() => tab = 1),
                ),
              if (phoneLayout(context))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: p == null ? null : ProviderIcon(p.url),
                  title: const Text('使用模型'),
                  subtitle: Text(
                    p == null ? '选择模型' : '${p.service} · ${p.label}',
                  ),
                  trailing: const Icon(Icons.expand_more),
                  onTap: conflict
                      ? null
                      : () async {
                          final next = await pickModel(
                            context,
                            book.profiles,
                            p?.id,
                          );
                          if (mounted &&
                              next != null &&
                              next != p?.id &&
                              book.find(next) != null) {
                            change('model', next);
                          }
                        },
                )
              else
                Row(
                  children: [
                    ProviderIcon(p?.url ?? '', size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('使用模型'),
                          Text(
                            p?.service ?? '需要重新选择模型',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: DropdownButton<String>(
                        value: p?.id,
                        hint: const Text('选择模型'),
                        isExpanded: true,
                        selectedItemBuilder: (_) => [
                          for (final m in book.profiles)
                            Align(
                              alignment: Alignment.centerRight,
                              child: Text(
                                m.label,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        items: [
                          for (final m in book.profiles)
                            DropdownMenuItem(
                              value: m.id,
                              child: Text(
                                '${m.service} · ${m.label}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: conflict
                            ? null
                            : (v) {
                                if (v != null &&
                                    v != p?.id &&
                                    book.find(v) != null) {
                                  change('model', v);
                                }
                              },
                      ),
                    ),
                  ],
                ),
              const Divider(height: 30),
              Row(
                children: [
                  Text('角色指令', style: Theme.of(context).textTheme.titleMedium),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: conflict ? null : () => editor(id),
                    icon: const Icon(Icons.edit_outlined, size: 17),
                    label: const Text('编辑'),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SelectableText(
                  (b['system'] ?? '').isEmpty ? '尚未设置角色指令' : b['system'],
                  style: const TextStyle(height: 1.75),
                ),
              ),
              const SizedBox(height: 24),
              Text('能力', style: Theme.of(context).textTheme.titleMedium),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.build_outlined),
                title: const Text('允许使用工具'),
                subtitle: const Text('访问文件或操作设备仍需相应权限。'),
                value: b['tools'] == true,
                onChanged: conflict ? null : (v) => change('tools', v),
              ),
              const Divider(height: 1),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.psychology_outlined),
                title: const Text('长期记忆'),
                subtitle: const Text('仅使用本机已授权的记忆。'),
                value: !settings.memoryOff.contains(id),
                onChanged: (v) {
                  if (v) {
                    settings.memoryOff.remove(id);
                  } else {
                    settings.memoryOff.add(id);
                  }
                  book.save();
                },
              ),
              if (id != settings.defaultAgent && p != null)
                TextButton(
                  onPressed: () {
                    settings.defaultAgent = id;
                    book.save();
                  },
                  child: const Text('设为默认智能体'),
                ),
            ],
          ],
        );
      },
    );
  }

  Future<void> invoke(String peer, Json offer) async {
    final String key = offer['id'];
    final remote = key.startsWith('a:');
    Json? local;
    if (!remote && settings.agents.isNotEmpty) {
      final choice = await sheet<String>(context, '本机提示词', [
        option('chat', '通用对话', '不使用智能体提示词', Icons.chat_bubble_outline),
        for (final id in settings.agents)
          option(
            id,
            settings.body(id)!['label'],
            '发送提示词给远端模型',
            Icons.smart_toy_outlined,
          ),
      ]);
      if (!mounted || choice == null) return;
      local = settings.body(choice);
    }
    if (!await confirm(
          remote ? '委托远端智能体？' : '借用远端模型？',
          '本话题的问题与上下文将发送到 ${mesh.online[peer]?.cardName} 和其模型服务 ${offer["endpoint"]}。可能消耗对方额度。\n${remote ? "使用对方的提示词和模型。" : "使用本机提示词。"}不授予设备工具权限。',
        ) ||
        !mounted) {
      return;
    }
    start({
      'peer': peer,
      'id': key,
      'label':
          '${local?["label"] ?? offer["label"]} · ${remote ? "远端智能体" : "远端模型"}',
      'rev': offer['rev'],
      'system': local?['system'] ?? '',
    });
  }

  Widget devicePanel(Peer p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.services)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('刷新可用服务'),
              onPressed: p.connected ? () => mesh.refresh(p.id) : null,
            ),
          ),
        ...device(p.id),
      ],
    );
  }

  List<Widget> configuration(Peer peer) {
    final id = peer.id;
    final state = mesh.status(id);
    final enabled = settings.peers.contains(id);
    final active = mesh.online[id];
    final message = switch (state) {
      ConfigSyncStatus.off => '同步智能体、模型和供应商密钥，对方可独立使用。',
      ConfigSyncStatus.offline => '设备离线，重连后自动同步',
      ConfigSyncStatus.waiting => '等待对方确认，也可在对方的设备详情中开启',
      ConfigSyncStatus.checking => '正在核对配置…',
      ConfigSyncStatus.pending => '等待对方接收本机更改',
      ConfigSyncStatus.conflict => '智能体有冲突，请选择保留的版本',
      ConfigSyncStatus.failed => mesh.error(id) ?? '同步失败，将自动重试',
      ConfigSyncStatus.remoteConflict => '对方有冲突，请在对方设备选择版本',
      ConfigSyncStatus.synced => '双方配置已同步',
    };
    final colors = Theme.of(context).colorScheme;
    return [
      SwitchListTile(
        key: const ValueKey('agent-sync'),
        contentPadding: EdgeInsets.zero,
        title: const Text('智能体与模型配置'),
        subtitle: Text(
          message,
          style: TextStyle(
            color:
                state == ConfigSyncStatus.failed ||
                    state == ConfigSyncStatus.conflict
                ? colors.error
                : state == ConfigSyncStatus.synced
                ? colors.primary
                : null,
          ),
        ),
        value: enabled,
        onChanged: !mesh.enabled || (!enabled && active == null)
            ? null
            : (v) {
                if (!v ||
                    (peer.trusted &&
                        peer.connected &&
                        peer.session.isNotEmpty &&
                        mesh.online[id]?.session == peer.session &&
                        mesh.enabled)) {
                  mesh.sync(id, v);
                }
              },
      ),
      if (enabled) ...[
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '本机 ${settings.agents.length} 个智能体 · ${book.profiles.length} 个模型',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            TextButton.icon(
              key: const ValueKey('sync-config-now'),
              onPressed: active == null || mesh.busy(id)
                  ? null
                  : () async {
                      await mesh.refresh(id, manual: true);
                      if (mounted &&
                          widget.peer?.id == id &&
                          mobileFeedback(context) &&
                          mesh.status(id) == ConfigSyncStatus.synced) {
                        note('同步成功');
                      }
                    },
              icon: const Icon(Icons.sync, size: 17),
              label: const Text('立即同步'),
            ),
          ],
        ),
        for (final key in settings.conflicts.keys.toList())
          ExpansionTile(
            key: ValueKey('resolve-$key'),
            tilePadding: EdgeInsets.zero,
            leading: Icon(Icons.warning_amber_rounded, color: colors.error),
            title: Text('处理冲突 · ${AgentSettings.label(settings.body(key))}'),
            children: [VersionHistory(book, key, conflictsOnly: true)],
          ),
        Text(
          '供应商密钥随配置同步，关闭后保留已收到的密钥。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    ];
  }

  List<Widget> device(String peer) {
    final p = mesh.online[peer];
    final active = p != null;
    final grants = mesh.grants[peer] ?? {};
    final offers = mesh.discovered[peer] ?? [];
    return [
      if (!widget.services) ...configuration(widget.peer!),
      if (widget.services) ...[
        heading('使用对方的服务'),
        if (offers.isEmpty)
          const ListTile(
            title: Text('暂无可用服务'),
            subtitle: Text('在对方设备允许调用后，点上方刷新。'),
          ),
        for (final o in offers)
          ListTile(
            key: ValueKey('invoke-${o["id"]}'),
            leading: Icon(
              o['id'].startsWith('a:')
                  ? Icons.smart_toy_outlined
                  : Icons.memory,
            ),
            title: Text(o['label']),
            subtitle: Text(
              '${o["id"].startsWith("a:") ? "委托智能体" : "借用模型"} · ${o["model"]}',
            ),
            trailing: const Icon(Icons.arrow_forward),
            onTap: () => invoke(peer, o),
          ),
        heading('本次连接允许对方调用'),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 14),
          child: Text('使用本机模型额度。断开、撤销或配置改变后失效。仅提供对话和操作规划。读取本机文件需另行授权。'),
        ),
        for (final k in [
          ...settings.agents,
          for (final m in book.profiles) 'm:${m.id}',
        ])
          if (mesh.profile(k) != null && settings.body(k) != null)
            SwitchListTile(
              key: ValueKey('allow-$k'),
              title: Text(settings.body(k)?['label'] ?? mesh.profile(k)!.label),
              subtitle: Text(
                '${k.startsWith("a:") ? "运行智能体" : "提供模型"} · ${mesh.profile(k)!.service}',
              ),
              value: grants.contains(k),
              onChanged: active ? (v) => mesh.grant(peer, k, v) : null,
            ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: book,
    builder: (_, _) =>
        widget.peer == null ? agents() : devicePanel(widget.peer!),
  );
}
