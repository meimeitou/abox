import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'input_fields.dart';

import 'conversations.dart';
import 'lan.dart';
import 'directories.dart' show previewFile;
import 'share_inbox.dart';
import 'storage_center.dart';
import 'receipt_versions.dart';

String fileType(String name, bool tree) {
  if (tree) return '文件夹';
  final ext = name.split('.').last.toLowerCase();
  if (['png', 'jpg', 'jpeg', 'gif', 'bmp', 'webp'].contains(ext)) return '图片';
  if (['mp4', 'mov', 'm4v', 'webm', 'avi'].contains(ext)) return '视频';
  if ([
    'txt',
    'md',
    'json',
    'csv',
    'doc',
    'docx',
    'pdf',
    'xls',
    'xlsx',
    'ppt',
    'pptx',
    'html',
    'log',
  ].contains(ext)) {
    return '文档';
  }
  return '其他';
}

class Receipt {
  const Receipt(this.t, this.path, this.date, [this.replacedBy]);
  final String? replacedBy;
  final Transfer t;
  final String path;
  final DateTime date;
  String get type => fileType(t.name, t.directory);
}

// The inbox is independent of timeline retention and works with networking off.
Future<List<Receipt>> receipts(String root) => Isolate.run(() {
  final items = <Receipt>[];
  final dir = Directory(root);
  if (!dir.existsSync()) return items;
  for (final f in dir.listSync(followLinks: false).whereType<File>()) {
    final name = f.uri.pathSegments.last;
    if (!RegExp(r'^[0-9a-f]{64}\.json$').hasMatch(name)) continue;
    try {
      final t = Transfer(jsonDecode(f.readAsStringSync()));
      if (!t.incoming ||
          t.status != 'complete' ||
          '${t.id}.json' != name ||
          t.peer.length != 64) {
        continue;
      }
      final path = '$root/${t.id}.${t.suffix}';
      if (FileSystemEntity.typeSync(path, followLinks: false) !=
          (t.directory
              ? FileSystemEntityType.directory
              : FileSystemEntityType.file)) {
        continue;
      }
      items.add(Receipt(t, path, f.lastModifiedSync()));
    } catch (_) {
      continue;
    }
  }
  items.sort((a, b) => b.date.compareTo(a.date));
  try {
    final versions = ReceiptVersions.read(root);
    final live = {for (final r in items) r.t.id};
    return [
      for (final r in items)
        if (live.contains(versions[r.t.id]))
          Receipt(r.t, r.path, r.date, versions[r.t.id])
        else
          r,
    ];
  } catch (_) {
    return items;
  }
});

Future<void> showLocal(
  BuildContext context,
  String path,
  String name, {
  Transfer? receipt,
}) async {
  try {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw '文件不存在';
    }
    if (receipt != null && Lan.systemDocument(name)) {
      if (await Lan.openDocument(receipt) != true) throw '无法打开，请另存后查看';
      return;
    }
    final photo = fileType(name, false) == '图片';
    final data = photo ? null : await previewFile(File(path), name);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
        scrollable: true,
        content: photo
            ? InteractiveViewer(
                child: Image.file(
                  File(path),
                  cacheWidth: 1440,
                  errorBuilder: (_, _, _) => const Text('无法预览图片'),
                ),
              )
            : SelectableText(
                '${data!["text"]}${data["truncated"] == true ? "\n… 仅显示前 32 KiB" : ""}',
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  } catch (e) {
    if (context.mounted) {
      showAppNotice(context, e is String ? e : '文件暂时不可用');
    }
  }
}

class FolderView extends StatefulWidget {
  const FolderView(this.path, this.name, {super.key});
  final String path, name;
  @override
  State<FolderView> createState() => _FolderViewState();
}

