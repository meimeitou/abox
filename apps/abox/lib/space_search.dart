import 'dart:async';
import 'dart:convert';

import 'item_card.dart';
import 'file_manager.dart';
import 'receive_center.dart' show fileType;

import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'conversations.dart';
import 'directories.dart';
import 'lan.dart';
import 'space_index.dart';

class SpaceSearch extends StatefulWidget {
  const SpaceSearch(
    this.service,
    this.query,
    this.filter,
    this.forward, {
    required this.preview,
    required this.permissions,
    required this.openLink,
    super.key,
  });
  final DirectoryService service;
  final VoidCallback permissions;
  final Future<void> Function(SharedItem) preview;
  final Future<void> Function(String) openLink;
  final String query, filter;
  final Future<void> Function(SharedItem) forward;
  @override
  State<SpaceSearch> createState() => _SpaceSearchState();
}

class _Results {
  _Results(this.peer, {this.root});
  final Entry? root;
  bool truncated = false;
  int offset = 0;
  final Peer peer;
  final rows = <Entry>[];
  String? error;
  bool busy = false, more = false;
  VoidCallback? abort;
}

class _SpaceSearchState extends State<SpaceSearch>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  bool directories = false;
  String get filter => widget.filter;
  bool get filesAllowed =>
      ['全部', '图片', '文件', '文件夹'].contains(filter) &&
      widget.query.trim().isNotEmpty;
  bool expanded = false;
  @override
  void didUpdateWidget(SpaceSearch old) {
    super.didUpdateWidget(old);
    if (widget.query != old.query ||
        widget.filter != old.filter ||
        widget.service != old.service) {
      reset();
      if (!filesAllowed) directories = false;
      if (widget.service != old.service) selected.clear();
    }
  }

  final selected = <String>{};
  final results = <_Results>[];
  final loading = <Entry>{};
  final saved = <Entry, SharedItem>{};
  DirectoryService get svc => widget.service;
  Information get info => svc.book.info;
  List<Peer> get devices => info.ranked(svc.online);
  bool live(Peer p) =>
      svc.online.any((v) => v.id == p.id && v.session == p.session);
  void reset() {
    for (final group in results) {
      group.abort?.call();
    }
    results.clear();
    saved.clear();
    loading.clear();
  }

  @override
  void dispose() {
    reset();

    super.dispose();
  }

  void notice(String text) {
    if (mounted) {
      showAppNotice(context, text);
    }
  }

  void submit() {
    FocusScope.of(context).unfocus();
    if (!validSpaceTerm(widget.query.trim(), filter)) {
      notice('输入 256 字节以内的非敏感关键词，或选择一类内容');
      return;
    }
    final peers = devices.where((p) => selected.contains(p.id)).toList();
    if (peers.isEmpty) {
      notice('请先选择在线设备');
      return;
    }
    setState(() {
      reset();
      results.addAll(
        peers.map(
          (p) => _Results(p, root: directories ? <String, dynamic>{} : null),
        ),
      );
    });
    for (final g in results) {
      unawaited(fetch(g));
    }
  }

  Future<void> fetch(_Results g) async {
    if (g.busy) return;
    setState(() {
      g.busy = true;
      g.error = null;
    });
    try {
      final roots = g.root != null && g.root!.isEmpty;
      final response = await svc.request(g.peer, {
        'action': roots
            ? 'roots'
            : g.root == null
            ? 'space'
            : 'search',
        'root': roots ? '' : g.root?['id'] ?? spaceKinds[filter],
        'query': roots ? '' : widget.query.trim(),
        'path': <String>[],
        'offset': g.offset,
      }, onCancel: (f) => g.abort = f);
      if (!mounted || !results.contains(g) || !live(g.peer)) return;
      final entries = (response['rows'] as List).cast<Entry>();
      g.offset += entries.length;
      for (final r in entries) {
        if (g.root == null || roots) {
          g.rows.add(r);
          continue;
        }
        final kind = r['dir'] == true
            ? '文件夹'
            : fileType(r['name'], false) == '图片'
            ? '图片'
            : '文件';
        if (filter == '图片' && kind != '图片' ||
            filter == '文件夹' && kind != '文件夹') {
          continue;
        }
        g.rows.add({
          'kind': kind,
          'body': r['name'],
          'star': false,
          'clip': false,
          'category': '',
          'size': r['size'],
          'directoryRoot': g.root,
          'path': r['path'],
        });
      }
      g.more = response['more'] == true;
      g.truncated = response['truncated'] == true;
    } catch (e) {
      g.error = e is String ? e : '查询失败，请检查连接';
    } finally {
      g.abort = null;
      if (mounted && results.contains(g)) setState(() => g.busy = false);
    }
  }

  Future<void> use(
    Peer p,
    Entry r, {
    bool open = false,
    bool star = false,
    bool forward = false,
  }) async {
    if (!live(p) || !loading.add(r)) return;
    setState(() {});
    try {
      SharedItem? item = saved[r];
      if (item != null && !info.items.contains(item)) item = null;
      final root = r['directoryRoot'];
      if (item == null && root != null) {
        final reply = await svc.request(p, {
          'action': open ? 'preview' : 'download',
          'root': root['id'],
          'path': r['path'],
          'query': '',
        });
        if (open) {
          if (mounted && loading.contains(r) && live(p)) {
            await showDialog<void>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(r['body']),
                scrollable: true,
                content: reply['image'] != null
                    ? Image.memory(
                        base64Decode(reply['image']),
                        cacheWidth: 240,
                      )
                    : SelectableText(
                        reply['text'] +
                            (reply['truncated'] == true ? '\n仅显示前 32 KiB' : ''),
                      ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('关闭预览'),
                  ),
                ],
              ),
            );
          }
          return;
        }
        final t = Transfer(reply['transfer']);
        if (!t.incoming ||
            t.status != 'complete' ||
            t.peer != p.id ||
            t.directory ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(t.id)) {
          throw '下载未完成';
        }
        info.transfers([t]);
        item = info.items.where((i) => i.id == t.id).firstOrNull;
        if (item == null) throw '请在收件箱查看文件';
      } else if (item == null && r['id'] != null) {
        final reply = await svc.request(p, {
          'action': r['tree'] ? 'space_tree' : 'space_file',
          'root': r['id'],
          'path': [r['body']],
          'query': r['size'].toString(),
        });
        final id = reply['transfer']['id'];
        item = info.items.where((i) => i.id == id).firstOrNull;
        if (item == null) throw '请在收件箱查看文件';
      } else if (item == null) {
        if (forward || open) {
          item = SharedItem('', r['body'], r['kind'], p.id, 0);
        } else {
          info.add(r['body'], peer: p.id, clip: r['clip']);
          item = info.items.first;
        }
      }
      if (!mounted || !loading.contains(r) || !live(p)) return;
      if (info.items.contains(item)) {
        if (item.category.isEmpty && (r['category'] as String).isNotEmpty) {
          info.classify({item.id}, r['category']);
        }
        if (star && !item.star) info.favorite(item);
        saved[r] = item;
      }
      if (open) {
        await widget.preview(item);
      } else if (forward) {
        await widget.forward(item);
      } else {
        notice(star ? '已收藏到本机' : '已保存到本机');
      }
    } catch (e) {
      notice(e is String ? e : '操作失败，请检查版本和可用空间');
    } finally {
      loading.remove(r);
      if (mounted) setState(() {});
    }
  }

  Widget hit(Peer p, Entry r) {
    final root = r['directoryRoot'];
    final directory = root != null && r['kind'] == '文件夹';
    final file = root != null || r['id'] != null;
    final busy = loading.contains(r);
    final item = saved[r];
    final local = item != null && info.items.contains(item) ? item : null;
    final String body = r['body'];
    void open() {
      if (!live(p)) return;
      if (directory) {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => FileManager(
              svc,
              widget.permissions,
              initialPeer: p,
              initialRoot: root,
              initialPath: List<String>.from(r['path']),
            ),
          ),
        );
      } else {
        use(p, r, open: true);
      }
    }

    return ItemCard(
      kind: r['kind'],
      clip: r['clip'],
      body: body,
      category: r['category'],
      origin: p.cardName,
      onTap: open,
      busy: busy,
      details: busy
          ? '正在处理…'
          : root != null
          ? '${root["name"]}/${r["path"].join("/")}'
          : file
          ? sizeText(r['size'])
          : r['star']
          ? '对端收藏'
          : '信息空间',
      trailing: [
        if (!directory)
          IconButton(
            tooltip: '收藏到本机',
            icon: Icon(local?.star == true ? Icons.star : Icons.star_border),
            onPressed: busy || local?.star == true
                ? null
                : () => use(p, r, star: true),
          ),
      ],
      actions: directory
          ? [TextButton(onPressed: open, child: const Text('浏览目录'))]
          : [
              if (!file && r['kind'] == '链接')
                IconButton(
                  tooltip: '打开链接',
                  onPressed: () => widget.openLink(body),
                  icon: const Icon(Icons.open_in_new),
                ),
              if (!file)
                IconButton(
                  tooltip: '复制内容',
                  icon: const Icon(Icons.copy, size: 18),
                  onPressed: () => copyItemText(body, notice),
                ),
              if (file)
                IconButton(
                  tooltip: local != null
                      ? '打开文件'
                      : root != null
                      ? '预览'
                      : '下载并打开',
                  icon: const Icon(Icons.open_in_new, size: 19),
                  onPressed: busy ? null : open,
                ),
              TextButton(
                onPressed: busy || local != null ? null : () => use(p, r),
                child: Text(
                  local != null
                      ? '已保存'
                      : file
                      ? '下载'
                      : '保存到本机',
                ),
              ),
              IconButton(
                tooltip: file && local == null ? '获取并转发' : '转发',
                icon: const Icon(Icons.forward_outlined, size: 20),
                onPressed: busy ? null : () => use(p, r, forward: true),
              ),
            ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final online = expanded ? devices : const <Peer>[];
    final ids = online.map((v) => v.id).toSet();
    selected.removeWhere((id) => !ids.contains(id));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextButton.icon(
          onPressed: () {
            FocusScope.of(context).unfocus();
            setState(() {
              expanded = !expanded;
              if (!expanded) reset();
            });
          },
          icon: Icon(expanded ? Icons.expand_less : Icons.travel_explore),
          label: Text(expanded ? '收起跨设备搜索' : '跨设备搜索'),
        ),
        if (expanded) ...[
          if (online.isEmpty) const Text('暂无已配对的在线设备'),
          Wrap(
            spacing: 8,
            children: [
              for (final p in online)
                FilterChip(
                  key: ValueKey('search-${p.label}'),
                  label: Text(
                    p.cardName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  selected: selected.contains(p.id),
                  onSelected: (on) {
                    if (on && selected.length >= 4) {
                      notice('一次最多搜索 4 台设备');
                      return;
                    }
                    setState(() {
                      reset();
                      if (on) {
                        selected.add(p.id);
                      } else {
                        selected.remove(p.id);
                      }
                    });
                  },
                ),
            ],
          ),
          if (filesAllowed)
            Wrap(
              spacing: 8,
              children: [
                for (final directory in [false, true])
                  ChoiceChip(
                    label: Text(directory ? '授权目录' : '信息空间'),
                    selected: directories == directory,
                    onSelected: (_) => setState(() {
                      reset();
                      directories = directory;
                    }),
                  ),
              ],
            ),
          Text(
            directories
                ? '先获取目录清单，再点击目录按文件名搜索。'
                : '仅点击搜索才发送关键词和类型。剪贴板限对端收藏，远程文件先下载再打开或转发。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            icon: const Icon(Icons.search),
            onPressed: selected.isEmpty ? null : submit,
            label: Text(directories ? '选择授权目录' : '搜索所选设备'),
          ),
          for (final g in results) ...[
            const SizedBox(height: 12),
            Text(
              '${g.peer.cardName} · ${live(g.peer) ? g.rows.length : 0} 项',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (!live(g.peer))
              const Text('连接已变化，请重新搜索')
            else ...[
              for (final r in g.rows)
                if (g.root != null && g.root!.isEmpty)
                  ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(r['name']),
                    trailing: const Icon(Icons.search),
                    onTap: () {
                      final next = _Results(g.peer, root: r);
                      setState(() => results[results.indexOf(g)] = next);
                      fetch(next);
                    },
                  )
                else
                  hit(g.peer, r),
              if (g.busy) ...[
                const LinearProgressIndicator(),
                TextButton(
                  onPressed: () => g.abort?.call(),
                  child: const Text('取消查询'),
                ),
              ] else if (g.error != null)
                ListTile(
                  title: Text(g.error!),
                  trailing: TextButton(
                    onPressed: () => fetch(g),
                    child: const Text('重试'),
                  ),
                )
              else if (g.more)
                TextButton(onPressed: () => fetch(g), child: const Text('加载更多'))
              else if (g.rows.isEmpty)
                const Text('没有匹配的可共享内容'),
              if (g.truncated) const Text('仅搜索了部分子目录，请缩小范围'),
            ],
          ],
          const Divider(),
        ],
      ],
    );
  }
}
