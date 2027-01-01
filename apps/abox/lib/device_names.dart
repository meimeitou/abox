part of 'lan.dart';

// Presentation only. Protocol messages, grants and routing use the original IDs.
abstract final class DeviceNames {
  static final models = <String, String>{};
  static final lastReports = <String, int>{};
  static final _names = <String, String>{};
  static final _suffixes = <String, String>{};
  static String _local = '';

  static String get localName {
    if (Platform.isWindows) return 'Windows 电脑';
    if (Platform.isMacOS) {
      final name = Platform.localHostname.replaceFirst(RegExp(r'\.local$'), '');
      if (name.isNotEmpty) return name;
    }
    return Platform.isAndroid
        ? 'Android'
        : Platform.isIOS
        ? 'iPhone'
        : '本机';
  }

  static String primary(String? alias, String fallback) {
    final first = alias
        ?.split(RegExp('[、，,]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .firstOrNull;
    return first ?? (fallback.isEmpty ? '设备' : fallback);
  }

  static String model(DeviceInfo info) {
    final m = info.model;
    if (info.platform == 'Android' &&
        RegExp(
          '^Android SDK built for|^sdk_gphone|^sdk_phone',
          caseSensitive: false,
        ).hasMatch(m)) {
      return 'Android 模拟器';
    }
    if (info.platform == 'macOS' && RegExp(r'^Mac\d+,\d+$').hasMatch(m)) {
      return 'Mac';
    }
    return m;
  }

  // Persist only display data. A cached name never implies a live connection.
  static bool rememberReport(Peer peer, DeviceInfo info) {
    if (!peer.trusted || !peer.connected) return false;
    final value = model(info);
    if (value.isEmpty || models[peer.id] == value) return false;
    models[peer.id] = value;
    return true;
  }

  static String suffix(String id) =>
      _suffixes[id] ?? id.substring(0, id.length.clamp(0, 4)).toUpperCase();
  static String text(String id) {
    if (id.isEmpty) return '本机';
    return '${id == _local ? localName : _names[id] ?? models[id] ?? "设备"} · ${suffix(id)}';
  }

  // Only expand IDs in structured tool output and explicit device mentions.
  static String resolve(String token) {
    final matches = {
      ..._names.keys,
      ...models.keys,
      if (_local.isNotEmpty) _local,
    }.where((id) => id.toLowerCase().startsWith(token.toLowerCase()));
    return matches.length == 1 ? text(matches.single) : token;
  }

  static String present(
    String value, {
    bool mentions = false,
    bool markdown = false,
  }) {
    final pattern = mentions
        ? RegExp(r'@([a-fA-F0-9]{64}|[a-fA-F0-9]{10})(?![a-zA-Z0-9])')
        : RegExp(r'\b([a-fA-F0-9]{10})\b');
    return value.replaceAllMapped(pattern, (m) {
      var name = resolve(m[1]!);
      if (markdown) {
        name = name.replaceAllMapped(
          RegExp(r'[\\*_`\[\]()|<>~]'),
          (match) => '\\${match[0]}',
        );
      }
      return mentions ? '@$name' : name;
    });
  }

  static bool update(
    String local,
    List<Peer> peers,
    Map<String, String> aliases,
  ) {
    var changed = false;
    _local = local;
    _names.clear();
    for (final e in aliases.entries) {
      _names[e.key] = primary(e.value, models[e.key] ?? '');
    }
    for (final p in peers.where((p) => p.trusted)) {
      if (p.info != null && rememberReport(p, p.info!)) changed = true;
      if (aliases.containsKey(p.id)) p.alias = aliases[p.id];
      _names[p.id] = p.name;
    }
    final ids = {
      ..._names.keys,
      ...models.keys,
      ...peers.map((p) => p.id),
      if (local.isNotEmpty) local,
    }.toList()..sort();
    _suffixes.clear();
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      var n = 4;
      for (final j in [i - 1, i + 1]) {
        if (j < 0 || j >= ids.length) continue;
        while (n < id.length && ids[j].startsWith(id.substring(0, n))) {
          n++;
        }
      }
      if (n > 4) _suffixes[id] = id.substring(0, n).toUpperCase();
    }
    return changed;
  }

  static void clear() {
    _names.clear();
    _suffixes.clear();
    models.clear();
    lastReports.clear();
    _local = '';
  }
}
