part of 'conversations.dart';

// Remote entries never become local information rows just by being indexed.
// This prevents forwarding one device's private index to a third device.
class LibraryCopy {
  LibraryCopy(this.row);
  final Json row;
  String get id => row['id'];
  String get kind => row['kind'];
  String get body => row['body'];
  String get category => row['category'] ?? '';

  bool get waiting => ['failed', 'queued', 'auto'].contains(job);

  String receipt = '', job = '', mode = '';
  String get digest => row['digest'] ?? '';
  String get content => fileIdentity(digest, row['size'], row['tree']);
  int get time => row['time'];
  String get encoded =>
      jsonEncode({'row': row, 'receipt': receipt, 'job': job, 'mode': mode});
  factory LibraryCopy.read(Json data) => LibraryCopy(data['row'])
    ..receipt = data['receipt']
    ..job = data['job']
    ..mode = data['mode'];
  bool matches(ItemQuery q) {
    if (q.filter != '全部' && q.filter != kind && q.filter != '文件') return false;
    final text = '$body $category'.toLowerCase();
    return q.words.every(text.contains);
  }
}

bool libraryCategory(String value) =>
    value.length <= 32 &&
    !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value) &&
    !sensitiveText(value);

class LibraryLink {
  LibraryLink(this.peer, this.name);
  final String peer;
  String name;
  // All additional privileges are off at enrollment.
  bool listFiles = false, allowFiles = false;
  final categoryModes = <String, String>{};
  String policy(LibraryCopy c) =>
      c.mode.isNotEmpty ? c.mode : categoryModes[c.category] ?? 'manual';
  bool canFetch = false;
  String revision = '', status = '';
  int updated = 0;
  final entries = <String, LibraryCopy>{};
  Json get settings => {
    'name': name,
    'list': listFiles,
    'files': allowFiles,

    'categories': categoryModes,
    'canFetch': canFetch,

    'updated': updated,
    'revision': revision,
  };
  factory LibraryLink.read(String peer, Json r) => LibraryLink(peer, r['name'])
    ..listFiles = r['list'] == true
    ..allowFiles = r['files'] == true
    ..categoryModes.addAll(Map<String, String>.from(r['categories'] ?? {}))
    ..canFetch = r['canFetch'] == true
    ..updated = r['updated']
    ..revision = r['revision'];

  void clear() {
    entries.clear();
    categoryModes.clear();
    revision = '';
    canFetch = false;
    updated = 0;
  }

  // Replace only after every page passed validation, including a stable revision.
  void merge(String version, List<Json> rows, {required bool fetch}) {
    final next = <String, LibraryCopy>{};
    if (!fetch) categoryModes.clear();
    for (final r in rows) {
      final copy = LibraryCopy(r);
      final old = entries[copy.id];
      if (next.containsKey(copy.id)) throw const FormatException();
      if (old != null &&
          old.body == copy.body &&
          old.kind == copy.kind &&
          old.row['size'] == r['size'] &&
          (old.digest.isEmpty || old.digest == copy.digest)) {
        copy.receipt = old.receipt;
        if (fetch) {
          copy.job = old.job;
          copy.mode = old.mode;
        }
      }
      if (fetch &&
          {"keep", "wifi"}.contains(policy(copy)) &&
          copy.receipt.isEmpty &&
          copy.job.isEmpty) {
        copy.job = 'auto';
      }
      next[copy.id] = copy;
    }
    entries
      ..clear()
      ..addAll(next);
    revision = version;
    canFetch = fetch;

    updated = DateTime.now().millisecondsSinceEpoch;
  }
}

class PersonalLibrary {
  PersonalLibrary(this.info);
  final Information info;
  final links = <String, LibraryLink>{};
  void Function(String)? cancel;
  bool permitted(String peer, ToolSpec tool) =>
      info.policies?.call().access(tool, peer) != Access.deny;
  bool filesAllowed(String peer) =>
      permitted(peer, ToolSpec.files) && permitted(peer, ToolSpec.retrieve);
  bool allowed(String peer) =>
      ToolRegistry.deviceKey(peer) && permitted(peer, ToolSpec.space);
  void enable(String peer, String name) {
    if (!allowed(peer)) throw '请先解除信息空间禁用';
    links.putIfAbsent(peer, () => LibraryLink(peer, name));
    info.save();
  }

  void revoke(String peer) {
    final link = links.remove(peer);
    if (link == null) return;
    link.clear();
    cancel?.call(peer);
    info.save();
  }

  void enforce() {
    for (final link in links.values.toList()) {
      final peer = link.peer;
      if (!allowed(peer)) {
        links.remove(peer);
        link.clear();
        cancel?.call(peer);
      } else if (!filesAllowed(peer)) {
        link.allowFiles = link.listFiles = link.canFetch = false;
        link.categoryModes.clear();
        link.entries.clear();
        link.revision = '';
        cancel?.call(peer);
      }
    }
  }

  void queue(LibraryLink link, LibraryCopy copy, String job) {
    if (links[link.peer] != link || link.entries[copy.id] != copy) {
      return;
    }
    if (job == 'queued' && (!link.canFetch || !filesAllowed(link.peer))) return;
    copy.job = job;
    if (job == 'skip') cancel?.call(link.peer);
    info.save();
  }

  bool visible(LibraryLink link, SharedItem i) {
    if (i.clip ||
        i.localImage ||
        sensitiveText(i.body) ||
        !libraryCategory(i.category)) {
      return false;
    }
    final file = i.file;
    if (file == null) return false;
    return link.listFiles &&
        filesAllowed(link.peer) &&
        file.incoming &&
        file.status == 'complete' &&
        file.id == i.id &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(i.id);
  }

  Iterable<Json> projection(LibraryLink link) sync* {
    for (final i in info.items) {
      if (!visible(link, i)) continue;
      final file = i.file!;
      yield <String, dynamic>{
        'id': i.id,
        'time': i.time,
        'kind': i.kind,
        'body': i.body,
        if (!file.directory && validDigest(file.digest)) 'digest': file.digest,
        'tree': file.directory,
        'size': file.size,
      };
    }
  }

  bool canServe(String peer, Json q) {
    final link = links[peer];
    if (link == null ||
        !allowed(peer) ||
        !link.allowFiles ||
        !filesAllowed(peer)) {
      return false;
    }
    return info.items.any(
      (i) =>
          i.id == q['root'] &&
          i.file != null &&
          visible(link, i) &&
          i.file!.name == (q['path'] as List).last &&
          (q['path'].length == 1 ||
              (q['path'].length == 2 &&
                  i.file!.digest == q['path'][0] &&
                  validDigest(i.file!.digest))) &&
          i.file!.size.toString() == q['query'] &&
          i.file!.directory == (q['action'] == 'library_tree'),
    );
  }

  void update(SharedItem i, String category, bool pinned) {
    if (!i.star || !info.items.contains(i) || !libraryCategory(category)) {
      throw const FormatException();
    }
    i.category = category;
    i.pinned = pinned;
    i.version = _id();
    info.save();
  }
}
