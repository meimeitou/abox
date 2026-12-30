part of 'information_center.dart';

extension _ReplicaCards on _InformationCenterState {
  Widget archiveBar(Set<String> tags, List<SpaceGroup> groups) {
    final count = groups.where((g) => g.copies > 1).length;
    final bytes = groups.fold<int>(0, (n, g) => n + g.redundantBytes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              PopupMenuButton<String>(
                tooltip: '时间筛选',
                initialValue: period,
                onSelected: changePeriod,
                itemBuilder: (_) => [
                  for (final v in ['全部时间', '今天', '近 7 天', '近 30 天'])
                    PopupMenuItem(value: v, child: Text(v)),
                ],
                child: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Row(
                    children: [
                      const Icon(Icons.schedule, size: 17),
                      const SizedBox(width: 4),
                      Text(period),
                      const Icon(Icons.arrow_drop_down, size: 18),
                    ],
                  ),
                ),
              ),
              for (final t in ({
                ...tags,
                if (archive.isNotEmpty) archive,
              }.toList()..sort()))
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FilterChip(
                    label: Text(t),
                    selected: t == archive,
                    onSelected: (v) => changeArchive(v ? t : ''),
                  ),
                ),
            ],
          ),
        ),
        if (count > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '已合并 $count 组相同内容${bytes == 0 ? "" : " · 本机重复占用 ${sizeText(bytes)}"}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  IconButton replicaButton(SpaceGroup group) => IconButton(
    tooltip: '管理副本',
    onPressed: () => manageReplicas(group),
    icon: Badge(
      isLabelVisible: group.copies > 1,
      label: Text('${group.copies}'),
      child: const Icon(Icons.layers_outlined, size: 20),
    ),
  );

  SharedItem? savedCopy(LibraryCopy c) {
    final saved = info.receipts[c.receipt];
    if (c.content.isEmpty) return saved;
    if (saved != null && localIdentity(saved) == c.content) return saved;
    return info.receipts.values
        .where((i) => localIdentity(i) == c.content)
        .firstOrNull;
  }

  Widget groupCard(SpaceGroup group) {
    if (group.local.isNotEmpty) {
      final i = group.local.first;
      return card(
        i,
        receiptOnly: inboxItems.contains(i) && !info.items.contains(i),
        group: group,
      );
    }
    final activePeers = {
      for (final p in widget.peers)
        if (p.trusted && p.connected) p.id: p,
    };
    int priority(RemoteSource s) {
      final l = s.link, c = s.copy;

      if (widget.directories?.library.active(l.peer) == c.id) return -2;

      final p = activePeers[l.peer];
      return (l.canFetch && l.policy(c) != 'index' ? 0 : 16) +
          (p == null ? 8 : routeRank(p));
    }

    final s = group.remote.reduce((a, b) => priority(a) <= priority(b) ? a : b);
    return cachedCard(s.link, s.copy, savedCopy(s.copy), group);
  }

  Future<void> manageReplicas(SpaceGroup group) async {
    final file =
        group.local.firstOrNull?.file != null || group.remote.isNotEmpty;
    final sources = group.remote.where((s) => s.link.canFetch).toList();
    final local =
        group.local.firstOrNull ??
        (file ? savedCopy(group.remote.first.copy) : null);
    bool category = false;
    final result = await showDialog<Object>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, redraw) => AlertDialog(
          scrollable: true,
          title: const Text('管理副本'),
          content: SizedBox(
            width: 410,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  local?.body ?? group.remote.first.copy.body,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(ctx).textTheme.titleSmall,
                ),
                if (file)
                  Text(
                    sizeText(
                      local?.file?.size ?? group.remote.first.copy.row['size'],
                    ),
                  ),
                for (final i
                    in group.local.isEmpty && local != null
                        ? [local]
                        : group.local)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.offline_pin_outlined),
                    title: Text('本机 · ${i.file == null ? "已保存" : "离线可用"}'),
                    subtitle: Text(
                      i.body,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => Navigator.pop(ctx, i),
                  ),
                for (final s in group.remote)
                  Builder(
                    builder: (_) {
                      final l = s.link, c = s.copy;
                      final p = widget.peers
                          .where(
                            (p) => p.id == l.peer && p.connected && p.trusted,
                          )
                          .firstOrNull;
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          p == null
                              ? Icons.cloud_off_outlined
                              : Icons.cloud_done_outlined,
                        ),
                        title: Text(
                          l.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${p?.status ?? "离线 · 最近索引"}${l.canFetch ? " · ${replicaModes[l.policy(c)]}" : " · 仅索引"}\n${c.body}',
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      );
                    },
                  ),
                if (local?.file?.blockPull == true)
                  Text(local!.file!.blockSummary),
                if (group.redundantBytes > 0)
                  Text('本机重复占用 ${sizeText(group.redundantBytes)}，可在收件箱核对后删除。'),
                if (sources.isNotEmpty) ...[
                  const Divider(),
                  Text('本机保存策略', style: Theme.of(ctx).textTheme.titleSmall),
                  const Text('适用于上方已授权的文件来源。自动下载可能使用流量。切换策略会保留已下载文件。'),
                  if (sources.first.copy.category.isNotEmpty)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: category,
                      title: Text(
                        '应用到 ${sources.first.link.name} 的分类「${sources.first.copy.category}」及新增文件',
                      ),
                      onChanged: (v) => redraw(() => category = v == true),
                    ),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final mode in replicaModes.entries)
                        ChoiceChip(
                          label: Text(mode.value),
                          selected: sources.every(
                            (s) => s.link.policy(s.copy) == mode.key,
                          ),
                          onSelected: (_) => Navigator.pop(ctx, mode.key),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          actions: [
            if (local?.file != null && widget.onInbox != null)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'inbox'),
                child: const Text('收件箱'),
              ),
            if (local?.file != null)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'backup'),
                child: const Text('备份到设备'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || result == null) return;
    if (result is SharedItem) {
      await preview(result);
      return;
    }
    if (result == 'inbox') {
      widget.onInbox?.call();
      return;
    }
    if (result == 'backup' && local != null) {
      await forward(local);
      return;
    }
    if (result is! String || !replicaModes.containsKey(result)) return;
    final targets = category ? [sources.first] : sources;
    if (targets.any(
      (s) =>
          info.library.links[s.link.peer] != s.link ||
          s.link.entries[s.copy.id] != s.copy ||
          !s.link.canFetch,
    )) {
      notice('索引或授权已变化，请重新选择');
      return;
    }
    info.library.configureCopies(targets, result, category: category);
    notice('保存策略已更新 · ${replicaModes[result]}');
  }
}
