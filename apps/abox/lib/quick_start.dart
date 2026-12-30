part of 'workspace.dart';

extension _QuickStart on _WorkspaceState {
  Widget deviceStrip() {
    final peers = book.info
        .ranked(widget.peers.where((p) => p.trusted && p.connected))
        .toList();
    final preferred = peers.indexWhere((p) => p.id == book.replica.preferred);
    if (preferred > 0) {
      peers.insert(0, peers.removeAt(preferred));
    }
    return Column(
      children: [
        if (peers.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '最近使用的设备',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final p in peers.take(phoneLayout(context) ? 2 : 3))
              DropCard(
                peer: p,
                child: ActionChip(
                  key: ValueKey('assistant-device-${p.id}'),
                  avatar: Icon(
                    p.id == book.replica.preferred
                        ? Icons.star
                        : _deviceIcon(p),
                    color: colors.primary,
                    size: 17,
                  ),
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 142),
                    child: Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  backgroundColor: current.target == p.id
                      ? colors.primaryContainer
                      : colors.surface,
                  onPressed: current.busy
                      ? null
                      : () {
                          if (!canSelectTarget) {
                            chooseDevice();
                            return;
                          }
                          setTarget(current.target == p.id ? 'auto' : p.id);
                        },
                ),
              ),
            if (peers.isEmpty)
              TextButton.icon(
                onPressed: !widget.running ? widget.onEnable : () => go(4),
                icon: const Icon(Icons.add_link),
                label: Text(widget.running ? '配对设备' : '开启设备连接'),
              )
            else
              IconButton(
                tooltip: '更多设备',
                onPressed: chooseDevice,
                icon: const Icon(Icons.more_horiz),
              ),
          ],
        ),
        if (widget.peers.any(
          (p) => p.trusted && !p.connected && p.id == book.replica.preferred,
        ))
          Text(
            '常用设备暂时离线 · 发送文件将排队等待重连',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        if (widget.clips?.pending == true)
          const LinearProgressIndicator()
        else if (widget.clips?.status.isNotEmpty == true)
          Text(
            widget.clips!.status,
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
  }

  Future<void> quick(String action) async {
    final replica = book.replica;
    replica.actionUses.update(action, (v) => v + 1, ifAbsent: () => 1);
    book.save();
    if (action == '查找文件' || action == '智能整理') return;
    if (!widget.running) {
      go(4);
      return;
    }
    final clip = action == '获取剪贴板';
    final peers = book.info.ranked(
      widget.peers.where((p) => p.trusted && (p.connected || !clip)),
    );
    if (peers.isEmpty) {
      go(4);
      notice(clip ? '需要一台在线设备' : '请先配对设备');
      return;
    }
    final explicit = current.target.isNotEmpty
        ? current.target
        : replica.preferred;
    final fixed = widget.peers
        .where((p) => p.trusted && p.id == explicit)
        .firstOrNull;
    final String? id = fixed != null && (fixed.connected || !clip)
        ? fixed.id
        : fixed == null && peers.length == 1
        ? peers.single.id
        : phoneLayout(context)
        ? await pickOne<String>(context, clip ? '从哪台设备复制？' : '发送到哪台设备？', [
            for (final p in peers)
              PickItem(
                p.id,
                p.name,
                _deviceIcon(p),
                detail: '${p.suffix} · ${p.cardStatus}',
                online: p.connected,
              ),
          ])
        : await sheet<String>(context, clip ? '从哪台设备复制？' : '发送到哪台设备？', [
            for (final p in peers)
              option(p.id, p.cardName, p.cardStatus, _deviceIcon(p)),
          ]);
    if (!mounted || id == null) return;
    final p = widget.peers.where((p) => p.id == id && p.trusted).firstOrNull;
    if (p == null || clip && !p.connected) {
      notice('设备已断开，请重新选择');
      return;
    }
    if (clip) {
      if (widget.clips == null) return;
      await widget.clips!.fetch(id);
    } else if (widget.onPickMedia != null &&
        (action == '照片' || action == '文件夹')) {
      widget.onPickMedia!(p, action == '照片' ? 'pickPhotos' : 'pickFolder');
    } else {
      (action == '发送文件' ? widget.onPickFiles ?? widget.onSend : widget.onSend)(
        p,
      );
    }
  }
}
