import 'sensitive.dart';

import 'dart:convert';
import 'dart:io';

import 'share_inbox.dart';
import 'item_card.dart';
import 'space_search.dart';
import 'space_index.dart';
import 'receive_center.dart';
import 'directories.dart'
    show
        DirectoryService,
        previewFile,
        SyncCenter,
        folders,
        visibleName,
        SyncPlan;

import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'input_fields.dart';

import 'conversations.dart';
import 'lan.dart';
import 'file_manager.dart';
import 'tool_registry.dart';

import 'tool_center.dart';

part 'library_cards.dart';
part 'replica_cards.dart';

class InformationCenter extends StatefulWidget {
  const InformationCenter(
    this.book,
    this.lan,
    this.directories,
    this.peers,
    this.center,
    this.manage,
    this.sendFile, {
    this.devices,
    this.searchFocus,
    this.onSearch,
    this.onInbox,
    this.initialFilter = '全部',
    this.inbox,
    this.compact = false,
    this.shortcutsOnly = false,
    this.transfers = const [],
    this.transferTile,
    this.onOpen,
    super.key,
  });
  final Widget? devices;
  final FocusNode? searchFocus;
  final ValueChanged<String>? onSearch;
  final VoidCallback? onInbox;
  final String initialFilter;
  final ShareInbox? inbox;
  final bool compact, shortcutsOnly;
  final List<Transfer> transfers;
  final Widget Function(Transfer)? transferTile;
  final ValueChanged<Topic>? onOpen;
  final Conversations book;
  final Lan? lan;
  final DirectoryService? directories;
  final List<Peer> peers;
  final VoidCallback center, manage;
  final ValueChanged<Peer> sendFile;
  @override
  State<InformationCenter> createState() => _InformationCenterState();
}

class _InformationCenterState extends State<InformationCenter> {
  Information get info => widget.book.info;
  Iterable<Peer> get online =>
      info.ranked(widget.peers.where((p) => p.connected && p.trusted));
  String filter = '全部', query = '', device = '';
  // Peer updates rebuild this view even when the search has not changed.
  final _topicHits =
      Expando<
        ({
          String query,
          String title,
          int count,
          Turn? last,
          String? answer,
          bool hit,
        })
      >();
  bool _matchesConversation(Topic topic, String q) {
    final last = topic.messages.lastOrNull;
    final cached = _topicHits[topic];
    if (cached != null &&
        cached.query == q &&
        cached.title == topic.title &&
        cached.count == topic.messages.length &&
        cached.last == last &&
        cached.answer == last?.answer) {
      return cached.hit;
    }
    final hit =
        topic.title.toLowerCase().contains(q) ||
        topic.messages.any(
          (m) =>
              m.question.toLowerCase().contains(q) ||
              m.answer.toLowerCase().contains(q),
        );
    _topicHits[topic] = (
      query: q,
      title: topic.title,
      count: topic.messages.length,
      last: last,
      answer: last?.answer,
      hit: hit,
    );
    return hit;
  }

  String category = '', archive = '', period = '全部时间';
  void changePeriod(String value) => setState(() {
    period = value;
    selected.clear();
  });
  void changeArchive(String value) => setState(() {
    archive = value;
    selected.clear();
  });

  String libraryPane = '已收藏';
  void switchLibrary(String value) => setState(() {
    libraryPane = value;
    category = '';
    device = '';
    selected.clear();
  });

  final selected = <String>{};
  String source(String id) =>
      widget.peers.where((p) => p.id == id).firstOrNull?.displayName ??
      info.library.links[id]?.name ??
      DeviceNames.text(id);

