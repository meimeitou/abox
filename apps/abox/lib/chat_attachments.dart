part of 'chat.dart';

extension _Attachments on _ChatState {
  void message(String value) {
    if (mounted) {
      showAppNotice(context, value);
    }
  }

  Future<void> pickAttachment(
    String method, {
    bool keyboardPaste = false,
  }) async {
    if (picking || sending) return;
    picking = true;
    try {
      final root = await Lan.dataDirectory();
      final files = await Lan.pickBatch(method);
      if (files.isEmpty) {
        if (method == 'pasteFiles' && mounted) {
          if (!keyboardPaste) {
            await handleAdd('paste');
          } else {
            // Keep normal text paste semantics including replacing a selection.
            final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
            if (!mounted || !input.hasFocus || text == null || text.isEmpty) {
              return;
            }
            final value = draft.value;
            if (!value.composing.isCollapsed) return;
            final range = value.selection.isValid
                ? value.selection
                : TextSelection.collapsed(offset: value.text.length);
            draft.value = TextEditingValue(
              text: value.text.replaceRange(range.start, range.end, text),
              selection: TextSelection.collapsed(
                offset: range.start + text.length,
              ),
            );
            topic.draft = draft.text;
            if (queued != null) queue(null);
          }
        }
        return;
      }
      final List<Map<String, dynamic>> rows;
      try {
        rows = parseShare(jsonEncode(files));
      } on FormatException {
        // Native pickers have already copied these into the private outbox.
        await discard([
          for (final item in files)
            if (item['token'] is String &&
                RegExp(r'^[a-f0-9]{32}$').hasMatch(item['token']))
              {'file': stagedItem(item, '$root/lan/outbox/${item["token"]}')},
        ]);
        rethrow;
      }
      for (final r in rows) {
        r['file'] = stagedItem(r, '$root/lan/outbox/${r["token"]}');
      }
      if (!mounted || attachments.length + rows.length > 100) {
        await discard(rows);
        message('最多添加 100 项');
        return;
      }
      refreshAttachments(() => attachments.addAll(rows));
    } catch (e) {
      message(method == 'camera' ? '相机不可用，请选择已有图片' : '无法添加附件，请检查访问权限和可用空间');
    } finally {
      picking = false;
    }
  }

  Future<void> discard(Iterable<Map<String, dynamic>> rows) async {
    for (final row in rows) {
      try {
        final f = row['file'] as FileSystemEntity;
        if (await f.exists()) await f.delete(recursive: true);
      } on FileSystemException {
        message('部分临时副本未能清理');
      }
    }
  }

