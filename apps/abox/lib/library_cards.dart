part of 'information_center.dart';

extension _LibraryCards on _InformationCenterState {
  Widget libraryHeader() {
    return Wrap(
      spacing: 6,
      children: [
        for (final value in ['已收藏', '已移出'])
          ChoiceChip(
            label: Text(value),
            selected: libraryPane == value,
            onSelected: (_) => switchLibrary(value),
          ),
      ],
    );
  }

  Widget cachedCard(
    LibraryLink link,
    LibraryCopy copy,
    SharedItem? saved,
    SpaceGroup group,
  ) {
    final online = widget.peers.any(
      (p) => p.trusted && p.connected && p.id == link.peer,
    );
    final active = widget.directories?.library.active(link.peer) == copy.id;
    void queue(String job) {
      info.library.requestCopies(link, copy, job);
      widget.directories?.library.refresh(link.peer);
    }

    final policy = link.policy(copy);
    final progress = active
        ? widget.transfers
              .where(
                (t) =>
                    t.incoming &&
                    (t.blockPull && copy.content.isNotEmpty ||
                        t.peer == link.peer && t.name == copy.body) &&
                    t.active &&
                    t.size == copy.row['size'] &&
                    (copy.content.isEmpty || t.digest == copy.digest),
              )
              .firstOrNull
        : null;
    final percent = progress == null || progress.size == 0
        ? ''
        : ' · ${(progress.done * 100 / progress.size).floor()}%';
    final workers = group.remote
        .where(
          (s) => widget.directories?.library.active(s.link.peer) == s.copy.id,
        )
        .length;
    final status = saved != null
        ? '已在收件箱'
        : !link.canFetch || policy == 'index'
        ? '仅索引'
        : active
        ? '正在获取 · ${workers > 1 ? "$workers 路并行" : link.name}$percent${progress != null && progress.resumed > 0 ? " · 复用 ${sizeText(progress.resumed)}" : ""}'
        : copy.job == 'failed'
        ? '获取失败'
        : copy.waiting && policy == 'wifi' && link.status == '等待 Wi-Fi'
        ? '等待 Wi-Fi'
        : copy.waiting
        ? (online ? '等待获取' : '上线后自动获取')
        : sizeText(copy.row['size']);
    return ItemCard(
      kind: copy.kind,
      body: copy.body,
      origin: group.copies > 1
          ? '共 ${group.copies} 份 · ${online ? "同步索引" : "离线索引"}'
          : '${link.name} · ${online ? "同步索引" : "离线索引"}',
      details: status,
      category: copy.category,
      onTap: saved == null
          ? () {
              if (policy == 'manual' &&
                  !copy.waiting &&
                  link.canFetch &&
                  online) {
                queue('queued');
              } else {
                manageReplicas(group);
              }
            }
          : () => preview(saved),
      actions: [
        replicaButton(group),
        if (saved != null)
          IconButton(
            tooltip: '打开文件',
            onPressed: () => preview(saved),
            icon: const Icon(Icons.open_in_new),
          ),
        if (saved != null)
          IconButton(
            tooltip: '转发',
            onPressed: () => forward(saved),
            icon: const Icon(Icons.forward_outlined),
          ),
        if (saved == null && link.canFetch && policy != 'index') ...[
          if (copy.waiting)
            TextButton(
              onPressed: () => queue('skip'),
              child: const Text('取消获取'),
            ),
          if (!copy.waiting || copy.job == 'failed')
            TextButton(
              onPressed: () => queue('queued'),
              child: Text(
                copy.job == 'failed'
                    ? '重试获取'
                    : online
                    ? '获取文件'
                    : '上线后获取',
              ),
            ),
        ],
      ],
    );
  }
}
