import 'dart:io';

import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, MethodChannel;
import 'package:material_ui/material_ui.dart';

Future<void> copyItemText(String text, ValueChanged<String> notice) async {
  try {
    if (Platform.isIOS) {
      // Use the same local-only pasteboard as device clipboard requests.
      const bridge = MethodChannel('abox/clipboard');
      final state = await bridge.invokeMapMethod<String, dynamic>('state');
      if (state?['ready'] != true ||
          await bridge.invokeMethod<bool>('write', {
                'text': text,
                'version': state!['version'],
              }) !=
              true) {
        notice('剪贴板已变化或不可用，请重试');
        return;
      }
    } else {
      await Clipboard.setData(ClipboardData(text: text));
    }
    notice('已复制');
  } catch (_) {
    notice('无法复制，请重试');
  }
}

/// The same actions occupy the same positions for local and remote content.
class ItemCard extends StatelessWidget {
  const ItemCard({
    super.key,
    required this.kind,
    required this.body,
    required this.origin,
    required this.details,
    required this.onTap,
    this.clip = false,
    this.category = '',
    this.onSelect,
    this.trailing = const [],
    this.actions = const [],
    this.busy = false,
  });
  final String kind, body, origin, details, category;
  final bool clip, busy;
  final VoidCallback? onTap, onSelect;
  final List<Widget> trailing, actions;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onLongPress: onSelect,
        onTap: busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    switch (kind) {
                      '链接' => Icons.link,
                      '图片' => Icons.image_outlined,
                      '文件夹' => Icons.folder_outlined,
                      '文本' => clip ? Icons.content_paste : Icons.notes,
                      _ => Icons.insert_drive_file_outlined,
                    },
                    color: c.primary,
                    size: 18,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '${clip ? "剪贴板 · " : ""}$kind · $origin',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.primary, fontSize: 12),
                    ),
                  ),
                  ...trailing,
                ],
              ),
              if (category.isNotEmpty)
                Text('# $category', style: TextStyle(color: c.tertiary)),
              Text(
                body,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 16, height: 1.4),
              ),
              if (busy) const LinearProgressIndicator(),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(details, style: Theme.of(context).textTheme.bodySmall),
                  Wrap(alignment: WrapAlignment.end, children: actions),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
