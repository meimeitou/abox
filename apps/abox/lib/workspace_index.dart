part of 'conversations.dart';

final _digestPattern = RegExp(r'^[a-f0-9]{64}$');
bool validDigest(String value) => _digestPattern.hasMatch(value);
String fileIdentity(String digest, int? size, bool? tree) =>
    tree == false && size != null && validDigest(digest)
    ? 'file:$size:$digest'
    : '';

String textIdentity(String text, String kind) {
  if (kind == '链接') {
    final uri = Uri.tryParse(text.trim());
    if (uri != null &&
        uri.hasAuthority &&
        ['http', 'https'].contains(uri.scheme)) {
      // Keep fragments, query order and path case. They can identify distinct resources.
      return 'url:${uri.path.isEmpty ? uri.replace(path: '/') : uri}';
    }
  }
  return 'text:$text';
}

String localIdentity(SharedItem item) {
  if (item.clip) return 'clip:${item.id}';
  final f = item.file;
  if (f == null) return textIdentity(item.body, item.kind);
  final key = fileIdentity(f.digest, f.size, f.directory);
  return key.isEmpty ? 'receipt:${item.id}' : key;
}

String archiveOf(String kind, String body) {
  if (kind != '文件') return kind;
  return switch (body.split('.').last.toLowerCase()) {
    'doc' ||
    'docx' ||
    'xlsx' ||
    'xls' ||
    'pdf' ||
    'md' ||
    'txt' ||
    'ppt' ||
    'pptx' ||
    'csv' => '文档',
    'mov' || 'mp4' || 'mkv' || 'm4a' || 'wav' || 'mp3' => '影音',
    '7z' || 'rar' || 'zip' || 'gz' || 'tar' => '压缩包',
    _ => '其他文件',
  };
}

typedef RemoteSource = ({LibraryLink link, LibraryCopy copy});

class SpaceGroup {
  final local = <SharedItem>[];
  final remote = <RemoteSource>[];
  bool pinned = false;
  int time = 0;
  int get copies => local.length + remote.length;
  void touch(bool pin, int when) {
    pinned = pinned || pin;
    time = max(time, when);
  }

  int get redundantBytes =>
      local.skip(1).fold(0, (n, i) => n + (i.file?.size ?? 0));
  int compare(SpaceGroup other) => pinned == other.pinned
      ? other.time.compareTo(time)
      : pinned
      ? -1
      : 1;
}

// A projection only. Local rows and each origin's authority remain independent.
List<SpaceGroup> workspaceGroups(
  Iterable<SharedItem> items,
  Iterable<RemoteSource> sources,
) {
  final groups = <String, SpaceGroup>{};
  final byReceipt = <String, String>{};
  for (final i in items) {
    final key = localIdentity(i);
    if (i.file != null) byReceipt[i.id] = key;
    final g = groups.putIfAbsent(key, SpaceGroup.new);
    g.local.add(i);
    g.touch(i.star && i.pinned, i.time);
  }
  for (final s in sources) {
    final c = s.copy;
    final key = c.content.isNotEmpty
        ? c.content
        : byReceipt[c.receipt] ?? 'remote:${s.link.peer}/${c.id}';
    final g = groups.putIfAbsent(key, SpaceGroup.new);
    g.remote.add(s);
    g.touch(false, c.time);
  }
  return groups.values.toList()..sort((a, b) => a.compare(b));
}

const replicaModes = {
  'index': '仅索引',
  'manual': '按需下载',
  'keep': '始终离线可用',
  'wifi': '仅 Wi-Fi 下载',
};

extension ReplicaPolicies on PersonalLibrary {
  List<RemoteSource> alternatives(LibraryLink link, LibraryCopy copy) => [
    for (final l in links.values)
      if (l.canFetch && allowed(l.peer) && filesAllowed(l.peer))
        for (final c in l.entries.values)
          if ((c == copy && l == link) ||
              (copy.content.isNotEmpty && copy.content == c.content))
            (link: l, copy: c),
  ];

  void configureCopies(
    List<RemoteSource> sources,
    String mode, {
    bool category = false,
  }) {
    if (!replicaModes.containsKey(mode)) throw ArgumentError.value(mode);
    for (final s in sources) {
      final l = s.link, c = s.copy;
      if (links[l.peer] != l ||
          l.entries[c.id] != c ||
          !l.canFetch ||
          !allowed(l.peer) ||
          !filesAllowed(l.peer)) {
        continue;
      }
      if (category && c.category.isEmpty) continue;
      if (category) l.categoryModes[c.category] = mode;
      for (final item
          in category
              ? l.entries.values.where((i) => i.category == c.category)
              : [c]) {
        item.mode = category ? '' : mode;
        item.job = item.receipt.isEmpty && (mode == 'wifi' || mode == 'keep')
            ? 'auto'
            : '';
      }
      cancel?.call(l.peer);
    }
    info.save();
  }

  void requestCopies(LibraryLink link, LibraryCopy copy, String job) {
    if (links[link.peer] != link || link.entries[copy.id] != copy) return;
    for (final s in alternatives(link, copy)) {
      if (job != 'skip' &&
          link.policy(copy) == 'wifi' &&
          s.link.policy(s.copy) != 'wifi') {
        continue;
      }
      if (s.link.policy(s.copy) == 'index' && job != 'skip') continue;
      if (job == 'skip' || s.copy.receipt.isEmpty) s.copy.job = job;
      if (job == 'skip') cancel?.call(s.link.peer);
    }
    info.save();
  }
}

int routeRank(Peer p) => switch (p.path) {
  'lan' => 0,
  'internet' || 'direct' => 1,
  'relay' => 3,
  _ => p.nearby ? 0 : 2,
};

int compareSources(Peer a, Peer b) {
  final rank = routeRank(a).compareTo(routeRank(b));
  if (rank != 0) return rank;
  final latency = (a.rtt ?? 99999).compareTo(b.rtt ?? 99999);
  return latency == 0 ? a.id.compareTo(b.id) : latency;
}
