import 'dart:io';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'lan.dart';

class SharedFiles extends StatefulWidget {
  const SharedFiles({super.key});
  @override
  State<SharedFiles> createState() => _SharedFilesState();
}

class _SharedFilesState extends State<SharedFiles> {
  bool busy = false;
  List<File> files = [];
  String? error;
  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<Directory> directory() async =>
      Directory('${await Lan.dataDirectory()}/lan/shared')
          .create(recursive: true);
  Future<void> refresh() async {
    try {
      final dir = await directory();
      final list = await dir
          .list(followLinks: false)
          .where((e) => e is File)
          .cast<File>()
          .toList();
      if (mounted) setState(() => files = list);
    } catch (_) {
      if (mounted) setState(() => error = '无法读取共享文件');
    }
  }

  Future<void> add() async {
    setState(() {
      busy = true;
      error = null;
    });
    File? staged;
    try {
      final dir = await directory();
      final picked = await Lan.pick();
      if (picked == null) return;
      staged = File('${dir.parent.path}/outbox/${picked["token"]}');
      final name = picked['name'] as String;
      if (name.trim().isEmpty ||
          name == '.' ||
          name == '..' ||
          utf8.encode(name).length > 240 ||
          RegExp(r'[/\\:\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]')
              .hasMatch(name)) {
        throw FormatException();
      }
      final to = '${dir.path}/$name';
      if (await FileSystemEntity.type(to, followLinks: false) !=
          FileSystemEntityType.notFound) {
        if (mounted) setState(() => error = '已有同名副本，请先移除');
        return;
      }
      await staged.rename(to);
      staged = null;
      await refresh();
    } catch (_) {
      if (mounted) setState(() => error = '无法添加，请检查文件名和可用空间');
    } finally {
      if (staged != null && await staged.exists()) await staged.delete();
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('共享文件')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('只有添加到此目录的副本可供远程工具搜索和发送。原文件和收件箱不共享。已获本次连接授权的设备也能访问新副本。'),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: busy ? null : add,
          icon: const Icon(Icons.add),
          label: Text(busy ? '正在添加…' : '添加文件副本'),
        ),
        if (error != null) Text(error!),
        if (files.isEmpty) const Center(child: Text('暂无共享文件')),
        for (final f in files)
          ListTile(
            leading: const Icon(Icons.insert_drive_file_outlined),
            title: Text(f.uri.pathSegments.last),
            trailing: IconButton(
              tooltip: '移除共享副本',
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: busy
                  ? null
                  : () async {
                      try {
                        await f.delete();
                        await refresh();
                      } catch (_) {
                        if (mounted) setState(() => error = '移除失败');
                      }
                    },
            ),
          ),
      ],
    ),
  );
}

class FileResult extends StatelessWidget {
  const FileResult(this.value, this.active, {super.key});
  final Map<String, dynamic> value;
  final bool active;
  @override
  Widget build(BuildContext context) {
    if (value['directories'] != null) {
      return const Text('授权目录 · 共享文件\n按名称搜索，或输入“请发送 完整文件名”。');
    }
    if (value['files'] != null) {
      final rows = value['files'] as List;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '共享文件 · ${rows.length} 项${rows.length == 50 ? "（最多显示 50 项）" : ""}',
          ),
          for (final f in rows)
            SelectableText('${f["name"]} · ${sizeText(f["size"])}'),
          if (rows.isNotEmpty) const Text('输入“请发送 完整文件名”接收到本机。'),
        ],
      );
    }
    final t = Transfer(value['transfer']);
    final done = t.status == 'complete';
    final fraction = t.size == 0 ? (done ? 1.0 : 0.0) : t.done / t.size;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(t.name),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: fraction),
        Text(
          '${(fraction * 100).floor()}% · ${sizeText(t.done)} / ${sizeText(t.size)}',
        ),
        if (done || active) Text(transferRate(t)),
        if (done || !active || t.status != 'transferring')
          Text(done || active ? t.label : '传输已中断'),
        if (done)
          TextButton(
            onPressed: () async {
              try {
                await Lan.exportFile(t);
              } catch (_) {
                if (context.mounted) {
                  showAppNotice(context, '无法导出文件');
                }
              }
            },
            child: const Text('另存为…'),
          ),
      ],
    );
  }
}
