part of 'workspace.dart';

class _SettingsPage extends StatefulWidget {
  const _SettingsPage(this.host, this.start);
  final _WorkspaceState host;
  final int? start;
  @override
  State<_SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<_SettingsPage> {
  static const names = [
    '通用',
    '智能体',
    '模型服务',
    '技能库',
    '工具与审批',
    '通知',
    '存储空间',
    '工作流',
  ];
  static const icons = [
    Icons.tune,
    Icons.auto_awesome_outlined,
    Icons.cloud_outlined,
    Icons.extension_outlined,
    Icons.shield_outlined,
    Icons.notifications_none,
    Icons.storage_outlined,
    Icons.account_tree_outlined,
  ];
  late int? pane = widget.start;
  String? selection;
  _WorkspaceState get host => widget.host;
  void change(int? next) => setState(() {
    pane = next;
    selection = null;
  });
  void pick(String? value) => setState(() => selection = value);
  void back() {
    if (selection != null) {
      pick(null);
    } else if (pane != null && widget.start == null) {
      change(null);
    } else {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host.settingsUpdates,
    builder: (context, _) {
      final c = Theme.of(context).colorScheme;
      final w = host.widget;
      final book = host.book;
      final tasks = w.directories?.tasks;
      final wide = host.wide;
      final active = pane ?? (wide ? 1 : null);
      Widget item(int n) => Padding(
        padding: EdgeInsets.only(bottom: wide ? 4 : 1),
        child: Material(
          color: active == n
              ? c.primary.withValues(alpha: .12)
              : wide
              ? Colors.transparent
              : c.surface,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            minTileHeight: wide ? 46 : 55,
            leading: Icon(icons[n], size: 20, color: !wide ? c.primary : null),
            title: Text(
              names[n],
              style: TextStyle(
                fontSize: wide ? 15 : 16,
                fontWeight: active == n ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
            selected: active == n,
            trailing: wide ? null : const Icon(Icons.chevron_right, size: 18),
            onTap: () => change(n),
          ),
        ),
      );
      Widget caption(String s) => Padding(
        padding: const EdgeInsets.fromLTRB(15, 22, 10, 8),
        child: Text(s, style: Theme.of(context).textTheme.bodySmall),
      );
      final menu = Material(
        color: c.surfaceContainerLow,
        child: Column(
          children: [
            if (wide) ...[
              SizedBox(
                height: 76,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: OutlinedButton.icon(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.arrow_back, size: 18),
                      label: const Text('返回应用'),
                    ),
                  ),
                ),
              ),
              const Divider(height: 1),
            ],
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 17, 14, 24),
                children: [
                  item(0),
                  caption('助手'),
                  item(1),
                  item(2),
                  if (tasks != null) ...[caption('自动化'), item(3), item(7)],
                  caption('系统'),
                  ListTile(
                    leading: const Icon(Icons.verified_user_outlined, size: 20),
                    title: const Text('工具与审批'),
                    onTap: host.center,
                  ),
                  if (tasks != null) item(5),
                  item(6),
                ],
              ),
            ),
            if (wide) ...[
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(12),
                child: ListTile(
                  leading: const Icon(Icons.laptop_mac),
                  title: const Text('本机'),
                  subtitle: Text(
                    '已连接 ${w.peers.where((e) => e.connected && e.trusted).length} 台',
                  ),
                ),
              ),
            ],
          ],
        ),
      );
      Widget body(int n) => switch (n) {
        1 => AgentCenter(book, openProviders: () => change(2)),
        2 => ProviderManager(book),
        3 || 7 || 5 =>
          tasks == null
              ? const Center(child: Text('请先开启设备连接'))
              : AutomationPage(
                  tasks,
                  n == 3
                      ? 5
                      : n == 7
                      ? 0
                      : 4,
                  '',
                  embedded: true,
                ),
        6 => host.storagePage(),
        _ => SettingsDetail(
          children: [
            SwitchListTile(
              title: const Text('深色模式'),
              value: c.brightness == Brightness.dark,
              onChanged: w.onTheme,
            ),
            host.heading('连接设置'),
            ...w.connectionSettings,
            ListTile(
              title: const Text('活动记录'),
              leading: const Icon(Icons.history),
              onTap: () => Navigator.pop(context, 2),
            ),
            if (wide)
              const ListTile(
                title: Text('快捷键'),
                subtitle: Text(
                  '⌘ K   全局搜索\n⌘ N   新建对话\n⌘ 1 / 2 / 3   助手、设备、任务\n⌘ ,   设置',
                ),
              ),
            host.heading('诊断'),
            ListTile(
              title: const Text('Rust 内核'),
              subtitle: Text(w.coreStatus),
            ),
            const ListTile(
              title: Text('网络隧道'),
              subtitle: Text('尚未接入 · 未修改系统网络'),
            ),
          ],
        ),
      };
      return PopScope<Object>(
        canPop:
            wide ||
            active == null ||
            (widget.start != null && selection == null),
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) back();
        },
        child: Scaffold(
          body: SafeArea(
            child: Row(
              children: [
                if (wide) ...[
                  SizedBox(
                    width: MediaQuery.sizeOf(context).width < 1100 ? 190 : 220,
                    child: menu,
                  ),
                  const VerticalDivider(width: 1),
                ],
                Expanded(
                  child: Column(
                    children: [
                      SizedBox(
                        height: wide ? 76 : 56,
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: wide ? 30 : 8,
                          ),
                          child: Row(
                            children: [
                              if (!wide) BackButton(onPressed: back),
                              Expanded(
                                child: Text(
                                  active == null ? '设置' : names[active],
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: wide ? 22 : 18,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const Divider(height: 1),
                      Expanded(
                        child: active == null
                            ? menu
                            : SettingsScope(
                                key: ValueKey(active),
                                wide: wide,
                                selection: selection,
                                pick: pick,
                                child: body(active),
                              ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
