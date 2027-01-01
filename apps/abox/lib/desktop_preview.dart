part of 'workspace.dart';

/// Preview stays local to its topic. All operations go through the same
/// immutable selection checks and approval flow as the original result card.
extension _DesktopPreview on _WorkspaceState {
  bool validResult(ResultFile? f) {
    if (f == null || f.job['state'] != '已完成' || tab != 0) return false;
    final rows = f.job['rows'] as List;
    return f.index < rows.length &&
        identical(rows[f.index], f.row) &&
        widget.directories?.tasks.jobs.contains(f.job) == true &&
        current.messages.any((t) => t.result?['job'] == f.job['id']);
  }

  bool canSendResult(ResultFile f, Peer target) =>
      validResult(f) &&
      !widget.busy &&
      book.active == null &&
      current.autoTools &&
      (f.saved.containsKey(f.index) || !book.execution.remote(current)) &&
      target.id != f.row['peer'] &&
      widget.peers.any(
        (v) =>
            v.trusted &&
            v.connected &&
            v.id == target.id &&
            v.session == target.session,
      );

  void sendResult(ResultFile f, Peer target) {
    if (!canSendResult(f, target)) {
      notice('文件或设备状态已变更，请重新选择');
      return;
    }
    final saved = f.saved[f.index];
    if (saved != null) {
      forwardLocal([saved], destination: target);
      return;
    }
    submitAssistant(
      '把第${f.index + 1}个发送到 @${target.label}',
      reference: f.job['id'],
      recipientId: target.id,
    );
  }

