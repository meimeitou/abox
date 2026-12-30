import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'assist_router.dart';
import 'chat.dart';
import 'lan.dart';

class ResultCard extends StatefulWidget {
  const ResultCard({
    required this.job,
    this.undo,
    this.saved = const {},
    this.openSaved,
    this.previewDocument,
    this.locate,
    this.forwardSaved,
    this.undoReplace,
    this.automate,
    this.analyze,
    this.sendSelection,
    required this.submit,
    required this.peers,
    required this.busy,
    super.key,
  });
  final FileMatch job;
  final Map<int, Transfer> saved;
  final ValueChanged<Transfer>? openSaved;
  final ValueChanged<String>? previewDocument;
  final ValueChanged<List<Transfer>>? forwardSaved;
  final VoidCallback? locate, undoReplace;
  final VoidCallback? undo, analyze, automate;
  final void Function(String, String)? sendSelection;
  final ValueChanged<String> submit;
  final List<Peer> peers;
  final bool busy;
  @override
  State<ResultCard> createState() => _ResultCardState();
}

class _ResultCardState extends State<ResultCard> {
  final selected = <int>{};
  int visible = 4;
  late bool picking = widget.job['select'] == true;
  late String? recipient = widget.job['suggestedTarget'];
  List<FileMatch> get rows => List<FileMatch>.from(widget.job['rows']);
  String ref(Iterable<int> indexes) =>
      indexes.map((i) => '第${i + 1}个').join('和');
  Future<void> send(List<int> indices, {bool change = false}) async {
    if (widget.forwardSaved != null &&
        indices.every(widget.saved.containsKey)) {
      widget.forwardSaved!([for (final i in indices) widget.saved[i]!]);
      return;
    }
    final sources = indices.map((i) => rows[i]['peer']).toSet();
    final targets = widget.peers
        .where((p) => p.connected && p.trusted && !sources.contains(p.id))
        .toList();
    if (targets.isEmpty) {
      showAppNotice(context, '请连接另一台已配对设备');
      return;
    }
    final target = !change && recipient != null
        ? recipient
        : await sheet<String>(context, '发送到哪台设备？', [
            for (final p in targets)
              option(
                p.id,
                p.cardName,
                '来源直接发送 · ${indices.length} 项',
                Icons.devices,
              ),
          ]);
    if (target != null && mounted && !widget.busy) {
      if (change) {
        setState(() => recipient = target);
        return;
      }
      final p = targets.where((p) => p.id == target).firstOrNull;
      if (p == null) {
        showAppNotice(context, '接收设备已离线，请重新选择');
        return;
      }
      final text = '把${ref(indices)}发送到 @${p.label}';
      if (widget.sendSelection != null) {
        widget.sendSelection!(text, p.id);
      } else {
        widget.submit(text);
      }
    }
  }

  Widget thumb(String data, double side, {BoxFit fit = BoxFit.cover}) {
    try {
      return Image.memory(
        base64Decode(data),
        width: side,
        height: side,
        fit: fit,
        errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
      );
    } on FormatException {
      return const Icon(Icons.broken_image_outlined);
    }
  }

