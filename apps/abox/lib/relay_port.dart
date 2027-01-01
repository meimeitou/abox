import 'dart:io';
import 'dart:math';

int? parseRelayPort(String value) {
  if (!RegExp(r'^[0-9]{1,5}$').hasMatch(value)) return null;
  final port = int.parse(value);
  return port > 0 && port <= 65535 ? port : null;
}

/// Return the authority accepted by the native HTTPS relay transport.
String normalizeRelay(String input) {
  final clean = input
      .trim()
      .toLowerCase()
      .replaceFirst(RegExp(r'^https://'), '')
      .replaceFirst(RegExp(r'/$'), '');
  final parts = clean.split(':');
  const error = FormatException('请输入域名或 IPv4 地址，可附加 1 至 65535 的端口');
  if (parts.length > 2 || clean.length > 259) throw error;
  final port = parts.length == 2 ? parseRelayPort(parts.last) : 443;
  final host = parts.first;
  final labels = host.split('.');
  if (port == null ||
      host.length > 253 ||
      labels.length < 2 ||
      labels.any(
        (s) => !RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(s),
      )) {
    throw error;
  }
  if (!RegExp('[a-z]').hasMatch(labels.last)) {
    if (labels.length != 4 ||
        labels.any(
          (s) =>
              int.tryParse(s) == null ||
              int.parse(s) > 255 ||
              s != int.parse(s).toString(),
        ) ||
        ['0', '127'].contains(labels.first) ||
        int.parse(labels.first) >= 224 ||
        host.startsWith('169.254.')) {
      throw error;
    }
  }
  return port == 443 ? host : '$host:$port';
}

List<String> directAddresses(String raw) {
  const invalid = FormatException(
    '请填写有效的主机和端口，例如 192.168.1.8:17890 或 [::1]:17890',
  );
  final out = <String>{};
  for (final entry
      in raw.trim().split(RegExp(r'[\s,，]+')).where((s) => s.isNotEmpty)) {
    final i = entry.lastIndexOf(':');
    if (i < 1 || entry.length > 259) throw invalid;
    final host = entry.substring(0, i).toLowerCase();
    final port = parseRelayPort(entry.substring(i + 1));
    if (port == null) throw invalid;
    if (host.startsWith('[') && host.endsWith(']')) {
      final ip = InternetAddress.tryParse(host.substring(1, host.length - 1));
      if (ip == null ||
          ip.type != InternetAddressType.IPv6 ||
          ip.isMulticast ||
          ip.rawAddress.every((b) => b == 0) ||
          host.contains('%')) {
        throw invalid;
      }
    } else {
      final labels = host.split('.');
      if (host.length > 253 ||
          labels.any(
            (l) =>
                !RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(l),
          )) {
        throw invalid;
      }
      if (!RegExp('[a-z]').hasMatch(labels.last)) {
        final ip = InternetAddress.tryParse(host);
        if (ip == null ||
            ip.isMulticast ||
            ip.address != host ||
            host == '0.0.0.0' ||
            host == '255.255.255.255') {
          throw invalid;
        }
      }
    }
    out.add('$host:$port');
    if (out.length > 8) throw const FormatException('最多添加 8 个地址');
  }
  return out.toList();
}

class PairInvite {
  const PairInvite._(
    this.id,
    this.relay,
    this.token,
    this.expires, [
    this.addresses = const [],
  ]);
  final List<String> addresses;
  bool get direct => addresses.isNotEmpty;
  final String id, relay, token;
  final DateTime expires;
  static final _id = RegExp(r'^[0-9a-f]{64}$');
  static const ttl = Duration(minutes: 5);
  factory PairInvite.issue(String id, String address, {bool direct = false}) {
    final routes = direct ? directAddresses(address) : <String>[];
    if (direct && routes.isEmpty) throw const FormatException("请先填写本机直连地址");
    if (!_id.hasMatch(id)) throw const FormatException('设备尚未就绪');
    final rng = Random.secure();
    return PairInvite._(
      id,
      direct ? '' : normalizeRelay(address),
      List.generate(
        32,
        (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join(),
      DateTime.now().add(ttl),
      routes,
    );
  }
  String get code => Uri(
    scheme: 'abox',
    host: 'pair',
    path: '/2',
    queryParameters: {
      'id': id,
      if (direct) 'direct': addresses.join(',') else 'relay': relay,
      'ticket': token,
      'until': expires.millisecondsSinceEpoch.toString(),
    },
  ).toString();
  factory PairInvite.read(String raw, String me) {
    const invalid = FormatException('邀请格式不正确，请复制完整邀请');
    if (raw.length > 3072) throw invalid;
    final u = Uri.tryParse(raw.trim());
    if (u == null ||
        u.scheme != 'abox' ||
        u.authority != 'pair' ||
        u.path != '/2' ||
        u.hasFragment ||
        u.queryParametersAll.length != 4 ||
        u.queryParametersAll.values.any((v) => v.length != 1)) {
      throw invalid;
    }
    final q = u.queryParameters;
    final id = q['id'] ?? '',
        token = q['ticket'] ?? '',
        until = int.tryParse(q['until'] ?? '') ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!_id.hasMatch(id) ||
        !_id.hasMatch(token) ||
        until > now + ttl.inMilliseconds + 30000) {
      throw invalid;
    }
    if (until <= now) throw const FormatException('邀请已过期，请让对方重新生成');
    if (id == me) throw const FormatException('不能与本机配对');
    final routes = directAddresses(q['direct'] ?? '');
    return PairInvite._(
      id,
      routes.isNotEmpty ? '' : normalizeRelay(q['relay'] ?? ''),
      token,
      DateTime.fromMillisecondsSinceEpoch(until),
      routes,
    );
  }
}
