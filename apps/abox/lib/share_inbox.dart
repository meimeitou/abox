import 'background_grant.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/gestures.dart' show HitTestResult;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:material_ui/material_ui.dart';

import 'directories.dart';
import 'lan.dart';
import 'file_batch.dart';
export 'file_batch.dart';

// A drop must land on a visible, connected card on the current route.
class DropCard extends StatefulWidget {
  const DropCard({super.key, required this.peer, required this.child});
  final Peer? peer;
  final Widget child;
  static final _cards = <_DropCardState>{};
  static String? locate(List? point, {bool drop = false}) {
    String? id;
    for (final card in _cards) {
      final box = card.context.findRenderObject() as RenderBox?;
      bool over = false;
      if (point != null &&
          box != null &&
          box.attached &&
          box.hasSize &&
          (card.widget.peer == null ||
              card.widget.peer!.trusted && card.widget.peer!.connected) &&
          ModalRoute.of(card.context)?.isCurrent == true) {
        final pos = Offset(
          (point[0] as num).toDouble(),
          (point[1] as num).toDouble(),
        );
        final local = box.globalToLocal(pos);
        over = box.paintBounds.contains(local);
        if (over) {
          final hit = HitTestResult();
          WidgetsBinding.instance.hitTestInView(
            hit,
            pos,
            View.of(card.context).viewId,
          );
          over = hit.path.any((entry) => entry.target == box);
        }
      }
      if (over) id = card.widget.peer?.id ?? '';
      if (card.highlight != (over && !drop)) card.setHover(over && !drop);
    }
    return id;
  }

  @override
  State<DropCard> createState() => _DropCardState();
}

class _DropCardState extends State<DropCard> {
  bool highlight = false;
  void setHover(bool value) => setState(() => highlight = value);
  @override
  void initState() {
    super.initState();
    DropCard._cards.add(this);
  }

  @override
  void dispose() {
    DropCard._cards.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DecoratedBox(
    position: DecorationPosition.foreground,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(16),
      border: highlight
          ? Border.all(color: Theme.of(context).colorScheme.primary, width: 3)
          : null,
    ),
    child: widget.child,
  );
}

// Normalize before comparing, including names from different document providers.
List<Entry> resolveNames(List<Entry> source, {bool skip = false}) {
  final rows = parseShare(jsonEncode(source));
  final used = <String>{};
  final reserved = {
    for (final row in rows)
      if (row['name'] is String) (row['name'] as String).toLowerCase(),
  };
  final result = <Entry>[];
  for (final row in rows) {
    final name = row['name'] as String?;
    if (name != null && !used.add(name.toLowerCase())) {
      if (skip) continue;
      final dot = name.lastIndexOf('.');
      final ext = dot > 0 && utf8.encode(name.substring(dot)).length < 200
          ? name.substring(dot)
          : '';
      var stem = name.substring(0, name.length - ext.length);
      for (int n = 2; ; n++) {
        final tail = ' ($n)$ext';
        while (utf8.encode(stem + tail).length > 240) {
          stem = String.fromCharCodes(stem.runes.take(stem.runes.length - 1));
        }
        final next = (stem + tail).toLowerCase();
        if (!reserved.contains(next) && used.add(next)) {
          row['name'] = stem + tail;
          break;
        }
      }
    }
    result.add(row);
  }
  return result;
}

Future<List<Entry>?> checkNames(
  BuildContext context,
  List<Entry> source,
) async {
  final renamed = resolveNames(source);
  final skipped = resolveNames(source, skip: true);
  if (renamed.length == skipped.length) return renamed;
  final keep = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('发现同名文件'),
      scrollable: true,
      content: Text(
        '本批有 ${renamed.length - skipped.length} 个重名项。自动改名会保留全部文件，跳过则只发送每组第一项。已有收件不会被覆盖。\n\n${renamed.map((r) => r["name"]).take(8).join("\n")}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('跳过重名项'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('自动改名'),
        ),
      ],
    ),
  );
  return keep == null
      ? null
      : keep
      ? renamed
      : skipped;
}