  Future<void> classify(Set<String> ids) async {
    String label = '';
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('设置分类'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const ValueKey('新分类'),
              maxLength: 32,
              decoration: const InputDecoration(hintText: '输入分类名称'),
              onChanged: (s) => label = s,
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final v in info.categories)
                  ActionChip(
                    label: Text(v),
                    onPressed: () => Navigator.pop(ctx, v),
                  ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ''),
            child: const Text('移除分类'),
          ),
          FilledButton(
            onPressed: () {
              if (label.trim().isNotEmpty) Navigator.pop(ctx, label.trim());
            },
            child: const Text('保存分类'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    info.classify(ids, choice);
    setState(() {
      selected.clear();
      category = '';
    });
  }

  final search = TextEditingController();
  String stamp(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms).toString().substring(5, 16);
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  void notice(String label) {
    if (mounted) {
      showAppNotice(context, label);
    }
  }

  Future<void> compose([String initial = '']) async {
    String draft = initial;
    bool image = false;
    final form = GlobalKey<FormFieldState<String>>();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(initial.isEmpty ? '快速记录' : '编辑副本'),
        scrollable: true,
        content: TextFormField(
          initialValue: initial,
          key: form,
          validator: (s) {
            if (s == null ||
                s.trim().isEmpty ||
                utf8.encode(s).length > 65536) {
              return '请输入 64 KiB 以内的内容';
            }
            if (sensitiveText(s)) return '请移除敏感信息后再保存';
            return null;
          },
          autofocus: true,
          minLines: 3,
          maxLines: 8,
          onChanged: (v) => draft = v,
          decoration: const InputDecoration(hintText: '输入文本或链接'),
        ),
        actions: [
          if (initial.isEmpty)
            IconButton(
              tooltip: '保存本机图片',
              icon: const Icon(Icons.image_outlined),
              onPressed: () {
                image = true;
                Navigator.pop(ctx);
              },
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(ctx, draft);
            },
            child: const Text('保存信息'),
          ),
        ],
      ),
    );
    if (mounted && image) {
      await quickImage();
      return;
    }
    if (!mounted || result == null) return;
    clearFilters();
    info.add(result);
    notice('已保存到本机');
  }

  void clearFilters() {
    setState(() {
      libraryPane = '已收藏';
      filter = '全部';
      archive = '';
      period = '全部时间';
      category = '';
      device = '';
      query = '';
      search.clear();
      selected.clear();
    });
  }

  Future<Peer?> target({bool files = false}) async {
    final candidates = files
        ? info.ranked(widget.peers.where((p) => p.trusted))
        : online;
    if (candidates.isEmpty) {
      widget.manage();
      return null;
    }
    return showDialog<Peer>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('选择接收设备'),
        children: [
          for (final p in candidates)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, p),
              child: Text(
                p.connected ? p.displayName : '上线后发送给 ${p.displayName}',
              ),
            ),
        ],
      ),
    );
  }

  Future<void> forward(SharedItem i) async {
    final p = await target(files: i.file != null);
    if (!mounted || p == null) return;
    final t = i.file;
    if (t == null) {
      try {
        await widget.directories!.sendNote(p, i.body);
        notice('已发送到对方信息空间');
      } catch (e) {
        notice(e is String ? e : '未能发送');
      }
      return;
    }
    final service = widget.lan;
    if (service == null ||
        !t.incoming ||
        !i.localImage && !RegExp(r'^[0-9a-f]{64}$').hasMatch(t.id)) {
      return;
    }
    if (t.directory) {
      final q = widget.inbox;
      if (q != null) {
        await q.stageBatch(
          p,
          [
            {
              'tree': true,
              'name': t.name,
              'file': Directory('${service.path}/inbox/${t.id}.tree'),
              'token': q.token(),
              'size': t.size,
              'count': t.tree?['count'],
            },
          ],
          move: false,
          internet: q.internetEnabled,
        );
      }
      return;
    }
    await widget.inbox?.stage(
      p,
      i.localImage
          ? File('${File(service.path).parent.path}/images/${i.id}')
          : File('${service.path}/inbox/${t.id}.data'),
      t.name,
      internet: widget.inbox!.internetEnabled,
    );
  }

  Future<void> remove(Set<String> ids) async {
    final images = info.items
        .where((i) => i.localImage && ids.contains(i.id))
        .toList();
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除 ${ids.length} 条记录？'),
        content: Text(
          images.isEmpty
              ? '仅删除本机信息中心记录，保留收件箱文件和其他设备上的内容。'
              : '同时删除快速记录的本机图片副本。原图和收件箱文件保留。',
        ),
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
    if (yes == true && mounted) {
      if (images.isNotEmpty) {
        try {
          final dir = await Lan.dataDirectory();
          for (final image in images) {
            final file = File('$dir/images/${image.id}');
            if (await file.exists()) await file.delete();
          }
        } catch (_) {
          notice('图片删除失败');
          return;
        }
        if (!mounted) return;
      }
      info.remove(ids);
      setState(selected.clear);
    }
  }

  void select(SharedItem i) => setState(() {
    if (!selected.add(i.id)) selected.remove(i.id);
  });
  Future<void> preview(SharedItem item) async {
    final t = item.file;
    File? file;
    String? body;
    if (t != null && t.incoming) {
      try {
        if (t.status != 'complete' ||
            !item.localImage && !RegExp(r'^[0-9a-f]{64}$').hasMatch(t.id)) {
          throw '无效收件记录';
        }
        final dir = await Lan.dataDirectory();
        if (t.directory) {
          if (mounted) {
            await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    FolderView('$dir/lan/inbox/${t.id}.tree', t.name),
              ),
            );
          }
          return;
        }
        file = item.localImage
            ? File('$dir/images/${item.id}')
            : File('$dir/lan/inbox/${t.id}.data');
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file ||
            await file.length() != t.size) {
          throw '文件缺失或已变化';
        }
        if (item.kind != '图片') {
          if (Lan.systemDocument(t.name)) {
            if (await Lan.openDocument(t) != true) throw '没有可用的查看器，请另存后打开';
            return;
          }
          final data = await previewFile(file, t.name);
          body = data['text'];
          if (data['truncated'] == true) {
            body = '$body\n… 仅显示前 32 KiB，请另存查看完整文件';
          }
        }
      } catch (e) {
        notice(
          e is String ? e.replaceAll('请下载后查看', '请另存后打开') : '无法打开文件，请尝试另存为',
        );
        return;
      }
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          file == null ? item.kind : item.body,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (file != null && item.kind == '图片')
              InteractiveViewer(
                child: Image.file(
                  file,
                  cacheWidth: 1440,
                  errorBuilder: (_, _, _) => const Text('无法打开图片'),
                ),
              )
            else
              SelectableText(body ?? item.body),
            if (t != null) Text(sizeText(t.size)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  bool get home => !widget.compact && widget.searchFocus == null;
  List<SharedItem> inboxItems = [];
  String? inboxError;
  @override
  void initState() {
    super.initState();
    filter = widget.initialFilter;
    if (!widget.compact && widget.inbox != null) loadInbox();
  }

  Future<void> loadInbox() async {
    try {
      final dir = await Lan.dataDirectory();
      final entries = await receipts('$dir/lan/inbox');
      if (!mounted) return;
      setState(() {
        inboxItems = [
          for (final r in entries)
            SharedItem(
              r.t.id,
              r.t.name,
              r.t.directory
                  ? '文件夹'
                  : r.type == '图片'
                  ? '图片'
                  : '文件',
              r.t.peer,
              r.date.millisecondsSinceEpoch,
              file: r.t,
            ),
        ];
        info.hydrate(inboxItems);
      });
    } catch (_) {
      if (mounted) setState(() => inboxError = '收件箱暂不可用');
    }
  }

  Future<void> quickImage() async {
    File? staged;
    try {
      final dir = await Lan.dataDirectory();
      final pick = await Lan.pick();
      if (pick == null) return;
      final String token = pick['token'], name = pick['name'];
      if (!RegExp(r'^[a-zA-Z0-9-]{1,64}$').hasMatch(token)) throw '无效图片';
      staged = File('$dir/lan/outbox/$token');
      if (!visibleName(name) ||
          fileType(name, false) != '图片' ||
          name.toLowerCase().endsWith('.bmp')) {
        throw '请选择 PNG、JPEG、GIF 或 WebP 图片';
      }
      final size = await staged.length();
      if (size > 16 << 20) throw '快速记录支持 16 MiB 以内的图片';
      await previewFile(staged, name);
      final id = 'image-$token';
      final dst = File('$dir/images/$id');
      await dst.parent.create(recursive: true);
      if (!mounted) return;
      await staged.rename(dst.path);
      staged = null;
      final t = Transfer({
        'id': id,
        'name': name,
        'incoming': true,
        'peer': '',
        'size': size,
        'done': size,
        'status': 'complete',
      });
      info.items.insert(
        0,
        SharedItem(
          id,
          name,
          '图片',
          '',
          DateTime.now().millisecondsSinceEpoch,
          file: t,
        ),
      );
      await info.save();
      notice('图片已保存到本机');
    } catch (e) {
      notice(e is String ? e : '未能保存图片');
    } finally {
      if (staged != null && await staged.exists()) await staged.delete();
    }
  }

  Future<void> openLink(String value) async {
    final url = Uri.tryParse(value.trim());
    if (url == null ||
        !['http', 'https'].contains(url.scheme) ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty) {
      notice('无法打开此链接');
      return;
    }
    try {
      if (await folders.invokeMethod<bool>('openLink', url.toString()) !=
          true) {
        throw '无法打开';
      }
    } catch (_) {
      notice('无法打开链接，请复制到浏览器');
    }
  }

  Widget card(SharedItem i, {bool receiptOnly = false, SpaceGroup? group}) {
    final t = i.file;
    final date = stamp(i.time);
    final origin = i.peer.isEmpty
        ? '本机'
        : '${i.outgoing ? "发往" : "来自"} ${source(i.peer)}';
    final normal = selected.isEmpty;
    final libraryView = !widget.compact && !home && filter == '收藏';
    return ItemCard(
      kind: i.kind,
      body: i.body,
      clip: i.clip,
      category: i.category,
      origin: group != null && group.copies > 1
          ? '本机 · 共 ${group.copies} 份'
          : receiptOnly
          ? '收件箱 · $origin'
          : origin,
      details: t == null
          ? date
          : '$date · ${sizeText(t.size)}${t.resumed > 0 ? " · 已复用 ${sizeText(t.resumed)}" : ""}',
      onTap: () => normal || receiptOnly ? preview(i) : select(i),
      onSelect: receiptOnly ? null : () => select(i),
      trailing: [
        if (normal && i.star && i.pinned && !libraryView)
          const Icon(Icons.push_pin, size: 16),
        if (normal && libraryView && i.star)
          IconButton(
            tooltip: i.pinned ? '取消置顶' : '置顶',
            icon: Icon(
              i.pinned ? Icons.push_pin : Icons.push_pin_outlined,
              size: 18,
            ),
            onPressed: () {
              info.pin(i);
            },
          ),
        if (normal && !widget.compact && !receiptOnly && !home)
          IconButton(
            tooltip: '设置分类',
            onPressed: () => classify({i.id}),
            icon: const Icon(Icons.label_outline, size: 20),
          ),
        if (!normal && !receiptOnly)
          Checkbox(value: selected.contains(i.id), onChanged: (_) => select(i))
        else
          IconButton(
            tooltip: i.star
                ? '取消收藏'
                : libraryView && i.removed
                ? '恢复收藏'
                : '收藏',
            onPressed: () {
              if (receiptOnly && !info.items.any((e) => e.id == i.id)) {
                info.items.add(i);
                info.items.sort((a, b) => b.time.compareTo(a.time));
              }
              info.favorite(i);
            },
            icon: Icon(i.star ? Icons.star : Icons.star_border, size: 21),
          ),
      ],
      actions: !normal
          ? []
          : [
              if (group != null && (group.copies > 1 || t != null))
                replicaButton(group),
              if (i.kind == '链接')
                IconButton(
                  tooltip: '打开链接',
                  onPressed: () => openLink(i.body),
                  icon: const Icon(Icons.open_in_new, size: 19),
                ),
              if (t == null) ...[
                if (!home)
                  IconButton(
                    tooltip: '编辑副本',
                    onPressed: () => compose(i.body),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                  ),
                IconButton(
                  tooltip: '复制内容',
                  onPressed: () => copyItemText(i.body, notice),
                  icon: const Icon(Icons.copy, size: 18),
                ),
              ],
              if (t != null && t.incoming) ...[
                IconButton(
                  tooltip: '打开文件',
                  onPressed: () => preview(i),
                  icon: const Icon(Icons.open_in_new, size: 19),
                ),
                if (!i.localImage)
                  IconButton(
                    tooltip: '另存为',
                    onPressed: () async {
                      try {
                        await Lan.exportFile(t);
                      } catch (_) {
                        notice('无法导出文件');
                      }
                    },
                    icon: const Icon(Icons.save_alt, size: 19),
                  ),
              ],
              if (t == null || t.incoming)
                IconButton(
                  tooltip: '转发',
                  onPressed: () => forward(i),
                  icon: const Icon(Icons.forward_outlined, size: 20),
                ),
              if (!home && !receiptOnly)
                IconButton(
                  tooltip: '删除记录',
                  onPressed: () => remove({i.id}),
                  icon: const Icon(Icons.delete_outline, size: 19),
                ),
            ],
    );
  }

  Widget syncCard(
    SyncPlan plan,
    String path,
    String kind,
    String hash,
    int size,
  ) {
    final sync = widget.directories!.sync;
    void task() => Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(plan.name)),
          body: ListView(children: [SyncCenter(sync, peerId: plan.peer)]),
        ),
      ),
    );
    Future<void> use(bool send) async {
      final targetPeer = send ? await target(files: true) : null;
      if (!mounted || send && targetPeer == null) return;
      if (sync.closed ||
          sync.plans[plan.id] != plan ||
          plan.rows[path]?['hash'] != hash ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
        notice('同步快照已变化');
        return;
      }
      final src = File('${sync.objects(plan).path}/$hash');
      final name = path.split('/').last;
      try {
        if (await FileSystemEntity.type(src.path, followLinks: false) !=
                FileSystemEntityType.file ||
            await src.length() != size) {
          throw '快照暂不可用';
        }
        if (!mounted) return;
        if (send) {
          await widget.inbox?.stage(
            targetPeer!,
            src,
            name,
            internet: widget.inbox!.internetEnabled,
          );
        } else {
          await showLocal(context, src.path, name);
        }
      } catch (_) {
        notice('请等待同步完成后重试');
      }
    }

    return ItemCard(
      kind: kind,
      body: path,
      origin: '同步快照 · ${plan.name}',
      details: hash == 'dir' ? '目录' : sizeText(size),
      onTap: hash == 'dir' ? task : () => use(false),
      actions: [
        IconButton(
          tooltip: '查看同步任务',
          onPressed: task,
          icon: const Icon(Icons.sync),
        ),
        if (hash != 'dir')
          IconButton(
            tooltip: '转发',
            onPressed: () => use(true),
            icon: const Icon(Icons.forward_outlined),
          ),
      ],
    );
  }

  Widget shortcuts() {
    Widget action(IconData icon, String name, VoidCallback onTap) => Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            children: [
              Icon(icon, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 6),
              Text(name, style: const TextStyle(fontSize: 13)),
            ],
          ),
        ),
      ),
    );
    return Row(
      children: [
        action(Icons.edit_outlined, '快速记录', () => compose()),
        action(Icons.send_outlined, '发文件', () async {
          final p = await target(files: true);
          if (mounted && p != null) widget.sendFile(p);
        }),
        action(Icons.star_border, '收藏', () => widget.onSearch?.call('收藏')),
        action(Icons.inbox_outlined, '收件箱', () => widget.onInbox?.call()),
      ],
    );
  }

  Future<void> moreTools() async {
    final svc = widget.directories;
    final page = await showDialog<Widget>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('文件工具'),
        children: [
          ListTile(
            leading: const Icon(Icons.folder_open),
            title: const Text('文件管理'),
            onTap: () => Navigator.pop(ctx, FileManager(svc, widget.center)),
          ),
          ListTile(
            leading: const Icon(Icons.folder_copy_outlined),
            title: const Text('文件夹同步'),
            onTap: svc == null
                ? null
                : () => Navigator.pop(ctx, SyncCenter(svc.sync)),
          ),
        ],
      ),
    );
    if (mounted && page != null) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.shortcutsOnly) return shortcuts();
    final c = Theme.of(context).colorScheme;
    final live = widget.peers
        .where(
          (p) =>
              p.connected &&
              p.trusted &&
              p.clipboard != 'block' &&
              widget.book.tools.canSync(p.id, p.session),
        )
        .length;
    final rows = <({int time, Widget Function() build})>[];
    final origins = <String>{};
    final categories = <String>{};
    var grouped = const <SpaceGroup>[];
    final local = <SharedItem>[];
    final remote = <RemoteSource>[];
    final archives = <String>{};
    final now = DateTime.now();
    final cutoff = switch (period) {
      '今天' => DateTime(now.year, now.month, now.day).millisecondsSinceEpoch,
      '近 7 天' => now.subtract(const Duration(days: 7)).millisecondsSinceEpoch,
      '近 30 天' => now.subtract(const Duration(days: 30)).millisecondsSinceEpoch,
      _ => 0,
    };
    bool visible(String kind, String body, int time) {
      final tag = archiveOf(kind, body);
      archives.add(tag);
      return (archive.isEmpty || tag == archive) && time >= cutoff;
    }

    bool matches(String peer, String body) {
      if (peer.isNotEmpty) origins.add(peer);
      return (device.isEmpty || device == peer) &&
          body.toLowerCase().contains(query.toLowerCase());
    }

    final libraryView = !home && !widget.compact && filter == '收藏';
    final term = ItemQuery(
      query,
      libraryView && libraryPane != '已收藏' ? '全部' : filter,
    );
    int cachedCount = 0;
    {
      for (final i in info.items) {
        if (i.peer.isNotEmpty) origins.add(i.peer);
        if (!widget.compact && i.category.isNotEmpty) {
          categories.add(i.category);
        }
      }
      final matches = info.search(
        term,
        device: device,
        category: category,
        activity: widget.compact,
      );
      if (widget.compact) {
        for (final i in matches) {
          rows.add((time: i.time, build: () => card(i)));
        }
      } else {
        if (!libraryView || libraryPane == '已移出' || libraryPane == '已收藏') {
          for (final i in matches) {
            if (libraryView && libraryPane == '已移出' && (!i.removed || i.star)) {
              continue;
            }
            if (visible(i.kind, i.body, i.time)) local.add(i);
          }
        }
        if (!libraryView) {
          for (final link in info.library.links.values) {
            origins.add(link.peer);
            if (device.isNotEmpty && device != link.peer) continue;
            for (final copy in link.entries.values) {
              if (copy.category.isNotEmpty) categories.add(copy.category);
              if (category.isNotEmpty && copy.category != category ||
                  !copy.matches(term)) {
                continue;
              }

              if (visible(copy.kind, copy.body, copy.time)) {
                remote.add((link: link, copy: copy));
              }
            }
          }
        }
        if (!libraryView && category.isEmpty) {
          final indexed = {
            for (final i in info.items)
              if (i.file != null) i.id,
          };
          for (final i in inboxItems) {
            origins.add(i.peer);
            if (!indexed.contains(i.id) &&
                (device.isEmpty || device == i.peer) &&
                term.accepts(i) &&
                visible(i.kind, i.body, i.time)) {
              local.add(i);
            }
          }
        }
        grouped = workspaceGroups(local, remote);
        cachedCount = grouped.where((g) => g.local.isEmpty).length;
      }
      if (!widget.compact &&
          !libraryView &&
          category.isEmpty &&
          archive.isEmpty &&
          cutoff == 0) {
        final sync = widget.directories?.sync;
        if (sync != null &&
            (device.isEmpty || device == 'local') &&
            (query.trim().isNotEmpty || ['文件', '文件夹', '图片'].contains(filter))) {
          for (final plan in sync.plans.values) {
            for (final row in plan.rows.values) {
              final String hash = row['hash'], path = row['path'];
              if (hash.isEmpty) continue;
              final kind = hash == 'dir'
                  ? '文件夹'
                  : fileType(path, false) == '图片'
                  ? '图片'
                  : '文件';
              if (filter != '全部' && filter != '文件' && filter != kind) continue;
              final name = ('${plan.name}/$path').toLowerCase();
              if (!term.words.every(name.contains)) continue;
              rows.add((
                time: 0,
                build: () => syncCard(plan, path, kind, hash, row['size']),
              ));
            }
          }
        }
      }
    }
    if (!widget.compact &&
        widget.onOpen != null &&
        query.trim().isNotEmpty &&
        filter == '全部' &&
        device.isEmpty &&
        category.isEmpty &&
        archive.isEmpty) {
      for (final t in widget.book.topics) {
        if (widget.book.replica.archived(t)) continue;
        final time = t.messages.lastOrNull?.time ?? 0;
        if (time < cutoff) continue;
        if (_matchesConversation(t, query.toLowerCase())) {
          rows.add((
            time: time,
            build: () => ListTile(
              leading: const Icon(Icons.chat_bubble_outline),
              title: Text(
                DeviceNames.present(t.title, mentions: true),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text('对话 · ${stamp(time)}'),
              onTap: () => widget.onOpen?.call(t),
            ),
          ));
        }
      }
    }
    if (widget.compact) {
      for (final r in widget.book.tools.records) {
        final title = ToolSpec.byId(r.tool)?.title ?? '权限审批';
        if (matches(r.peer, '$title ${r.outcome}') &&
            (filter == '全部' || filter == '审批')) {
          rows.add((
            time: r.time,
            build: () => ListTile(
              leading: const Icon(Icons.verified_user_outlined),
              title: Text(title),
              subtitle: Text('${eventLabel(r)} · ${stamp(r.time)}'),
              onTap: widget.center,
            ),
          ));
        }
      }
      for (final topic in widget.book.topics) {
        for (final turn in topic.messages.where((m) => m.tool.isNotEmpty)) {
          final tool = ToolSpec.byId(turn.toolName)?.title ?? '助手操作';
          if (matches(turn.target, '$tool ${topic.title}') &&
              (filter == '全部' || filter == '助手')) {
            rows.add((
              time: turn.time,
              build: () => ListTile(
                leading: const Icon(Icons.auto_awesome_outlined),
                title: Text(
                  topic.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text('$tool · ${turn.label} · ${stamp(turn.time)}'),
                onTap: () => widget.onOpen?.call(topic),
              ),
            ));
          }
        }
      }
      for (final t in widget.transfers.where(
        (v) =>
            !v.active &&
            v.status != 'complete' &&
            (widget.compact || filter == '传输'),
      )) {
        if (matches(t.peer, t.name) && (filter == '全部' || filter == '传输')) {
          rows.add((
            time: t.active ? 0x7fffffffffffffff : info.failedAt[t.id] ?? 0,
            build: () => widget.transferTile!(t),
          ));
        }
      }
    }
    if (widget.compact) rows.sort((a, b) => b.time.compareTo(a.time));
    final count = grouped.length + rows.length;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 30),
          itemCount: 1 + count,
          itemBuilder: (context, n) {
            if (n > 0) {
              return n <= grouped.length
                  ? groupCard(grouped[n - 1])
                  : rows[n - 1 - grouped.length].build();
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (home) ...[
                  Material(
                    color: c.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(16),
                    child: ListTile(
                      key: const ValueKey('global-search'),
                      leading: const Icon(Icons.search),
                      title: const Text(
                        '搜索文件、文本、链接…',
                        style: TextStyle(fontSize: 15),
                      ),
                      trailing: Platform.isMacOS ? const Text('⌘ K') : null,
                      onTap: () => widget.onSearch?.call('全部'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  shortcuts(),
                  if (widget.devices != null) widget.devices!,
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '最近共享',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      TextButton(
                        onPressed: () => widget.onSearch?.call('全部'),
                        child: const Text('查看全部'),
                      ),
                      IconButton(
                        tooltip: '文件工具',
                        onPressed: moreTools,
                        icon: const Icon(Icons.folder_open),
                      ),
                    ],
                  ),
                ],
                if (!home) ...[
                  if (filter == '剪贴板')
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('本机剪贴板历史'),
                      subtitle: Text(
                        live > 0
                            ? '本次连接会同步并保存新文本。关闭同步请前往审批中心。'
                            : '仅记录开启后可读取的新文本，最多 200 条，收藏除外。',
                      ),
                      value: info.history,
                      onChanged: info.toggle,
                    ),
                  SearchInput(
                    fieldKey: const ValueKey('信息搜索'),
                    controller: search,
                    focusNode: widget.searchFocus,
                    autofocus: widget.searchFocus != null && filter == '全部',
                    onSubmitted: (_) => FocusScope.of(context).unfocus(),
                    onChanged: (s) => setState(() {
                      query = s;
                      selected.clear();
                    }),
                    hint: widget.compact ? '搜索活动记录' : '搜索对话、内容、文件名或分类',
                    trailing: IconButton(
                      tooltip: '来源筛选',
                      icon: Icon(
                        Icons.tune,
                        color: device.isEmpty ? null : c.primary,
                      ),
                      onPressed: () async {
                        final v = await showDialog<String>(
                          context: context,
                          builder: (ctx) => SimpleDialog(
                            title: const Text('按设备筛选'),
                            children: [
                              for (final id in [
                                '',
                                if (!widget.compact) 'local',
                                ...origins,
                              ])
                                SimpleDialogOption(
                                  onPressed: () => Navigator.pop(ctx, id),
                                  child: Text(
                                    id.isEmpty
                                        ? '所有设备'
                                        : id == 'local'
                                        ? '本机'
                                        : source(id),
                                  ),
                                ),
                            ],
                          ),
                        );
                        if (mounted && v != null) {
                          setState(() {
                            device = v;
                            selected.clear();
                          });
                        }
                      },
                    ),
                  ),
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final label
                            in widget.compact
                                ? [
                                    '全部',
                                    '传输',
                                    '审批',
                                    '助手',
                                    '剪贴板',
                                    '收藏',
                                    '链接',
                                    '文本',
                                    '图片',
                                    '文件',
                                  ]
                                : spaceKinds.keys)
                          Padding(
                            padding: const EdgeInsets.only(right: 7),
                            child: ChoiceChip(
                              label: Text(label),
                              selected: filter == label,
                              onSelected: (_) => setState(() {
                                libraryPane = "已收藏";
                                filter = label;
                                archive = '';
                                period = '全部时间';
                                selected.clear();
                              }),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (libraryView) libraryHeader(),
                  if (!widget.compact &&
                      !libraryView &&
                      widget.directories != null)
                    SpaceSearch(
                      widget.directories!,
                      query,
                      filter,
                      forward,
                      permissions: widget.center,
                      preview: preview,
                      openLink: openLink,
                    ),
                  if (inboxError != null) Text(inboxError!),
                  if (!widget.compact &&
                      (categories.isNotEmpty || device.isNotEmpty))
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          if (device.isNotEmpty)
                            InputChip(
                              label: Text(
                                device == 'local' ? '本机' : source(device),
                              ),
                              onDeleted: () => setState(() {
                                device = '';
                                selected.clear();
                              }),
                            ),
                          for (final label in (categories.toList()..sort()))
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: FilterChip(
                                selected: category == label,
                                label: Text('# $label'),
                                onSelected: (on) => setState(() {
                                  category = on ? label : '';
                                  selected.clear();
                                }),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
                if (!widget.compact && !libraryView)
                  archiveBar(archives, grouped),
                if (!home || selected.isNotEmpty)
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          selected.isEmpty
                              ? widget.compact
                                    ? '时间线 · $count'
                                    : cachedCount == 0
                                    ? '本机 · $count'
                                    : '本机 ${count - cachedCount} · 设备索引 $cachedCount'
                              : '已选 ${selected.length} 项',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      if (selected.isNotEmpty) ...[
                        if (!widget.compact)
                          IconButton(
                            tooltip: '批量分类',
                            onPressed: () => classify({...selected}),
                            icon: const Icon(Icons.label_outline),
                          ),
                        TextButton(
                          onPressed: () => remove({...selected}),
                          child: const Text('删除'),
                        ),
                        TextButton(
                          onPressed: () => setState(selected.clear),
                          child: const Text('取消'),
                        ),
                      ] else if (query.isNotEmpty ||
                          device.isNotEmpty ||
                          archive.isNotEmpty ||
                          period != '全部时间' ||
                          category.isNotEmpty ||
                          filter != '全部')
                        TextButton(
                          onPressed: clearFilters,
                          child: const Text('清除筛选'),
                        )
                      else
                        const SizedBox(height: 52),
                    ],
                  ),
                if (count == 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 34),
                    child: Center(
                      child: Text(
                        filter == '全部' && query.isEmpty && device.isEmpty
                            ? widget.compact
                                  ? '共享内容、传输和审批记录会显示在这里'
                                  : '保存文本或链接，收到的文件也会出现在这里'
                            : '没有匹配的记录',
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
