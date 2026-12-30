import 'dart:convert';

import 'conversations.dart';
import 'sensitive.dart';

const spaceKinds = {
  '全部': 'all',
  '收藏': 'stars',
  '文件': 'files',
  '文本': 'notes',
  '链接': 'links',
  '剪贴板': 'clips',
  '图片': 'images',
  '文件夹': 'trees',
};

bool validSpaceTerm(String term, String kind) =>
    spaceKinds.containsKey(kind) &&
    (term.trim().isNotEmpty || kind != '全部') &&
    utf8.encode(term).length <= 256 &&
    !RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(term) &&
    !sensitiveText(term);

// Project only the fields that may be disclosed. Never serialize the local row,
// its source device, receipt path, transport tokens, or activity/approval history.
Json spacePage(Information info, Json q, {required bool clips}) {
  final filter = spaceKinds.entries
      .singleWhere((v) => v.value == q['root'])
      .key;
  final String query = q['query'];
  if (!validSpaceTerm(query, filter)) throw '请输入有效的关键词';
  final match = ItemQuery(query, filter);
  int skip = q['offset'] ?? 0, bytes = 0;
  final rows = <Json>[];
  for (final i in info.items) {
    final t = i.file;
    if (t != null &&
        (i.localImage ||
            !t.incoming ||
            t.status != 'complete' ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(t.id))) {
      continue;
    }
    if (i.clip && (!clips || !i.star)) continue;
    if (!match.accepts(i) ||
        sensitiveText(i.body) ||
        sensitiveText(i.category)) {
      continue;
    }
    if (skip-- > 0) continue;
    final row = <String, dynamic>{
      'body': i.body,
      'kind': i.kind,
      'category': i.category,
      'clip': i.clip,
      'star': i.star,
      if (t != null) ...{'id': t.id, 'size': t.size, 'tree': t.directory},
    };
    final length = utf8.encode(jsonEncode(row)).length;
    if (length > 300000) continue;
    if (rows.length >= 30 || bytes + length > 300000) {
      return {'rows': rows, 'more': true};
    }
    rows.add(row);
    bytes += length;
  }
  return {'rows': rows, 'more': false};
}

bool validSpacePage(Json result) {
  final rows = result['rows'];
  if (rows is! List ||
      rows.length > 30 ||
      result['more'] is! bool ||
      rows.isEmpty && result['more'] == true) {
    return false;
  }
  for (final r in rows) {
    if (r is! Json ||
        r['body'] is! String ||
        r['category'] is! String ||
        (r['category'] as String).length > 32 ||
        r['clip'] is! bool ||
        r['star'] is! bool ||
        r['clip'] == true && r['star'] != true) {
      return false;
    }
    final String text = r['body'];
    if (text.trim().isEmpty ||
        utf8.encode(text).length > 65536 ||
        sensitiveText(text)) {
      return false;
    }
    if (['文本', '链接'].contains(r['kind'])) {
      if (r['id'] != null || r['tree'] != null || r['size'] != null) {
        return false;
      }
    } else if (r['clip'] == true || !_validReceipt(r)) {
      return false;
    }
  }
  return true;
}

bool _validReceipt(Json r) {
  final text = r['body'];
  if (text is! String ||
      text.trim().isEmpty ||
      sensitiveText(text) ||
      !['文件', '文件夹', '图片', '文档', '视频', '其他'].contains(r['kind']) ||
      r['id'] is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(r['id']) ||
      r['size'] is! int ||
      r['size'] < 0 ||
      r['size'] > 16 << 30 ||
      r['tree'] != (r['kind'] == '文件夹') ||
      utf8.encode(text).length > 240 ||
      text == '.' ||
      text == '..' ||
      RegExp(r'[/\\:\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]')
          .hasMatch(text)) {
    return false;
  }
  return true;
}

bool validLibraryPage(Json page) {
  final rows = page['rows'];
  if (rows is! List ||
      rows.length > 30 ||
      page['more'] is! bool ||
      rows.isEmpty && page['more'] == true) {
    return false;
  }
  const fields = {'id', 'kind', 'body', 'tree', 'size', 'time', 'digest'};
  for (final row in rows) {
    if (row is! Json ||
        !row.keys.every(fields.contains) ||
        !_validReceipt(row) ||
        row['time'] is! int ||
        row['time'] < 0 ||
        row['time'] > 8640000000000000 ||
        (row.containsKey('digest') &&
            (row['tree'] != false ||
                row['digest'] is! String ||
                !validDigest(row['digest'])))) {
      return false;
    }
  }
  return true;
}

bool canRetrieve(Information info, Json q) => info.items.any((i) {
  final t = i.file;
  return t != null &&
      t.incoming &&
      t.status == 'complete' &&
      t.id == q['root'] &&
      t.size.toString() == q['query'] &&
      t.name == (q['path'] as List).single &&
      t.directory == (q['action'] == 'space_tree');
});
