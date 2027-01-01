import 'mobile_picker.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show HardwareKeyboard;

import 'share_inbox.dart' show ShareInbox, checkNames;

import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'input_fields.dart';

import 'directories.dart';
import 'lan.dart';

part 'linux_files.dart';

class FileManager extends StatefulWidget {
  const FileManager(
    this.service,
    this.permissions, {
    this.initialPeer,
    this.queue,
    this.workbench = false,
    this.initialRoot,
    this.initialPath = const [],
    this.embedded = false,
    this.visible = true,
    super.key,
  });
  final Peer? initialPeer;
  final ShareInbox? queue;
  final bool workbench;
  final Entry? initialRoot;
  final List<String> initialPath;
  final bool embedded, visible;
  final DirectoryService? service;
  final VoidCallback permissions;
  @override
  State<FileManager> createState() => _FileManagerState();
}

class _FileManagerState extends State<FileManager> {
  DirectoryService? get rpc => widget.service;
  Timer? timer;
  Entry? previewData, focused;
  bool grid = false;
  final thumbs = <String, String>{};
  String sort = '名称';
  bool descending = false;
  int? anchor;
  String fileKey(Entry e) => (e['path'] as List?)?.join('/') ?? e['name'];
  bool get desktop =>
      !Platform.isAndroid &&
      !Platform.isIOS &&
      MediaQuery.sizeOf(context).width >= 900;
  bool get split =>
      widget.workbench && MediaQuery.sizeOf(context).width >= 1150;
  List<Entry> get sorted {
    final list = rows.toList();
    list.sort((a, b) {
      if (a['dir'] != b['dir']) return a['dir'] == true ? -1 : 1;
      final diff = sort == '大小'
          ? ((a['size'] ?? 0) as int).compareTo(b['size'] ?? 0)
          : fileKey(a).toLowerCase().compareTo(fileKey(b).toLowerCase());
      return descending ? -diff : diff;
    });
    return list;
  }

  void select(Entry item, List<Entry> list, {bool toggle = false}) {
    final keyboard = HardwareKeyboard.instance;
    setState(() {
      final index = list.indexOf(item);
      final key = fileKey(item);
      if (!toggle && keyboard.isShiftPressed && anchor != null) {
        final first = anchor!;
        if (!keyboard.isMetaPressed && !keyboard.isControlPressed) {
          selected.clear();
        }
        for (
          int i = first < index ? first : index;
          i <= (first > index ? first : index);
          i++
        ) {
          if (list[i]['dir'] != true) selected[fileKey(list[i])] = list[i];
        }
      } else {
        anchor = index;
        if (!toggle && !keyboard.isMetaPressed && !keyboard.isControlPressed) {
          selected.clear();
        }
        if (selected.remove(key) == null) selected[key] = item;
      }
      if (focused != item) previewData = null;
      focused = selected.containsKey(key) ? item : null;
    });
  }

