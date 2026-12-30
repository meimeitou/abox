import 'dart:convert';
import 'dart:io';

import 'lan.dart';

typedef ShareRow = Map<String, dynamic>;

List<ShareRow> parseShare(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! List || decoded.any((row) => row is! ShareRow)) {
    throw const FormatException();
  }
  final rows = List<ShareRow>.from(decoded);
  if (rows.isEmpty || rows.length > 100) throw const FormatException();
  final tokens = <String>{};
  for (final row in rows) {
    for (final field in [
      'size',
      'completed',
      'sent',
      'checkpoint',
      'skipped',
      'count',
    ]) {
      final value = row[field];
      if (value != null &&
          (value is! int || value < 0 || value > 100 * (16 << 30))) {
        throw const FormatException();
      }
    }
    // Priority is an epoch timestamp, not a byte count.
    for (final field in ['priority', 'created']) {
      final value = row[field];
      if (value != null &&
          (value is! int || value < 0 || value > 8640000000000000)) {
        throw const FormatException();
      }
    }
    final target = row['target'];
    if (target != rows.first['target'] ||
        target != null &&
            (target is! String ||
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(target))) {
      throw const FormatException();
    }
    final text = row['text'];
    if (text is String) {
      if (text.trim().isEmpty ||
          utf8.encode(text).length > 65536 ||
          row.containsKey('token')) {
        throw const FormatException();
      }
    } else {
      final token = row['token'];
      if (text != null ||
          token is! String ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(token) ||
          !tokens.add(token) ||
          row['name'] is! String) {
        throw const FormatException();
      }
      final name = (row['name'] as String).replaceAll(
        RegExp(r'[/\\:\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]'),
        '_',
      );
      if (name.trim().isEmpty ||
          name == '.' ||
          name == '..' ||
          utf8.encode(name).length > 240) {
        throw const FormatException();
      }
      row['name'] = name;
    }
  }
  return rows;
}

/// Native share manifests describe imported items. Once accepted the durable
/// batch owns ordering, counters and checkpoints independently of row zero.
class FileBatch {
  FileBatch(this.folder, this.rows)
    : target = rows.first['target'],
      internet = rows.first['internet'] == true,
      created = rows.first['created'] ?? 0,
      order = rows.first['priority'],
      state = rows.first['state'] ?? 'queued',
      completed = rows.first['completed'] ?? 0,
      skipped = rows.first['skipped'] ?? 0,
      sent = rows.first['sent'] ?? 0,
      current = rows.first['checkpoint'] ?? 0;
  final Directory folder;
  final List<ShareRow> rows;
  final String target;
  final int created;
  final bool internet;
  String state;
  int? order;
  int get priority => order ?? created;
  Transfer? transfer;
  int skipped, completed, sent, current;
  bool stopping = false, storageError = false;
  int _saving = 0;
  bool get saving => _saving != 0;
  Future<void> get writes => _writes;
  Future<void> _writes = Future.value();

  static File journal(Directory dir) => File('${dir.path}/batch.json');
  static Future<FileBatch> load(Directory dir) async =>
      FileBatch.decode(dir, await journal(dir).readAsString());
  factory FileBatch.decode(Directory dir, String raw) {
    final data = jsonDecode(raw);
    if (data is! ShareRow ||
        data['rows'] is! List ||
        data['state'] is! String ||
        data['target'] is! String ||
        data['created'] is! int ||
        data['internet'] is! bool) {
      throw const FormatException();
    }
    final saved = data.remove('rows') as List;
    if (saved.isEmpty || saved.any((v) => v is! ShareRow)) {
      throw const FormatException();
    }
    final rows = parseShare(
      jsonEncode([
        for (final row in saved) {...row as ShareRow, ...data},
      ]),
    );
    if (rows.any((r) => r['token'] == null || r['size'] is! int)) {
      throw const FormatException();
    }
    final job = FileBatch(dir, rows);
    if (data['cursor'] != rows.first['token'] ||
        job.current > rows.first['size'] ||
        job.skipped > job.completed ||
        job.count > 100) {
      throw const FormatException();
    }
    return job;
  }

  void moveFailuresToEnd(String error) {
    rows.first['failure'] = error;
    if (rows.any((e) => e['failure'] == null)) {
      rows.add(rows.removeAt(0));
      current = 0;
    }
  }

  String get id => folder.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
  int get count => completed + rows.length;
  int get total =>
      sent + rows.fold<int>(0, (v, r) => v + (r['size'] as int? ?? 0));
  int get bytes => (sent + current).clamp(0, total);
  double get fraction => total == 0 ? completed / count : bytes / total;
  String get progress =>
      '$completed/$count 项 · ${sizeText(bytes)} / ${sizeText(total)}';
  void advance() {
    final item = rows.removeAt(0);
    if (item['skip'] == true) skipped++;
    sent += item['size'] as int? ?? 0;
    completed++;
    current = 0;
  }

  Future<void> save(String next) {
    state = next;
    final data = jsonEncode({
      'target': target,
      'created': created,
      'internet': internet,
      'state': next,
      'priority': ?order,
      'completed': completed,
      'skipped': skipped,
      'sent': sent,
      'cursor': rows.first['token'],
      'checkpoint': current,
      'rows': [
        for (final row in rows)
          {
            for (final key in const [
              'name',
              'token',
              'tree',
              'size',
              'count',
              'outbox',
              'skip',
              'failure',
            ])
              if (row.containsKey(key)) key: row[key],
          },
      ],
    });
    _saving++;
    return _writes = _writes.catchError((Object _) {}).then((_) async {
      try {
        final tmp = File('${folder.path}/batch.tmp');
        await tmp.writeAsString(data, flush: true);
        await tmp.rename(journal(folder).path);
        storageError = false;
      } catch (_) {
        storageError = true;
        state = 'failed';
        rethrow;
      } finally {
        _saving--;
      }
    });
  }
}
