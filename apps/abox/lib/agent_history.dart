import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'conversations.dart';

class VersionHistory extends StatelessWidget {
  const VersionHistory(
    this.book,
    this.id, {
    super.key,
    this.conflictsOnly = false,
  });
  final bool conflictsOnly;
  final Conversations book;
  final String id;
  AgentSettings get settings => book.agents;
  String summary(Json? b) => b == null
      ? '已删除'
      : '${b["label"]} · ${book.find(b["model"])?.label ?? "模型不可用"}\n${b["system"]}';
  @override
  Widget build(BuildContext context) {
    void note(String text) => showAppNotice(context, text);
    final list = [
      if (conflictsOnly)
        settings.records[id]!.first
      else
        ...settings.records[id]!,
      ...?settings.conflicts[id],
    ];
    final rev = settings.version(id);
    final conflictCount = settings.conflicts[id]?.length ?? 0;

    Future<void> restore(int index) async {
      final chosen = list[index];
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(conflictsOnly ? '保留这个版本并同步？' : '使用此版本？'),
          scrollable: true,
          content: Text(summary(chosen['body'])),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(conflictsOnly ? '保留并同步' : '恢复'),
            ),
          ],
        ),
      );
      if (yes == true && context.mounted) {
        if (settings.version(id) != rev ||
            (settings.conflicts[id]?.length ?? 0) != conflictCount ||
            (index >= list.length - conflictCount &&
                !settings.conflicts[id]!.any(
                  (item) => item['rev'] == chosen['rev'],
                ))) {
          note('配置已变化，请重新选择');
          return;
        }
        try {
          settings.restoreVersion(id, chosen);
          await book.save();
        } catch (_) {
          note('版本与当前服务不兼容');
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Text(conflictCount > 0 ? '配置有冲突，请选择保留的版本' : '恢复会创建新版本'),
        ),
        for (final (i, r) in list.indexed)
          ListTile(
            key: ValueKey('revision-$i'),
            title: Text(
              '${i == 0
                  ? "当前"
                  : i >= list.length - conflictCount
                  ? "冲突"
                  : "历史"} · ${DateTime.fromMillisecondsSinceEpoch(r["time"]).toString().split(".").first}',
            ),
            subtitle: Text(
              summary(r['body']),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: i == 0 && conflictCount == 0 ? null : () => restore(i),
          ),
      ],
    );
  }
}

List<Widget> archivedAgents(Conversations book) {
  final settings = book.agents;
  final keys = settings.records.keys.where(
    (k) => k.startsWith('a:') && settings.body(k) == null,
  );
  return [
    if (keys.isNotEmpty)
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        leading: const Icon(Icons.history),
        title: const Text('已删除的智能体'),
        children: [
          for (final key in keys)
            ExpansionTile(
              key: ValueKey(key),
              title: Text(
                settings.records[key]!
                        .map((r) => r['body']?['label'])
                        .whereType<String>()
                        .firstOrNull ??
                    '已删除',
              ),
              subtitle: Text(
                settings.conflicts.containsKey(key)
                    ? '配置冲突'
                    : settings.body(key) == null
                    ? '已删除'
                    : '历史版本',
              ),
              children: [VersionHistory(book, key)],
            ),
        ],
      ),
  ];
}
