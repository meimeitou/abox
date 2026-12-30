part of 'directories.dart';

bool textDocument(String path) => RegExp(
  r'\.(txt|md|csv|json|log|pdf)$',
  caseSensitive: false,
).hasMatch(path);

String? matchingExcerpt(String text, String term) {
  final m = RegExp(RegExp.escape(term), caseSensitive: false).firstMatch(text);
  if (m == null || term.isEmpty) return null;
  final start = max(0, m.start - 45), end = min(text.length, m.end + 70);
  return '${start > 0 ? "…" : ""}${text.substring(start, end).replaceAll(RegExp(r"\s+"), " ")}${end < text.length ? "…" : ""}';
}

// Local extractive summary, no external provider or interpretation of instructions.
String documentBrief(String text) {
  final sentences = text
      .split(RegExp(r'[\n。！？!?]+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .take(300)
      .toSet()
      .toList();
  if (sentences.isEmpty) return '没有可提取的文本';
  final key = RegExp(
    r'结论|决定|截止|金额|时间|计划|负责人|风险|要点|待办|总结|目标|deadline|total|summary|\d{4}[-年/]',
    caseSensitive: false,
  );
  final selected = {
    0,
    ...sentences.asMap().keys.where((i) => key.hasMatch(sentences[i])).take(4),
  };
  for (int i = 1; i < sentences.length && selected.length < 4; i++) {
    selected.add(i);
  }
  return '本机摘录 · ${text.length} 字符\n${(selected.toList()..sort()).map((i) => '• ${String.fromCharCodes(sentences[i].runes.take(160))}').join('\n')}';
}

extension FileText on TaskEndpoint {
  Future<String> document(Entry row) async {
    if (!textDocument(row['path']) || row['size'] > 2 << 20) {
      throw '仅支持 2 MiB 内的文本或 PDF';
    }
    if ((row['path'] as String).toLowerCase().endsWith('.pdf')) {
      return await folders.invokeMethod<String>('taskPdf', {
            ...args,
            'hash': row['hash'],
          }) ??
          '';
    }
    return utf8.decode(
      await blob(row['hash']).readAsBytes(),
      allowMalformed: true,
    );
  }
}
