import 'dart:async';

import 'package:material_ui/material_ui.dart';

typedef LinuxManagementData = Map<String, dynamic>;

class LinuxManagement extends StatefulWidget {
  const LinuxManagement({super.key, required this.request});
  final Future<LinuxManagementData> Function(LinuxManagementData) request;

  @override
  State<LinuxManagement> createState() => _LinuxManagementState();
}

class _LinuxManagementState extends State<LinuxManagement> {
  LinuxManagementData? data;
  String? note;
  bool busy = false, editing = false;
  late final Timer refresh;
  @override
  void initState() {
    super.initState();
    load();
    refresh = Timer.periodic(const Duration(seconds: 12), (_) {
      if (!editing &&
          !busy &&
          data?['authorized'] == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        load(quiet: true);
      }
    });
  }

  @override
  void dispose() {
    refresh.cancel();
    super.dispose();
  }

  Future<void> load({bool quiet = false, LinuxManagementData? change}) async {
    if (busy) return;
    busy = true;
    if (!quiet) setState(() => note = null);
    try {
      final answer = await widget
          .request(
            change == null
                ? {'op': 'status'}
                : {...change, 'revision': data?['revision']},
          )
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      if (answer['conflict'] == true) {
        note = '其他设备修改了设置，请刷新后再试';
        data = null;
      } else if (answer['restarting'] == true) {
        note = '传输空闲后重启，设备会自动重连';
        data = null;
      } else if (answer['error'] != null) {
        note = '设置未生效，请检查输入和连接';
      } else if (answer['authorized'] == false &&
          RegExp(r'^[a-f0-9]{64}$').hasMatch(answer['requester'].toString())) {
        data = answer;
      } else if (answer['authorized'] == true &&
          answer['revision'] is int &&
          answer['name'] is String &&
          answer['roots'] is List &&
          answer['devices'] is List &&
          answer['active'] is List &&
          answer['logs'] is List) {
        data = answer;
      } else {
        data = null;
        note = '此设备暂不支持远程管理';
      }
    } catch (_) {
      data = null;
      note = '无法确认设备状态，请刷新后检查';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> edit(String field) async {
    if (busy) return;
    final name = field == 'name';
    editing = true;
    var value = data![field] as String;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(name ? 'Linux 设备名称' : '中继地址'),
        content: TextFormField(
          key: const ValueKey('linux-input'),
          initialValue: value,
          autofocus: true,
          maxLength: name ? 64 : 255,
          decoration: InputDecoration(
            hintText: name ? 'HomeServer' : 'relay.example.com:18443',
            helperText: name ? null : '留空关闭中继，重启服务后生效',
          ),
          onChanged: (s) => value = s,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('linux-save'),
            onPressed: () => Navigator.pop(ctx, value.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    editing = false;
    if (!mounted || result == null || result == data?[field]) return;
    if (name && result.isEmpty) {
      setState(() => note = '设备名称不能为空');
      return;
    }
    await load(
      change: name
          ? {'op': 'rename', 'name': result}
          : {'op': 'relay', 'address': result},
    );
  }

  Future<void> restart() async {
    editing = true;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('应用中继设置？'),
        content: const Text('当前传输结束后，Linux 服务会短暂断开并重连。仅可通过直连操作。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('重启服务'),
          ),
        ],
      ),
    );
    editing = false;
    if (mounted && yes == true) await load(change: {'op': 'restart'});
  }

  Widget toggle(
    String id,
    String label,
    bool value,
    LinuxManagementData command, {
    String? subtitle,
  }) {
    return SwitchListTile.adaptive(
      key: ValueKey('linux-$id'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 6),
      title: Text(label),
      subtitle: subtitle == null ? null : Text(subtitle),
      value: value,
      onChanged: busy
          ? null
          : (enabled) => load(change: {...command, 'enabled': enabled}),
    );
  }

  Widget metrics(LinuxManagementData d) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            for (final item in const {
              'cpu': 'CPU',
              'memory': '内存',
              'disk': '磁盘',
            }.entries)
              Expanded(
                child: Column(
                  children: [
                    Text(
                      d[item.key] is num ? '${d[item.key]}%' : '—',
                      style: theme.textTheme.titleLarge,
                    ),
                    Text(item.value, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget device(LinuxManagementData p, List roots) {
    final id = p['id'] as String;
    final suffix = id.substring(0, 8).toUpperCase();
    return ExpansionTile(
      key: ValueKey('linux-device-$id'),
      tilePadding: const EdgeInsets.symmetric(horizontal: 6),
      title: Text(
        "${p['name'] ?? '设备'} · $suffix",
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(p['online'] == true ? '在线' : '离线'),
      children: [
        toggle('allow-$id', '接收此设备的文件', p['allow'] == true, {
          'op': 'allow',
          'peer': id,
        }),
        for (final root in roots.whereType<String>())
          toggle('root-$id-$root', root, (p['roots'] as List).contains(root), {
            'op': 'assign',
            'peer': id,
            'root': root,
          }, subtitle: '允许浏览和下载'),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    const inset = EdgeInsets.symmetric(horizontal: 6);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Linux 远程管理',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              key: const ValueKey('linux-refresh'),
              tooltip: '刷新',
              onPressed: busy ? null : () => load(),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        if (busy && d == null) const LinearProgressIndicator(),
        if (note != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(note!),
          ),
        if (d?['authorized'] == false) ...[
          const Text('首次管理需在 Linux 终端执行以下命令，然后点击刷新。'),
          const SizedBox(height: 12),
          SelectableText(
            'abox admin grant ${d!['requester']}',
            style: const TextStyle(fontFamily: 'monospace'),
          ),
        ],
        if (d != null && d['authorized'] == true) ...[
          metrics(d),
          ListTile(
            key: const ValueKey('linux-name'),
            contentPadding: inset,
            title: Text(d['name']),
            subtitle: Text("ABox ${d['version']} · UDP ${d['port']}"),
            trailing: const Icon(Icons.edit_outlined),
            onTap: busy ? null : () => edit('name'),
          ),
          toggle('receive', '自动接收文件', d['receive'] == true, {
            'op': 'receive',
          }, subtitle: '仅限允许的配对设备'),
          toggle('pause', '暂停发送队列', d['paused'] == true, {
            'op': 'pause',
          }, subtitle: '不影响正在进行的传输'),
          for (final task
              in (d['active'] as List).whereType<LinuxManagementData>())
            ListTile(
              contentPadding: inset,
              title: Text(task['incoming'] == true ? '正在接收' : '正在发送'),
              subtitle: Text(
                "${task['done']} / ${task['size']} B · ${task['speed']} B/s",
              ),
            ),
          const Divider(),
          ListTile(
            key: const ValueKey('linux-relay'),
            contentPadding: inset,
            title: const Text('中继地址'),
            subtitle: Text(
              d['relay'] == ''
                  ? '未启用'
                  : "${d['relay']} · ${d['relayReady'] == true ? '已连接' : '未连接'}",
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: busy ? null : () => edit('relay'),
          ),
          if (d['relay'] != d['relayActive'])
            OutlinedButton(
              onPressed: busy ? null : restart,
              child: const Text('重启服务并应用'),
            ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              '设备权限与共享目录',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          if ((d['roots'] as List).isEmpty)
            const Text('在 Linux 终端用 abox admin publish 发布可分配的目录。'),
          for (final p
              in (d['devices'] as List).whereType<LinuxManagementData>())
            if (p['id'] is String &&
                (p['id'] as String).length == 64 &&
                p['roots'] is List)
              device(p, d['roots']),
          ExpansionTile(
            tilePadding: inset,
            title: const Text('服务日志'),
            children: [
              for (final line in (d['logs'] as List).whereType<String>().take(
                40,
              ))
                ListTile(dense: true, contentPadding: inset, title: Text(line)),
            ],
          ),
        ],
      ],
    );
  }
}
