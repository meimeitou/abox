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

class PairInvite {
  const PairInvite._(this.id, this.relay, this.token, this.expires);
  final String id, relay, token;
  final DateTime expires;
  static final _id = RegExp(r'^[0-9a-f]{64}$');
  static const ttl = Duration(minutes: 5);
  factory PairInvite.issue(String id, String address) {
    if (!_id.hasMatch(id)) throw const FormatException('设备尚未就绪');
    final rng = Random.secure();
    return PairInvite._(
      id,
      normalizeRelay(address),
      List.generate(
        32,
        (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join(),
      DateTime.now().add(ttl),
    );
  }
  String get code => Uri(
    scheme: 'abox',
    host: 'pair',
    path: '/2',
    queryParameters: {
      'id': id,
      'relay': relay,
      'ticket': token,
      'until': expires.millisecondsSinceEpoch.toString(),
    },
  ).toString();
  factory PairInvite.read(String raw, String me) {
    const invalid = FormatException('邀请格式不正确，请复制完整邀请');
    if (raw.length > 1024) throw invalid;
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
    return PairInvite._(
      id,
      normalizeRelay(q['relay'] ?? ''),
      token,
      DateTime.fromMillisecondsSinceEpoch(until),
    );
  }
}