  Future<void> inspectResult(ResultFile f) async {
    if (!validResult(f)) return;
    final side = splitPreview(MediaQuery.sizeOf(context));
    previewTopic = current;
    selectedFile = f;
    if (side) {
      hideRight = false;
      redraw();
      saveLayout();
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          child: SizedBox(
            width: 356,
            child: StatefulBuilder(
              builder: (_, refresh) => fileInspector(
                selectedFile!,
                refresh: refresh,
                close: () => Navigator.pop(ctx),
              ),
            ),
          ),
        ),
      ),
    );
    if (mounted) {
      selectedFile = null;
      redraw();
    }
  }

  Widget fileInspector(
    ResultFile f, {
    StateSetter? refresh,
    VoidCallback? close,
  }) {
    final source = widget.peers.where((p) => p.id == f.row['peer']).firstOrNull;
    final saved = f.saved[f.index];
    final path = f.row['path'] as String;
    final rows = f.job['rows'] as List;
    final enabled = book.active == null && current.autoTools && validResult(f);
    final local = widget.lan?.path;
    final canOpen = saved != null && local != null;
    void dismiss() {
      if (close != null) {
        close();
        return;
      }
      selectedFile = null;
      hideRight = true;
      redraw();
      saveLayout();
    }

    void request(bool preview) {
      if (!validResult(f)) return;
      close?.call();
      if (saved != null) {
        openRecent(saved);
        return;
      }
      final read = preview && !Lan.systemDocument(f.name);
      submitAssistant(
        '${read ? "预览" : "下载"}第${f.index + 1}个文件',
        reference: f.job['id'],
        openAfterDownload: preview && !read,
      );
    }

    Widget fallback() => Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.description_outlined, size: 54, color: colors.outline),
          const SizedBox(height: 12),
          TextButton(
            onPressed: enabled ? () => request(true) : null,
            child: Text(
              saved != null
                  ? '打开原件'
                  : Lan.systemDocument(f.name)
                  ? '下载后预览'
                  : '请求预览',
            ),
          ),
        ],
      ),
    );
    Widget content() {
      if (canOpen &&
          RegExp(
            r'\.(png|jpe?g|webp|gif)$',
            caseSensitive: false,
          ).hasMatch(f.name) &&
          RegExp(r'^[0-9a-f]{64}$').hasMatch(saved.id)) {
        return Image.file(
          File('$local/inbox/${saved.id}.${saved.suffix}'),
          cacheWidth: 840,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback(),
        );
      }
      if (f.previewImage case final MemoryImage provider) {
        return Image(
          image: provider,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback(),
        );
      }
      final excerpt = f.row['excerpt'];
      if (excerpt is String && excerpt.isNotEmpty) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(14),
          child: SelectableText(excerpt),
        );
      }
      return fallback();
    }

    void zoom() {
      if (f.picture == null && !canOpen && f.row['excerpt'] == null) {
        request(true);
        return;
      }
      showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          child: Stack(
            children: [
              Positioned.fill(
                child: InteractiveViewer(maxScale: 5, child: content()),
              ),
              const Positioned(top: 8, right: 8, child: CloseButton()),
            ],
          ),
        ),
      );
    }

    Widget prop(String key, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 76,
            child: Text(
              key,
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ],
      ),
    );
    final preview = ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: ColoredBox(
        color: colors.surfaceContainerLow,
        child: GestureDetector(
          onDoubleTap: zoom,
          child: SizedBox.expand(child: content()),
        ),
      ),
    );
    return Material(
      color: colors.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          children: [
            SizedBox(
              height: 60,
              child: Row(
                children: [
                  const Text(
                    '文件预览',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '放大预览',
                    icon: const Icon(Icons.open_in_full, size: 17),
                    onPressed: zoom,
                  ),
                  IconButton(
                    tooltip: '关闭预览',
                    icon: const Icon(Icons.close, size: 19),
                    onPressed: dismiss,
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (_, box) => ListView(
                  padding: EdgeInsets.zero,
                  children: [
                    SizedBox(
                      height: (box.maxHeight - 265).clamp(
                        163,
                        (box.maxWidth * 1.17).clamp(265, 510),
                      ),
                      child: enabled ? f.draggable(preview) : preview,
                    ),
                    if (rows.length > 1)
                      SizedBox(
                        height: 80,
                        child: Center(
                          child: ListView.builder(
                            scrollDirection: Axis.horizontal,
                            shrinkWrap: true,
                            itemCount: rows.length,
                            itemBuilder: (_, idx) => Center(
                              child: InkWell(
                                key: ValueKey('preview-thumb-$idx'),
                                onTap: () {
                                  if (!validResult(f)) return;
                                  selectedFile = f.at(idx);
                                  if (refresh == null) {
                                    redraw();
                                  } else {
                                    refresh(() {});
                                  }
                                },
                                child: Container(
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 3,
                                  ),
                                  padding: const EdgeInsets.all(2),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(7),
                                    border: Border.all(
                                      color: idx == f.index
                                          ? colors.primary
                                          : Colors.transparent,
                                      width: 2,
                                    ),
                                  ),
                                  child: f.at(idx).thumbnail(38, 48),
                                ),
                              ),
                            ),
                          ),
                        ),
                      )
                    else
                      const SizedBox(height: 18),
                    Text(
                      f.name,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 10),
                    prop(
                      '来源设备',
                      source?.cardName ?? DeviceNames.text(f.row['peer']),
                    ),
                    if (path.contains('/'))
                      prop('所在目录', path.substring(0, path.lastIndexOf('/'))),
                    prop('文件大小', sizeText(f.row['size'])),
                    if (f.picture != null && saved == null) prop('预览', '缩略图'),
                    const Divider(),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                    onPressed: enabled || canOpen ? () => request(false) : null,
                    icon: Icon(
                      saved != null
                          ? Icons.open_in_new
                          : Icons.download_outlined,
                      size: 17,
                    ),
                    label: Text(saved != null ? '打开原件' : '下载到本机'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Builder(
                    builder: (anchor) => FilledButton.icon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        padding: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(9),
                        ),
                      ),
                      onPressed: !enabled
                          ? null
                          : () async {
                              final targets = widget.peers
                                  .where((p) => canSendResult(f, p))
                                  .toList();
                              if (targets.isEmpty) {
                                notice('暂无可用的接收设备');
                                return;
                              }
                              final box =
                                  anchor.findRenderObject() as RenderBox;
                              final dest = await showMenu<Peer>(
                                context: anchor,
                                position: RelativeRect.fromRect(
                                  box.localToGlobal(Offset.zero) & box.size,
                                  Offset.zero & MediaQuery.sizeOf(anchor),
                                ),
                                items: [
                                  for (final p in targets)
                                    PopupMenuItem(
                                      value: p,
                                      child: DeviceLabel(p.cardName),
                                    ),
                                ],
                              );
                              if (!mounted || dest == null || !anchor.mounted) {
                                return;
                              }
                              close?.call();
                              sendResult(f, dest);
                            },
                      icon: const Icon(Icons.forward_outlined, size: 17),
                      label: const Text('发送到  ⌄'),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
