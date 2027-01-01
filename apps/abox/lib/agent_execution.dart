part of 'workspace.dart';

/// A request stays bound to the topic, local agent and live Iroh sessions
/// the user chose. Recheck the whole set before and after every await.
class _AgentExecution {
  _AgentExecution(
    this.book,
    this.directories,
    this.peers,
    this.target,
    this.check,
  ) : topic = book.current,
      profile = book.selected,
      route = book.current.route,
      revisions = {
        for (final p in [...peers, ?target])
          p.id: book.tools.fileRevision(p.id),
      };
  final Conversations book;
  final DirectoryService directories;
  final Topic topic;
  final Profile? profile;
  final Map<String, dynamic>? route;
  final List<Peer> peers;
  final Peer? target;
  final void Function() check;
  final Map<String, (int, int)> revisions;
  FilePlanRun? planner;
  AgentPlan? plan;
  final reports = <String, String>{};

  void cancel() => planner?.cancel();
  void guard() {
    check();
    if (!topic.autoTools ||
        topic != book.current ||
        book.selected?.id != profile?.id ||
        topic.route != route ||
        route != null && (route!['peer'] != null || route!['tools'] != true)) {
      throw '智能体或会话已更改，请重新发起';
    }
    final online = directories.online;
    for (final p in [...peers, ?target]) {
      if (p.session.isEmpty ||
          !online.any(
            (v) => v.id == p.id && v.session == p.session && v.trusted,
          )) {
        throw '设备连接已变化，请重新选择';
      }
      if (revisions[p.id] != book.tools.fileRevision(p.id)) throw '权限已变更';
      for (final op in plan?.steps ?? const <AgentTool>[]) {
        if (p == target && op != AgentTool.forward) continue;
        if (!book.tools.permitsAgent(op.permission, p.id)) {
          throw '${op.title}权限已关闭';
        }
      }
    }
  }

  Future<AgentPlan> propose(String question, Turn turn) async {
    guard();
    final selected = profile;
    if (selected == null) throw '请配置模型或拆分为简单操作';
    final remote = target != null;
    final available = AgentPlan.offered(book.tools, remote: remote)
        .where(
          (op) =>
              peers.every((p) => book.tools.permitsAgent(op.permission, p.id)),
        )
        .toList();
    turn.answer = '正在规划跨设备操作…';
    book.save();
    final run = planner = FilePlanRun(book, []);
    try {
      final validated =
          await AgentPlan.request(
            question,
            available,
            remote: remote,
            guard: guard,
            ask: (prompt) => run.modelPlan(
              selected,
              topic.modelRoute,
              task: prompt,
              proposal: true,
            ),
          ).timeout(
            const Duration(seconds: 45),
            onTimeout: () {
              run.cancel();
              throw '规划超时，请重试';
            },
          );

      plan = validated;
      guard();
      turn.result = {'steps': validated.label};
      turn.answer = validated.label;
      book.save();
      return validated;
    } on FormatException {
      throw '模型未返回可验证的计划，请重新描述';
    } finally {
      planner = null;
    }
  }

  Future<void> inspect(Iterable<AgentTool> steps, Turn turn) async {
    final service = directories;
    for (final op in steps) {
      if (op != AgentTool.info && op != AgentTool.roots) continue;
      for (final peer in peers) {
        guard();
        if (!book.tools.permitsAgent(op.permission, peer.id)) {
          throw '${op.title}权限已关闭';
        }
        turn.answer = '${peer.cardName} · ${op.title}…';
        book.save();
        final String line;
        if (op == AgentTool.info) {
          final fresh = await service.refreshInfo(peer);
          guard();
          final report = service.lan.deviceInfo[peer.id];
          final info = fresh && report?.$1 == peer.session ? report?.$2 : null;
          line = [
            info?.summary ?? peer.cardStatus,
            if (info?.battery != null) '电量 ${info!.battery}%',
            if (info?.freeBytes != null) '可用空间 ${sizeText(info!.freeBytes!)}',
            if (info == null) '实时数据未上报',
          ].join(' · ');
        } else {
          final result = await service.request(peer, {
            'action': 'roots',
            'root': '',
            'path': [],
            'query': '',
          });
          guard();
          final names = (result['rows'] as List)
              .map((v) => v['name'])
              .join('、');
          line = names.isEmpty ? '未共享目录' : '授权目录 · $names';
        }
        reports[peer.id] = [?reports[peer.id], line].join('\n');
      }
    }
  }