Future<void> copyTree(String source, String dest) => Isolate.run(() {
  if (FileSystemEntity.typeSync(source, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw '目录不可用';
  }
  Directory(dest).createSync();
  for (final entry in Directory(
    source,
  ).listSync(recursive: true, followLinks: false)) {
    final path = dest + entry.path.substring(source.length);
    if (entry is Directory) {
      Directory(path).createSync();
    } else if (entry is File) {
      entry.copySync(path);
    } else {
      throw '目录含符号链接';
    }
  }
});

FileSystemEntity stagedItem(Entry row, String path) =>
    row['tree'] == true ? Directory(path) : File(path);

class ShareInbox extends ChangeNotifier {
  ShareInbox(this.service, this.message, {this.onQueued});
  final VoidCallback? onQueued;
  final DirectoryService? Function() service;
  final ValueChanged<String> message;
  static const channel = MethodChannel('abox/share');
  Directory? folder;
  List<Entry> rows = [];
  bool sending = false, closed = false, reading = false, rescan = false;
  String? get target => rows.firstOrNull?['target'];
  bool get retry => rows.firstOrNull?['retry'] == true;
  final jobs = <FileBatch>[];
  final running = <FileBatch>{};
  FileBatch? get active => running.firstOrNull;
  static const slots = 3;
  // Fill one lane per online peer first, then a second for distinct names.
  List<FileBatch> schedule(
    Set<String> online,
    bool internet, {
    int limit = slots,
  }) {
    final selected = <FileBatch>[];
    // Preserve the head, manual priorities and FIFO among equally sized jobs.
    // A small file can use a spare lane without overtaking an older namesake.
    final names = <(String, String)>{};
    final overdue = DateTime.now().millisecondsSinceEpoch - 120000;
    final quick = <FileBatch>[], rest = <FileBatch>[];
    for (final j in jobs) {
      if (j.saving ||
          j.state != 'queued' ||
          !online.contains(j.target) ||
          (internet && !j.internet) ||
          running.contains(j)) {
        continue;
      }
      final key = (j.target, j.rows.first['name'].toString().toLowerCase());
      if (!names.add(key)) continue;
      final urgent =
          j.order != null ||
          (running.isEmpty && quick.isEmpty && rest.isEmpty) ||
          j.created > 0 && j.created < overdue;
      (urgent || j.total - j.bytes <= 1 << 20 ? quick : rest).add(j);
    }
    for (final cap in [1, 2]) {
      for (final j in quick.followedBy(rest)) {
        if (running.length + selected.length >= min(limit, slots)) {
          return selected;
        }
        if (selected.contains(j)) continue;
        final same = running
            .followedBy(selected)
            .where((x) => x.target == j.target);
        if (same.length >= cap ||
            same.any(
              (x) =>
                  x.rows.first['name'].toString().toLowerCase() ==
                  j.rows.first['name'].toString().toLowerCase(),
            )) {
          continue;
        }
        selected.add(j);
      }
    }
    return selected;
  }

  int get queueBytes => jobs.fold(0, (sum, j) => sum + j.total - j.sent);
  bool get filesOnly =>
      rows.isNotEmpty && rows.every((r) => r["token"] != null);
  String get summary => rows.map((e) => e['text'] ?? e['name']).join('\n');
  bool suspended = false;
  final interrupted = <FileBatch>{};
  // Only an already running transfer can bridge a temporary disconnect.
  // Never start a foreground service merely for a newly queued offline job.
  final _reconnecting = <FileBatch, Stopwatch>{};
  static const reconnectGrace = Duration(seconds: 60);
  void _pruneReconnects() {
    _reconnecting.removeWhere(
      (job, age) =>
          suspended ||
          closed ||
          job.state != 'queued' ||
          !jobs.contains(job) ||
          running.contains(job) ||
          age.elapsed >= reconnectGrace,
    );
  }

  void background() {
    if (grant.restricted) _restrict();
  }

  late final BackgroundGrant grant = BackgroundGrant(() {
    if (closed) return;
    if (grant.restricted &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      _restrict();
    }
    notifyListeners();
  });

  void _restrict() {
    suspended = true;
    interrupted.addAll(running);
    final svc = service();
    if (svc == null || svc.closed) return;
    svc.tasks.suspendBackground();
    for (final job in running) {
      final transfer = job.transfer;
      if (transfer != null && transfer.active && !job.stopping) {
        job.stopping = svc.lan.answer(transfer.id, false);
      }
    }
  }

  void resume() {
    suspended = false;
    grant.reset();
    service()?.tasks.resumeBackground();
  }

  // Send a compact snapshot. Native controls refer to durable batch IDs, never list positions.
  void syncSystem(List<Transfer> transfers, {bool disconnected = false}) {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) return;
    final incoming = transfers
        .where((t) => t.incoming && t.active && t.status != 'waiting')
        .toList();
    if (disconnected) _reconnecting.clear();
    _pruneReconnects();
    final outgoing = disconnected ? <FileBatch>[] : running.toList();
    final waiting =
        _reconnecting.isNotEmpty && outgoing.isEmpty && incoming.isEmpty;
    final total =
        outgoing.fold<int>(0, (n, j) => n + j.total) +
        incoming.fold<int>(0, (n, t) => n + t.size);
    final done =
        outgoing.fold<int>(0, (n, j) => n + j.bytes) +
        incoming.fold<int>(0, (n, t) => n + t.done);
    final hosting = !disconnected && service()?.book.execution.hosting == true;
    final taskActive = !disconnected && service()?.tasks.active != null;
    final active =
        hosting ||
        taskActive ||
        waiting ||
        outgoing.isNotEmpty ||
        incoming.isNotEmpty;
    final snapshot = {
      'active': active,
      'percent': total == 0 ? 0 : (100 * done ~/ total).clamp(0, 100),
      'label': waiting
          ? '网络中断，等待设备重新连接'
          : hosting && outgoing.isEmpty && incoming.isEmpty
          ? '正在执行远程对话'
          : taskActive && outgoing.isEmpty && incoming.isEmpty
          ? '文件任务执行中'
          : '发送 ${outgoing.length} · 接收 ${incoming.length} · ${sizeText(done)} / ${sizeText(total)}',
      if (Platform.isMacOS)
        'jobs': [
          for (final j in jobs)
            if (j.state != 'removed')
              {
                'id': j.id,
                'label': '${j.rows.first["name"]} · ${j.progress}',
                'state': j.state,
                'busy': outgoing.contains(j),
              },
        ],
    };
    final key = Platform.isAndroid
        ? '$hosting/$waiting/${snapshot['active']}/${snapshot['percent']}/${outgoing.length}/${incoming.length}/$total'
        : jsonEncode(snapshot);
    unawaited(
      grant.publish(
        active,
        key,
        () => channel.invokeMethod<bool>('progress', snapshot),
      ),
    );
  }

  void start() {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'manage') {
        final args = call.arguments as Map;
        final job = jobs.where((j) => j.id == args['id']).firstOrNull;
        if (job != null &&
            job.state == args['from'] &&
            ['paused', 'queued', 'removed'].contains(args['state'])) {
          await change(job, args['state']);
        }
        return null;
      }
      if (call.method == 'expired') {
        if (WidgetsBinding.instance.lifecycleState !=
            AppLifecycleState.resumed) {
          grant.expire();
        } else {
          resume();
        }
        return null;
      }
      if (call.method == 'hover') {
        DropCard.locate(call.arguments);
        return null;
      }
      if (call.method == 'dropTarget') {
        final id = DropCard.locate(call.arguments, drop: true);
        message(id == null ? '请拖放到在线设备卡片或助手输入框' : '正在准备分享…');
        return id;
      }
      if (call.method == 'ready') await scan();
      if (call.method == 'shareReadFailed') message('无法读取分享内容，请检查文件权限、数量和大小');
      if (call.method == 'failed') message('请检查文件夹权限、链接和空间，单项不超过 16 GiB');
      return null;
    });
  }

  @override
  void dispose() {
    closed = true;
    grant.reset();
    channel.setMethodCallHandler(null);
    super.dispose();
  }

  Future<String?> _queueRoot() async {
    if (Platform.isWindows) {
      return '${await Lan.dataDirectory()}\\share-queue';
    }
    return channel.invokeMethod<String>('root');
  }

  Future<void> scan() async {
    if (closed) return;
    if (sending || reading) {
      rescan = true;
      return;
    }
    reading = true;
    try {
      final path = await _queueRoot();
      if (path == null || closed) return;
      final root = Directory(path);
      if (!await root.exists()) return;
      await for (final dir in root.list(followLinks: false)) {
        if (dir is! Directory ||
            !RegExp(
              r'^[a-fA-F0-9-]{36}$',
            ).hasMatch(dir.uri.pathSegments.where((s) => s.isNotEmpty).last)) {
          continue;
        }
        if (jobs.any((j) => j.folder.uri == dir.uri) ||
            folder?.uri == dir.uri) {
          continue;
        }
        final journal = FileBatch.journal(dir);
        final saved = await journal.exists();
        final file = saved ? journal : File('${dir.path}/manifest.json');
        if (!await file.exists()) {
          if (DateTime.now().difference((await dir.stat()).modified).inDays >
              1) {
            await dir.delete(recursive: true);
          }
          continue;
        }
        try {
          final raw = await file.readAsString();
          final persisted = saved ? FileBatch.decode(dir, raw) : null;
          final items = persisted?.rows ?? parseShare(raw);
          if (closed) return;
          if (sending) {
            rescan = true;
            return;
          }
          if (jobs.any((j) => j.folder.uri == dir.uri)) continue;
          if (persisted != null || items.first['state'] != null) {
            if ((persisted == null && items.first['state'] is! String) ||
                items.first['target'] == null ||
                items.first['created'] is! int ||
                items.any((r) => r['token'] == null)) {
              throw const FormatException();
            }
            final job = persisted ?? FileBatch(dir, items);
            // A killed sender may leave the transport's temporary copy behind.
            for (final entry in items) {
              final stale = entry.remove('outbox');
              if (stale is String &&
                  RegExp(r'^[0-9a-f]{32}$').hasMatch(stale)) {
                final tmp = stagedItem(
                  entry,
                  '${await Lan.dataDirectory()}/lan/outbox/$stale',
                );
                if (await tmp.exists()) await tmp.delete(recursive: true);
              }
            }
            if (job.state == 'removed' ||
                DateTime.now().millisecondsSinceEpoch - job.created >
                    const Duration(days: 7).inMilliseconds) {
              await dir.delete(recursive: true);
              continue;
            }
            if (!['queued', 'paused', 'failed'].contains(job.state)) {
              throw const FormatException();
            }
            jobs.add(job);
            jobs.sort((a, b) => a.priority.compareTo(b.priority));
            notifyListeners();
            continue;
          }
          if (folder != null) continue;
          folder = dir;
          rows = items;
          notifyListeners();
        } on FormatException {
          // A damaged manifest can be the only reference to staged originals.
          message('无法读取分享记录，已保留原文件');
        }
      }
    } catch (_) {
      if (!closed) message('无法读取系统分享，请检查权限和存储空间');
    } finally {
      reading = false;
      if (rescan) {
        rescan = false;
        unawaited(scan());
      }
    }
  }

  Future<void> discard() async {
    if (sending || folder == null) return;
    try {
      await folder!.delete(recursive: true);
      folder = null;

      rows = [];
      if (!closed) {
        notifyListeners();
        await scan();
      }
    } catch (_) {
      if (!closed) message('无法清理分享副本');
    }
  }

  Future<void> choose(
    BuildContext context,
    bool internet, {
    String? only,
  }) async {
    if (sending || rows.isEmpty) return;
    final svc = service();
    final peers =
        svc?.book.info.ranked(
          (filesOnly
                  ? svc.lan.read().peers.where((p) => p.trusted)
                  : svc.online)
              .where(
                (p) =>
                    (only == null || p.id == only) &&
                    (target == null || target == p.id),
              ),
        ) ??
        <Peer>[];
    final batch = folder;
    final recipient = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(retry ? '重试剩余 ${rows.length} 项' : '分享 ${rows.length} 项'),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(summary, maxLines: 5, overflow: TextOverflow.ellipsis),
          ),
          if (internet)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('发送可能消耗蜂窝流量'),
            ),
          if (peers.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Text('请开启设备连接并等待接收设备上线。'),
            ),
          for (final peer in peers)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, peer.id),
              child: Text(
                peer.connected
                    ? '发送给 ${peer.displayName}'
                    : '上线后发送给 ${peer.displayName}',
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, ''),
            child: const Text('丢弃分享'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('稍后处理'),
          ),
        ],
      ),
    );
    if (closed || recipient == null || batch != folder || sending) return;
    if (recipient.isEmpty) {
      await discard();
      return;
    }
    if (svc == null || svc != service()) return;
    final peer = peers.singleWhere((p) => p.id == recipient);
    if (filesOnly && rows.length > 1) {
      if (!context.mounted) return;
      final selected = await checkNames(context, rows);
      if (selected == null ||
          closed ||
          sending ||
          batch != folder ||
          svc != service()) {
        return;
      }
      rows = selected;
    }
    await deliver(peer, internet: internet);
  }

  String token() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<void> persist() async {
    final temp = File('${folder!.path}/manifest.tmp');
    await temp.writeAsString(jsonEncode(rows), flush: true);
    await temp.rename('${folder!.path}/manifest.json');
  }

  // Keep the original until the receiver acknowledges it. The transport consumes its own copy.
  Future<void> stage(
    Peer peer,
    File file,
    String name, {
    bool move = false,
    bool internet = false,
  }) => stageBatch(
    peer,
    [
      {'token': token(), 'name': name, 'file': file},
    ],
    move: move,
    internet: internet,
  );

  Future<void> stageBatch(
    Peer peer,
    List<Entry> files, {
    VoidCallback? onStaged,
    bool move = true,
    bool internet = false,
  }) async {
    if (closed || sending || folder != null) {
      message('请先处理待分享内容');
      return;
    }
    sending = true;
    notifyListeners();
    Directory? dir;
    try {
      final root = await _queueRoot();
      if (closed) return;
      if (root == null) throw StateError('分享目录不可用');
      final id = token();
      final batchId =
          '${id.substring(0, 8)}-${id.substring(8, 12)}-${id.substring(12, 16)}-${id.substring(16, 20)}-${id.substring(20)}';
      dir = Directory.fromUri(Directory(root).uri.resolve(batchId));
      final items = parseShare(
        jsonEncode([
          for (final r in files)
            {
              'name': r['name'],
              'token': r['token'],
              'target': peer.id,
              if (r['tree'] == true) ...{
                'tree': true,
                'size': r['size'],
                'count': r['count'],
              },
            },
        ]),
      );
      await dir.create(recursive: true);
      for (final row in files) {
        final file = row['file'] as FileSystemEntity;
        final dest = '${dir.path}/${row["token"]}';
        if (move) {
          try {
            await file.rename(dest);
            continue;
          } on FileSystemException {
            /* Cross-volume import. */
          }
        }
        if (file is Directory) {
          await copyTree(file.path, dest);
        } else {
          await (file as File).copy(dest);
        }
      }
      if (closed) {
        await dir.delete(recursive: true);
        return;
      }
      folder = dir;
      rows = items;
      await persist();
    } catch (_) {
      folder = null;
      rows = [];
      if (dir != null && await dir.exists()) await dir.delete(recursive: true);
      if (!closed) message('无法准备分享，请检查文件和空间');
      return;
    } finally {
      sending = false;
      if (!closed) {
        notifyListeners();
        if (rescan && folder == null) {
          rescan = false;
          unawaited(scan());
        }
      }
    }
    await deliver(peer, internet: internet);
    if (folder == null && !closed) onStaged?.call();
  }

  Future<void> deliver(Peer peer, {bool internet = false}) async {
    if (closed ||
        sending ||
        rows.isEmpty ||
        (target != null && target != peer.id)) {
      return;
    }
    if (filesOnly && peer.trusted) {
      sending = true;
      final now = DateTime.now().millisecondsSinceEpoch;
      final job = FileBatch(folder!, [
        for (final r in rows)
          {...r, 'target': peer.id, 'created': now, 'internet': internet},
      ]);
      try {
        for (final row in job.rows) {
          if (row['tree'] == true) continue;
          row['size'] = await File('${job.folder.path}/${row["token"]}')
              .length();
        }
        await job.save('queued');
        jobs.add(job);
        rows = [];
        folder = null;
        if (!closed) {
          message(peer.connected ? '已加入传输队列' : '对方上线后自动发送');
          onQueued?.call();
        }
      } catch (_) {
        if (!closed) message('队列写入失败，请检查空间');
      } finally {
        sending = false;
        if (!closed) {
          notifyListeners();
          unawaited(scan());
        }
      }
      return;
    }
    final svc = service();
    if (svc == null || !live(svc, peer)) {
      message('设备已离线，请重新连接后重试');
      return;
    }
    sending = true;

    notifyListeners();
    try {
      for (final row in rows) {
        row['target'] = peer.id;
        row['retry'] = true;
      }
      await persist();
      while (rows.isNotEmpty) {
        if (!live(svc, peer)) throw '连接已变化，请重新选择设备';
        final row = rows.first;
        if (row['text'] != null) {
          await svc.sendNote(peer, row['text']);
        } else {
          await sendFile(svc, peer, row);
        }
        rows.removeAt(0);
        if (rows.isNotEmpty) {
          await persist();
          if (!closed) notifyListeners();
        }
      }
      if (!closed) message('分享完成');
    } catch (error) {
      if (!closed) message(error is String ? error : '分享未完成，请检查文件或网络');
    } finally {
      sending = false;
      if (!closed) {
        if (rows.isEmpty) {
          await discard();
        } else {
          notifyListeners();
        }
      }
    }
  }

  bool live(DirectoryService svc, Peer p) =>
      !closed &&
      svc == service() &&
      !svc.closed &&
      svc.online.any((x) => x.id == p.id && x.session == p.session);
  Future<void> sendFile(
    DirectoryService svc,
    Peer p,
    Entry row, {
    FileBatch? batch,
  }) async {
    final lan = svc.lan;
    final token = this.token();
    final out = File('${lan.path}/outbox/$token');
    final source = stagedItem(
      row,
      '${(batch?.folder ?? folder!).path}/${row["token"]}',
    );
    final kind = await FileSystemEntity.type(source.path, followLinks: false);
    if (source is File
        ? kind != FileSystemEntityType.file || await source.length() > 16 << 30
        : kind != FileSystemEntityType.directory) {
      throw '文件不可用或超过 16 GiB';
    }
    if (!live(svc, p)) throw '连接已变化';
    final before = lan.read().transfers;
    if (before.any(
      (t) =>
          t.active &&
          !t.incoming &&
          t.peer == p.id &&
          t.name.toLowerCase() == row['name'].toString().toLowerCase(),
    )) {
      throw '已有发送任务，请完成后重试';
    }
    // Android and macOS stage immutable files under the same private
    // support root as the LAN store. iOS uses a separate App Group.
    final queueKey =
        batch != null &&
            source is File &&
            (Platform.isAndroid || Platform.isMacOS)
        ? '${batch.id}/${row["token"]}'
        : null;
    bool queued = false;
    try {
      if (batch != null) {
        if (batch.state != 'queued') return;
        if (queueKey == null) row['outbox'] = token;
        await batch.save('queued');
      }
      if (queueKey == null) {
        await out.parent.create(recursive: true);
        if (source is Directory) {
          await copyTree(source.path, out.path);
        } else {
          await (source as File).copy(out.path);
        }
      }
      if (batch != null && batch.state != 'queued') return;
      if (suspended || (batch != null && interrupted.contains(batch))) {
        throw '后台任务已暂停';
      }
      if (!live(svc, p) ||
          !(queueKey == null
              ? lan.send(p.id, token, row['name'])
              : lan.sendQueued(p.id, token, row['name'], queueKey))) {
        throw '未发出邀请，请检查连接';
      }
      queued = true;
      final clock = Stopwatch()..start();
      while (live(svc, p)) {
        final current = lan
            .read()
            .transfers
            .where((t) => !t.incoming && t.token == token && t.peer == p.id)
            .firstOrNull;
        if (current != null && batch != null) {
          batch.transfer = current;
          if (!closed &&
              current.done != batch.current &&
              (current.done > 0 || current.status == 'transferring')) {
            batch.current = current.done;
            notifyListeners();
          }
          if ((batch.state != 'queued' || interrupted.contains(batch)) &&
              current.active &&
              !batch.stopping) {
            batch.stopping = lan.answer(current.id, false);
          }
        }
        if (current != null && !current.active) {
          if (current.status == 'skipped') {
            row['skip'] = true;
            return;
          }
          if (current.status != 'complete') {
            if (current.status == 'rejected') throw '对方已拒绝';
            throw current.label;
          }
          return;
        }
        if (current == null && clock.elapsed.inSeconds > 12) {
          throw '发送未启动，请检查传输记录';
        }
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
      throw '连接已断开，请核对收件记录';
    } finally {
      final tmp = stagedItem(row, out.path);
      if (queueKey == null && !queued && await tmp.exists()) {
        await tmp.delete(recursive: true);
      }
    }
  }

  void pump(List<Peer> peers, bool internet) {
    internetEnabled = internet;
    if (closed ||
        suspended ||
        running.length >= slots ||
        reading ||
        jobs.isEmpty) {
      return;
    }
    final svc = service();
    if (svc == null || svc.closed) return;
    for (final job in jobs) {
      if (!running.contains(job) &&
          job.state != 'removed' &&
          DateTime.now().millisecondsSinceEpoch - job.created >
              const Duration(days: 7).inMilliseconds) {
        unawaited(change(job, 'removed'));
        continue;
      }
    }
    final available = {
      for (final p in peers)
        if (p.trusted && p.connected) p.id: p,
    };
    for (final job in schedule(
      available.keys.toSet(),
      internet,
      limit: svc.book.backgroundLanes,
    )) {
      final peer = available[job.target]!;
      _reconnecting.remove(job);
      running.add(job);
      job.stopping = false;
      job.transfer = null;
      unawaited(runBatch(job, svc, peer));
    }
  }

  Future<void> runBatch(FileBatch job, DirectoryService svc, Peer peer) async {
    try {
      await sendFile(svc, peer, job.rows.first, batch: job);
      if (job.state == 'queued') {
        if (job.rows.length == 1) {
          await job.save('removed');
          final missed = job.skipped + (job.rows.first['skip'] == true ? 1 : 0);
          if (!closed && (job.count > 1 || missed > 0)) {
            message('已发送 ${job.count - missed} 项 · 跳过 $missed 项');
          }
        } else {
          final sent = job.rows.first;
          job.advance();
          await job.save(
            job.rows.first['failure'] == null ? 'queued' : 'failed',
          );
          await stagedItem(
            sent,
            '${job.folder.path}/${sent['token']}',
          ).delete(recursive: true);
        }
      }
    } catch (e) {
      if (job.storageError) {
        if (!closed) message('保存进度失败，任务已停止，请核对收件记录');
        return;
      }
      if (job.state == 'queued' &&
          (e == '对方已拒绝' ||
              (!suspended && !interrupted.contains(job) && live(svc, peer)))) {
        job.moveFailuresToEnd(e is String ? e : '传输失败');
        await change(
          job,
          job.rows.first['failure'] == null ? 'queued' : 'failed',
        );
        if (!closed) message(e is String ? e : '传输失败，请重试');
      }
    } finally {
      if (Platform.isAndroid &&
          !closed &&
          !suspended &&
          !svc.closed &&
          job.state == 'queued' &&
          grant.state == BackgroundState.running &&
          !interrupted.contains(job) &&
          !live(svc, peer)) {
        _reconnecting[job] = Stopwatch()..start();
      }
      interrupted.remove(job);
      running.remove(job);
      if (job.state == 'removed') await removeJob(job);
      if (!closed &&
          jobs.every((j) => j.state != 'queued') &&
          live(svc, peer)) {
        syncSystem(svc.lan.read().transfers);
      }
      if (!closed) notifyListeners();
    }
  }

  Future<void> removeJob(FileBatch job) async {
    jobs.remove(job);
    try {
      await job.writes;
      await job.folder.delete(recursive: true);
    } catch (_) {
      if (!closed) message('无法清理队列副本');
    }
  }

  Future<void> change(FileBatch job, String state) async {
    if (!jobs.contains(job) || job.state == 'removed') return;
    try {
      if (state == 'queued' && job.state == 'failed') {
        for (final row in job.rows) {
          row.remove('failure');
        }
      }
      await job.save(state);
      if (state == 'removed' && !running.contains(job) && jobs.contains(job)) {
        await removeJob(job);
      }
    } catch (_) {
      if (!closed) message('任务状态保存失败，请检查空间');
    }
    if (!closed) {
      notifyListeners();
      if (Platform.isMacOS) syncSystem(const []);
      if (Platform.isAndroid && _reconnecting.containsKey(job)) {
        syncSystem(service()?.lan.read().transfers ?? const []);
      }
    }
  }

  Future<void> prioritize(FileBatch job) async {
    if (!jobs.contains(job)) return;
    job.order = max(0, jobs.first.priority - 1);
    jobs.sort((a, b) => a.priority.compareTo(b.priority));
    await change(job, job.state);
  }

  Widget tile(FileBatch job, List<Peer> peers) {
    final p = peers.where((p) => p.id == job.target && p.trusted).firstOrNull;
    final running = this.running.contains(job);
    final status = switch (job.state) {
      'removed' => '正在取消',
      'failed' => '发送失败',
      'paused' => running ? '正在暂停' : '已暂停',
      _ =>
        running
            ? '正在发送'
            : p?.connected != true
            ? '等待上线'
            : !job.internet && internetEnabled
            ? '等待切回仅局域网'
            : '排队中',
    };
    final resume = job.state == 'paused' || job.state == 'failed';
    return Card(
      child: ListTile(
        title: Text(
          job.rows.first['name'],
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$status · ${p?.displayName ?? DeviceNames.text(job.target)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (job.total > 0 || job.count > 1) ...[
              Text(job.progress),
              LinearProgressIndicator(value: job.fraction),
            ],
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: job.state == 'failed'
                  ? '重试失败项'
                  : resume
                  ? '继续发送'
                  : '暂停发送',
              icon: Icon(resume ? Icons.play_arrow : Icons.pause),
              onPressed: running && resume
                  ? null
                  : () => change(job, resume ? 'queued' : 'paused'),
            ),
            IconButton(
              tooltip: '取消发送',
              icon: const Icon(Icons.close),
              onPressed: () => change(job, 'removed'),
            ),
          ],
        ),
      ),
    );
  }

  bool internetEnabled = false;
}

Future<List<String>> treePaths(String root) => Isolate.run(() {
  final paths = Directory(root)
      .listSync(recursive: true, followLinks: false)
      .map(
        (e) => e.path.substring(root.length + 1) + (e is Directory ? '/' : ''),
      )
      .toList();
  return paths..sort();
});
