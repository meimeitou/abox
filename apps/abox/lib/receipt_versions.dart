import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:material_ui/material_ui.dart';

import 'lan.dart';
import 'mobile_picker.dart';

// Inbox objects are immutable and content-verified. Replacement changes which
// receipt is visible, never the bytes referenced by another task or favorite.
class ReceiptVersions {
  static final _id = RegExp(r'^[a-f0-9]{64}$');
  static Map<String, String> read(String root) {
    final file = File('$root/.versions');
    if (!file.existsSync()) return {};
    return Map<String, String>.from(jsonDecode(file.readAsStringSync()));
  }

  static Future<void> _queue = Future.value();
  static Future<void> replace(
    String root,
    Map<String, String> pairs, {
    bool undo = false,
  }) {
    final next = _queue.then(
      (_) => Isolate.run(() {
        final map = read(root);
        Transfer checked(String id) {
          if (!_id.hasMatch(id)) throw '收件编号无效';
          final t = Transfer(
            jsonDecode(File('$root/$id.json').readAsStringSync()),
          );
          final file = File('$root/$id.data');
          if (t.id != id ||
              t.directory ||
              !t.incoming ||
              t.status != 'complete' ||
              t.peer.length != 64 ||
              t.done != t.size ||
              FileSystemEntity.typeSync(file.path, followLinks: false) !=
                  FileSystemEntityType.file ||
              file.lengthSync() != t.size) {
            throw '文件已变更';
          }
          return t;
        }

        for (final e in pairs.entries) {
          final old = checked(e.key), fresh = checked(e.value);
          if (old.id == fresh.id ||
              old.peer != fresh.peer ||
              old.name != fresh.name ||
              map.containsKey(fresh.id)) {
            throw '收件已变化';
          }
          if (undo) {
            if (map[old.id] != fresh.id) throw '已不是当前版本';
            map.remove(old.id);
            map[fresh.id] = old.id;
          } else {
            if (map.containsKey(old.id) && map[old.id] != fresh.id) {
              throw '原收件已更改';
            }
            map[old.id] = fresh.id;
          }
        }
        final tmp = File('$root/.versions.tmp');
        tmp.writeAsStringSync(jsonEncode(map), flush: true);
        tmp.renameSync('$root/.versions');
      }),
    );
    _queue = next.catchError((Object _) {});
    return next;
  }
}

enum ConflictChoice { both, replace, skip }

Future<ConflictChoice?> compareReceipts(
  BuildContext context,
  List<({String name, int size, int? time, int oldSize, int oldTime})> pairs,
) {
  String describe(int size, int? time) => [
    sizeText(size),
    if (time != null)
      DateTime.fromMillisecondsSinceEpoch(time)
          .toLocal()
          .toString()
          .substring(0, 16),
  ].join(' · ');
  return pickerPanel<ConflictChoice>(
    null,
    context,
    '发现 ${pairs.length} 个同名文件',
    Builder(
      builder: (ctx) {
        final c = Theme.of(ctx).colorScheme;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('替换后，原件会保存在收件箱的“历史版本”中，可以撤销。'),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 250),
                child: ListView.builder(
                  itemCount: pairs.length,
                  shrinkWrap: true,
                  primary: false,
                  itemBuilder: (_, j) {
                    final p = pairs[j];
                    return Container(
                      padding: const EdgeInsets.all(14),
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: c.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            p.name,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 8),
                          Text('接收文件　${describe(p.size, p.time)}'),
                          const SizedBox(height: 6),
                          Text('本机文件　${describe(p.oldSize, p.oldTime)}'),
                        ],
                      ),
                    );
                  },
                ),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, ConflictChoice.both),
                child: const Text('保留两份'),
              ),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  backgroundColor: c.errorContainer,
                  foregroundColor: c.onErrorContainer,
                ),
                onPressed: () => Navigator.pop(ctx, ConflictChoice.replace),
                child: const Text('替换本机文件'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, ConflictChoice.skip),
                child: const Text('跳过同名文件'),
              ),
            ],
          ),
        );
      },
    ),
  );
}