  FileInstruction? instruction;
  // Explicit commands are compiled locally. A validated model proposal is
  // already typed and must not be reinterpreted by text matching.
  Future<FileMatch> preview(
    String text,
    String sourceText, {
    required bool pick,
    required bool transfer,
    required bool downloadsOnly,
    required bool fromCard,
    required FileMatch? prior,
    required String? operation,
    required String? term,
  }) async {
    final engine = directories.tasks;
    final ids = peers.map((p) => p.id).toList();
    final devices = peers;
    final follow = prior != null;
    final destination = target;
    final proposal = plan;
    if (proposal != null) {
      guard();
      final compiled = proposal.instruction;
      final job = await engine.preview(
        text,
        ids,
        '整理',
        '归档-',
        owner: topic,
        destination: destination?.id,
        previousScopes: prior?['scopes'],
        downloadsOnly: downloadsOnly || prior?['downloadsOnly'] == true,
        local: compiled,
        expectedSteps: compiled.steps,
        fixedKeyword: prior?['plan']['keyword'] ?? proposal.keyword,
      );
      guard();
      job['agentSteps'] = proposal.label;
      return job;
    }
    final key = RegExp(r'文件名(?:包含|含有|为)\s*([^\s的，。]+)').firstMatch(text)?[1];
    final hint = follow ? '仅在上一轮清单内执行，keyword 留空。' : '';
    final collect =
        !pick &&
        (transfer ||
            RegExp('下载(?!目录|文件夹|的文件)|收集|取回|(?:保存到|存到)(?:这台电脑|这台手机|本机|本地|当前设备)')
                .hasMatch(text));
    var localSource = sourceText;
    // Remove just the chosen mention, leaving quoted file names intact.
    for (final p in devices) {
      for (final name in {
        p.cardName,
        p.modelName,
        p.name,
        ...?p.alias?.split(RegExp('[，,、]')),
      }) {
        if (name.trim().isNotEmpty) {
          localSource = localSource.replaceFirst(
            RegExp(
              '@${RegExp.escape(name)}(?=[的上里\\s，。！?]|\$)',
              caseSensitive: false,
            ),
            '',
          );
        }
      }
    }
    final local = instruction =
        (operation == null && RegExp('下载全部文件并按类型整理').hasMatch(text)
        ? const FileInstruction(['search', 'collect', 'organize'], '')
        : operation == null
        ? FileInstruction.parse(
            localSource,
            follow: follow,
            transfer: transfer,
            pick: pick,
          )
        : null);
    if (local == null &&
        RegExp('创建|新建').hasMatch(text) &&
        !RegExp('复制|移动').hasMatch(text)) {
      throw '请说明目录名称，例如「新建文件夹 资料」';
    }
    if (pick && (operation != null || local == null)) throw '请先搜索要选择的文件';
    if (transfer &&
        sourceText.trim().replaceAll(RegExp('^(请|把|将|帮我)+'), '').isEmpty) {
      throw '请先指定需要发送的文件';
    }
    final dup = RegExp('去重|查重|重复').hasMatch(text);
    final organize = RegExp('按类型|分类整理').hasMatch(text);
    final simple =
        transfer ||
        !RegExp(
          '删除|改名|重命名|复制|移动|新建|创建|预览|读取|回收|归档|rename|copy|move|trash|read|mkdir|download',
          caseSensitive: false,
        ).hasMatch(text);
    final preview = fromCard && text.startsWith('预览第');
    final ops = [
      'search',
      if (preview) 'read',
      if (dup) 'duplicates',
      if (collect) 'collect',
      if (collect && organize && !transfer) 'organize',
    ];
    return engine.preview(
      text,
      ids,
      '整理',
      '归档-',
      owner: topic,
      destination: pick ? null : destination?.id,
      previousScopes: prior?['scopes'],
      downloadsOnly: downloadsOnly || prior?['downloadsOnly'] == true,
      local: local,
      operation: operation,
      term: term,
      fixedKeyword:
          prior?['plan']['keyword'] ?? key ?? (operation != null ? '' : null),
      instruction:
          '$hint${simple ? "严格按顺序规划 ${ops.join("、")}，不要附加其他步骤。" : ""}用户原话如下\n$text',
      fromCard: fromCard,
      expectedSteps:
          local?.steps ??
          (operation == null && (simple || preview) ? ops : null),
    );
  }
}
