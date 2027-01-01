part of 'directories.dart';

/// No raw paths or RPC actions come from a delegated model. Resolve the
/// request against this device's directory, with the caller's permissions.
extension ExecutorTools on DirectoryService {
  Future<String?> executeTools(
    String caller,
    String text,
    Entry? agent,
    void Function() check,
  ) async {
    final open = OpenInstruction.parse(text);
    if (open != null && agent?['run'] != null) {
      return openOnDevice(
        open,
        caller,
        agent!['run'],
        agent['scope'] ?? '',
        check,
        agent['progress'],
      );
    }
    final kind = classifyAsk(text);
    if (kind == AskKind.chat || forbidsAction(text)) return null;
    if (kind == AskKind.clipboard) return '剪贴板需要在操作设备上确认，请使用设备页。';
    final location = book.execution;
    final candidates = online;
    final explicit = choosePeers(text, candidates).named || text.contains('@');
    final String scope = agent?['scope'] ?? '';
    final question = explicit
        ? text
        : scope.isNotEmpty
        ? '@$scope $text'
        : location.scoped(text, agent);
    final session = book.agents.mesh.online[caller]?.session ?? '';
    final spec = kind == AskKind.devices ? ToolSpec.devices : ToolSpec.folders;
    bool valid() {
      check();
      return !closed &&
          (caller == location.self || book.tools.allGranted(caller, session)) &&
          book.tools.permitsAgent(spec, caller);
    }

    if (!valid()) throw '未授权';
    if (asksForDeviceList(text)) {
      return [
        '执行设备 · ${DeviceNames.localName}',
        for (final p in candidates) '${p.cardName} · ${p.cardStatus}',
      ].join('\n');
    }
    final parts = question.split(RegExp(r'(?:发送|发|传)到\s*'));
    final source = parts.first;
    final ids = RegExp(r'@([0-9a-fA-F]{4,64})(?![0-9a-fA-F])')
        .allMatches(source)
        .map((m) => m[1]!.toLowerCase())
        .toSet();
    final local = ids.isEmpty
        ? (source.contains('执行端') || source.contains('执行设备'))
        : ids.length == 1 &&
              location.self.startsWith(ids.single) &&
              !candidates.any((p) => p.id.startsWith(ids.single));
    final choice = choosePeers(source, candidates);
    final p = local ? null : choice.options.singleOrNull;
    if (parts.length > 2 ||
        ids.length > 1 ||
        !local && (p == null || !choice.named && question.contains('@'))) {
      return '请明确指定一台在线设备。';
    }
    if (p != null &&
        (!book.tools.allGranted(p.id, p.session) ||
            !book.tools.permitsAgent(spec, p.id))) {
      throw '需要设备授权';
    }
    if (kind == AskKind.devices) {
      if (p == null) {
        return '${DeviceNames.localName} · ${Platform.operatingSystemVersion}';
      }
      await refreshInfo(p);
      if (!valid()) throw '权限已变更';
      return '${p.cardName} · ${lan.deviceInfo[p.id]?.$2.summary ?? p.cardStatus}';
    }
    if (kind != AskKind.files) return '请说明要执行的设备操作';
    final keyword =
        RegExp(r'文件名(?:包含|含有|为)\s*([^\s的，。]+)').firstMatch(source)?[1] ??
        FileInstruction.parse(source, follow: false, transfer: false)?.keyword;
    if (parts.length == 2) {
      final to = choosePeers(parts.last, candidates);
      final dest = to.options.singleOrNull;
      if (p == null ||
          !choice.named ||
          dest == null ||
          dest.id == p.id ||
          !to.named ||
          keyword == null ||
          keyword.isEmpty ||
          !book.tools.permitsAgent(ToolSpec.tasks, caller) ||
          !book.tools.allGranted(dest.id, dest.session)) {
        return '请明确指定来源、文件名和目标设备';
      }
      final job = await tasks.preview(
        text,
        [p.id],
        '整理',
        '归档-',
        destination: dest.id,
        local: FileInstruction(['search', 'collect'], keyword),
      );
      final rows = List<Entry>.from(job['rows']);
      if (!valid() ||
          rows.length != 1 ||
          rows.single['path'].toString().split('/').last != keyword ||
          ![p, dest].every(
            (v) =>
                book.tools.allGranted(v.id, v.session) &&
                book.tools.permitsAgent(ToolSpec.tasks, v.id),
          )) {
        return '未匹配唯一的完整文件名，未发送';
      }
      await tasks.confirm(job, rows, true);
      return '${p.cardName} → ${dest.cardName} · ${job["state"]}';
    }
    final roots = p == null
        ? await folderRows()
        : List<Entry>.from(
            (await request(p, {
              'action': 'roots',
              'root': '',
              'path': [],
              'query': '',
            }))['rows'],
          );
    if (!valid()) throw '未授权';
    if (roots.isEmpty) return '没有授权目录';
    if (keyword == null || keyword.isEmpty) {
      return '授权目录 · ${roots.map((r) => r["name"]).join("、")}';
    }
    final hits = <String>[];
    for (final root in roots.take(10)) {
      if (!valid()) throw '未授权';
      final q = {
        'action': 'search',
        'root': root['id'],
        'path': <String>[],
        'query': keyword,
      };
      final r = p == null ? await enumerate(q, valid) : await request(p, q);
      if (!valid()) throw '未授权';
      for (final item in r['rows']) {
        hits.add(item['name']);
      }
      if (hits.length >= 50) break;
    }
    return hits.isEmpty ? '没有匹配文件' : hits.take(50).join('\n');
  }
}
