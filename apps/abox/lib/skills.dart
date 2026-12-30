part of 'directories.dart';

// Only declarative operations are portable. No root IDs, grants or execution history.
class AssistantSkill {
  const AssistantSkill(this.name, this.spec, this.version);
  final String name;
  final FlowSpec spec;
  final int version;
  Entry get wire => {'name': name, 'spec': spec.wire, 'version': version};
  static AssistantSkill read(Entry v) {
    final String name = v['name'];
    final int version = v['version'];
    if (name.trim().isEmpty ||
        name.length > 60 ||
        sensitiveText(name) ||
        version < 1 ||
        version > 100000) {
      throw '技能名称或版本不正确';
    }
    final s = FlowSpec.read(v['spec']);
    if (sensitiveText(s.keyword)) throw '请移除敏感信息';
    return AssistantSkill(name, s, version);
  }
}

class FileRule {
  const FileRule(this.kind, this.value);
  static const labels = {
    'recent': '近几天（含今天）',
    'group': '文件类别',
    'include': '路径包含',
    'exclude': '路径不含',
    'type': '扩展名为',
    'min': '至少字节',
    'max': '至多字节',
    'prefix': '文件名开头',
  };
  final String kind, value;
  Entry get wire => {'kind': kind, 'value': value};
  String get title => '${labels[kind]} · $value';
  factory FileRule.read(Entry m) {
    final String k = m['kind'], v = m['value'];
    final n = int.tryParse(v) ?? -1;
    if (!labels.containsKey(k) ||
        v.trim().isEmpty ||
        v.length > 60 ||
        sensitiveText(v) ||
        k == 'recent' && (n < 1 || n > 366) ||
        k == 'group' && v != '文档' ||
        (['min', 'max'].contains(k) && (n < 0 || n > 16 << 30))) {
      throw '节点条件无效';
    }
    return FileRule(k, v);
  }
  bool _recent(dynamic modified, int days) {
    if (modified is! int) return false;
    final now = DateTime.now();
    return modified >=
            DateTime(
              now.year,
              now.month,
              now.day - days + 1,
            ).millisecondsSinceEpoch &&
        modified <
            DateTime(now.year, now.month, now.day + 1).millisecondsSinceEpoch;
  }

  bool matches(Entry row) {
    final path = (row['path'] as String).toLowerCase(), v = value.toLowerCase();
    return switch (kind) {
      'recent' => _recent(row['modified'], int.parse(value)),
      'group' => RegExp(
        r'\.(pdf|docx?|txt|xlsx?|pptx?|md|csv|rtf|odt)$',
      ).hasMatch(path),
      'include' => path.contains(v),
      'exclude' => !path.contains(v),
      'type' => path.endsWith('.$v'),
      'prefix' => path.split('/').last.startsWith(v),
      'min' => row['size'] >= int.parse(v),
      'max' => row['size'] <= int.parse(v),
      _ => false,
    };
  }
}
