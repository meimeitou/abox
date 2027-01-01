part of 'directories.dart';

Future<List<Entry>> _parseStaticPage(String source) =>
    Isolate.run(() => staticPage(source));

// The owner picks one HTML entry. Clients never supply paths, headers or URLs.
List<Entry> staticPage(String source) {
  final doc = html.parse(source);
  for (final e in doc.querySelectorAll(
    'script,style,noscript,template,object,iframe,svg,form,embed,video,audio,canvas,link',
  )) {
    e.remove();
  }
  final blocks = <Entry>[];
  final text = StringBuffer();
  int remaining = 12000, images = 0;
  void flush() {
    final value = text.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    if (value.isNotEmpty) blocks.add({'text': value});
    text.clear();
  }

  void walk(dom.Node node, int depth) {
    if (remaining <= 0 || blocks.length >= 80 || depth > 32) return;
    if (node is dom.Text) {
      final data = String.fromCharCodes(node.data.runes.take(remaining));
      remaining -= data.length;
      text.write(data);
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName;
    final line = const {
      'p',
      'div',
      'li',
      'br',
      'h1',
      'h2',
      'h3',
      'section',
      'tr',
      'td',
      'img',
    }.contains(tag);
    if (line) flush();
    if (tag == 'img' && images < 4) {
      final src = node.attributes['src'] ?? '';
      final parts = src.split('/');
      if (parts.length <= 4 &&
          parts.every(visibleName) &&
          !src.contains(RegExp(r'[%?#]')) &&
          RegExp(r'\.(png|jpe?g)$', caseSensitive: false).hasMatch(src)) {
        blocks.add({'asset': parts});
        images++;
      }
    }
    for (final n in node.nodes) {
      walk(n, depth + 1);
    }
    if (line) flush();
  }

  if (doc.body != null) walk(doc.body!, 0);
  flush();
  return blocks;
}

extension PublishedReader on DirectoryService {
  Future<Entry> readPublished(
    Entry item,
    String term,
    bool Function() live,
  ) async {
    final String root = item['resource'];
    void check() {
      if (closed || !live()) throw '服务不可用';
    }

    Future<List<int>> read(List<String> path, int limit) async {
      check();
      if (!path.every(visibleName)) throw '无效资源';
      final token = await folders.invokeMethod<String>('folderStage', {
        'root': root,
        'path': path,
        'limit': limit,
      });
      if (token == null || !RegExp(r'^[a-f0-9]{32}$').hasMatch(token)) {
        throw '无法读取';
      }
      final file = File('${lan.path}/outbox/$token');
      try {
        check();
        if (await file.length() > limit) throw '资源过大';
        final bytes = await file.readAsBytes();
        check();
        return bytes;
      } finally {
        if (await file.exists()) await file.delete();
      }
    }

    check();
    if (!(await folderRows()).any((r) => r['id'] == root)) throw '授权目录已移除';
    if (item['kind'] == 'web') {
      final source = utf8.decode(
        await read([item['page']], 128 * 1024),
        allowMalformed: true,
      );
      final blocks = await _parseStaticPage(source);
      final rows = <Entry>[];
      int budget = 128 * 1024;
      for (final row in blocks) {
        check();
        if (row['text'] != null) {
          rows.add(row);
          continue;
        }
        try {
          final bytes = await read(List<String>.from(row['asset']), budget);
          budget -= bytes.length;
          rows.add({'image': base64Encode(bytes)});
        } catch (_) {
          check();
        }
      }
      return {'blocks': rows};
    }
    final rows = <Entry>[];
    final queue = [<String>[]];
    var remaining = 4 << 20, seen = 0;
    bool truncated = false;
    scan:
    for (int i = 0; i < queue.length; i++) {
      check();
      final path = queue[i];
      final list = await folderRows({'root': root, 'path': path});
      for (final f in list) {
        check();
        final String name = f['name'];
        if (!visibleName(name)) continue;
        final next = [...path, name];
        if (f['dir'] == true) {
          if (queue.length < 40 && next.length < 12) {
            queue.add(next);
          } else {
            truncated = true;
          }
          continue;
        }
        if (!RegExp(r'\.(md|txt|csv)$', caseSensitive: false).hasMatch(name)) {
          continue;
        }
        if (++seen > 100 || remaining <= 0) {
          truncated = true;
          break scan;
        }
        if (f['size'] > min(remaining, 512 << 10)) {
          truncated = true;
          continue;
        }
        try {
          final bytes = await read(next, min(remaining, 512 << 10));
          remaining -= bytes.length;
          final snippet = matchingExcerpt(utf8.decode(bytes), term);
          if (snippet != null) {
            rows.add({'source': next.join('/'), 'excerpt': snippet});
          }
          if (rows.length >= 8) {
            truncated = true;
            break scan;
          }
        } catch (_) {
          check();
          truncated = true;
        }
      }
    }
    return {'matches': rows, 'truncated': truncated};
  }
}
