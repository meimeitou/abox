part of 'workspace.dart';

extension _RoutePicker on _WorkspaceState {
  Future<Peer?> _chooseHost(String ref) async {
    final peers = book.agents.mesh.online.values.toList();
    final matches = choosePeers(ref, peers);
    final options = matches.named
        ? matches.options
        : peers
              .where((p) => p.name.toLowerCase() == ref.toLowerCase())
              .toList();
    if (options.isEmpty) throw '找不到指定设备，请用 @ 选择在线设备';
    if (options.length == 1) return options.first;
    final id = await sheet<String>(context, '选择设备', [
      for (final p in options)
        option(p.id, p.cardName, p.availability, _deviceIcon(p)),
    ]);
    return options.where((p) => p.id == id).singleOrNull;
  }

  Future<void> routeQuestion(String input) async {
    final t = current;
    final x = book.execution;
    if (routing || book.active != null) return;
    final original = t.draft;
    final agent = t.agentId;
    final profile = t.profileId;
    final previous = t.messages.lastOrNull;
    final location = t.execution;
    final automatic = t.automatic;
    final shared = t.sharedModel;
    bool valid() =>
        mounted &&
        book.current == t &&
        book.active == null &&
        t.agentId == agent &&
        t.profileId == profile &&
        t.messages.lastOrNull == previous &&
        t.execution == location &&
        t.automatic == automatic &&
        t.sharedModel == shared;
    var sent = false;
    routing = true;
    try {
      var text = input;
      if (text.contains('【知识库摘录】')) {
        if (book.selected == null) throw '请先选择对话模型';
        sent = true;
        await book.send(text, null, plainOnly: true);
        return;
      }
      final command = executionCommand(text);
      Peer? requested;
      if (command != null) {
        requested = await _chooseHost(command.host);
        if (!mounted || requested == null || !valid()) return;
        text = command.prompt;
        if (command.model) {
          if (x.remote(t)) throw '请先选择本机执行，再借用对方模型';
          final options = book.services
              .available('model', peer: requested.id)
              .toList();
          if (options.isEmpty) throw '对方没有共享模型，请在设备详情添加共享服务';
          final id = options.length == 1
              ? options.single['id']
              : await sheet<String>(context, '选择共享模型', [
                  for (final v in options)
                    option(
                      v['id'],
                      v['label'],
                      requested.cardName,
                      Icons.auto_awesome_outlined,
                    ),
                ]);
          if (!valid() || id == null) return;
          final chosen = options.firstWhere((v) => v['id'] == id);
          if (shared?['id'] != id) {
            final yes = await _allowRoute(
              '借用 ${book.services.title(chosen)}',
              '本轮和后续对话将使用此模型。当前智能体在本机运行，问题和近期上下文会发送到模型设备。',
            );
            if (!valid() || !yes) return;
            book.services.useModel(chosen);
          }
          sent = true;
          await book.send(text, null, plainOnly: true);
          return;
        }
      }
      // Resolve the destination on the sender so an alias never gets resolved
      // differently on the machine running the assistant.
      if (requested != null &&
          !forbidsAction(text) &&
          OpenInstruction.parse(text) == null) {
        final send = RegExp(
          r'^(?:把|将)(.+?)(?:发送|发|传)(?:到|给)\s*(@[^@，,。\n]+)[。]?$',
        ).firstMatch(text);
        if (send != null) {
          var name = send[1]!.trim();
          if (const {'原图', '这张图', '这张原图', '这个文件'}.contains(name)) {
            final rows = lastRows().where((r) => r['peer'] == requested!.id);
            final row = previewFile?.row ?? rows.singleOrNull;
            if (row == null || row['peer'] != requested.id) {
              throw '请先选中这台设备上的文件，或指定完整文件名';
            }
            name = row['path'].toString().split('/').last;
          }
          if (!RemoteActions.validFile(name) || name.contains('@')) {
            throw '请指定一张图片或 PDF 的完整文件名';
          }
          final target = await _chooseHost(send[2]!.trim());
          if (target == null || !valid()) return;
          text = '把执行端上的$name发送到 @${target.id}';
        }
      }
      final open = OpenInstruction.parse(text);
      final kind = classifyAsk(text);
      final autoChat =
          kind == AskKind.chat &&
          !automationCommand(text) &&
          !text.contains('@') &&
          t.target.isEmpty &&
          t.filePeers.isEmpty;
      if (requested == null &&
          (!automatic || x.remote(t) || (!autoChat && open?.kind != 'file'))) {
        sent = true;
        await submitAssistant(text);
        return;
      }
      final files = open?.kind == 'file' || open?.kind == 'delivery';
      String? source, destination;
      int bytes = 0;
      if (files) {
        final target = open!.resolve(
          book.agents.mesh.online.values.toList(),
          t.target,
        );
        if (target == null) throw '请用 @ 指定唯一的目标设备';
        destination = target.id;
        if (requested != null && open.kind == 'file') {
          text = '把${open.value}发送到 @$destination 并打开';
        }
        final matches = lastRows().where(
          (r) => r['path'].toString().split('/').last == open.value,
        );
        final row = previewFile?.name == open.value
            ? previewFile!.row
            : matches.singleOrNull;
        source = requested?.id ?? row?['peer'] ?? x.self;
        bytes = row?['size'] ?? 0;
        if (requested == null && source == x.self) {
          sent = true;
          await submitAssistant(text);
          return;
        }
      }
      final options = await x.recommendations(
        t,
        requested: requested?.id,
        source: source,
        destination: destination,
        bytes: bytes,
        needsFiles: files,
        needsTools: open != null || kind != AskKind.chat,
      );
      if (!mounted || !valid()) return;
      if (options.isEmpty) throw '没有符合条件的执行设备，请检查连接、智能体版本及模型权限';
      var pick = options.first;
      if (pick.peer == null) {
        sent = true;
        await submitAssistant(text);
        return;
      }
      final ties = options
          .where((v) => v.score == pick.score && v.peer != null)
          .toList();
      if (ties.length > 1) {
        final key = await sheet<String>(context, '选择本轮执行设备', [
          for (final v in ties)
            option(
              v.consent,
              v.peer!.cardName,
              '${v.offer["label"]} · ${v.offer["model"]}',
              Icons.devices,
            ),
        ]);
        if (!valid() || key == null) return;
        pick = ties.firstWhere((v) => v.consent == key);
      }
      final host = pick.peer!;
      final scope = '${pick.consent}/${destination ?? ""}/${t.autoTools}';
      if (t.lastChoice != scope) {
        final fileInfo = destination == null
            ? ''
            : '将把 ${open!.value} 发到 ${x.name(destination)}。';
        final yes = await _allowRoute(
          '由 ${host.cardName} 执行本轮？',
          '${requested == null ? pick.reason : "按你的指定切换本轮执行设备"}。$fileInfo将发送本轮问题和近期上下文，使用 ${pick.offer["label"]}。',
        );
        if (!valid() || !yes) return;
      }
      if (book.agents.mesh.online[host.id]?.session != host.session ||
          x.capabilities(host.id)?.operations.contains('execute') != true) {
        throw '设备连接或授权已变化，请再次选择';
      }
      t.lastChoice = scope;
      sent = true;
      await book.send(text, null, plainOnly: true, runAt: pick);
    } catch (e) {
      if (mounted) notice(e is String ? e : '无法选择设备，请检查共享权限');
    } finally {
      routing = false;
      if (!sent &&
          mounted &&
          current == t &&
          (t.draft.isEmpty || t.draft == original)) {
        t.restoreDraft = true;
        t.draft = original.isEmpty ? input : original;
        t.localDraft = true;
        book.refreshAgents();
      }
    }
  }

  Future<bool> _allowRoute(String title, String detail) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(detail),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('继续'),
            ),
          ],
        ),
      ) ??
      false;
}
