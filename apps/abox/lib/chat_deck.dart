part of 'chat.dart';

extension _Deck on _ChatState {
  Widget quickGrid() {
    const choices = [
      ('发送文件', Icons.send_outlined, ''),
      ('获取剪贴板', Icons.content_paste, ''),
      ('查找文件', Icons.search, '搜索文件名包含 '),
      ('智能整理', Icons.drive_file_move_outline, '按类型整理文件名包含 '),
    ];
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: phoneLayout(context) ? 440 : 650),
      child: LayoutBuilder(
        builder: (ctx, b) {
          final four =
              b.maxWidth >= 580 && MediaQuery.textScalerOf(ctx).scale(14) < 16;
          final wide =
              b.maxWidth >= 308 && MediaQuery.textScalerOf(ctx).scale(14) < 19;
          return Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              for (final item in choices)
                SizedBox(
                  width: four
                      ? (b.maxWidth - 30) / 4
                      : wide
                      ? (b.maxWidth - 10) / 2
                      : b.maxWidth,
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      minimumSize: Size(0, four ? 50 : 56),
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.symmetric(horizontal: 15),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(15),
                      ),
                      backgroundColor: c.surfaceContainerLow,
                      foregroundColor: c.onSurface,
                    ),
                    icon: Icon(item.$2, size: 21, color: c.primary),
                    label: Text(item.$1),
                    onPressed: widget.blocked
                        ? null
                        : () {
                            if (item.$3.isNotEmpty &&
                                (topic.route?['peer'] != null ||
                                    topic.route != null &&
                                        topic.route?['tools'] != true ||
                                    !topic.autoTools)) {
                              widget.chooseDevice();
                              return;
                            }
                            widget.quick?.call(item.$1);
                            if (item.$3.isNotEmpty) insert(item.$3);
                          },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Future<void> addMenu() async {
    final action = await pickerPanel<String>(
      addKey,
      context,
      '添加与工具',
      Builder(
        builder: (ctx) {
          final c = Theme.of(ctx).colorScheme;
          final items = [
            if (widget.quick != null) ...[
              ('photo', '图片', Icons.photo_outlined),
              ('send', '文件', Icons.insert_drive_file_outlined),
              ('folder', '文件夹', Icons.folder_outlined),
            ],
            if (mobile)
              ('camera', '拍照', Icons.camera_alt_outlined)
            else
              ('ref', '引用信息', Icons.add_link),
            ('clipboard', '剪贴板', Icons.content_paste),
            if (widget.shortcuts != null)
              ('skills', '技能', Icons.auto_awesome_outlined)
            else
              ('mention', '引用设备', Icons.alternate_email),
          ];
          return LayoutBuilder(
            builder: (ctx, b) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  runSpacing: 20,
                  children: [
                    for (final item in items)
                      SizedBox(
                        width: b.maxWidth / 3,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () => Navigator.pop(ctx, item.$1),
                          child: Column(
                            children: [
                              Container(
                                width: 52,
                                height: 52,
                                decoration: BoxDecoration(
                                  color: c.surfaceContainerLow,
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: Icon(item.$3, color: c.primary),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                item.$2,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    if (widget.shortcuts != null)
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, 'mention'),
                        child: const Text('引用设备'),
                      ),
                    if (attachments.isNotEmpty)
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, 'clear'),
                        child: Text('移除附件 (${attachments.length})'),
                      ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, 'context'),
                      child: const Text('对话选项'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
    if (!mounted) return;
    await handleAdd(action);
  }

  Future<void> handleAdd(String? action) async {
    switch (action) {
      case 'photo':
        await pickAttachment('pickPhotos');
      case 'folder':
        await pickAttachment('pickFolder');
      case 'camera':
        await pickAttachment('camera');
      case 'clear':
        final old = attachments.toList();
        refreshAttachments(attachments.clear);
        await discard(old);
      case 'mention':
        await mention();
      case 'skills':
        final choice = await pickOne<String>(context, '选择技能', [
          const PickItem('find', '查找文件', Icons.search),
          const PickItem('sort', '按类型整理文件', Icons.drive_file_move_outline),
          const PickItem('clip', '获取剪贴板', Icons.content_paste),
          const PickItem(
            'library',
            '技能库',
            Icons.extension_outlined,
            detail: '本机与共享技能',
          ),
        ], anchor: addKey);
        if (!mounted || choice == null || widget.blocked) return;
        if (choice == 'library') {
          widget.shortcuts?.call(5);
        } else if (choice == 'clip') {
          widget.quick?.call('获取剪贴板');
        } else if (!topic.autoTools ||
            topic.route?['peer'] != null ||
            topic.route != null && topic.route?['tools'] != true) {
          widget.chooseDevice();
        } else {
          insert(choice == 'find' ? '搜索文件名包含 ' : '按类型整理文件名包含 ');
        }
      case 'context':
        await contextOptions();
      case 'ref':
        await references();
      case 'clipboard':
        await pickAttachment('pasteFiles');
      case 'paste':
        final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
        if (!mounted || text == null) return;
        if (text.length + draft.text.length > 4096 || sensitiveText(text)) {
          showAppNotice(context, '内容过长或可能包含敏感信息，请手动选择需要的文字');
          return;
        }
        insert(text);
      case 'send':
        await pickAttachment('pickFiles');
      case 'files':
        widget.chooseFiles?.call();
      case 'agents':
        widget.chooseAgent?.call();
      case 'model':
        widget.chooseModel();
    }
  }

  Future<void> references() async {
    final book = widget.book;
    if (book == null) return;
    final rows = widget.lastRows?.call() ?? [];
    final shared = book.info.items
        .where(
          (e) =>
              !e.removed &&
              !e.clip &&
              e.body.trim().isNotEmpty &&
              !sensitiveText(e.body),
        )
        .take(30);
    final result = await sheet<String>(context, '引用信息到输入框', [
      const ListTile(title: Text('发送时，引用文字会交给当前模型。文件仅引用名称。')),
      for (final (i, row) in rows.take(20).indexed)
        option(
          '第${i + 1}个文件',
          '${row['path']}',
          '上一份清单',
          Icons.description_outlined,
        ),
      for (final e in shared)
        option(
          e.file?.name ?? String.fromCharCodes(e.body.runes.take(1000)),
          String.fromCharCodes((e.file?.name ?? e.body).runes.take(60)),
          e.kind,
          Icons.link,
        ),
      if (rows.isEmpty && shared.isEmpty)
        const ListTile(title: Text('还没有可引用的共享信息')),
    ]);
    if (!mounted || result == null || widget.blocked) return;
    if (draft.text.endsWith('#')) {
      draft.text = draft.text.substring(0, draft.text.length - 1);
    }
    insert(result);
  }

  void queueDraft() {
    if (queued != null) {
      queue(null);
      return;
    }
    if (draft.text.trim().isEmpty || draft.text.length > 4096) return;
    queue(draft.text);
  }

  Future<void> groupTopic() async {
    final b = widget.book!;
    var text = b.replica.groups[topic.id] ?? '';
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('本机话题分组'),
        scrollable: true,
        content: TextFormField(
          initialValue: text,
          maxLength: 24,
          autofocus: true,
          onChanged: (s) => text = s,
          decoration: const InputDecoration(hintText: '工作、生活… 留空移出分组'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (v == null || !mounted) return;
    if (v.isEmpty) {
      b.replica.groups.remove(topic.id);
    } else {
      b.replica.groups[topic.id] = v;
    }
    await b.save();
  }

  Future<void> topics() async {
    final b = widget.book!;
    final items = b.topics.where((t) => !b.replica.archived(t)).toList();
    final groups = {for (final t in items) b.replica.groups[t.id] ?? '其他'};
    final chosen = await sheet<String>(context, '选择分组', [
      for (final g in groups)
        option(
          g,
          g,
          '${items.where((t) => (b.replica.groups[t.id] ?? '其他') == g).length} 个话题',
          Icons.folder_outlined,
        ),
    ]);
    if (chosen == null || !mounted) return;
    final list = items
        .where((t) => (b.replica.groups[t.id] ?? '其他') == chosen)
        .toList();
    final next = await showDialog<Topic>(
      context: context,
      builder: (ctx) => Dialog(
        child: SizedBox(
          width: 430,
          height: 420,
          child: ListView.builder(
            itemCount: list.length,
            itemBuilder: (_, i) => ListTile(
              title: Text(list[i].title, maxLines: 2),
              onTap: () => Navigator.pop(ctx, list[i]),
            ),
          ),
        ),
      ),
    );
    if (mounted && next != null && b.topics.contains(next)) b.open(next);
  }

  Future<void> inspect() async {
    await sheet<String>(context, '本轮上下文', contextRows());
  }

  List<Widget> contextRows() {
    final b = widget.book!, p = widget.model;
    final ctx = b.replica.withMemory(draft.text);
    final tasks = topic.messages.reversed
        .where((e) => e.result?['job'] != null)
        .take(4);
    return [
      ListTile(
        title: Text(p?.model ?? '尚未选择模型'),
        subtitle: Text(
          '${widget.device} · 窗口 ${Profile.windows[p?.window ?? 262144]} · 上轮 ${topic.messages.lastOrNull?.tokens ?? 0} tokens',
        ),
      ),
      for (final peer in widget.peers.where((p) => p.trusted))
        ListTile(title: Text(peer.cardName), subtitle: Text(peer.availability)),
      for (final t in tasks)
        ListTile(
          title: Text(t.question, maxLines: 2),
          subtitle: Text(t.answer, maxLines: 2),
        ),
      ListTile(
        title: const Text('补充上下文预算'),
        subtitle: Text(
          '最多 1,600 字符 · 已授权记忆 ${b.replica.modelMemory.length} 条 · ${b.replica.expandedContext.contains(topic.id) ? "早期召回已开启" : "早期召回已关闭"}',
        ),
      ),
      const Divider(),
      const Text('设备与任务仅在本机展示。以下是普通对话的补充内容预览。'),
      SelectableText(ctx ?? '没有补充上下文'),
    ];
  }
}
