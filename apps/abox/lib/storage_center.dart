import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:material_ui/material_ui.dart';

import 'core.dart' show libraryPath;
import 'lan.dart';
import 'share_inbox.dart';

class TransferStorage {
  TransferStorage(this.home);
  final String home;
  static const choices = [1, 7, 30, 0];
  File get preference => File('$home/partial-retention');
  Future<int> retention() async {
    if (!await preference.exists()) return 7;
    final n = int.tryParse(await preference.readAsString());
    if (n == null || !choices.contains(n)) throw const FormatException();
    return n;
  }

  Future<void> change(int days) async {
    if (!choices.contains(days)) throw ArgumentError.value(days);
    final tmp = File('${preference.path}.tmp');
    await tmp.writeAsString('$days', flush: true);
    await tmp.rename(preference.path);
  }

  // -1 reports usage, zero is reserved for explicit confirmed cleanup.
  Future<Map<String, dynamic>> inspect([int days = -1]) => Isolate.run(() {
    final lib = DynamicLibrary.open(libraryPath);
    final inspect = lib
        .lookupFunction<
          Pointer<Utf8> Function(Pointer<Utf8>, Int32),
          Pointer<Utf8> Function(Pointer<Utf8>, int)
        >('abox_storage');
    final release = lib
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('abox_string_free');
    final ptr = using(
      (a) => inspect('$home/lan'.toNativeUtf8(allocator: a), days),
    );
    if (ptr == nullptr) throw StateError('无法读取存储');
    try {
      return jsonDecode(ptr.toDartString()) as Map<String, dynamic>;
    } finally {
      release(ptr);
    }
  });
  static Future<void> automatic() async {
    try {
      final store = TransferStorage(await Lan.dataDirectory());
      final days = await store.retention();
      if (days > 0) await store.inspect(days);
    } catch (_) {
      // Failure to inspect must never prevent launching or connecting.
    }
  }
}

class StorageCenter extends StatefulWidget {
  const StorageCenter(
    this.queue,
    this.received, {
    super.key,
    this.embedded = false,
  });
  final bool embedded;
  final ShareInbox? queue;
  final Future<int> Function() received;
  @override
  State<StorageCenter> createState() => _StorageCenterState();
}

class _StorageCenterState extends State<StorageCenter> {
  Map<String, dynamic>? usage;
  int days = 7, received = 0, queued = 0;
  bool busy = false;
  String? notice;
  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh({int? keep, bool purge = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      final store = TransferStorage(await Lan.dataDirectory());
      if (keep != null) await store.change(keep);
      days = await store.retention();
      final stats = await store.inspect(purge ? 0 : -1);
      received = await widget.received();
      queued = widget.queue?.queueBytes ?? 0;
      usage = stats;
      if (stats['errors'] != 0) {
        notice = '部分缓存无法清理，请稍后刷新';
      } else if (purge) {
        notice = stats['busy'] == true
            ? '有接收任务，已跳过清理'
            : '已清理 ${sizeText(stats["removed"])} 断点缓存';
      } else if (keep != null) {
        notice = '设置已保存，下次自动清理时生效';
      }
    } catch (_) {
      notice = '暂时无法读取或更新存储信息，请刷新重试';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> confirm() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理全部断点缓存？'),
        content: const Text('中断的文件将需要重新传输。不会删除已收文件、发送队列或原文件。有接收任务时会跳过清理。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认清理'),
          ),
        ],
      ),
    );
    if (mounted && yes == true) await refresh(purge: true);
  }

  @override
  Widget build(BuildContext context) {
    final stats = usage;
    Widget row(IconData icon, String label, int bytes) => ListTile(
      leading: Icon(icon),
      title: Text(label),
      trailing: Text(sizeText(bytes)),
    );
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        title: widget.embedded ? null : const Text('存储空间'),
        actions: [
          IconButton(
            tooltip: '刷新存储',
            onPressed: busy ? null : () => refresh(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (busy) const LinearProgressIndicator(),
                if (notice != null)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(notice!),
                  ),
                if (stats != null) ...[
                  row(Icons.storage, '设备可用空间', stats['free']),
                  const Divider(),
                  row(Icons.inbox_outlined, '已收文件和文件夹', received),
                  row(Icons.outbox_outlined, '发送队列副本', queued),
                  row(Icons.restore, '断点缓存', stats['partial']),
                  const Text('按文件大小统计。已收内容永久保留，可在收件箱选择删除。发送队列副本保留 7 天。'),
                  const SizedBox(height: 24),
                  Text(
                    '自动清理断点缓存',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const Text('启动、回到前台和定时检查时，清理超过保留期未更新的断点。接收期间跳过。'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final n in TransferStorage.choices)
                        ChoiceChip(
                          label: Text(n == 0 ? '关闭' : '$n 天'),
                          selected: days == n,
                          onSelected: busy ? null : (_) => refresh(keep: n),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  OutlinedButton.icon(
                    onPressed: busy || stats['partial'] == 0 ? null : confirm,
                    icon: const Icon(Icons.cleaning_services_outlined),
                    label: const Text('清理断点缓存'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