  void showPhoto(String data, String name) => showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: InteractiveViewer(child: thumb(data, 320, fit: BoxFit.contain)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final job = widget.job, all = rows;
    final palette = Theme.of(context).colorScheme;
    final indexes =
        selected.isEmpty
              ? List.generate(all.length, (i) => i)
              : selected.toList()
          ..sort();
    final delivered = job['target'] != null && job['state'] == '已完成';
    final downloaded = widget.saved.isNotEmpty;
    final pickedBytes = selected.fold<int>(
      0,
      (v, i) => v + (all[i]['size'] as int),
    );
    final dest = widget.peers
        .where((p) => p.id == recipient && p.trusted)
        .firstOrNull;
    final folders = job['folders'] as Map?;
    final used = all.where((r) => r['duplicate'] == true).length;
    final results = List<String>.from(job['results']);
    final changes = (job['plan']['steps'] as List).any(
      ['sort', 'move', 'rename', 'trash'].contains,
    );
    final disabled = widget.busy || changes;
    final previews = job['images'] as Map?;
    final pictures = <int>[
      for (var i = 0; i < all.length && i < 4; i++)
        if (previews?['$i'] is String) i,
    ];
    final gallery =
        pictures.length > 1 && MediaQuery.sizeOf(context).width >= 900;
    final show = all.take(visible);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.check_circle_outline,
                  size: 18,
                  color: palette.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    picking
                        ? '已选 ${selected.length} / ${all.length} 项${selected.isEmpty ? "" : " · ${sizeText(pickedBytes)}"}'
                        : '${downloaded
                              ? "接收完成"
                              : delivered
                              ? "已送达"
                              : changes
                              ? "已完成"
                              : "找到"} · ${downloaded ? widget.saved.length : all.length} 个文件${used > 0 ? " · $used 份重复" : ""}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (picking)
                  TextButton(
                    onPressed: () => setState(() {
                      if (selected.length == all.length) {
                        selected.clear();
                      } else {
                        selected.addAll(List.generate(all.length, (i) => i));
                      }
                    }),
                    child: Text(selected.length == all.length ? '清除' : '全选'),
                  ),
                if (!changes)
                  PopupMenuButton<String>(
                    tooltip: '更多文件操作',
                    enabled: !disabled && (!picking || selected.isNotEmpty),
                    onSelected: (action) {
                      switch (action) {
                        case 'locate':
                          widget.locate?.call();
                        case 'send':
                          send(indexes);
                        case 'sort':
                          widget.submit('下载${ref(indexes)}文件并按类型整理');
                        case 'summary':
                          widget.submit('总结${ref(indexes)}个文件');
                      }
                    },
                    itemBuilder: (_) => [
                      if (downloaded && widget.locate != null)
                        const PopupMenuItem(
                          value: 'locate',
                          child: Text('查看位置'),
                        ),
                      const PopupMenuItem(value: 'send', child: Text('发送到…')),
                      const PopupMenuItem(value: 'sort', child: Text('分类收件')),
                      if (indexes.length <= 10)
                        const PopupMenuItem(
                          value: 'summary',
                          child: Text('提取摘要'),
                        ),
                    ],
                  ),
              ],
            ),
            if (gallery)
              Row(
                children: [
                  for (final i in pictures)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Tooltip(
                          message: all[i]['path'],
                          child: InkWell(
                            onTap: () =>
                                showPhoto(previews['$i'], all[i]['path']),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: AspectRatio(
                                aspectRatio: 1.5,
                                child: thumb(previews!['$i'], 120),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            if (show.isNotEmpty) const Divider(height: 14),
            if (delivered) Text('已直传至 ${DeviceNames.text(job["target"])}'),
            if (folders != null && folders.isNotEmpty)
              Text(
                folders.entries
                    .map((e) => '${DeviceNames.text(e.key)} · ${e.value}')
                    .join('、'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (picking && recipient != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: disabled
                      ? null
                      : () => send(indexes, change: true),
                  icon: const Icon(Icons.arrow_forward, size: 16),
                  label: Text('${dest?.cardName ?? "接收设备已移除"} · 更换'),
                ),
              ),
            for (final (i, r) in show.indexed)
              Builder(
                builder: (context) {
                  final name = r['path'] as String;
                  final picture = previews?['$i'];
                  final source = widget.peers
                      .where((p) => p.id == r['peer'])
                      .firstOrNull;
                  final received = widget.saved[i];
                  void open() {
                    if (received != null) {
                      widget.openSaved?.call(received);
                      return;
                    }
                    if (picture is String) {
                      showPhoto(picture, name);
                      return;
                    }
                    if (Lan.systemDocument(name)) {
                      (widget.previewDocument ?? widget.submit)(
                        '下载第${i + 1}个文件',
                      );
                    } else {
                      widget.submit('预览第${i + 1}个文件');
                    }
                  }

                  void toggle() => setState(() {
                    picking = true;
                    if (!selected.add(i)) selected.remove(i);
                  });
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    key: ValueKey('pick-${job["id"]}-$i'),
                    leading: picking
                        ? Checkbox(
                            value: selected.contains(i),
                            onChanged: disabled ? null : (_) => toggle(),
                          )
                        : picture is String
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: thumb(picture, 42),
                          )
                        : Container(
                            width: 40,
                            height: 44,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              color: palette.surfaceContainerLow,
                            ),
                            child: Icon(
                              changes
                                  ? Icons.history
                                  : name.toLowerCase().endsWith('.pdf')
                                  ? Icons.picture_as_pdf_outlined
                                  : Icons.insert_drive_file_outlined,
                              color: palette.primary,
                              size: 22,
                            ),
                          ),
                    title: Text(
                      name.split('/').last,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${r["excerpt"] == null ? "" : "${r["excerpt"]}\n"}${source?.cardName ?? DeviceNames.text(r["peer"])} · ${sizeText(r["size"])}${r["duplicate"] == true ? " · 内容相同" : ""}',
                      maxLines: r['excerpt'] == null ? 1 : 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    selected: selected.contains(i),
                    selectedTileColor: palette.primaryContainer,
                    onLongPress: disabled ? null : toggle,
                    onTap: disabled && received == null
                        ? null
                        : picking
                        ? toggle
                        : open,
                    trailing: changes || picking
                        ? null
                        : IconButton(
                            tooltip: received != null
                                ? '打开第${i + 1}项'
                                : Lan.systemDocument(name)
                                ? '下载后预览第${i + 1}项'
                                : '预览第${i + 1}项',
                            onPressed: disabled && received == null
                                ? null
                                : open,
                            icon: const Icon(Icons.chevron_right, size: 20),
                          ),
                  );
                },
              ),
            if (all.length > 4)
              TextButton(
                onPressed: () => setState(
                  () => visible = visible >= all.length ? 4 : visible + 50,
                ),
                child: Text(
                  visible >= all.length
                      ? '收起文件'
                      : all.length > 50
                      ? '更多文件 · $visible / ${all.length}'
                      : '查看全部 ${all.length} 项',
                ),
              ),
            if (results.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                initiallyExpanded:
                    (job["plan"]["steps"] as List).contains("read") &&
                    pictures.isEmpty,
                title: Text('执行结果 · ${results.length}'),
                children: [
                  for (final result in results)
                    SelectableText(DeviceNames.present(result)),
                ],
              ),
            if (changes && widget.automate != null && !picking)
              TextButton.icon(
                onPressed: widget.busy ? null : widget.automate,
                icon: const Icon(Icons.schedule),
                label: const Text('设为自动化'),
              ),
            if (widget.undo != null)
              TextButton.icon(
                icon: const Icon(Icons.undo),
                onPressed: widget.busy ? null : widget.undo,
                label: const Text('撤销更改'),
              ),
            if (widget.analyze != null)
              FilledButton.tonal(
                onPressed: widget.busy ? null : widget.analyze,
                child: const Text('用模型分析摘录'),
              ),
            if (!changes)
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (downloaded && !picking) ...[
                    FilledButton.icon(
                      icon: const Icon(Icons.folder_open, size: 17),
                      label: const Text('打开'),
                      onPressed: () =>
                          widget.openSaved?.call(widget.saved.values.first),
                    ),
                    FilledButton.tonal(
                      onPressed: widget.forwardSaved == null
                          ? null
                          : () => widget.forwardSaved!(
                              widget.saved.values.toList(),
                            ),
                      child: const Text('转发'),
                    ),
                  ] else ...[
                    if (picking && recipient != null)
                      FilledButton.icon(
                        icon: const Icon(Icons.send_outlined, size: 17),
                        onPressed:
                            disabled ||
                                selected.isEmpty ||
                                dest?.connected != true
                            ? null
                            : () => send(indexes),
                        label: Text(
                          dest?.connected != true
                              ? '接收设备离线'
                              : '发送 ${selected.length} 份',
                        ),
                      )
                    else
                      FilledButton.icon(
                        icon: const Icon(Icons.download_outlined, size: 17),
                        onPressed: disabled || picking && selected.isEmpty
                            ? null
                            : () => widget.submit(
                                picking ? '下载${ref(indexes)}文件' : '下载这些文件',
                              ),
                        label: Text(
                          picking
                              ? '下载选中项 (${selected.length})'
                              : delivered
                              ? '保存到本机'
                              : '全部下载',
                        ),
                      ),
                    if (picking && recipient == null)
                      TextButton(
                        onPressed: disabled || selected.isEmpty
                            ? null
                            : () => send(indexes),
                        child: const Text('发送到…'),
                      ),
                    FilledButton.tonal(
                      onPressed: disabled
                          ? null
                          : () => setState(() {
                              selected.clear();
                              picking = !picking;
                            }),
                      child: Text(picking ? '取消' : '选择文件'),
                    ),
                  ],
                  if (!picking && widget.automate != null)
                    TextButton(
                      onPressed: widget.busy ? null : widget.automate,
                      child: const Text('设为自动化'),
                    ),
                ],
              ),
            if (widget.undoReplace != null)
              Row(
                children: [
                  const Expanded(child: Text('已替换同名文件')),
                  TextButton(
                    onPressed: widget.undoReplace,
                    child: const Text('撤销替换'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
