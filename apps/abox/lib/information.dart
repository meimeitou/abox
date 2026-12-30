part of 'conversations.dart';

class SharedItem {
  SharedItem(
    this.id,
    this.body,
    this.kind,
    this.peer,
    this.time, {
    this.star = false,
    this.category = "",
    this.file,
    this.clip = false,
    this.outgoing = false,
    this.pinned = false,
    this.removed = false,
    this.version = '',
  });
  final String id, body, kind, peer;
  Transfer? file;
  final bool clip, outgoing;
  final int time;
  bool star, pinned, removed;
  String version;
  String get revision => version.isEmpty ? id : version;
  String category;
  bool get localImage =>
      file != null &&
      peer.isEmpty &&
      kind == '图片' &&
      RegExp(r'^image-[a-zA-Z0-9-]{1,64}$').hasMatch(id);
  late final _lowerBody = body.toLowerCase();
  bool matches(String term, String filter) =>
      ItemQuery(term, filter).accepts(this);

  Json get row => {
    'body': body,
    'kind': kind,
    'peer': peer,
    'time': time,
    'star': star ? 1 : 0,
    'category': category,
    'clip': clip ? 1 : 0,
    'outgoing': outgoing ? 1 : 0,
    'transfer': file == null
        ? null
        : jsonEncode({
            'id': file!.id,
            'name': file!.name,
            'peer': file!.peer,
            'incoming': file!.incoming,
            'size': file!.size,
            'done': file!.done,
            'digest': file!.digest,
            if (file!.blockPull) ...{
              'sources': file!.sources,
              'payload': file!.payload,
              'parallel': file!.parallel,
            },
            'status': 'complete',
            'protocol': file!.protocol,
            if (file!.directory) 'tree': file!.tree,
            'resumed': file!.resumed,
            'elapsed_ms': file!.elapsedMs,
            'bytes_per_sec': file!.bytesPerSecond,
          }),
  };
  factory SharedItem.read(Json r) => SharedItem(
    r['id'],
    r['body'],
    r['kind'],
    r['peer'],
    r['time'],
    star: r['star'] == 1,
    category: r['category'] ?? '',
    clip: r['clip'] == 1,
    outgoing: r['outgoing'] == 1,
    file: r['transfer'] == null ? null : Transfer(jsonDecode(r['transfer'])),
  );
}

// Compile the terms once per query. Categories and favorites can change in place.
class ItemQuery {
  ItemQuery(String term, this.filter)
    : words = term.trim().isEmpty
          ? const <String>[]
          : term.trim().toLowerCase().split(RegExp(r'\s+'));
  final String filter;
  final List<String> words;
  bool accepts(SharedItem i) {
    if (!(filter == '全部' ||
        filter == i.kind ||
        (filter == '文件' || filter == '传输') && i.file != null ||
        filter == '收藏' && i.star ||
        filter == '剪贴板' && i.clip)) {
      return false;
    }
    for (final word in words) {
      if (!i._lowerBody.contains(word) &&
          (i.category.isEmpty || !i.category.toLowerCase().contains(word))) {
        return false;
      }
    }
    return true;
  }
}

class Information {
  Information(this._save, {this.policies});
  final ToolRegistry Function()? policies;
  late final library = PersonalLibrary(this);
  final Future<void> Function() _save;
  int generation = 0;
  Future<void> save() {
    generation++;
    return _save();
  }

  final items = <SharedItem>[];
  // Receipt metadata survives removal of a timeline row.
  final receipts = <String, SharedItem>{};
  void registerReceipt(SharedItem item) {
    final file = item.file;
    if (file != null && file.incoming && !item.localImage) {
      receipts[item.id] = item;
    }
  }

  void deletedReceipt(String id) {
    receipts.remove(id);
    for (final link in library.links.values) {
      for (final c in link.entries.values.where((e) => e.receipt == id)) {
        c.receipt = '';
        c.mode = 'manual';
        c.job = 'skip';
      }
    }
    remove({id});
  }

  void hydrate(List<SharedItem> disk) {
    final byId = {
      for (final i in items)
        if (i.file != null) i.id: i,
    };
    bool changed = false;
    for (final r in disk) {
      final item = byId[r.id];
      if (item != null &&
          item.file!.digest.isEmpty &&
          r.file!.digest.isNotEmpty) {
        item.file = r.file;
        changed = true;
      }
      registerReceipt(item ?? r);
    }
    if (changed) save();
  }

  final seen = <String>{};
  bool history = false;