class _FolderViewState extends State<FolderView> {
  late final result = treePaths(widget.path);
  String prefix = '', query = '';
  final search = TextEditingController();
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  void enter(String path) => setState(() {
    prefix = path;
    query = '';
    search.clear();
  });
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.name),
      leading: IconButton(
        tooltip: '返回目录',
        icon: const Icon(Icons.arrow_back),
        onPressed: () {
          if (prefix.isEmpty) {
            Navigator.pop(context);
            return;
          }
          final parent = prefix.substring(0, prefix.length - 1);
          enter(parent.substring(0, parent.lastIndexOf('/') + 1));
        },
      ),
    ),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('/$prefix', maxLines: 2, overflow: TextOverflow.ellipsis),
            SearchInput(
              controller: search,
              hint: '搜索此目录及子目录',
              onChanged: (s) => setState(() => query = s.toLowerCase()),
            ),
            Expanded(
              child: FutureBuilder<List<String>>(
                future: result,
                builder: (context, s) {
                  if (s.hasError) return const Center(child: Text('无法读取目录'));
                  if (!s.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final rows = s.data!
                      .where((p) => p.startsWith(prefix) && p != prefix)
                      .map((p) => p.substring(prefix.length))
                      .where(
                        (p) => query.isEmpty
                            ? !p.replaceFirst(RegExp(r'/$'), '').contains('/')
                            : p.toLowerCase().contains(query),
                      )
                      .toList();
                  if (rows.isEmpty) {
                    return Center(child: Text(query.isEmpty ? '空目录' : '没有匹配项'));
                  }
                  return ListView.builder(
                    key: ValueKey(prefix + query),
                    itemCount: rows.length,
                    itemBuilder: (_, i) {
                      final value = rows[i], dir = value.endsWith('/');
                      return ListTile(
                        leading: Icon(
                          dir
                              ? Icons.folder_outlined
                              : Icons.insert_drive_file_outlined,
                        ),
                        title: Text(
                          dir ? value.substring(0, value.length - 1) : value,
                        ),
                        onTap: () {
                          if (dir) {
                            enter(prefix + value);
                          } else {
                            showLocal(
                              context,
                              '${widget.path}/$prefix$value',
                              value.split('/').last,
                            );
                          }
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class ReceiveCenter extends StatefulWidget {
  const ReceiveCenter(
    this.book,
    this.queue,
    this.peers,
    this.transfers, {
    super.key,
  });
  final Conversations book;
  final ShareInbox? queue;
  final List<Peer> peers;
  final List<Transfer> transfers;
  @override
  State<ReceiveCenter> createState() => _ReceiveCenterState();
}

class _ReceiveCenterState extends State<ReceiveCenter> {
  late Future<List<Receipt>> data = load();
  final selected = <String>{};
  String kind = '全部', query = '', peer = '', period = '全部日期';
  Future<List<Receipt>> load() async =>
      receipts('${await Lan.dataDirectory()}/lan/inbox');
  void reload() => setState(() {
    data = load();
    selected.clear();
  });
  @override
  void didUpdateWidget(ReceiveCenter old) {
    super.didUpdateWidget(old);
    String key(ReceiveCenter w) => w.transfers
        .where((t) => t.incoming && t.status == 'complete')
        .map((t) => t.id)
        .join();
    if (key(old) != key(widget)) {
      data = load();
      selected.clear();
    }
  }

  void notice(String text) {
    if (mounted) {
      showAppNotice(context, text);
    }
  }

  String source(String id) =>
      widget.peers.where((p) => p.id == id).firstOrNull?.displayName ??
      DeviceNames.text(id);
  Future<void> remove(List<Receipt> list) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除 ${list.length} 项收件？'),
        content: const Text('将从本机删除选中的文件、目录内容和关联记录，无法撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    for (final r in list) {
      try {
        final file = r.t.directory ? Directory(r.path) : File(r.path);
        await file.delete(recursive: true);
        widget.book.info.deletedReceipt(r.t.id);
        await File('${file.parent.path}/${r.t.id}.json').delete();
      } catch (_) {
        notice('清理失败，请刷新后重试');
      }
    }
    if (mounted) reload();
  }

  Future<void> forward(List<Receipt> list) async {
    final q = widget.queue;
    if (q == null || list.length > 100) {
      notice('一次最多转发 100 项');
      return;
    }
    final peers = widget.peers.where((p) => p.trusted);
    if (peers.isEmpty) {
      notice('请先连接或配对设备');
      return;
    }
    final p = await showDialog<Peer>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('转发 ${list.length} 项'),
        children: [
          if (q.internetEnabled)
            const Padding(padding: EdgeInsets.all(16), child: Text('可能消耗蜂窝流量')),
          for (final p in peers)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, p),
              child: Text(
                p.connected ? p.displayName : '上线后发送给 ${p.displayName}',
              ),
            ),
        ],
      ),
    );
    if (!mounted || p == null) return;
    final files = {for (final r in list) q.token(): r};
    final names = await checkNames(context, [
      for (final e in files.entries) {'name': e.value.t.name, 'token': e.key},
    ]);
    if (names == null || !mounted) return;
    final rows = <Map<String, dynamic>>[];
    for (final n in names) {
      final r = files[n['token']]!;
      rows.add({
        ...n,
        'tree': r.t.directory,
        'file': r.t.directory ? Directory(r.path) : File(r.path),
        'size': r.t.size,
        'count': r.t.tree?['count'],
      });
    }
    await q.stageBatch(p, rows, move: false, internet: q.internetEnabled);
    if (mounted) setState(selected.clear);
  }

  void select(Receipt r) => setState(() {
    if (!selected.add(r.t.id)) selected.remove(r.t.id);
  });
  void open(Receipt r) {
    if (r.t.directory) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => FolderView(r.path, r.t.name)),
      );
    } else {
      showLocal(context, r.path, r.t.name, receipt: r.t);
    }
  }

  Future<void> action(String value, Receipt r) async {
    try {
      if (value == '恢复此版本' && r.replacedBy != null) {
        await ReceiptVersions.replace(File(r.path).parent.path, {
          r.t.id: r.replacedBy!,
        }, undo: true);
        if (mounted) {
          kind = '全部';
          reload();
          notice('已恢复原文件');
        }
        return;
      }
      if (value == '另存为') {
        if (await Lan.exportFile(r.t) == true) notice('已另存');
      }
      if (value == '转发') await forward([r]);
      if (value == '删除') await remove([r]);
      if (value == '多选') select(r);
      if (value == '收藏') {
        final info = widget.book.info;
        final old = info.items.where((i) => i.id == r.t.id).firstOrNull;
        if (old != null) {
          info.favorite(old);
        } else {
          info.items.insert(
            0,
            SharedItem(
              r.t.id,
              r.t.name,
              r.type,
              r.t.peer,
              r.date.millisecondsSinceEpoch,
              file: r.t,
              star: true,
            ),
          );
          await info.save();
        }
        if (mounted) setState(() {});
      }
    } catch (_) {
      notice('操作未完成，请检查文件和可用空间');
    }
  }

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 860),
      child: FutureBuilder<List<Receipt>>(
        future: data,
        builder: (context, s) {
          if (s.hasError) return const Center(child: Text('收件箱暂不可用'));
          if (!s.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final all = s.data!;
          final favorites = widget.book.info.items
              .where((i) => i.star)
              .map((i) => i.id)
              .toSet();
          final now = DateTime.now();
          final start = DateTime(now.year, now.month, now.day);
          final list = all
              .where(
                (r) =>
                    (peer.isEmpty || peer == r.t.peer) &&
                    (period == '全部日期' ||
                        !r.date.isBefore(
                          period == '今天'
                              ? start
                              : start.subtract(const Duration(days: 6)),
                        )) &&
                    (kind == '历史版本'
                        ? r.replacedBy != null
                        : r.replacedBy == null) &&
                    (kind == '历史版本' ||
                        kind == '全部' ||
                        kind == r.type ||
                        kind == '收藏' && favorites.contains(r.t.id)) &&
                    r.t.name.toLowerCase().contains(query.toLowerCase()),
              )
              .toList();
          final batch = list.where((r) => selected.contains(r.t.id)).toList();
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              children: [
                if (selected.isEmpty) ...[
                  Row(
                    children: [
                      Expanded(
                        child: SearchInput(
                          initialValue: query,
                          hint: '搜索收件名称',
                          onChanged: (s) => setState(() => query = s),
                        ),
                      ),
                      IconButton(
                        tooltip: '存储空间',
                        icon: const Icon(Icons.storage),
                        onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => StorageCenter(
                              widget.queue,
                              () async => (await load()).fold<int>(
                                0,
                                (n, r) => n + r.t.size,
                              ),
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '刷新收件箱',
                        onPressed: reload,
                        icon: const Icon(Icons.refresh),
                      ),
                    ],
                  ),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        PopupMenuButton<String>(
                          tooltip: '来源设备',
                          onSelected: (v) => setState(() => peer = v),
                          itemBuilder: (_) => [
                            const PopupMenuItem(value: '', child: Text('全部设备')),
                            for (final p in all.map((r) => r.t.peer).toSet())
                              PopupMenuItem(value: p, child: Text(source(p))),
                          ],
                          child: Chip(
                            label: Text(peer.isEmpty ? '全部设备' : source(peer)),
                          ),
                        ),
                        const SizedBox(width: 6),
                        PopupMenuButton<String>(
                          tooltip: '日期范围',
                          onSelected: (v) => setState(() => period = v),
                          itemBuilder: (_) => [
                            for (final d in ['全部日期', '今天', '近七天'])
                              PopupMenuItem(value: d, child: Text(d)),
                          ],
                          child: Chip(label: Text(period)),
                        ),
                        for (final label in [
                          '全部',
                          '文件夹',
                          '图片',
                          '视频',
                          '文档',
                          '其他',
                          '收藏',
                          if (all.any((r) => r.replacedBy != null)) '历史版本',
                        ])
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: ChoiceChip(
                              label: Text(label),
                              selected: kind == label,
                              onSelected: (_) => setState(() => kind = label),
                            ),
                          ),
                      ],
                    ),
                  ),
                ] else
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('已选 ${batch.length} 项'),
                      TextButton(
                        onPressed: () => forward(batch),
                        child: const Text('转发'),
                      ),
                      TextButton(
                        onPressed: () => remove(batch),
                        child: const Text('删除'),
                      ),
                      TextButton(
                        onPressed: () => setState(selected.clear),
                        child: const Text('取消'),
                      ),
                    ],
                  ),
                Expanded(
                  child: list.isEmpty
                      ? Center(
                          child: Text(
                            all.isEmpty ? '收到的文件和目录会出现在这里' : '没有匹配的收件',
                          ),
                        )
                      : ListView.builder(
                          itemCount: list.length,
                          itemBuilder: (_, index) {
                            final r = list[index], t = r.t;
                            final star = favorites.contains(t.id);
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: selected.isNotEmpty
                                  ? Checkbox(
                                      value: selected.contains(t.id),
                                      onChanged: (_) => select(r),
                                    )
                                  : Icon(
                                      star
                                          ? Icons.star
                                          : t.directory
                                          ? Icons.folder_outlined
                                          : r.type == '图片'
                                          ? Icons.image_outlined
                                          : Icons.insert_drive_file_outlined,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary,
                                    ),
                              title: Text(
                                t.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${source(t.peer)} · ${r.date.toString().substring(5, 16)}\n${t.directory ? "${t.tree!["count"]} 个文件 · " : ""}${sizeText(t.size)}',
                              ),
                              onLongPress: () => select(r),
                              onTap: () =>
                                  selected.isNotEmpty ? select(r) : open(r),
                              trailing: selected.isNotEmpty
                                  ? null
                                  : PopupMenuButton<String>(
                                      tooltip: '管理 ${t.name}',
                                      onSelected: (v) => action(v, r),
                                      itemBuilder: (_) => [
                                        for (final v in [
                                          if (r.replacedBy != null &&
                                              !all.any(
                                                (v) =>
                                                    v.t.id == r.replacedBy &&
                                                    v.replacedBy != null,
                                              ))
                                            '恢复此版本',
                                          '另存为',
                                          '转发',
                                          '收藏',
                                          '多选',
                                          '删除',
                                        ])
                                          PopupMenuItem(
                                            value: v,
                                            child: Text(
                                              v == '收藏' && star ? '取消收藏' : v,
                                            ),
                                          ),
                                      ],
                                    ),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}
