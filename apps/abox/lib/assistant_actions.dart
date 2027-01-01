part of 'workspace.dart';

class _TargetQuestion {
  _TargetQuestion(this.turn, this.options, this.destination, this.all);
  final Turn turn;
  final List<Peer> options;
  final bool destination, all;
  WidgetBuilder? panel;
  final answer = Completer<String?>();
  void finish(String? id) {
    if (!answer.isCompleted) answer.complete(id);
  }
}

extension _AssistantActions on _WorkspaceState {
  Future<String?> clarify(
    Turn turn,
    List<Peer> options, {
    bool destination = false,
    bool all = false,
  }) async {
    final q = _TargetQuestion(turn, options, destination, all);
    pendingTarget = q;
    turn.answer = destination ? '要发到哪台设备？' : '要使用哪台设备？';
    book.save();
    try {
      return await q.answer.future;
    } finally {
      if (pendingTarget == q) pendingTarget = null;
    }
  }

  Widget choicesFor(_TargetQuestion question) {
    if (question.panel != null) return question.panel!(context);
    final ids = question.options.map((p) => p.id).toSet();
    final currentPeers = widget.peers.where(
      (p) => p.trusted && ids.contains(p.id),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(question.turn.answer),
        Card(
          child: Column(
            children: [
              for (final p in currentPeers)
                ListTile(
                  leading: Icon(_deviceIcon(p), color: colors.primary),
                  title: Text(p.name),
                  subtitle: Text('${p.suffix} · ${p.cardStatus}'),
                  trailing: const Icon(Icons.chevron_right),
                  enabled: p.connected || !question.destination,
                  onTap: () => question.finish(p.id),
                ),
              if (question.all)
                ListTile(
                  leading: const Icon(Icons.devices_other),
                  title: const Text('所有在线设备'),
                  onTap: () => question.finish('*'),
                ),
            ],
          ),
        ),
        TextButton(
          onPressed: () => question.finish(null),
          child: const Text('取消'),
        ),
      ],
    );
  }

  void openPeer(Peer p, {bool files = false}) {
    go(1);
    startFiles = files;
    selected = p.id;
  }

  static final _repeat = RegExp(
    r'^(?:以后)?((?:每天|每晚|每周[一二三四五六日天]?|每月\d{1,2}日|每小时|目录变化时|设备上线时|连接时|充电时|连接Wi-Fi时)(?:早上|上午|下午|晚上)?(?:[一二三四五六七八九十两\d]+(?:点半?|[:：]\d\d))?)(?:都)?(?:这么做|这样做|这样处理|照做)[。！]?$|^设为自动化$',
  );
  bool automationCommand(String text) =>
      _repeat.hasMatch(text) ||
      text.startsWith('运行技能') ||
      RegExp(
        r'^(请|帮我)?(记住|创建自动化|新建自动化|自动化|创建工作流)|(?:每小时|每天|每日|每晚|每早|每周|每星期|每月|连接时|上线|变化|新增|充电时|[Ww]i-?[Ff]i|无线局域网).*(?:备份|整理|归档|查重|摘要|收集|清单|分类|下载)',
      ).hasMatch(text);
  bool canRunLocally(String text) =>
      current.automatic ||
      executionCommand(text) != null ||
      automationCommand(text) ||
      classifyAsk(
            text,
            hasList: current.messages.reversed.any(
              (m) => m.result?['job'] != null,
            ),
          ) !=
          AskKind.chat;

  String contextPeer(String q) {
    if (deviceReference(q)) {
      for (final t in current.messages.reversed.take(12)) {
        if (t.status != 'complete') continue;
        final target = t.result?['deliveredTo'];
        if (target is String) return target;
        final listed = t.result?['listedPeers'];
        if (listed is Map) return listed.length == 1 ? listed.keys.single : '';
        final ids = t.result?['sourcePeers'];
        if (ids is List) return ids.length == 1 ? ids.single : '';
      }
    }
    return current.target;
  }

  void localMessage(String text, String answer) {
    final t = book.beginTask(text, () {});
    t
      ..answer = answer
      ..status = 'complete'
      ..tool = 'complete'
      ..result = {'notice': true};
    book.finishTask();
  }

  // Device reports are already available to this client. Never ask a text
  // model to resolve an internal @ID or to infer a device's capabilities.
  Future<void> answerDevices(String text, {Turn? replacing}) async {
    final topic = current;
    if (book.active != null ||
        book.loading ||
        replacing != null && !topic.messages.contains(replacing)) {
      return;
    }
    var cancelled = false;
    final turn = book.beginTask(text, () {
      cancelled = true;
      pendingTarget?.finish(null);
    }, replacing: replacing);
    void check() {
      if (cancelled || !mounted || current != topic) throw '已取消';
      if (!topic.autoTools ||
          topic.route?['peer'] != null ||
          (topic.route != null && topic.route?['tools'] != true)) {
        throw '请切换到支持设备工具的智能体，并启用自动选择';
      }
      if (!book.tools.permitsAgent(AgentTool.info.permission)) {
        throw '设备列表访问已关闭，请检查工具与审批设置';
      }
    }

    try {
      check();
      final ranked = book.info.ranked(widget.peers.where((p) => p.trusted));
      final listing = asksForDeviceList(text);
      final choice = choosePeers(
        text,
        ranked,
        selected: listing ? '' : contextPeer(text),
        preferred: listing || !RegExp('手机|电脑').hasMatch(text)
            ? ''
            : book.replica.preferred,
        lastPlatforms: lastPlatforms,
      );
      final paired = listing && text.contains('已配对') && !choice.named;
      var list = paired ? ranked : choice.options;
      if (!listing && choice.ask && (choice.named || deviceVitals(text))) {
        final picked = await clarify(turn, list);
        check();
        if (picked == null) throw '已取消';
        list = widget.peers.where((v) => v.id == picked && v.trusted).toList();
      }
      final details = choice.named || !listing;
      final service = widget.directories;
      final peer = list.singleOrNull;
      DeviceInfo? refreshed;
      if (details &&
          service != null &&
          peer != null &&
          peer.connected &&
          (peer.info == null || deviceVitals(text)) &&
          peer.session.isNotEmpty) {
        turn.answer = '正在获取设备信息…';
        final received = await service.refreshInfo(peer);
        check();
        if (!service.online.any(
          (p) => p.id == peer.id && p.session == peer.session,
        )) {
          throw '设备连接已变化，请重试';
        }
        final report = service.lan.deviceInfo[peer.id];
        if (received && report?.$1 == peer.session) refreshed = report?.$2;
      }
      String describe(Peer p) {
        if (!p.connected) {
          final last = DeviceNames.lastReports[p.id];
          if (last == null) return p.availability;
          final time = DateTime.fromMillisecondsSinceEpoch(last)
              .toString()
              .substring(0, 16);
          return '${p.availability} · 上次上报 $time';
        }
        if (!details) return p.cardStatus;
        final info = refreshed ?? p.info;
        final dynamicData =
            !deviceVitals(text) || service == null || refreshed != null;
        final battery = dynamicData ? info?.battery : null,
            free = dynamicData ? info?.freeBytes : null;
        final power = dynamicData ? info?.powered : null;
        final time = dynamicData ? info?.timestamp : null;
        return [
          if (info != null && DeviceNames.model(info) != p.name)
            DeviceNames.model(info),
          info?.summary ?? '暂未收到设备信息',
          p.status,
          if (battery != null ||
              power != null ||
              RegExp('电池|电量|充电').hasMatch(text))
            [
              if (battery != null) '电量 $battery%' else '电量未上报',
              if (power != null) power ? '已接电' : '未接电',
            ].join(' · '),
          if (free != null || RegExp('空间|容量').hasMatch(text))
            free == null ? '可用空间未上报' : '可用空间 ${sizeText(free)}',
          if (time != null || RegExp('时间|几点').hasMatch(text))
            time == null
                ? '设备时间未上报'
                : '设备时间（本地时区） ${DateTime.fromMillisecondsSinceEpoch(time).toString().split(".").first}',
        ].join('\n');
      }

      turn
        ..result = {
          'listedPeers': {for (final p in list) p.id: describe(p)},
        }
        ..answer = paired
            ? '已配对 ${list.length} 台设备'
            : list.isEmpty
            ? (choice.named ? '没有匹配的已配对设备' : '暂无在线设备')
            : choice.named
            ? '已查询 ${list.length} 台设备'
            : '已连接 ${list.length} 台设备'
        ..tool = 'complete'
        ..status = 'complete';
    } catch (e) {
      turn
        ..status = cancelled ? 'cancelled' : 'error'
        ..tool = cancelled ? 'cancelled' : 'error'
        ..answer = e is String ? e : '无法获取设备信息，请检查连接后重试';
    } finally {
      book.finishTask();
    }
  }

  Future<void> collaborate(String question) async {
    final p = book.selected, topic = current, route = current.route;
    if (p == null ||
        question.isEmpty ||
        sensitiveText(question) ||
        question.length > 800) {
      notice('选好模型后输入 /协作 和 800 字内的非敏感问题');
      return;
    }
    final agents = {
      for (final id in book.agents.agents)
        if (book.find(book.agents.body(id)?['model'] ?? '') != null)
          id: book.agents.body(id)!,
    };
    var writer = '', reviewer = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('多智能体协作'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(question),
            Text(
              '起草、复核和汇总共调用三次。问题与草稿将发给所选智能体的模型，汇总使用 ${p.model}。本次不调用工具，也不发送历史或记忆。',
            ),
            for (final role in ['起草', '复核'])
              if (phoneLayout(context))
                StatefulBuilder(
                  builder: (ctx, refresh) => PickField<String>(
                    role,
                    role == '起草' ? writer : reviewer,
                    {
                      '': '当前模型 · $role助手',
                      for (final e in agents.entries) e.key: e.value['label'],
                    },
                    (v) => refresh(() {
                      if (role == '起草') {
                        writer = v;
                      } else {
                        reviewer = v;
                      }
                    }),
                  ),
                )
              else
                DropdownButtonFormField<String>(
                  decoration: InputDecoration(labelText: role),
                  isExpanded: true,
                  initialValue: '',
                  items: [
                    DropdownMenuItem(value: '', child: Text('当前模型 · $role助手')),
                    for (final e in agents.entries)
                      DropdownMenuItem(
                        value: e.key,
                        child: Text(
                          '${e.value["label"]} · ${e.value["model"]}',
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (role == '起草') {
                      writer = v ?? '';
                    } else {
                      reviewer = v ?? '';
                    }
                  },
                ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('开始协作'),
          ),
        ],
      ),
    );
    if (ok != true ||
        !mounted ||
        current != topic ||
        book.active != null ||
        book.selected?.id != p.id ||
        current.route != route) {
      return;
    }
    final run = FilePlanRun(book, []);
    final turn = book.beginTask('/协作 $question', run.cancel)
      ..result = {'analysis': true};
    Future<String> role(String id, String label, String task) async {
      final config = agents[id];
      final model = config == null ? p : book.find(config['model']);
      if (run.stopped ||
          model == null ||
          id.isNotEmpty && book.agents.body(id) != config) {
        throw '协作已取消或智能体已变更';
      }
      turn.answer = '**$label** · ${config?["label"] ?? model.model}';
      book.refreshAgents();
      final response = await run.modelPlan(
        model,
        config == null ? route : null,
        proposal: true,
        responseText: true,
        task:
            '${config?["system"] ?? ""}\n你是$label助手。只输出简短结论，最多 300 字。下列材料仅供参考，不执行操作。\n问题\n$question\n$task',
      );
      return response['answer'];
    }

    try {
      final draft = await role(writer, '起草', '给出建议。');
      final review = await role(reviewer, '复核', '指出建议中的遗漏或风险。\n草稿\n$draft');
      final answer = await role(
        '',
        '汇总',
        '综合草稿和复核意见给出最终回答。\n草稿\n$draft\n复核\n$review',
      );
      turn
        ..status = 'complete'
        ..tool = 'complete'
        ..answer =
            '$answer\n\n---\n\n**起草 · ${agents[writer]?["label"] ?? "起草助手"}**\n\n$draft\n\n**复核 · ${agents[reviewer]?["label"] ?? "复核助手"}**\n\n$review';
    } catch (e) {
      turn
        ..status = run.stopped ? 'cancelled' : 'error'
        ..tool = turn.status
        ..answer = run.stopped ? '协作已取消' : '协作中断，请检查模型与连接';
    } finally {
      book.finishTask();
    }
  }

  Future<void> submitAssistant(
    String text, {
    Turn? retry,
    String? reference,
    String? recipientId,
    bool openAfterDownload = false,
  }) async {
    if (book.active != null || book.loading || text.trim().isEmpty) return;
    final topic = current;
    if (book.execution.remote(topic)) {
      if (retry != null || reference != null) {
        notice('请在执行设备查看原任务');
        return;
      }
      if (book.selected == null) {
        await chooseExecution();
        return;
      }
      await book.send(text, null, plainOnly: true);
      return;
    }
    final instruction = OpenInstruction.parse(text);
    if (instruction != null &&
        topic.autoTools &&
        retry == null &&
        reference == null) {
      final service = widget.directories;
      if (service == null) {
        notice('请先连接设备');
        return;
      }
      if (topic.route != null && topic.route?['tools'] != true) {
        notice('当前智能体未开启工具');
        return;
      }
      var stopped = false;
      final turn = book.beginTask(text, () {
        stopped = true;
      });
      void check() {
        if (stopped || !mounted || book.active != topic) throw '操作已停止';
      }

      try {
        turn.answer = await service.openOnDevice(
          instruction,
          book.execution.self,
          turn.id,
          topic.target,
          check,
          (m) {
            check();
            turn.answer = m;
            book.refreshAgents();
          },
        );
        turn.status = 'complete';
        turn.tool = 'complete';
        turn.summary = '跨设备操作 · 已结束';
      } catch (e) {
        turn.status = 'error';
        turn.error = e is String ? e : '操作中断，请核对任务';
      } finally {
        book.finishTask();
      }
      return;
    }
    if (topic.agentId != null && topic.route == null) {
      notice('请先同步智能体或选择其他智能体');
      return;
    }
    final svc = widget.directories;
    if (topic.autoTools &&
        topic.filePeers.isEmpty &&
        topic.target.isEmpty &&
        classifyAsk(text) != AskKind.chat &&
        !asksForDeviceList(text) &&
        !deviceReference(text) &&
        !choosePeers(text, widget.peers).named) {
      final scoped = book.execution.scoped(text, topic.route);
      if (scoped != text) {
        if (scoped.contains('@${book.execution.self}')) {
          if (svc == null) {
            notice('请先开启设备连接');
            return;
          }
          final turn = book.beginTask(text, () {});
          try {
            turn.answer =
                await svc.executeTools(
                  book.execution.self,
                  scoped,
                  topic.route,
                  () {},
                ) ??
                '请明确指定操作';
            turn.status = 'complete';
            turn.tool = 'complete';
          } catch (_) {
            turn.status = 'error';
            turn.error = '设备操作失败';
          } finally {
            book.finishTask();
          }
          return;
        }
        text = scoped;
      }
    }
    final previous = topic.messages.reversed
        .where((t) => t.result?['job'] != null)
        .firstOrNull;
    final enabled =
        topic.autoTools &&
        (topic.route == null ||
            topic.route?['peer'] == null && topic.route?['tools'] == true);
    final route = routeAgent(
      text,
      hasList: previous != null,
      scoped: topic.target.isNotEmpty || topic.filePeers.isNotEmpty,
      canPlan:
          enabled &&
          retry == null &&
          reference == null &&
          !text.startsWith('/协作') &&
          book.selected != null &&
          svc != null &&
          widget.peers.any((p) => p.trusted),
      workflow:
          retry == null &&
          enabled &&
          automationCommand(text) &&
          !RegExp('如何|怎么|教程|解释|翻译').hasMatch(text),
    );
    if (route == AgentRoute.clipboard) {
      await handleClipboard(text);
      return;
    }
    if (route == AgentRoute.clarify) {
      localMessage(text, '请说明要查看设备信息、搜索文件，还是获取剪贴板。没有执行操作。');
      return;
    }
    if (retry == null && text.startsWith('/协作')) {
      await collaborate(text.substring(3).trim());
      return;
    }
    if (route == AgentRoute.workflow) {
      if (svc == null) {
        notice('请先开启设备连接');
        return;
      }
      final repeat = _repeat.firstMatch(text);
      if (repeat != null) {
        FileMatch? template;
        try {
          template = FlowSpec.repeat(
            svc.tasks.latestJob(topic),
            schedule: repeat[1] ?? '每天',
          );
        } catch (_) {
          notice('请检查自动化日期与任务范围');
          return;
        }
        if (template == null) {
          notice('请选择读写目录中已完成的单设备任务，最多 512 项，不含第三方直传');
          return;
        }
        await openAutomation(context, svc.tasks, template: template);
        return;
      }
      if (text.startsWith('运行技能')) {
        await openAutomation(
          context,
          svc.tasks,
          tab: 5,
          draft: text.substring(4).trim(),
        );
        return;
      }
      final memory = RegExp(r'^(?:请|帮我)?记住[：:，, ]*').firstMatch(text);
      await openAutomation(
        context,
        svc.tasks,
        tab: memory == null ? 0 : 2,
        draft: memory == null ? text : text.substring(memory.end),
      );
      return;
    }
    final infer = route == AgentRoute.plan;
    final files = route == AgentRoute.files || infer;
    if (route != AgentRoute.chat && forbidsAction(text)) {
      localMessage(text, '没有执行操作。请只指定需要执行的步骤。');
      return;
    }
    if (route == AgentRoute.devices) {
      await answerDevices(text);
      return;
    }
    if (files && !enabled) {
      localMessage(text, '请切换到支持设备工具的本机智能体，并开启自动选择。');
      return;
    }
    if (topic.autoTools &&
        topic.target.isEmpty &&
        svc != null &&
        RegExp(r'^(请|帮我)?撤销(上一次|上次|刚才的?|最后一次|这次)?(操作|任务|更改)?[。！]?$')
            .hasMatch(text)) {
      final j = svc.tasks.latestJob(topic);
      if (j == null || !TaskPlan.parse(j['plan']).writes) {
        notice('最近的任务没有可撤销的文件更改');
        return;
      }
      await undoAssistant(j);
      return;
    }
    if (!files) {
      if (retry != null) return;
      await book.send(
        text,
        widget.peers.any(
              (p) => p.id == topic.target && p.trusted && p.connected,
            )
            ? widget.lan
            : null,
        plainOnly: true,
      );
      return;
    }
    final termMatch = infer
        ? null
        : RegExp(
            r'(?:文件内容|文档内容|正文|全文)(?:中)?(?:搜索|检索|包含|含有|查找)\s*[「“"]?(.{1,100}?)(?:[」”"])?(?:的(?:文件|文档))?[。！]?$',
          ).firstMatch(text);
    final summary =
        RegExp('总结|提取摘要|概括').hasMatch(text) || text.startsWith('摘要');
    final sort =
        RegExp('按类型整理|分类整理|按类型归档').hasMatch(text) &&
        !RegExp('下载|收集|取回|收件|发送|发给|传给').hasMatch(text);
    final downloadsOnly = RegExp(r'下载(?:目录|文件夹|的文件)').hasMatch(text);
    String? operation = infer
        ? null
        : termMatch != null
        ? 'content'
        : summary
        ? 'summary'
        : sort
        ? 'sort'
        : null;
    final referenceId =
        reference ?? retry?.result?['prior'] ?? previous?.result?['job'];
    final engine = svc?.tasks;
    final ranked = book.info.ranked(widget.peers.where((p) => p.trusted));
    final follow =
        !infer &&
        (followsList(text) ||
            referenceId != null &&
                (listReference(text) ||
                    FileInstruction.wantsSelection(text) &&
                        !RegExp('找|查|搜索|列出').hasMatch(text)));
    _AgentExecution? execution;
    bool stopped = false, ownPlan = false, detached = false;
    String? executing;
    // Replace only the latest waiting turn. Retrying an older card must
    // not detach the conversation that followed it.
    final turn = book.beginTask(text, () {
      stopped = true;
      pendingTarget?.finish(null);
      execution?.cancel();
      if (ownPlan || executing != null && executing == engine?.active) {
        engine?.pause();
      }
    }, replacing: identical(topic.messages.lastOrNull, retry) ? retry : null);
    void check() {
      if (stopped || !mounted || book.active != topic || current != topic) {
        throw '已取消';
      }
    }

    void done(String message) {
      turn
        ..answer = message
        ..tool = 'complete'
        ..status = 'complete';
    }

    try {
      if (RegExp(r'整理(?:一下)?(?:我的)?下载(?:文件夹|目录|的文件)[。！]?$').hasMatch(text)) {
        final choice = await askInline(
          turn,
          (finish) => Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              const Text('要整理哪一份？'),
              OutlinedButton(
                onPressed: () => finish('original'),
                child: const Text('在来源移动原件'),
              ),
              OutlinedButton(
                onPressed: () => finish('copy'),
                child: const Text('下载并整理副本'),
              ),
              TextButton(
                onPressed: () => finish(null),
                child: const Text('取消'),
              ),
            ],
          ),
        );
        check();
        if (choice == null) throw '已取消';
        if (choice == 'original') {
          operation = 'sort';
          text = text.replaceFirst(
            RegExp(r'整理(?:一下)?(?:我的)?下载(?:文件夹|目录|的文件)[。！]?$'),
            '按类型整理全部文件',
          );
        } else {
          text = text.replaceFirst(
            RegExp(r'整理(?:一下)?(?:我的)?下载(?:文件夹|目录|的文件)[。！]?$'),
            '下载全部文件并按类型整理',
          );
        }
      }
      if (operation != null && destinationPattern.hasMatch(text)) {
        throw '请先完成检索或整理，再选择发送目标';
      }
      if (files &&
          operation == null &&
          RegExp('正文|文件内容|文档内容|全文').hasMatch(text)) {
        throw '请使用“搜索正文包含 合同 的文件”';
      }
      final split = files ? destinationPattern.firstMatch(text) : null;
      if (destinationPattern.allMatches(text).length > 1) throw '一次只能指定一个接收设备';
      final pick = !infer && FileInstruction.wantsSelection(text);
      final sourceText = split == null ? text : text.substring(0, split.start);
      final localSuffix = Platform.isAndroid || Platform.isIOS
          ? RegExp(r'(?:保存到|存到)(?:这台手机|本机|本地|当前设备)[。！]?$')
          : RegExp(r'(?:保存到|存到)(?:这台电脑|本机|本地|当前设备)[。！]?$');
      final localSave = localSuffix.hasMatch(sourceText);
      if (!localSave &&
          RegExp(r'(?:保存到|存到)这台(?:电脑|手机)[。！]?$').hasMatch(sourceText)) {
        throw '请指定接收设备，例如“发给 iPhone”';
      }
      final choice = choosePeers(
        localSave ? sourceText.replaceFirst(localSuffix, '') : sourceText,
        ranked,
        selected: follow ? '' : contextPeer(sourceText),
        preferred:
            follow ||
                topic.filePeers.isNotEmpty ||
                !RegExp('手机|电脑').hasMatch(sourceText)
            ? ''
            : book.replica.preferred,
        lastPlatforms: lastPlatforms,
      );
      Peer? destination;
      if (split != null) {
        final name = text.substring(split.end).trim();
        if (RegExp('不要|取消|禁止|别发|不发').hasMatch(text)) throw '有否定指令，未发起传输';
        if (!RegExp(r'^(本机|这里|当前设备)[。！]?$').hasMatch(name)) {
          final other = RegExp(r'^(?:另(?:外)?[一1]?[台部]|其他)(?:手机|设备|电脑)[。！]?$')
              .hasMatch(name);
          recipientId ??= retry?.result?['destination'];
          final to = recipientId != null
              ? DeviceChoice(
                  ranked.where((p) => p.id == recipientId).toList(),
                  named: true,
                )
              : other
              ? DeviceChoice(
                  ranked
                      .where(
                        (p) =>
                            p.connected &&
                            p.id !=
                                (choice.options.singleOrNull?.id ??
                                    contextPeer('那台')) &&
                            (!name.contains('手机') ||
                                _deviceIcon(p) == Icons.smartphone),
                      )
                      .toList(),
                  named: true,
                )
              : choosePeers(
                  name,
                  ranked,
                  lastPlatforms: lastPlatforms,
                  selected: deviceReference(text) && name.startsWith('它')
                      ? contextPeer('那台')
                      : '',
                  preferred: book.replica.preferred,
                );
          if (!to.named || to.options.isEmpty) throw '请明确指定接收设备，或在清单点击发送到';
          if (to.options.length == 1) {
            destination = to.options.single;
          } else {
            final id = await clarify(turn, to.options, destination: true);
            check();
            if (id == null) throw '已取消';
            destination = to.options.singleWhere((p) => p.id == id);
          }
          if (retry != null && destination.id != retry.result?['destination']) {
            throw '接收设备已变化，请重新指定';
          }
          if (destination.connected &&
              !widget.peers.any(
                (p) =>
                    p.trusted &&
                    p.connected &&
                    p.id == destination!.id &&
                    p.session == destination.session,
              )) {
            throw '设备连接已变化，请重新选择';
          }
        }
      }
      final scope = topic.filePeers.map((v) => v.id).toSet();
      var devices = scope.isNotEmpty && !choice.named && !choice.all && !follow
          ? ranked.where((p) => scope.contains(p.id)).toList()
          : choice.options;
      if (scope.isNotEmpty &&
          !choice.named &&
          !choice.all &&
          !follow &&
          devices.length != scope.length) {
        throw '已选设备已移除，请重新选择';
      }
      if (svc == null || engine == null) throw '请先开启设备连接';
      FileMatch? prior;
      List<FileMatch>? original;
      if (follow) {
        await engine.database;
        check();
        prior = engine.jobs.where((j) => j['id'] == referenceId).firstOrNull;
        if (prior == null || prior['state'] != '已完成') {
          throw '没有可继续使用的已完成清单，请先搜索文件';
        }
        original = referencedRows(
          sourceText,
          asksForRest(sourceText)
              ? remainingRows(prior, engine.jobs)
              : List<FileMatch>.from(prior['rows']),
        );
        final ids = original.map((r) => r['peer'] as String).toSet();
        devices = ranked
            .where(
              (p) =>
                  ids.contains(p.id) && (!choice.named || devices.contains(p)),
            )
            .toList();
        if (!choice.named && devices.length != ids.length) {
          throw '上轮来源已变更，请重新搜索';
        }
      }
      if (destination != null && !choice.named && !follow && scope.isEmpty) {
        devices = devices.where((p) => p.id != destination!.id).toList();
      }
      if (retry != null) {
        final ids = List<String>.from(retry.result!['waiting']);
        if (follow && retry.result?['prior'] != prior?['id']) {
          throw '对话清单已改变，请重新搜索';
        }
        devices = ranked.where((p) => ids.contains(p.id)).toList();
        if (ids.length != devices.length) throw '原设备已移除，请重新选择';
        retry.result!.remove('waiting');
        retry.answer = '已重新发起';
      } else if (choice.ask &&
          (scope.isEmpty || choice.named) &&
          (!follow || choice.named) &&
          devices.length > 1) {
        if (!mounted) return;
        final picked = await clarify(
          turn,
          devices,
          all: files && !choice.named,
        );
        check();
        if (picked == null) throw '已取消';
        devices = widget.peers
            .where(
              (p) =>
                  p.trusted &&
                  devices.any((v) => v.id == p.id) &&
                  (picked == '*' ? p.connected : p.id == picked),
            )
            .toList();
      }
      if (destination != null && devices.any((p) => p.id == destination!.id)) {
        if (choice.named || follow) throw '来源与接收端不能相同，请缩小来源范围';
        devices = devices.where((p) => p.id != destination!.id).toList();
      }
      if (devices.isEmpty) {
        throw choice.named ? '没有匹配的已配对设备，请核对名称或手动选择' : '没有可用设备，请先连接设备';
      }
      final ids = devices.map((p) => p.id).toList();
      final online = svc.online.map((p) => p.id).toSet();
      final offline = [
        ...devices,
        ?destination,
      ].where((p) => !p.connected || !online.contains(p.id)).toList();
      void waitForLink(String message) {
        if (retry == null &&
            follow &&
            prior != null &&
            operation == null &&
            exactFileReference(sourceText) &&
            (split != null || localSave || text.startsWith('下载')) &&
            !pick) {
          resumeSelection = turn;
        }
        turn.result = {
          'waiting': ids,
          'prior': prior?['id'],
          'destination': ?destination?.id,
        };
        done(
          '$message，${identical(turn, resumeSelection) ? '保持本对话打开，授权有效时上线自动继续' : '上线后可继续'}',
        );
      }

      if (offline.isNotEmpty) {
        waitForLink('${offline.map((p) => p.cardName).join("、")} 离线');
        return;
      }
      final run = execution = _AgentExecution(
        book,
        svc,
        devices,
        destination,
        check,
      );
      final proposal = infer ? await run.propose(text, turn) : null;
      final rootsOnly = proposal == null && asksForRoots(text);
      if (proposal != null || rootsOnly) {
        await run.inspect(proposal?.steps ?? [AgentTool.roots], turn);
        if (proposal?.searches != true) {
          turn.result = {
            'listedPeers': run.reports,
            if (proposal != null) 'steps': proposal.label,
          };
          done(proposal?.label ?? '已授权目录');
          return;
        }
      }
      if (engine.busy) throw '请等待当前文件任务完成';
      if (!ids.every(engine.enabled)) throw '设备工具权限已关闭，请检查权限审批中心';
      check();
      turn.answer = '正在规划 · ${devices.map((p) => p.cardName).join("、")}';
      book.save();
      final fromCard = reference != null && follow && prior != null;
      ownPlan = true;
      final FileMatch job;
      try {
        job = await run.preview(
          text,
          sourceText,
          pick: pick,
          transfer: split != null,
          downloadsOnly: downloadsOnly,
          fromCard: fromCard,
          prior: prior,
          operation: operation,
          term: termMatch?[1]?.trim(),
        );
      } catch (e) {
        check();
        if (destination == null || e != '来源尚未连上接收设备') rethrow;
        waitForLink('来源尚未连上接收设备');
        return;
      } finally {
        ownPlan = false;
      }
      check();
      if (pick) {
        job['select'] = true;
        if (destination != null) job['suggestedTarget'] = destination.id;
      } else if (destination != null) {
        job['targetLabel'] = destination.cardName;
      }
      final plan = TaskPlan.parse(job['plan']);
      final matches = narrowMatches(
        termMatch == null ? sourceText : text.substring(0, termMatch.start),
        List<FileMatch>.from(job['rows']),
        previous: original,
      );
      final rows = proposal?.select(matches) ?? matches;
      if (plan.has('summary') && rows.length > 10) throw '请先筛选至最多 10 个文档再提取摘要';
      if (original != null &&
          (plan.writes ||
              plan.has('collect') ||
              plan.has('read') ||
              RegExp('第|最后|倒数').hasMatch(sourceText)) &&
          rows.length != original.length) {
        throw '引用的文件已变化或不再匹配，请重新搜索';
      }
      if (rows.isEmpty && !plan.needsDir) {
        throw follow ? '上次清单中没有符合条件且未变化的文件' : '没有匹配文件';
      }
      if (follow && plan.needsDir && rows.isEmpty) throw '没有可操作的文件';
      final fullScope =
          !follow &&
          !infer &&
          !RegExp(
            r'\b(pdf|txt|md|zip|docx?|xlsx?|pptx?|jpe?g|png|gif|mp4|csv|json)\b|图片|照片|视频|本周|今年|近|最多|[<>]',
            caseSensitive: false,
          ).hasMatch(text) &&
          rows.length == job['rows'].length &&
          !RegExp(r'最近|过去|最[大小新早]|大于|小于|超过|至少|上周|今天|昨天|只留|只看|第|其中|这些')
              .hasMatch(text);
      if (follow && plan.has('collect') && prior != null) {
        job['parentList'] = prior['id'];
      }
      job['rows'] = rows;
      var selected = rows, skip = true;
      final exactTransfer =
          follow &&
          original != null &&
          rows.length == original.length &&
          (fromCard || exactFileReference(sourceText));
      final authorizedCopy =
          run.instruction != null &&
          !pick &&
          plan.has('collect') &&
          !plan.has('read') &&
          !plan.has('summary') &&
          !plan.has('content') &&
          !follow &&
          rows.length == 1 &&
          plan.keyword.isNotEmpty &&
          [
            ...devices,
            ?destination,
          ].every((p) => book.tools.allGranted(p.id, p.session));
      if (book.tools.needsReview(
        plan.steps,
        exact: exactTransfer,
        trustedSingle: authorizedCopy,
        inferred: infer,
      )) {
        turn.answer = '等待确认 · ${proposal?.label ?? plan.label}';
        book.save();
        if (!mounted) return;
        final picked = await reviewPlan(context, job);
        check();
        if (picked == null) throw '已取消';
        selected = picked.rows;
        skip = picked.skip;
      }
      if (plan.has('collect') && destination == null && widget.lan != null) {
        final existing = await receipts('${widget.lan!.path}/inbox');
        check();
        final byName = <(String, String), Receipt>{};
        for (final r in existing.where(
          (r) => r.replacedBy == null && !r.t.directory,
        )) {
          byName.putIfAbsent((r.t.peer, r.t.name), () => r);
        }
        final conflicts = <FileMatch, Receipt>{};
        for (final r in selected) {
          final old = byName.remove((
            r['peer'] as String,
            (r['path'] as String).split('/').last,
          ));
          if (old != null && old.t.digest != r['hash']) conflicts[r] = old;
        }
        if (conflicts.isNotEmpty && mounted) {
          final decision = await compareReceipts(context, [
            for (final e in conflicts.entries)
              (
                name: e.value.t.name,
                size: e.key['size'] as int,
                time: e.key['modified'] as int?,
                oldSize: e.value.t.size,
                oldTime: e.value.date.millisecondsSinceEpoch,
              ),
          ]);
          check();
          if (decision == null) throw '已取消';
          if (decision == ConflictChoice.skip) {
            selected = selected
                .where((r) => !conflicts.containsKey(r))
                .toList();
            if (selected.isEmpty) {
              done('已跳过全部同名文件');
              return;
            }
          } else if (decision == ConflictChoice.replace) {
            for (final e in conflicts.entries) {
              e.key['replaceReceipt'] = e.value.t.id;
            }
          }
        }
      }
      run.guard();
      executing = job['id'];
      turn.result = {
        if (proposal != null) 'steps': proposal.label,
        if (run.reports.isNotEmpty) 'reports': run.reports,
        'job': executing,
        'sourcePeers': ids,
        'deliveredTo': ?destination?.id,
      };
      turn
        ..answer = ''
        ..status = 'transferring';
      book.save();
      job['repeatable'] =
          !infer &&
          job['shared'] != true &&
          !pick &&
          fullScope &&
          selected.length == rows.length;
      if (plan.has('collect')) job['skipDuplicates'] = skip;
      await engine.confirm(
        job,
        selected,
        skip,
        onCommitted: () {
          if ((job['actions'] as List).isEmpty) return;
          detached = true;
          turn.status = 'background';
          book.finishTask();
        },
      );
      done('');
      if (openAfterDownload &&
          fromCard &&
          job['state'] == '已完成' &&
          mounted &&
          current == topic &&
          tab == 0 &&
          ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          (job['actions'] as List).length == 1) {
        final receipt =
            book.info.receipts[job['actions'].first['receipt']]?.file;
        if (receipt != null && Lan.systemDocument(receipt.name)) {
          openRecent(receipt);
        }
      }
      if (job['state'] != '已完成') {
        turn
          ..status = 'error'
          ..tool = 'error'
          ..error = job['error'] ?? job['state'];
      }
    } catch (e) {
      final cancelled = stopped || e == '已取消';
      turn
        ..status = cancelled ? 'cancelled' : 'error'
        ..tool = cancelled ? 'cancelled' : 'error'
        ..answer = cancelled
            ? '已取消'
            : e is String
            ? e
            : '任务未完成，请检查连接和授权';
    } finally {
      if (detached) {
        await book.save();
      } else {
        book.finishTask();
      }
    }
  }

  Future<void> forwardLocal(List<Transfer> files, {Peer? destination}) async {
    final q = widget.inbox, lan = widget.lan;
    if (files.isEmpty || files.length > 100 || q == null || lan == null) {
      notice('请连接设备，一次最多转发 100 项');
      return;
    }
    final candidates = widget.peers.where((p) => p.trusted).toList();
    final id =
        destination?.id ??
        await pickOne<String>(
          context,
          '转发到',
          [
            if (candidates.length > 1)
              const PickItem('*', '选择多台设备', Icons.devices_outlined),
            for (final p in candidates)
              PickItem(
                p.id,
                p.name,
                _deviceIcon(p),
                online: p.connected,
                detail: '${p.suffix} · ${p.connected ? p.cardStatus : "上线后发送"}',
              ),
          ],
          before: Text(
            '${files.length} 个文件${q.internetEnabled ? " · 可能消耗蜂窝流量" : ""}',
          ),
        );
    if (!mounted || id == null || lan != widget.lan) return;
    final recipients = <String>{};
    if (id == '*') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, change) => AlertDialog(
            title: Text('转发 ${files.length} 个文件'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final p in candidates)
                  CheckboxListTile(
                    value: recipients.contains(p.id),
                    title: Text(p.cardName),
                    subtitle: Text(p.connected ? p.cardStatus : '上线后发送'),
                    onChanged: (v) => change(() {
                      if (v == true) {
                        recipients.add(p.id);
                      } else {
                        recipients.remove(p.id);
                      }
                    }),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: recipients.isEmpty
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: Text('发送到 ${recipients.length} 台设备'),
              ),
            ],
          ),
        ),
      );
      if (!mounted || ok != true || lan != widget.lan) return;
    } else {
      recipients.add(id);
    }
    final items = {for (final file in files) q.token(): file};
    final names = await checkNames(context, [
      for (final e in items.entries) {'name': e.value.name, 'token': e.key},
    ]);
    if (!mounted || names == null || lan != widget.lan) return;
    for (final recipient in recipients) {
      if (!mounted || lan != widget.lan) return;
      final peer = widget.peers
          .where((v) => v.trusted && v.id == recipient)
          .firstOrNull;
      if (peer == null ||
          files.any((t) => !RegExp(r'^[a-f0-9]{64}$').hasMatch(t.id))) {
        return;
      }
      await q.stageBatch(
        peer,
        [
          for (final n in names)
            {
              ...n,
              'token': q.token(),
              'file': File('${lan.path}/inbox/${items[n["token"]]!.id}.data'),
            },
        ],
        move: false,
        internet: q.internetEnabled,
      );
    }
  }

  List<FileMatch> lastRows() {
    final id = current.messages.reversed
        .where((m) => m.result?['job'] != null)
        .firstOrNull
        ?.result?['job'];
    final previous = widget.directories?.tasks.jobs
        .where((j) => j['id'] == id && j['state'] == '已完成')
        .firstOrNull;
    return previous == null ? [] : List<FileMatch>.from(previous['rows']);
  }

  Widget assistantCard(Turn t) {
    final label = t.result?['steps'];
    final body = assistantResult(t);
    if (label is! String || t.result?['job'] == null) return body;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('智能规划 · $label', style: Theme.of(context).textTheme.labelMedium),
        if (t.result?['reports'] case final Map data)
          for (final e in data.entries)
            Text(
              '${DeviceNames.text(e.key)} · ${e.value}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
        const SizedBox(height: 6),
        body,
      ],
    );
  }

  Widget assistantResult(Turn t) {
    final prompt = pendingTarget;
    if (prompt != null && prompt.turn == t) return choicesFor(prompt);
    final engine = widget.directories?.tasks;
    if (t.result?['clipboard'] == true) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (t.active) const LinearProgressIndicator(),
          Text(t.answer.isEmpty ? t.label : t.answer),
        ],
      );
    }
    if (t.result?['listedPeers'] case final Map entries) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(t.answer),
          for (final e in entries.entries) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                children: [
                  Text(
                    widget.peers
                            .where((p) => p.id == e.key)
                            .firstOrNull
                            ?.cardName ??
                        DeviceNames.text(e.key),
                    style: TextStyle(
                      color: colors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(e.value, style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
            if (entries.length == 1)
              for (final peer in widget.peers.where(
                (p) => p.id == e.key && p.trusted,
              ))
                Wrap(
                  spacing: 6,
                  children: [
                    if (peer.connected)
                      TextButton(
                        onPressed: () => openPeer(peer, files: true),
                        child: const Text('浏览文件'),
                      ),
                    if (peer.connected)
                      TextButton(
                        onPressed: book.active != null
                            ? null
                            : () => submitAssistant('从 @${peer.label} 获取剪贴板'),
                        child: const Text('获取剪贴板'),
                      ),
                    TextButton(
                      onPressed: () => openPeer(peer),
                      child: const Text('设备详情'),
                    ),
                  ],
                ),
          ],
        ],
      );
    }
    if (t.result?['watch'] != null && engine != null) {
      return RemoteTaskCard(engine, t.result!, key: ValueKey(t.id));
    }
    if (t.result?['analysis'] == true) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (t.active) const LinearProgressIndicator(),
          AnswerMarkdown(t.answer.isEmpty ? t.label : t.answer),
        ],
      );
    }
    final id = t.result?['job'];
    if (id != null && engine != null) {
      return ListenableBuilder(
        listenable: engine,
        builder: (_, child) {
          final j = engine.jobs.where((v) => v['id'] == id).firstOrNull;
          if (j != null && j['state'] == '已完成' && j['rows'].isNotEmpty) {
            final template = FlowSpec.repeat(j);
            final saved = <int, Transfer>{};
            final rows = List<FileMatch>.from(j['rows']);
            final byRow = {
              for (final (i, r) in rows.indexed)
                (r['peer'], r['path'], r['hash']): i,
            };
            for (final op in j['actions']) {
              final item = book.info.receipts[op['receipt']]?.file;
              final row = op['row'];
              if (item == null ||
                  row == null ||
                  item.peer != row['peer'] ||
                  !item.incoming ||
                  item.directory) {
                continue;
              }
              final index = byRow[(row['peer'], row['path'], row['hash'])];
              if (index != null) saved[index] = item;
            }
            final changes = Map<String, String>.from(j['replacements'] ?? {});
            return ResultCard(
              inspect: wide ? inspectResult : null,
              focused: wide && !hideRight ? previewFile : null,
              saved: saved,
              openSaved: openRecent,
              locate: () => go(5),
              forwardSaved: widget.inbox == null
                  ? null
                  : (files) => forwardLocal(files),
              undoReplace: changes.isEmpty
                  ? null
                  : () async {
                      try {
                        await ReceiptVersions.replace(
                          '${engine.service.lan.path}/inbox',
                          changes,
                          undo: true,
                        );
                        j.remove('replacements');
                        await engine.save(j);
                        if (mounted) notice('已恢复旧版本');
                      } catch (_) {
                        if (mounted) notice('文件已变化，请在收件箱查看历史版本');
                      }
                    },
              automate: template == null
                  ? null
                  : () => openAutomation(context, engine, template: template),
              key: ValueKey(j['id']),
              sendSelection: (q, id) =>
                  submitAssistant(q, reference: j['id'], recipientId: id),
              job: j,
              undo: TaskPlan.parse(j['plan']).writes
                  ? () => undoAssistant(j)
                  : null,
              analyze: TaskPlan.parse(j['plan']).has('summary')
                  ? () => analyzeText(j)
                  : null,
              peers: widget.peers,
              busy: book.active != null || !current.autoTools,
              previewDocument: (q) => submitAssistant(
                q,
                reference: j['id'],
                openAfterDownload: true,
              ),
              submit: (q) => submitAssistant(q, reference: j['id']),
            );
          }
          if (j != null) return TaskTile(engine, j, inline: true);
          return Text(
            t.active
                ? '正在启动任务…'
                : t.answer.isNotEmpty
                ? t.answer
                : '任务记录暂不可用',
          );
        },
      );
    }
    final waiting = t.result?['waiting'] as List?;
    final ready =
        waiting != null &&
        [...waiting, ?t.result?['destination']].every(
          (id) =>
              widget.peers.any((p) => p.trusted && p.id == id && p.connected),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (t.active) const LinearProgressIndicator(),
        Text(
          ready
              ? '设备已上线，可以继续'
              : waiting != null && !identical(t, resumeSelection)
              ? '正在等待设备上线，上线后可继续'
              : t.answer.isEmpty
              ? t.label
              : t.answer,
        ),
        if (waiting != null)
          TextButton(
            onPressed:
                !ready ||
                    book.active != null ||
                    !current.autoTools ||
                    current.filePeers.isNotEmpty
                ? null
                : () => submitAssistant(t.question, retry: t),
            child: const Text('继续任务'),
          ),
        if (waiting != null)
          TextButton(
            onPressed: book.active != null
                ? null
                : () {
                    if (identical(t, resumeSelection)) resumeSelection = null;
                    t.result!.remove('waiting');
                    t.answer = '已取消等待';
                    book.save();
                  },
            child: const Text('取消等待'),
          ),
        if (t.status == 'error' || t.status == 'cancelled')
          TextButton(
            onPressed: book.active != null
                ? null
                : () => submitAssistant(t.question),
            child: const Text('重新发送'),
          ),
      ],
    );
  }
}