  Future<void> menu(Entry item, List<Entry> list, Offset pos) async {
    if (busy) return;
    if (!selected.containsKey(fileKey(item))) {
      setState(() {
        selected
          ..clear()
          ..[fileKey(item)] = item;
        anchor = list.indexOf(item);
        focused = item;
        previewData = null;
      });
    }
    final size = MediaQuery.sizeOf(context);
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(pos & Size.zero, Offset.zero & size),
      items: [
        ...changes(),
        const PopupMenuItem(value: 'preview', child: Text('预览')),
        const PopupMenuItem(value: 'copy', child: Text('复制文件名')),
        PopupMenuItem(
          value: 'download',
          child: Text('下载所选（${selected.length}）'),
        ),
        if (widget.queue != null)
          const PopupMenuItem(value: 'forward', child: Text('发送到设备…')),
      ],
    );
    if (!mounted || busy || !rows.contains(item)) return;
    if (const {'copyFile', 'move', 'trash'}.contains(action)) {
      await linuxAction(action!, item);
      return;
    }
    if (action == 'copy') {
      await copyWithNotice(context, item['name']);
    }
    if (action == 'preview') await preview(item);
    if (action == 'download') await download();
    if (action == 'forward') await forward();
  }

  String? recipient;
  Future<void> forward({Peer? destination}) async {
    if (busy || selected.isEmpty) return;
    final targets = rpc!.online.where((x) => x.id != peer!.id).toList();
    if (targets.isEmpty || selected.length > 100) {
      showAppNotice(context, targets.isEmpty ? '没有其他在线设备' : '一次最多转发 100 项');
      return;
    }
    final from = peer!;
    final batch = selected.values.toList();
    final folder = root!['id'] as String;
    var target =
        targets
            .where((x) => x.id == (destination?.id ?? recipient))
            .firstOrNull ??
        targets.first;
    if (destination != null &&
        (target.id != destination.id ||
            target.session != destination.session)) {
      showAppNotice(context, '目标连接已改变，请重新选择');
      return;
    }
    var direct =
        (!linuxRoot || manageRoot) && batch.every((x) => x['size'] >= 0);
    final known = direct;
    final total = batch.fold<int>(0, (n, x) => n + (x['size'] as int));
    final ok =
        destination != null && known ||
        (await showModalBottomSheet<bool>(
              context: context,
              showDragHandle: true,
              isScrollControlled: true,
              useSafeArea: true,
              builder: (c) => StatefulBuilder(
                builder: (c, refresh) => SafeArea(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                    children: [
                      Text('发送到设备', style: Theme.of(c).textTheme.titleLarge),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${from.cardName} · ${batch.length} 项 ${known ? sizeText(total) : ""}',
                        ),
                        subtitle: Text(
                          batch.map((e) => e['name']).join('、'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      for (final x in targets)
                        ListTile(
                          selected: target == x,
                          leading: const Icon(Icons.devices),
                          title: Text(x.cardName),
                          trailing: target == x
                              ? const Icon(Icons.check_circle)
                              : null,
                          onTap: () => refresh(() => target = x),
                        ),
                      const Divider(),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('设备间直传'),
                        subtitle: Text(
                          direct
                              ? '接收端从来源设备获取，本机不保存副本。可能使用网络中继。'
                              : '先下载到本机收件箱，再转发到目标设备。',
                        ),
                        value: direct,
                        onChanged: known
                            ? (v) => refresh(() => direct = v)
                            : null,
                      ),
                      if (widget.queue!.internetEnabled)
                        const Text('跨网传输可能使用蜂窝流量'),
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: () => Navigator.pop(c, true),
                        child: Text(direct ? '开始直传' : '下载并转发'),
                      ),
                    ],
                  ),
                ),
              ),
            )) ==
            true;
    if (!mounted || !ok || busy || peer?.id != from.id) return;
    if (!direct) {
      await download(target);
      return;
    }
    await run(() async {
      stop = false;
      try {
        if (linuxRoot) {
          var sent = 0;
          for (final row in batch) {
            if (stop || !mounted) break;
            final r = await linuxOp('send', row['path'], {'target': target.id});
            if (r['queued'] == null) throw '直传未加入队列';
            sent++;
          }
          if (mounted) {
            showAppNotice(context, '已加入 Linux 发送队列 · $sent 项');
            selected.clear();
          }
          return;
        }
        await rpc!.sendDirect(
          from,
          target,
          folder,
          batch,
          () => stop && mounted,
          (m) {
            if (mounted) setState(() => progress = m);
          },
        );
        if (!mounted) return;
        showAppNotice(context, progress);
        selected.clear();
        focused = previewData = null;
      } finally {
        progress = '';
      }
    });
  }

  final search = TextEditingController();
  Peer? peer;
  Entry? root;
  List<String> path = [];
  List<Entry> local = [], rows = [];
  final selected = <String, Entry>{};
  bool busy = false, more = false, truncated = false, stop = false;
  String term = '', error = '', progress = '', active = '';
  List<String> results = [];
  @override
  void initState() {
    super.initState();
    peer = widget.initialPeer;
    root = widget.initialRoot;
    path = widget.initialPath;
    if (peer == null) {
      reload();
    } else {
      browse();
    }
    if (!widget.embedded) {
      timer = Timer.periodic(const Duration(milliseconds: 600), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    stop = true;
    search.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() task) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await task();
    } catch (e) {
      error = e is String ? e : '无法完成操作，请检查系统目录授权或重新连接';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> reload([String? method, String? id]) => run(() async {
    if (method != null) await folders.invokeMethod(method, {'root': id});
    if (method == "folderRemove" && id != null) {
      rpc?.book.services.removeRoot(id);
    }
    local = await folderRows();
  });
  Future<Entry> ask(
    String action,
    List target, {
    String query = '',
    int offset = 0,
  }) => rpc!.request(peer!, {
    'action': action,
    'root': root?['id'] ?? '',
    'path': target,
    'query': query,
    'offset': offset,
  });
  Future<void> browse({String query = '', bool append = false}) =>
      run(() async {
        if (!append) {
          thumbs.clear();
          rows = [];
          anchor = null;
          previewData = focused = null;
          selected.clear();
          more = truncated = false;
          results = [];
          term = query;
          if (search.text != query) search.text = query;
        }
        final result = await ask(
          root == null
              ? 'roots'
              : query.isEmpty
              ? 'list'
              : 'search',
          path,
          query: query,
          offset: rows.length,
        );
        anchor = null;
        if (result['access'] != null) root?['access'] = result['access'];
        rows.addAll(List<Entry>.from(result['rows']));
        more = result['more'] == true;
        truncated = result['truncated'] == true;
      });
  void up() {
    if (path.isNotEmpty) {
      path = path.sublist(0, path.length - 1);
    } else {
      root = null;
    }
    browse();
  }

  Widget previewBody(Entry r) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (r['image'] != null)
        Image.memory(
          base64Decode(r['image']),
          cacheWidth: 240,
          errorBuilder: (_, e, stack) => const Text('无法显示图片'),
        )
      else
        SelectableText(r['text']),
      if (r['truncated'] == true) const Text('仅显示前 32 KiB'),
    ],
  );
  Future<void> preview(Entry item) => run(() async {
    final ext = item['name'].toString().split('.').last.toLowerCase();
    if (linuxRoot && ext == 'pdf') {
      await pdf(item);
      return;
    }
    final r =
        linuxRoot && const {'jpg', 'png', 'jpeg', 'webp', 'gif'}.contains(ext)
        ? await imagePreview(item)
        : await ask('preview', item['path']);
    if (!mounted || !widget.visible) return;
    if (r['image'] is String) {
      if (thumbs.length >= 40) thumbs.remove(thumbs.keys.first);
      thumbs[fileKey(item)] = r['image'];
    }
    // Previewing outside a batch must not change or mislabel its actions.
    if (split && (selected.isEmpty || selected.containsKey(fileKey(item)))) {
      focused = item;
      previewData = r;
      return;
    }
    unawaited(
      showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(item['name']),
          scrollable: true,
          content: previewBody(r),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('关闭预览'),
            ),
          ],
        ),
      ),
    );
  });
  Future<void> download([Peer? target]) => run(() async {
    final received = <Entry>[];
    final batch = selected.entries.toList();
    results = [];
    stop = false;
    for (final entry in batch) {
      if (stop || !mounted) break;
      final name = entry.value['name'] as String;
      setState(() {
        active = name;
        progress = '正在下载 ${results.length + 1} / ${batch.length}';
      });
      try {
        final result = await ask('download', entry.value['path']);
        if (result['transfer']?['status'] != 'complete') throw '校验失败';
        if (!mounted) break;
        if (target != null) {
          final t = Transfer(result['transfer']);
          if (!t.incoming ||
              t.peer != peer!.id ||
              t.directory ||
              !RegExp(r'^[0-9a-f]{64}$').hasMatch(t.id)) {
            throw '无法校验转发来源';
          }
          received.add({
            'name': t.name,
            'token': widget.queue!.token(),
            'file': File('${rpc!.lan.path}/inbox/${t.id}.data'),
            'size': t.size,
          });
        }
        selected.remove(entry.key);
        if (focused == entry.value) focused = previewData = null;
        results.add('$name · 已校验，保存在收件箱');
      } catch (e) {
        results.add('$name · $e');
      }
    }
    progress = active = '';
    if (!mounted || target == null) return;
    if (stop || received.length != batch.length) throw '下载未全部完成，未转发';
    final byToken = {for (final e in received) e['token']: e['file']};
    final names = await checkNames(context, [
      for (final e in received) {'token': e['token'], 'name': e['name']},
    ]);
    if (!mounted || names == null) return;
    if (!rpc!.online.any(
      (x) => x.id == target.id && x.session == target.session,
    )) {
      throw '目标连接已变更，未转发';
    }
    final queue = widget.queue!;
    await queue.stageBatch(
      target,
      [
        for (final e in names) {...e, "file": byToken[e["token"]]},
      ],
      move: false,
      internet: queue.internetEnabled,
    );
  });
  Widget tile(Entry item, List<Entry> list) {
    final String name = item['name'];
    final dir = root == null || item['dir'] == true;
    final key = (item['path'] as List?)?.join('/') ?? name;
    final checked = selected.containsKey(key);
    if (grid && root != null) {
      final c = Theme.of(context).colorScheme;
      final thumb = thumbs[key];
      return GestureDetector(
        onSecondaryTapDown: dir || busy
            ? null
            : (e) => menu(item, list, e.globalPosition),
        child: Material(
          color: checked ? c.primaryContainer : c.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: busy
                ? null
                : () {
                    if (dir) {
                      path = List<String>.from(item['path']);
                      browse();
                    } else if (!desktop && selected.isEmpty) {
                      preview(item);
                    } else {
                      select(item, list, toggle: !desktop);
                    }
                  },
            onDoubleTap: busy || dir || !desktop ? null : () => preview(item),
            onLongPress: busy || dir
                ? null
                : () => select(item, list, toggle: true),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      children: [
                        Expanded(
                          child: Center(
                            child: thumb == null
                                ? Icon(
                                    dir
                                        ? Icons.folder_rounded
                                        : RegExp(
                                            r'\.(jpg|jpeg|png|webp)$',
                                            caseSensitive: false,
                                          ).hasMatch(name)
                                        ? Icons.image_outlined
                                        : Icons.description_outlined,
                                    size: 44,
                                    color: c.primary,
                                  )
                                : Image.memory(
                                    base64Decode(thumb),
                                    fit: BoxFit.contain,
                                  ),
                          ),
                        ),
                        Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                        ),
                        Text(
                          dir ? '文件夹' : sizeText(item['size']),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
                if (!dir)
                  Positioned(
                    top: 0,
                    right: 0,
                    child: Checkbox(
                      value: checked,
                      onChanged: busy
                          ? null
                          : (_) => select(item, list, toggle: true),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    if (desktop && root != null) {
      final c = Theme.of(context).colorScheme;
      return GestureDetector(
        onSecondaryTapDown: dir || busy
            ? null
            : (e) => menu(item, list, e.globalPosition),
        child: Material(
          color: checked ? c.primaryContainer : Colors.transparent,
          child: InkWell(
            onTap: busy
                ? null
                : dir
                ? () {
                    path = List<String>.from(item['path']);
                    browse();
                  }
                : () => select(item, list),
            onDoubleTap: busy || dir ? null : () => preview(item),
            child: Container(
              height: 52,
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.outlineVariant)),
              ),
              child: Row(
                children: [
                  if (dir)
                    const SizedBox(width: 48)
                  else
                    Checkbox(
                      key: ValueKey('select-$key'),
                      value: checked,
                      onChanged: busy
                          ? null
                          : (_) => select(item, list, toggle: true),
                    ),
                  Icon(
                    dir ? Icons.folder : Icons.insert_drive_file_outlined,
                    color: c.primary,
                    size: 21,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Tooltip(
                      message: key,
                      child: Text(
                        term.isEmpty ? name : key,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 90,
                    child: Text(dir ? '文件夹' : sizeText(item['size'])),
                  ),
                  if (dir && manageRoot)
                    PopupMenuButton<String>(
                      enabled: !busy,
                      onSelected: (a) => linuxAction(a, item),
                      itemBuilder: (_) => changes().skip(1).toList(),
                    )
                  else if (dir)
                    const Icon(Icons.chevron_right)
                  else
                    IconButton(
                      tooltip: '预览',
                      onPressed: busy ? null : () => preview(item),
                      icon: const Icon(Icons.visibility_outlined, size: 18),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return ListTile(
      onLongPress: dir || busy ? null : () => select(item, list, toggle: true),
      selected: checked,
      title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: root == null
          ? null
          : Text(
              [
                if (term.isNotEmpty) key,
                if (!dir && item['size'] >= 0) sizeText(item['size']),
                if (!dir) '点击预览',
              ].join(' · '),
            ),
      leading: Icon(
        dir ? Icons.folder : Icons.insert_drive_file_outlined,
        color: Theme.of(context).colorScheme.primary,
      ),
      trailing: writeRoot
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!dir)
                  Checkbox(
                    value: checked,
                    onChanged: busy
                        ? null
                        : (_) => select(item, list, toggle: true),
                  ),
                if (!dir || manageRoot)
                  PopupMenuButton<String>(
                    enabled: !busy,
                    onSelected: (a) => linuxAction(a, item),
                    itemBuilder: (_) => changes()
                        .where(
                          (e) =>
                              !dir ||
                              e is PopupMenuItem<String> &&
                                  e.value != 'copyFile',
                        )
                        .toList(),
                  ),
              ],
            )
          : dir
          ? const Icon(Icons.chevron_right)
          : Checkbox(
              key: ValueKey('select-$key'),
              value: checked,
              onChanged: busy
                  ? null
                  : (_) => setState(() {
                      if (checked) {
                        selected.remove(key);
                      } else {
                        selected[key] = item;
                      }
                    }),
            ),
      enabled: !busy,
      onTap: () {
        if (!dir) {
          if (selected.isNotEmpty) {
            select(item, list, toggle: true);
            return;
          }
          preview(item);
          return;
        }
        if (root == null) {
          root = item;
          path = [];
        } else {
          path = List<String>.from(item['path']);
        }
        browse();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = desktop ? sorted : rows;
    final service = rpc;
    final peers = service == null
        ? <Peer>[]
        : service.book.info.ranked(service.online);
    final p = peer;
    final online =
        p != null && peers.any((x) => x.id == p.id && x.session == p.session);
    final t = active.isEmpty || !online
        ? null
        : rpc!.lan
              .read()
              .transfers
              .where(
                (v) =>
                    v.incoming &&
                    v.active &&
                    v.peer == p.id &&
                    v.name == active,
              )
              .firstOrNull;
    final targets = peers.where((x) => x.id != p?.id).toList();
    final dest =
        targets.where((x) => x.id == recipient).firstOrNull ??
        targets.firstOrNull;
    final heading = Theme.of(context).textTheme.titleMedium;
    final status = <Widget>[
      if (busy)
        LinearProgressIndicator(
          value: t == null || t.size == 0 ? null : t.done / t.size,
        ),
      if (progress.isNotEmpty)
        ListTile(
          title: Text(progress),
          subtitle: Text(
            t == null
                ? active
                : '$active · ${sizeText(t.done)} / ${sizeText(t.size)} · ${transferRate(t)}',
          ),
          trailing: TextButton(
            onPressed: () => setState(() => stop = true),
            child: Text(
              stop
                  ? '即将停止'
                  : active.isEmpty
                  ? '停止直传'
                  : '本项后停止',
            ),
          ),
        ),
    ];
    final actions = <Widget>[
      if (online && selected.isNotEmpty && progress.isEmpty)
        Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            onPressed: busy ? null : download,
            icon: const Icon(Icons.download),
            label: Text('下载所选（${selected.length}）'),
          ),
        ),
    ];
    final contents = <Widget>[
      if (!widget.embedded && !widget.workbench) ...[
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ChoiceChip(
              label: const Text('本机目录'),
              selected: p == null,
              onSelected: busy
                  ? null
                  : (_) {
                      peer = null;
                      root = null;
                      path = [];
                      selected.clear();
                      results = [];
                      reload();
                    },
            ),
            for (final x in peers)
              ChoiceChip(
                label: Text(x.displayName),
                key: ValueKey('device-${x.label}'),
                selected: online && x.id == p.id,
                onSelected: busy
                    ? null
                    : (_) {
                        peer = x;
                        root = null;
                        path = [];
                        browse();
                      },
              ),
          ],
        ),
        const SizedBox(height: 18),
      ],
      if (error.isNotEmpty)
        Text(
          error,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      if (p == null) ...[
        Text('共享给已授权设备', style: heading),
        const SizedBox(height: 6),
        const Text('文件管理和智能体可浏览、搜索及下载这些目录中的文件，不能修改原件。'),
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: busy ? null : () => reload('folderPick'),
          icon: const Icon(Icons.create_new_folder_outlined),
          label: const Text('授权本机目录'),
        ),
        for (final r in local)
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(r['name']),
            trailing: TextButton(
              onPressed: busy ? null : () => reload('folderRemove', r['id']),
              child: const Text('撤销目录'),
            ),
          ),
        if (rpc != null)
          ListTile(
            leading: const Icon(Icons.drive_file_rename_outline),
            title: const Text('读写与自动化目录'),
            subtitle: Text(
              rpc!.tasks.host.root?['name'] ?? '尚未授权，仅用于修改原件和定时任务',
            ),
            trailing: TextButton(
              onPressed: busy
                  ? null
                  : () => run(() async {
                      final host = rpc!.tasks.host;
                      await rpc!.tasks.database;
                      if (host.root == null) {
                        await host.pick();
                      } else {
                        if (!context.mounted) return;
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (c) => AlertDialog(
                            title: const Text('撤销读写目录？'),
                            content: const Text('关联的定时任务将停止，文件保留。'),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(c),
                                child: const Text('取消'),
                              ),
                              TextButton(
                                onPressed: () => Navigator.pop(c, true),
                                child: const Text('撤销目录'),
                              ),
                            ],
                          ),
                        );
                        if (ok == true) await host.forget();
                      }
                    }),
              child: Text(rpc!.tasks.host.root == null ? '选择目录' : '撤销权限'),
            ),
          ),
        if (peers.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 24),
            child: Text('请在设备页连接并配对，随后在这里选择在线设备。'),
          ),
      ] else if (!online)
        const Text('连接已结束，请重新选择在线设备。')
      else ...[
        Row(
          children: [
            if (root != null)
              IconButton(
                tooltip: '上一级',
                onPressed: busy ? null : up,
                icon: const Icon(Icons.arrow_upward),
              ),
            Expanded(
              child: root == null
                  ? Text('对方授权目录', style: heading)
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      reverse: true,
                      child: Row(
                        children: [
                          for (int i = 0; i <= path.length; i++) ...[
                            if (i > 0)
                              const Icon(Icons.chevron_right, size: 16),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () {
                                      path = path.take(i).toList();
                                      browse();
                                    },
                              child: Text(i == 0 ? root!['name'] : path[i - 1]),
                            ),
                          ],
                        ],
                      ),
                    ),
            ),
            if (root != null)
              IconButton(
                tooltip: grid ? '列表视图' : '网格视图',
                onPressed: () => setState(() => grid = !grid),
                icon: Icon(grid ? Icons.view_list_outlined : Icons.grid_view),
              ),
            if (linuxRoot) linuxMenu(),
            IconButton(
              tooltip: '刷新目录',
              onPressed: busy ? null : () => browse(),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        if (root != null)
          SearchInput(
            fieldKey: const ValueKey('folder-search'),
            controller: search,
            enabled: !busy,
            hint: linuxRoot
                ? '搜索名称、type=pdf、size>=1024 或 since=时间戳'
                : '搜索当前目录和子目录',
            onSubmitted: (v) => browse(query: v.trim()),
          ),
        if (rows.isEmpty && !busy && error.isEmpty)
          Text(
            root == null
                ? '对方尚未授权目录'
                : term.isEmpty
                ? '目录为空'
                : '未找到匹配文件',
          ),
        if (desktop && root != null)
          Row(
            children: [
              for (final field in ['名称', '大小'])
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() {
                          anchor = null;
                          descending = sort == field && !descending;
                          sort = field;
                        }),
                  child: Text(
                    '$field ${sort == field ? (descending ? "↓" : "↑") : ""}',
                  ),
                ),
              const Spacer(),
              Text('${rows.length} 项'),
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                        if (selected.isNotEmpty) {
                          selected.clear();
                          focused = previewData = null;
                        } else {
                          for (final e in list.where((e) => e['dir'] != true)) {
                            selected[fileKey(e)] = e;
                          }
                        }
                      }),
                child: Text(selected.isEmpty ? '全选' : '取消选择'),
              ),
            ],
          ),
        if (grid && root != null)
          GridView.builder(
            shrinkWrap: true,
            primary: false,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 190,
              mainAxisExtent: 158,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
            ),
            itemCount: list.length,
            itemBuilder: (_, i) => tile(list[i], list),
          )
        else
          for (final row in list) tile(row, list),
        if (more)
          TextButton(
            onPressed: busy ? null : () => browse(query: term, append: true),
            child: const Text('加载更多'),
          ),
        if (truncated) const Text('已达到搜索范围上限，请进入子目录继续搜索。'),
        for (final line in results) ListTile(dense: true, title: Text(line)),
      ],
    ];
    if (widget.workbench) {
      final item = selected.isEmpty || selected.containsValue(focused)
          ? focused
          : null;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ...status,
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: contents,
                  ),
                ),
                if (!split) ...[
                  ...actions,
                  if (online && widget.queue != null && selected.isNotEmpty)
                    TextButton(
                      onPressed: busy ? null : forward,
                      child: const Text('发送到设备…'),
                    ),
                ],
              ],
            ),
          ),
          if (split) ...[
            const VerticalDivider(width: 1),
            SizedBox(
              width: 276,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(
                    selected.isEmpty && item != null
                        ? '文件预览'
                        : '所选项目 · ${selected.length}',
                    style: heading,
                  ),
                  const SizedBox(height: 12),
                  if (item == null && selected.isEmpty)
                    const Text('单击选择，双击预览。按住 Shift 连选，⌘ 或 Ctrl 多选。'),
                  if (selected.length > 1 ||
                      item == null && selected.isNotEmpty) ...[
                    for (final e in selected.values.take(3))
                      Row(
                        children: [
                          if (thumbs.containsKey(fileKey(e)))
                            Image.memory(
                              base64Decode(thumbs[fileKey(e)]!),
                              width: 32,
                              height: 32,
                            ),
                          Expanded(
                            child: Text(
                              e['name'],
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(sizeText(e['size'])),
                        ],
                      ),
                    if (selected.length > 3)
                      Text('另有 ${selected.length - 3} 项'),
                  ],
                  if (item != null) ...[
                    if (previewData != null && online)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 235),
                        child: SingleChildScrollView(
                          child: previewBody(previewData!),
                        ),
                      )
                    else if (selected.length <= 1)
                      Icon(
                        Icons.description_outlined,
                        size: 68,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    if (selected.length <= 1 || previewData != null) ...[
                      const SizedBox(height: 12),
                      Text(item['name'], style: heading),
                      Text(sizeText(item['size'])),
                    ],
                    if (previewData == null && online)
                      OutlinedButton(
                        onPressed: busy ? null : () => preview(item),
                        child: const Text('预览文件'),
                      ),
                  ],
                  const Divider(height: 28),
                  Text('来源 · ${p?.cardName ?? "本机"}'),
                  if (online &&
                      widget.queue != null &&
                      selected.isNotEmpty &&
                      dest != null) ...[
                    if (phoneLayout(context))
                      ListTile(
                        title: Text('发送到 · ${dest.cardName}'),
                        trailing: const Icon(Icons.expand_more),
                        onTap: busy
                            ? null
                            : () async {
                                final id = await pickOne<String>(
                                  context,
                                  '选择接收设备',
                                  [
                                    for (final x in targets)
                                      PickItem(
                                        x.id,
                                        x.name,
                                        Icons.devices,
                                        detail: '${x.suffix} · ${x.cardStatus}',
                                        online: x.connected,
                                      ),
                                  ],
                                  selected: dest.id,
                                );
                                if (mounted && id != null) {
                                  setState(() => recipient = id);
                                }
                              },
                      )
                    else
                      DropdownButton<String>(
                        value: dest.id,
                        isExpanded: true,
                        items: [
                          for (final x in targets)
                            DropdownMenuItem(
                              value: x.id,
                              child: Text(
                                '发送到 · ${x.cardName}',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: busy
                            ? null
                            : (value) => setState(() => recipient = value),
                      ),
                    if (selected.values.every((e) => e['size'] >= 0)) ...[
                      const Text('设备间直传，本机不保存副本。可能使用网络中继。'),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: busy
                            ? null
                            : () => forward(destination: dest),
                        icon: const Icon(Icons.send_outlined),
                        label: Text(
                          '直传 ${selected.length} 项 · ${sizeText(selected.values.fold<int>(0, (n, e) => n + (e["size"] as int)))}',
                        ),
                      ),
                    ],
                    TextButton(
                      onPressed: busy ? null : forward,
                      child: const Text('更多发送方式…'),
                    ),
                  ],
                  ...actions,
                  const Text('下载位置 · 本机收件箱'),
                ],
              ),
            ),
          ],
        ],
      );
    }
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [...status, ...actions, ...contents],
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('文件管理'),
        actions: [
          IconButton(
            tooltip: '权限审批中心',
            icon: const Icon(Icons.verified_user_outlined),
            onPressed: widget.permissions,
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 850),
            child: Column(
              children: [
                ...status,
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: contents,
                  ),
                ),
                if (widget.queue != null && selected.isNotEmpty && online)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ...actions,
                      TextButton(
                        onPressed: busy ? null : forward,
                        child: const Text('发送到…'),
                      ),
                    ],
                  )
                else
                  ...actions,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