  Widget attachmentRow() => SizedBox(
    height: 52,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      primary: false,
      itemCount: attachments.length,
      separatorBuilder: (_, _) => const SizedBox(width: 6),
      itemBuilder: (ctx, j) {
        final row = attachments[j], name = row['name'] as String;
        final photo =
            RegExp(
              r'\.(jpe?g|png|gif|webp|heic)$',
              caseSensitive: false,
            ).hasMatch(name) &&
            row['file'] is File;
        return InputChip(
          key: ValueKey(row['token']),
          label: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(ctx).width.clamp(200, 500) * .5,
            ),
            child: Text(name, overflow: TextOverflow.ellipsis),
          ),
          avatar: photo
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Image.file(
                    row['file'],
                    width: 26,
                    height: 26,
                    fit: BoxFit.cover,
                    cacheWidth: 80,
                    errorBuilder: (_, _, _) => const Icon(Icons.image_outlined),
                  ),
                )
              : Icon(
                  row['tree'] == true
                      ? Icons.folder_outlined
                      : Icons.description_outlined,
                  size: 18,
                ),
          onPressed: () => pickerPanel<void>(
            null,
            context,
            name,
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (photo)
                  Image.file(
                    row['file'],
                    cacheWidth: 1080,
                    errorBuilder: (_, _, _) => const Text('暂不支持预览此图片'),
                  ),
                Text('${sizeText(row["size"])} · 仅在本机暂存'),
              ],
            ),
          ),
          deleteButtonTooltipMessage: '移除附件',
          onDeleted: sending
              ? null
              : () {
                  refreshAttachments(() => attachments.remove(row));
                  discard([row]);
                },
        );
      },
    ),
  );
  Future<void> sendOptions({bool direct = false}) async {
    if (sending || widget.blocked || picking) return;
    final text = draft.text.trim();
    if (attachments.isEmpty && text.isEmpty) return;
    final peers = widget.peers.where((p) => p.trusted).toList()
      ..sort(
        (a, b) =>
            (a.id == topic.target
                    ? 0
                    : a.connected
                    ? 1
                    : 2)
                .compareTo(
                  b.id == topic.target
                      ? 0
                      : b.connected
                      ? 1
                      : 2,
                ),
      );
    if (!direct) {
      final value = await sheet<String>(context, '发送方式', [
        if (text.isNotEmpty)
          option(
            'ask',
            '发给智能体',
            attachments.isEmpty ? '发送当前草稿' : '仅发送文字，附件保留在本机',
            Icons.auto_awesome_outlined,
          ),
        option(
          'device',
          '直接发给设备',
          attachments.isEmpty
              ? '发送文字，不经过模型'
              : '发送 ${attachments.length} 个附件，文字保留在输入框',
          Icons.devices_outlined,
        ),
      ]);
      if (!mounted || value == null || widget.blocked) return;
      if (value == 'ask') {
        submit(text);
        return;
      }
    }
    if (peers.isEmpty) {
      message('请先配对设备');
      return;
    }
    final q = widget.inbox;
    if (q == null) {
      message('请先开启设备连接');
      return;
    }
    final target = await pickOne<String>(
      context,
      attachments.isEmpty ? '发送文字到' : '发送 ${attachments.length} 个附件到',
      [
        for (final p in peers)
          PickItem(
            p.id,
            p.name,
            Icons.devices_outlined,
            online: p.connected,
            enabled: p.connected || attachments.isNotEmpty,
            detail: '${p.suffix} · ${p.connected ? p.cardStatus : "上线后发送"}',
          ),
      ],
      selected: topic.target,
      before: Padding(
        padding: const EdgeInsets.all(10),
        child: Text(
          [
            if (attachments.isEmpty)
              text
            else
              '${sizeText(attachments.fold<int>(0, (n, r) => n + (r['size'] as int)))} · 不上传模型',
            if (attachments.isNotEmpty && text.isNotEmpty) '草稿文字将保留，不随附件发送',
            if (q.internetEnabled) '可能消耗蜂窝流量',
          ].join('\n'),
        ),
      ),
    );
    if (!mounted || target == null || sending || q != widget.inbox) return;
    final p = widget.peers
        .where((p) => p.trusted && p.id == target)
        .firstOrNull;
    if (p == null) {
      message('设备已移除');
      return;
    }
    refreshAttachments(() => sending = true);
    try {
      if (attachments.isEmpty) {
        final svc = q.service();
        if (svc == null || !p.connected || text.isEmpty) throw '设备已断开';
        await svc.sendNote(p, text);
        if (mounted && draft.text.trim() == text) {
          draft.clear();
          topic.draft = '';
        }
        message('已发送到 ${p.name}');
        return;
      }
      final names = await checkNames(context, [
        for (final r in attachments) {...r}..remove('file'),
      ]);
      if (!mounted ||
          names == null ||
          !widget.peers.any((v) => v.trusted && v.id == target)) {
        return;
      }
      final staged = {for (final row in attachments) row['token']: row['file']};
      await q.stageBatch(
        p,
        [
          for (final row in names) {...row, 'file': staged[row['token']]},
        ],
        move: false,
        internet: q.internetEnabled,
        onStaged: () {
          final old = attachments.toList();
          attachments.clear();
          discard(old);
        },
      );
    } catch (_) {
      message('发送失败，请检查设备连接和存储空间');
    } finally {
      if (mounted) {
        refreshAttachments(() => sending = false);
      } else {
        discard(attachments);
      }
    }
  }
}
