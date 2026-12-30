part of 'task_pages.dart';

extension _FlowEditor on _AutomationPageState {
  Future<FileRule?> ruleForm([FileRule? previous]) async {
    var kind = previous?.kind ?? 'exclude', value = previous?.value ?? '';
    String? error;
    return showDialog<FileRule>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('编辑条件'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: kind,
                items: [
                  for (final e in FileRule.labels.entries)
                    DropdownMenuItem(value: e.key, child: Text(e.value)),
                ],
                onChanged: (s) => kind = s!,
              ),
              TextFormField(
                initialValue: value,
                maxLength: 60,
                onChanged: (s) => value = s,
                decoration: InputDecoration(labelText: '匹配值', errorText: error),
              ),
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
                  Navigator.pop(
                    ctx,
                    FileRule.read({'kind': kind, 'value': value.trim()}),
                  );
                } catch (_) {
                  set(() => error = '请检查条件值与字节范围');
                }
              },
              child: const Text('应用'),
            ),
          ],
        ),
      ),
    );
  }

  Future<Pipeline?> graph(FlowSpec f) async {
    final rules = f.pipeline.rules.toList();
    var any = f.pipeline.any;
    return showDialog<Pipeline>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          Widget tile(IconData icon, String label, {String? sub}) => Card(
            child: ListTile(
              leading: Icon(icon),
              title: Text(label),
              subtitle: sub == null ? null : Text(sub),
            ),
          );
          final wide = MediaQuery.sizeOf(ctx).width >= 840;
          final start = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              tile(Icons.schedule, f.when),
              tile(
                Icons.search,
                f.keyword.isEmpty ? '全部文件' : f.keyword,
                sub: '从已授权目录读取',
              ),
            ],
          );
          final filter = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                value: any,
                onChanged: (x) => set(() => any = x),
                title: Text(any ? '任一命中' : '全部满足'),
                subtitle: Text('未命中则跳过 · ${rules.length} / 20'),
              ),
              for (final (i, r) in rules.indexed)
                Card(
                  child: ListTile(
                    title: Text('${i + 1}. ${r.title}'),
                    onTap: () async {
                      final next = await ruleForm(r);
                      if (next != null && ctx.mounted) {
                        set(() => rules[i] = next);
                      }
                    },
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (i > 0)
                          IconButton(
                            tooltip: '上移',
                            onPressed: () => set(
                              () => rules.insert(i - 1, rules.removeAt(i)),
                            ),
                            icon: const Icon(Icons.arrow_upward),
                          ),
                        IconButton(
                          tooltip: '移除节点',
                          onPressed: () => set(() => rules.removeAt(i)),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ),
                ),
              TextButton.icon(
                onPressed: rules.length == 20
                    ? null
                    : () async {
                        final r = await ruleForm();
                        if (ctx.mounted && r != null) set(() => rules.add(r));
                      },
                icon: const Icon(Icons.add),
                label: const Text('添加条件节点'),
              ),
            ],
          );
          final end = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              tile(
                Icons.play_circle_outline,
                flowActions[f.action]!,
                sub: '匹配后执行 · 最多 ${f.pipeline.capacity} 项',
              ),
              tile(Icons.notifications_none, '生成报告并通知'),
            ],
          );
          return AlertDialog(
            title: const Text('工作流步骤'),
            scrollable: true,
            content: SizedBox(
              width: wide ? 920 : 400,
              child: wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: start),
                        const Icon(Icons.arrow_forward),
                        Expanded(flex: 2, child: filter),
                        const Icon(Icons.arrow_forward),
                        Expanded(child: end),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        start,
                        const Icon(Icons.south),
                        filter,
                        const Icon(Icons.south),
                        end,
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(
                  ctx,
                  Pipeline.read({
                    ...f.pipeline.wire,
                    'rules': [for (final r in rules) r.wire],
                    'any': any,
                  }),
                ),
                child: const Text('保存步骤'),
              ),
            ],
          );
        },
      ),
    );
  }
}