  // Derive recency from the persisted timeline. Failed attempts never promote a peer.
  List<Peer> ranked(Iterable<Peer> peers) {
    final last = <String, int>{};
    for (final i in items) {
      if (i.peer.isNotEmpty && i.time > (last[i.peer] ?? -1)) {
        last[i.peer] = i.time;
      }
    }
    int group(Peer p) => p.trusted && p.connected
        ? 0
        : p.trusted
        ? 1
        : 2;
    return peers.toList()..sort((a, b) {
      final status = group(a).compareTo(group(b));
      if (status != 0) return status;
      final recent = (last[b.id] ?? -1).compareTo(last[a.id] ?? -1);
      if (recent != 0) return recent;
      final name = a.displayName.compareTo(b.displayName);
      return name != 0 ? name : a.id.compareTo(b.id);
    });
  }

  List<SharedItem> search(
    ItemQuery query, {
    String device = '',
    String category = '',
    bool activity = false,
  }) => [
    for (final i in items)
      if ((activity || !i.outgoing || i.file == null) &&
          (device.isEmpty ||
              device == i.peer ||
              device == 'local' && i.peer.isEmpty) &&
          (category.isEmpty || category == i.category) &&
          query.accepts(i))
        i,
  ];

  void toggle(bool on) {
    history = on;
    save();
  }

  void add(
    String body, {
    String peer = '',
    bool clip = false,
    bool outgoing = false,
  }) {
    if (body.trim().isEmpty || utf8.encode(body).length > 65536) return;
    final url = Uri.tryParse(body.trim());
    final link =
        url != null &&
        ['http', 'https'].contains(url.scheme) &&
        url.host.isNotEmpty &&
        !body.trim().contains(RegExp(r'\s'));
    final old = items
        .where(
          (i) =>
              i.file == null &&
              i.body == body &&
              i.clip == clip &&
              (clip || (i.peer == peer && i.outgoing == outgoing)),
        )
        .firstOrNull;
    if (old != null) items.remove(old);
    items.insert(
      0,
      SharedItem(
        old?.id ?? _id(),
        body,
        link ? '链接' : '文本',
        peer,
        DateTime.now().millisecondsSinceEpoch,
        clip: clip,
        star: old?.star ?? false,
        version: old?.version ?? '',
        pinned: old?.pinned ?? false,
        removed: old?.removed ?? false,
        category: old?.category ?? "",
        outgoing: outgoing,
      ),
    );
    int count = 0;
    items.removeWhere((i) => i.clip && !i.star && ++count > 200);
    save();
  }

  // Keep failure times stable across filters and navigation until the transport drops the task.
  final failedAt = <String, int>{};
  void transfers(List<Transfer> tasks) {
    final failures = tasks
        .where((t) => !t.active && t.status != 'complete')
        .map((t) => t.id)
        .toSet();
    failedAt.removeWhere((id, _) => !failures.contains(id));
    for (final id in failures) {
      failedAt.putIfAbsent(id, () => DateTime.now().millisecondsSinceEpoch);
    }
    bool dirty = false;
    for (final t in tasks.reversed) {
      if (t.status != 'complete' || !seen.add(t.id)) continue;
      final previous = t.tree?['replaces'];
      if (t.incoming && previous != null && previous != '') {
        receipts.remove(previous);
        items.removeWhere((i) => i.id == previous);
      }
      final image = RegExp(
        r'\.(png|jpe?g|webp|gif|bmp)$',
        caseSensitive: false,
      ).hasMatch(t.name);
      items.insert(
        0,
        SharedItem(
          t.id,
          t.name,
          t.directory
              ? '文件夹'
              : image
              ? '图片'
              : '文件',
          t.peer,
          DateTime.now().millisecondsSinceEpoch,
          file: t,
          outgoing: !t.incoming,
        ),
      );
      registerReceipt(items.first);
      dirty = true;
    }
    if (dirty) save();
  }

  void classify(Set<String> ids, String category) {
    final value = category.trim();
    if (value.length > 32 || RegExp(r'[\x00-\x1F]').hasMatch(value)) {
      throw const FormatException();
    }
    for (final i in items.where((i) => ids.contains(i.id))) {
      if (i.category == value) continue;
      i.category = value;
      i.version = _id();
    }
    save();
  }

  List<String> get categories =>
      items.map((i) => i.category).where((s) => s.isNotEmpty).toSet().toList()
        ..sort();

  void pin(SharedItem i) {
    if (!i.star) return;
    i.pinned = !i.pinned;
    i.version = _id();
    save();
  }

  void favorite(SharedItem item) {
    item.star = !item.star;
    item.removed = !item.star;
    item.version = _id();
    save();
  }

  void remove(Set<String> ids) {
    items.removeWhere((i) => ids.contains(i.id));
    save();
  }
}
