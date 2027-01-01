import 'dart:io' show Platform, FileSystemEntity, File, FileSystemException;
import 'dart:convert' show jsonEncode;

// flutter_markdown_plus 1.1 reads this SDK theme by type. The standalone
// cupertino_ui theme cannot supply its dark-mode defaults.
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart' as cu;
import 'package:flutter/services.dart'
    show
        Clipboard,
        HardwareKeyboard,
        LogicalKeyboardKey,
        KeyDownEvent,
        KeyRepeatEvent,
        KeyEvent;
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';
import 'services_panel.dart';

import 'input_fields.dart';
import 'mobile_picker.dart';

import 'conversations.dart';
import 'sensitive.dart';
import 'tool_registry.dart';
import 'tool_center.dart';
import 'share_inbox.dart'
    show DropCard, ShareInbox, checkNames, parseShare, stagedItem;
import 'lan.dart';

part 'chat_deck.dart';
part 'chat_attachments.dart';
part 'chat_welcome.dart';

class DeviceLabel extends StatelessWidget {
  const DeviceLabel(this.label, {super.key, this.style});
  final String label;
  final TextStyle? style;
  @override
  Widget build(BuildContext context) {
    final split = label.lastIndexOf(' · ');
    if (split < 0) {
      return Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            label.substring(0, split),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        Text(
          label.substring(split),
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 11,
          ),
        ),
      ],
    );
  }
}

Widget option(String id, String title, String subtitle, IconData icon) =>
    Builder(
      builder: (context) => ListTile(
        leading: Icon(icon),
        title: Text(title),
        subtitle: subtitle.isEmpty ? null : Text(subtitle),
        onTap: () => Navigator.pop(context, id),
      ),
    );
Future<T?> sheet<T>(BuildContext context, String title, List<Widget> items) {
  if (phoneLayout(context)) {
    return phonePanel<T>(
      context,
      title,
      Column(mainAxisSize: MainAxisSize.min, children: items),
    );
  }
  final body = SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(title, style: Theme.of(context).textTheme.titleMedium),
            trailing: const CloseButton(),
          ),
          ...items,
        ],
      ),
    ),
  );
  return showDialog<T>(
    context: context,
    builder: (_) => Dialog(child: SizedBox(width: 425, child: body)),
  );
}

class Chat extends StatefulWidget {
  const Chat({
    super.key,
    required this.topic,
    required this.device,
    this.deviceIcon = Icons.devices_outlined,
    required this.model,
    this.peers = const [],
    this.book,
    this.taskCard,
    this.quick,
    this.inbox,
    this.deviceStrip,
    this.handoff,
    this.lastRows,
    this.shortcuts,
    this.localAsk,
    this.chooseAgent,
    this.chooseFiles,
    required this.chooseDevice,
    this.targetKey,
    this.agentKey,
    this.modelKey,
    required this.chooseModel,
    required this.submit,
    required this.cancel,
    required this.blocked,
    required this.replay,
    required this.version,
  });
  final Widget Function(Turn)? taskCard;
  final Widget? deviceStrip;
  final ShareInbox? inbox;
  final ValueChanged<String>? quick;
  final ValueChanged<int>? shortcuts;
  final VoidCallback? handoff;
  final List<Map<String, dynamic>> Function()? lastRows;
  final bool Function(String)? localAsk;
  final List<Peer> peers;
  final Conversations? book;
  final Topic topic;
  final String device;
  final IconData deviceIcon;
  final Key? targetKey, modelKey, agentKey;
  final Profile? model;
  final ValueChanged<String> submit;
  final VoidCallback? chooseAgent, chooseFiles;
  final VoidCallback chooseDevice, chooseModel, cancel;
  final bool blocked;
  final void Function(Turn, String) replay;
  final void Function(Turn, Turn) version;

  @override
  State<Chat> createState() => _ChatState();
}

class _ChatState extends State<Chat> {
  bool get mobile => Platform.isAndroid || Platform.isIOS;
  Topic get topic => widget.topic;
  ColorScheme get c => Theme.of(context).colorScheme;
  late final draft = TextEditingController(text: topic.draft);
  final scroll = ScrollController(keepScrollOffset: false);
  @override
  void initState() {
    super.initState();
    last = topic.messages.lastOrNull?.id;
    follow();
  }

  String? queued;
  void queue(String? text) => setState(() => queued = text);
  bool stayAtEnd = true;
  String? last;
  bool pendingScroll = false;
  void follow() {
    if (pendingScroll) return;
    pendingScroll = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      pendingScroll = false;
      if (mounted && stayAtEnd && scroll.hasClients && scroll.offset > 0) {
        scroll.jumpTo(0);
      }
    });
  }

  @override
  void didUpdateWidget(Chat oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (topic.restoreDraft) {
      topic.restoreDraft = false;
      if (draft.text.isEmpty) {
        draft.value = TextEditingValue(
          text: topic.draft,
          selection: TextSelection.collapsed(offset: topic.draft.length),
        );
      }
    }
    final latest = topic.messages.lastOrNull?.id;
    if (latest != last) {
      last = latest;
      stayAtEnd = true;
    }
    if (stayAtEnd) follow();
    if (queued != null && !widget.blocked && !topic.busy) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || queued == null || widget.blocked || topic.busy) return;
        final message = queued!;
        setState(() => queued = null);
        // User reviews the draft again if the previous request failed.
        if (topic.messages.lastOrNull?.status == 'complete' &&
            draft.text == message) {
          submit(message);
        }
      });
    }
  }

  @override
  void dispose() {
    if (!sending) discard(attachments);
    input.dispose();
    draft.dispose();
    scroll.dispose();
    super.dispose();
  }

  void insert(String text) {
    final next = draft.text + text;
    topic.localDraft = true;
    topic.draft = next;
    draft.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    input.requestFocus();
  }

  final addKey = GlobalKey();
  final attachments = <Map<String, dynamic>>[];
  bool sending = false, picking = false;
  void refreshAttachments(VoidCallback f) => setState(f);
  final input = FocusNode();
  void send() {
    if (topic.busy || sending) return;
    if (attachments.isNotEmpty) {
      sendOptions(direct: draft.text.trim().isEmpty);
      return;
    }
    submit(draft.text.trim());
  }

  void submit(String text) {
    if (text.isEmpty || widget.blocked) return;
    for (final cmd in const {
      '/搜索': '搜索文件名包含 ',
      '/备份': '创建自动化 备份 ',
      '/总结': '总结文件 ',
      '/整理': '按类型整理文件名包含 ',
      '/记忆': '记住 ',
    }.entries) {
      if (text == cmd.key || text.startsWith('${cmd.key} ')) {
        text = cmd.value + text.substring(cmd.key.length).trim();
        if (text == cmd.value) {
          draft.clear();
          insert(text);
          return;
        }
      }
    }
    // Keep explicit device mentions stable when a remark later changes.
    for (final p in widget.peers.where((p) => p.trusted)) {
      text = text.replaceAll('@${p.cardName}', '@${p.label}');
    }
    if (widget.model == null && widget.localAsk?.call(text) != true) {
      widget.chooseModel();
      return;
    }
    if (text.length > 4096) {
      showAppNotice(context, '请将问题缩短到 4096 个字符以内');
      return;
    }
    if (mobile) input.unfocus();
    widget.submit(text);
    draft.clear();
    follow();
  }

  Widget icon(String label, IconData glyph, VoidCallback tap) => IconButton(
    tooltip: label,
    onPressed: tap,
    icon: Icon(glyph, size: 18),
    constraints: const BoxConstraints.tightFor(width: 36, height: 36),
    style: IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  );
  bool get workbench => widget.agentKey != null && !mobile;
  String assistantName(Turn turn) => workbench
      ? (turn.origin?['agentName'] ?? topic.agentName ?? 'ABox 助手')
      : 'ABox 助手';
  Widget bubble(String text) => Align(
    alignment: Alignment.centerRight,
    child: Container(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * .78,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      decoration: BoxDecoration(
        color: workbench ? c.primaryContainer : c.surfaceContainer,
        borderRadius: workbench
            ? const BorderRadius.only(
                topLeft: Radius.circular(15),
                topRight: Radius.circular(4),
                bottomLeft: Radius.circular(15),
                bottomRight: Radius.circular(15),
              )
            : BorderRadius.circular(17),
      ),
      child: Text(text, style: const TextStyle(fontSize: 15, height: 1.55)),
    ),
  );
  Future<void> edit(Turn turn) async {
    final controller = TextEditingController(text: turn.question);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑消息'),
        scrollable: true,
        content: SizedBox(
          width: 470,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('编辑消息'),
                controller: controller,
                autofocus: true,
                minLines: 2,
                maxLines: 8,
                maxLength: 4096,
                decoration: const InputDecoration(hintText: '输入修改后的消息'),
              ),
              const Text('将生成新版本。原回答和后续对话可以通过版本箭头找回。'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('保存并重新生成'),
          ),
        ],
      ),
    );
    if (mounted && value != null && value.isNotEmpty && !widget.blocked) {
      widget.replay(turn, value);
      follow();
    }
  }

  Widget controls(Turn turn) {
    final versions = topic.versions(turn);
    final index = versions.indexOf(turn);
    final first = turn.firstMs;
    final rate = turn.elapsedMs > 0 && turn.outputTokens != null
        ? (turn.outputTokens! * 1000 / turn.elapsedMs).toStringAsFixed(1)
        : null;
    final desktop = MediaQuery.sizeOf(context).width >= 900;
    final metrics = [
      if (first != null) '首字 $first ms',
      if (turn.elapsedMs > 0) '${(turn.elapsedMs / 1000).toStringAsFixed(1)} s',
      if (turn.tokens != null) '${turn.tokens} tokens',
      if (rate != null) '$rate tok/s',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!widget.blocked)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (desktop && turn.answer.isNotEmpty)
                icon(
                  '复制回答',
                  Icons.copy_outlined,
                  () => copyWithNotice(
                    context,
                    turn.result?['listedPeers'] is Map
                        ? [
                            turn.answer,
                            for (final e
                                in (turn.result!['listedPeers'] as Map).entries)
                              '${DeviceNames.text(e.key)}\n${e.value}',
                          ].join('\n\n')
                        : turn.toolName == ToolSpec.devices.id
                        ? DeviceNames.present(turn.answer)
                        : turn.answer,
                  ),
                ),
              if (!desktop && metrics.isNotEmpty)
                IconButton(
                  tooltip: '生成详情',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.info_outline, size: 16),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: const Text('生成详情'),
                      content: Text(metrics.join(' · ')),
                    ),
                  ),
                ),
              if (versions.length > 1) ...[
                IconButton(
                  tooltip: '上一版本',
                  visualDensity: VisualDensity.compact,
                  onPressed: index > 0
                      ? () => widget.version(turn, versions[index - 1])
                      : null,
                  icon: const Icon(Icons.chevron_left, size: 20),
                ),
                Text(
                  '${index + 1} / ${versions.length}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                IconButton(
                  tooltip: '下一版本',
                  visualDensity: VisualDensity.compact,
                  onPressed: index + 1 < versions.length
                      ? () => widget.version(turn, versions[index + 1])
                      : null,
                  icon: const Icon(Icons.chevron_right, size: 20),
                ),
              ],
              if (!desktop && turn.toolName != ToolSpec.devices.id)
                icon('编辑消息', Icons.edit_outlined, () => edit(turn)),
              if (turn.summary == null)
                icon('重新生成', Icons.refresh_rounded, () {
                  widget.replay(turn, turn.question);
                  follow();
                }),
              if (desktop)
                PopupMenuButton<String>(
                  tooltip: '更多回答操作',
                  icon: const Icon(Icons.more_horiz, size: 18),
                  onSelected: (action) {
                    if (action == 'edit') edit(turn);
                    if (action == 'details') {
                      showDialog<void>(
                        context: context,
                        builder: (_) => AlertDialog(
                          title: const Text('生成详情'),
                          content: Text(metrics.join(' · ')),
                          actions: const [CloseButton()],
                        ),
                      );
                    }
                    if (action == 'quote') {
                      insert(
                        '${turn.answer.split('\n').map((l) => '> $l').join('\n')}\n\n',
                      );
                    }
                    if (action == 'continue') {
                      submit('请从上一条回答的末尾继续，不要重复已回答的部分。');
                    }
                  },
                  itemBuilder: (_) => [
                    if (turn.toolName != ToolSpec.devices.id)
                      const PopupMenuItem(value: 'edit', child: Text('编辑消息')),
                    if (turn.tool.isEmpty && turn.answer.isNotEmpty)
                      const PopupMenuItem(value: 'quote', child: Text('引用回答')),
                    if (turn.status == 'complete' &&
                        turn.tool.isEmpty &&
                        turn.summary == null &&
                        turn == topic.messages.last)
                      const PopupMenuItem(
                        value: 'continue',
                        child: Text('继续生成'),
                      ),
                    if (metrics.isNotEmpty)
                      const PopupMenuItem(
                        value: 'details',
                        child: Text('生成详情'),
                      ),
                  ],
                ),
              if (!desktop &&
                  turn.status == 'complete' &&
                  turn.tool.isEmpty &&
                  turn.summary == null &&
                  turn == topic.messages.last)
                TextButton(
                  onPressed: () => submit('请从上一条回答的末尾继续，不要重复已回答的部分。'),
                  child: const Text('继续生成'),
                ),
            ],
          ),
      ],
    );
  }

  Widget source(Turn turn) {
    final loc = widget.book?.execution;
    if (loc == null ||
        turn.origin == null ||
        turn.sender == loc.self &&
            turn.executor == loc.self &&
            turn.origin?['modelPeer'] == null) {
      return const SizedBox.shrink();
    }
    return Text(
      [
        if (turn.sender != loc.self && turn.sender != turn.executor)
          '来自 ${loc.name(turn.sender, turn.origin?["senderName"])}',
        '${loc.name(turn.executor, turn.origin?["executorName"])} 执行',
        if (turn.origin?['modelPeer'] != null)
          '模型来自 ${loc.name(turn.origin!["modelPeer"])}',
      ].join(' · '),
      style: Theme.of(context).textTheme.bodySmall,
    );
  }

  Widget replyAuthor(Turn turn) => Flexible(
    child: Text(
      assistantName(turn),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontWeight: FontWeight.w600),
    ),
  );

  Widget reply(Turn turn) {
    if (turn.toolName == ToolSpec.tasks.id && widget.taskCard != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          bubble(DeviceNames.present(turn.question, mentions: true)),
          source(turn),
          const SizedBox(height: 20),
          Row(
            children: [
              Image.asset('assets/logo.png', width: 22),
              const SizedBox(width: 8),
              replyAuthor(turn),
              const SizedBox(width: 10),
              Text(
                TimeOfDay.fromDateTime(
                  DateTime.fromMillisecondsSinceEpoch(turn.time),
                ).format(context),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: workbench ? 696 : 560),
              child: Padding(
                padding: EdgeInsets.only(left: workbench ? 32 : 0),
                child: widget.taskCard!(turn),
              ),
            ),
          ),
          if (!turn.active &&
              (turn.result?['listedPeers'] != null ||
                  topic.versions(turn).length > 1))
            controls(turn),
        ],
      );
    }
    final date = DateTime.fromMillisecondsSinceEpoch(turn.time);
    final tool = turn.result;
    final pending = turn.status == 'approval';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        bubble(DeviceNames.present(turn.question, mentions: true)),
        source(turn),
        const SizedBox(height: 16),
        Row(
          children: [
            Image.asset('assets/logo.png', height: 22, width: 22),
            const SizedBox(width: 8),
            replyAuthor(turn),
            const SizedBox(width: 8),
            Text(
              TimeOfDay.fromDateTime(date).format(context),
              style: TextStyle(color: c.outline, fontSize: 12),
            ),
            const Spacer(),
            if (MediaQuery.sizeOf(context).width < 900 &&
                turn.answer.isNotEmpty &&
                !turn.active &&
                turn.tool.isEmpty)
              icon('引用回答', Icons.format_quote, () {
                final quoted = turn.answer
                    .split('\n')
                    .map((l) => '> $l')
                    .join('\n');
                topic.localDraft = true;
                topic.draft = '$quoted\n\n${draft.text}';
                draft.value = TextEditingValue(
                  text: topic.draft,
                  selection: TextSelection.collapsed(
                    offset: topic.draft.length,
                  ),
                );
              }),
            if ((MediaQuery.sizeOf(context).width < 900 ||
                    turn.toolName == ToolSpec.workspace.id) &&
                turn.answer.isNotEmpty &&
                !turn.active)
              icon(
                '复制回答',
                Icons.copy_outlined,
                () => copyWithNotice(context, turn.answer),
              ),
          ],
        ),
        if (turn.tool.isNotEmpty)
          if (!turn.active &&
              turn.tool == 'approved' &&
              turn.answer.isNotEmpty &&
              turn.toolName != ToolSpec.workspace.id &&
              turn.toolName != ToolSpec.files.id)
            ExpansionTile(
              dense: true,
              tilePadding: EdgeInsets.zero,
              leading: Icon(
                Icons.check_circle_outline,
                color: c.primary,
                size: 17,
              ),
              title: Text(
                '${ToolSpec.byId(turn.toolName)?.title ?? "工具调用"} · 已完成',
              ),
              children: [ToolCard(turn)],
            )
          else
            ToolCard(turn),
        if (turn.status == 'complete' &&
            turn.target.isNotEmpty &&
            turn.tool.isEmpty)
          Text('本轮仅由模型回答，未查询设备', style: Theme.of(context).textTheme.bodySmall),
        if (turn.answer.isNotEmpty && turn.toolName != ToolSpec.workspace.id)
          Padding(
            padding: EdgeInsets.only(
              left: workbench ? 32 : 0,
              top: 8,
              bottom: 10,
            ),
            child: AnswerMarkdown(
              turn.toolName == ToolSpec.devices.id
                  ? DeviceNames.present(turn.answer, markdown: true)
                  : turn.answer,
            ),
          ),
        if (turn.active && !pending && turn.toolName != ToolSpec.workspace.id)
          Row(
            children: [
              const SizedBox.square(
                dimension: 13,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Text(
                turn.summary == '跨设备任务'
                    ? '跨设备任务进行中'
                    : turn.status == 'streaming'
                    ? '正在生成'
                    : turn.label,
                style: TextStyle(fontSize: 13, color: c.primary),
              ),
            ],
          ),
        if (!turn.active &&
            turn.toolName != ToolSpec.workspace.id &&
            turn.status != 'complete' &&
            (turn.tool.isEmpty || tool != null))
          Text(
            turn.label,
            style: TextStyle(
              color: turn.status == 'error' ? c.error : c.onSurfaceVariant,
            ),
          ),
        if (turn.toolName != ToolSpec.workspace.id &&
            (turn.status == 'error' || turn.status == 'cancelled'))
          TextButton(
            onPressed: widget.blocked
                ? null
                : () => widget.replay(turn, turn.question),
            child: const Text('重新发送'),
          ),
        if (!turn.active && turn.toolName != ToolSpec.workspace.id)
          Padding(
            padding: EdgeInsets.only(left: workbench ? 32 : 0),
            child: controls(turn),
          ),
      ],
    );
  }

  Widget messages() => NotificationListener<ScrollUpdateNotification>(
    onNotification: (n) {
      if (n.depth == 0 &&
          (n.dragDetails != null || (n.scrollDelta ?? 0) != 0)) {
        stayAtEnd = n.metrics.extentBefore < 42;
      }
      return false;
    },
    child: ListView.separated(
      controller: scroll,
      // Build the newest replies first. Jumping from the head to an
      // estimated end forces layout of intervening variable-height rows.
      reverse: true,
      padding: const EdgeInsets.symmetric(vertical: 14),
      itemCount: topic.messages.length,
      itemBuilder: (context, index) {
        final turn = topic.messages[topic.messages.length - 1 - index];
        return KeyedSubtree(key: ValueKey(turn.id), child: reply(turn));
      },
      separatorBuilder: (_, _) => const SizedBox(height: 26),
    ),
  );

  Future<void> mention() async {
    final book = widget.book;
    if (book == null) return;
    final files = widget.lastRows?.call() ?? [];
    final knowledge = book.services.available('knowledge').toList();
    final item = await sheet<String>(context, '引用到对话', [
      for (final (n, v) in knowledge.indexed)
        option(
          'kb/$n',
          book.services.title(v),
          '搜索知识库',
          Icons.menu_book_outlined,
        ),
      option('history-search', '搜索历史对话', '选择片段后插入输入框', Icons.manage_search),
      for (final p in widget.peers.where((p) => p.trusted))
        option('@${p.cardName} ', p.cardName, p.availability, Icons.devices),
      if (topic.messages.any((m) => m.result?['job'] != null))
        option('这些文件', '上次的文件清单', '也可输入“第二个”或“最后一个”', Icons.folder_outlined),
      if (!book.execution.remote(topic))
        for (final id in book.agents.agents)
          option(
            'agent/$id',
            '@${book.agents.body(id)!['label']}',
            '在当前对话中切换',
            Icons.smart_toy_outlined,
          ),
      option('manage', '切换智能体', '', Icons.tune),
      for (final (i, f) in files.take(50).indexed)
        option(
          '第${i + 1}个文件',
          '${i + 1}. ${f['path']}',
          sizeText(f['size']),
          Icons.insert_drive_file_outlined,
        ),
    ]);
    if (!mounted || item == null || widget.blocked) return;
    if (item.startsWith('kb/')) {
      if (draft.text.endsWith('@')) {
        draft.text = draft.text.substring(0, draft.text.length - 1);
        topic.draft = draft.text;
      }
      await readService(
        context,
        book,
        knowledge[int.parse(item.substring(3))],
        quote: (quote) {
          if (mounted && !widget.blocked) {
            insert(draft.text.isEmpty ? quote : '\n$quote');
          }
        },
      );
      return;
    }
    if (item == 'history-search') {
      await recall(book);
      return;
    }
    if (item == 'manage') {
      widget.chooseAgent?.call();
      return;
    }
    if (item.startsWith('agent/')) {
      final id = item.substring(6);
      final b = book.agents.body(id);
      if (b != null && book.find(b['model']) != null) {
        book.switchAssistant(id);
      } else {
        widget.chooseAgent?.call();
      }
      return;
    }
    final start = draft.selection.isValid
        ? draft.selection.start
        : draft.text.length;
    final end = draft.selection.isValid ? draft.selection.end : start;
    final from = start > 0 && draft.text[start - 1] == '@' ? start - 1 : start;
    topic.localDraft = true;
    topic.draft = draft.text.replaceRange(from, end, item);
    draft.value = TextEditingValue(
      text: topic.draft,
      selection: TextSelection.collapsed(offset: from + item.length),
    );
  }

  Future<void> recall(Conversations book) async {
    String q = '';
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          final matches = book.topics
              .where((t) => !book.replica.privateTopics.contains(t.id))
              .expand((t) => t.messages.reversed)
              .where(
                (m) =>
                    m.status == 'complete' &&
                    m.tool.isEmpty &&
                    m.result == null &&
                    m.target.isEmpty &&
                    (m.question.toLowerCase().contains(q) ||
                        m.answer.toLowerCase().contains(q)),
              )
              .take(30);
          return AlertDialog(
            title: const Text('引用历史问答'),
            scrollable: true,
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SearchInput(
                    autofocus: true,
                    hint: '搜索问题或回答',
                    onChanged: (v) => refresh(() => q = v.toLowerCase().trim()),
                  ),
                  const Text('点选后将片段插入输入框，发送前可修改。'),
                  for (final m in matches)
                    ListTile(
                      title: Text(
                        m.question,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        m.answer,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.pop(
                        ctx,
                        String.fromCharCodes(
                          '${m.question}\n${m.answer}'.runes.take(800),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      ),
    );
    if (result != null && mounted && !widget.blocked) {
      if (draft.text.endsWith('@')) {
        draft.text = draft.text.substring(0, draft.text.length - 1);
      }
      insert('> ${result.replaceAll("\n", "\n> ")}\n');
    }
  }

  Future<void> contextOptions() async {
    final b = widget.book!;
    const limit = Topic.remoteHistoryLimit;
    final count = topic.history(limit: limit).length;
    final value = await sheet<String>(context, '对话上下文', [
      ...[
        option('device', '选择目标设备', widget.device, Icons.devices_outlined),
        option(
          'model',
          '切换模型',
          widget.model?.label ?? '',
          Icons.view_in_ar_outlined,
        ),
        option('ref', '引用共享信息', '文本、链接和文件名', Icons.add_link),
        option('paste', '粘贴文字', '发送前可修改', Icons.content_paste),
        if (widget.chooseFiles != null)
          option('files', '多设备文件', '选择授权设备和文件', Icons.folder_copy_outlined),
      ],
      option('groups', '切换话题组', '查看其他对话', Icons.tab),
      if (widget.handoff != null && topic.messages.isNotEmpty)
        option('handoff', '接续对话', '交给其他设备继续', Icons.devices),
      if (widget.shortcuts != null) ...[
        option(
          'automation',
          '自动化',
          '创建和管理工作流',
          Icons.auto_awesome_motion_outlined,
        ),
        option('skills', '运行技能', '查看本机与共享技能', Icons.extension_outlined),
        option('sync', '会话同步', '管理同步设备和草稿接续', Icons.sync),
        option('chain', '编排工作流', '组合节点、条件和并行检查', Icons.account_tree_outlined),
      ],
      option('/协作', '多智能体协作', '分工起草、复核、合并答案', Icons.groups_outlined),
      option('inspect', '查看本轮上下文', '模型、工作记忆与已授权偏好', Icons.layers_outlined),
      option(
        'group',
        '话题分组',
        b.replica.groups[topic.id] ?? '未分组',
        Icons.folder_outlined,
      ),
      if (draft.text.trim().isNotEmpty)
        option('star', '收藏当前提示词', '仅存本机', Icons.star_outline),
      for (final s in b.replica.favorites)
        option('saved/$s', s, '点按插入 · 再次收藏可移除', Icons.star),
      option(
        'expand',
        b.replica.expandedContext.contains(topic.id) ? '关闭早期问答召回' : '启用早期问答召回',
        '已使用 $count / $limit 轮。启用后可将本话题首轮、两段相关摘录和两段决策摘录随问题发给模型。',
        Icons.history,
      ),
      option('history', '引用历史问答', '手动选取其他话题的片段', Icons.manage_search),
      for (final entry in const {
        '/搜索': '搜索文件',
        '/备份': '创建备份',
        '/整理': '整理文件',
        '/总结': '总结文档',
        '/记忆': '保存偏好',
      }.entries)
        option(entry.key, entry.key, entry.value, Icons.bolt),
    ]);
    if (!mounted || value == null) return;
    if (value == 'device') {
      widget.chooseDevice();
      return;
    }
    if (const {'model', 'ref', 'paste', 'files'}.contains(value)) {
      return handleAdd(value);
    }
    if (value == 'groups') {
      await topics();
      return;
    }
    if (value == 'handoff') {
      widget.handoff?.call();
      return;
    }
    if (value == 'automation') {
      widget.shortcuts?.call(0);
      return;
    }
    if (value == 'skills' || value == 'chain' || value == 'sync') {
      widget.shortcuts?.call(
        value == 'sync'
            ? 1
            : value == 'skills'
            ? 5
            : 6,
      );
      return;
    }
    if (value == 'inspect') {
      await inspect();
      return;
    }
    if (value == 'group') {
      await groupTopic();
      return;
    }
    if (value == 'star') {
      final s = draft.text.trim(), items = b.replica.favorites;
      if (s.length > 600 || sensitiveText(s)) {
        showAppNotice(context, '请收藏 600 字内的非敏感内容');
        return;
      }
      if (!items.remove(s)) {
        items.insert(0, s);
        if (items.length > 40) items.removeLast();
      }
      await b.save();
      return;
    }
    if (value.startsWith('saved/')) {
      insert(value.substring(6));
      return;
    }
    if (value == 'history') {
      await recall(b);
      return;
    }
    if (value == 'expand') {
      if (!b.replica.expandedContext.remove(topic.id)) {
        b.replica.expandedContext.add(topic.id);
      }
      await b.save();
    } else {
      insert('$value ');
    }
  }

  KeyEventResult composeKey(FocusNode node, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (Platform.isMacOS &&
        event.logicalKey == LogicalKeyboardKey.keyV &&
        keyboard.isMetaPressed &&
        !keyboard.isShiftPressed &&
        !keyboard.isAltPressed &&
        draft.value.composing.isCollapsed) {
      if (event is KeyDownEvent) {
        pickAttachment('pasteFiles', keyboardPaste: true);
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final value = draft.value;
    if (!value.composing.isCollapsed) return KeyEventResult.ignored;
    if (event is KeyRepeatEvent) return KeyEventResult.handled;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (keyboard.isShiftPressed) {
      final range = value.selection.isValid
          ? value.selection
          : TextSelection.collapsed(offset: value.text.length);
      draft.value = TextEditingValue(
        text: value.text.replaceRange(range.start, range.end, '\n'),
        selection: TextSelection.collapsed(offset: range.start + 1),
      );
      topic.draft = draft.text;
      if (queued != null) queue(null);
    } else if (!keyboard.isAltPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isControlPressed) {
      send();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget phoneComposer(BoxConstraints space, Widget field, Widget sendButton) {
    final tight = space.maxHeight < 155;
    final peer = widget.peers
        .where((p) => p.id == topic.target && p.trusted)
        .firstOrNull;
    final device = peer == null
        ? widget.device
        : peer.connected
        ? peer.name
        : '${peer.name} · 离线';
    Widget trigger(
      String tip,
      String label,
      IconData icon,
      VoidCallback tap, {
      Key? key,
    }) => Tooltip(
      key: key,
      message: tip,
      child: TextButton(
        onPressed: topic.busy ? null : tap,
        style: TextButton.styleFrom(
          foregroundColor: c.onSurfaceVariant,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          minimumSize: const Size(44, 44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 17, color: c.primary),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                softWrap: true,
                style: TextStyle(
                  fontSize: space.maxWidth < 335 ? 13 : 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.expand_more, size: 16),
          ],
        ),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!tight)
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: space.maxHeight * .41),
            child: SingleChildScrollView(
              primary: false,
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 6,
                  children: [
                    trigger(
                      '选择目标设备',
                      device,
                      peer != null
                          ? widget.deviceIcon
                          : topic.autoTools && topic.target.isEmpty
                          ? Icons.auto_awesome_outlined
                          : Icons.devices_outlined,
                      widget.chooseDevice,
                      key: widget.targetKey,
                    ),
                    if (widget.model != null)
                      trigger(
                        '切换当前模型',
                        widget.model!.label,
                        Icons.view_in_ar_outlined,
                        widget.chooseModel,
                        key: widget.modelKey,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ListenableBuilder(
          listenable: input,
          builder: (ctx, child) => Container(
            key: const ValueKey('message-surface'),
            margin: EdgeInsets.only(bottom: tight ? 1 : 10),
            padding: EdgeInsets.symmetric(
              horizontal: 4,
              vertical: tight ? 0 : 4,
            ),
            decoration: BoxDecoration(
              color: c.brightness == Brightness.dark
                  ? c.surfaceContainerLow
                  : c.surface,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: input.hasFocus
                    ? c.primary
                    : Color.alphaBlend(
                        c.onSurface.withValues(alpha: .08),
                        c.outlineVariant,
                      ),
              ),
              boxShadow: [
                BoxShadow(
                  color: input.hasFocus
                      ? c.primary.withValues(alpha: .07)
                      : c.shadow.withValues(alpha: .045),
                  spreadRadius: input.hasFocus ? 3 : 0,
                  blurRadius: input.hasFocus ? 0 : 10,
                ),
              ],
            ),
            child: child,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (widget.book != null)
                IconButton(
                  key: addKey,
                  tooltip: '添加内容',
                  onPressed: addMenu,
                  icon: const Icon(Icons.add),
                ),
              Expanded(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: (space.maxHeight * (tight ? 0.85 : 0.50)).clamp(
                      44,
                      145,
                    ),
                  ),
                  child: field,
                ),
              ),
              if (topic.busy)
                icon(
                  queued == null ? '当前回答结束后发送' : '撤回排队消息',
                  queued == null ? Icons.playlist_add : Icons.undo,
                  queueDraft,
                ),
              sendButton,
            ],
          ),
        ),
      ],
    );
  }

  Widget composer(BoxConstraints space) {
    // The Scaffold has already removed the keyboard and workspace chrome.
    // Keep a single TextField subtree so resizing doesn't discard IME focus.
    final compact = space.maxHeight < 240;
    final desktop =
        !mobile && MediaQuery.sizeOf(context).width >= 900 && !compact;
    final roomy = desktop && space.maxWidth >= 590;
    final narrow = space.maxWidth < 400;
    final phone = phoneLayout(context);
    final field = Focus(
      canRequestFocus: false,
      onKeyEvent: mobile ? null : composeKey,
      child: TextField(
        controller: draft,
        focusNode: input,
        onChanged: (v) {
          if (v.isEmpty || topic.draft.isEmpty) {
            topic.localDraft = false;
          }
          topic.draft = v;
          if (queued != null) setState(() => queued = null);
          if (v == '/' && widget.book != null) {
            draft.clear();
            topic.draft = '';
            contextOptions();
          }
          if (v == '@' || v.endsWith(' @')) mention();
          if (v == '#' || v.endsWith(' #')) references();
          if (v == '+') {
            draft.clear();
            topic.draft = '';
            addMenu();
          }
        },
        onSubmitted: (_) => send(),
        textInputAction: mobile
            ? TextInputAction.send
            : TextInputAction.newline,
        keyboardType: TextInputType.multiline,
        minLines: roomy && space.maxHeight >= 420 ? 2 : 1,
        maxLines: compact
            ? 2
            : desktop && space.maxHeight >= 420
            ? 7
            : 4,
        style: TextStyle(fontSize: desktop || phone ? 16 : 15, height: 1.5),
        decoration: InputDecoration(
          hintText: desktop ? '输入消息，@ 引用设备或文件，/ 使用技能' : '输入消息…',
          hintMaxLines: 1,
          filled: false,
          isDense: true,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: phone
              ? const EdgeInsets.symmetric(vertical: 9, horizontal: 2)
              : EdgeInsets.fromLTRB(8, compact ? 7 : 6, 8, compact ? 7 : 12),
        ),
      ),
    );
    final sendButton = topic.busy
        ? IconButton.filled(
            tooltip: '取消生成',
            onPressed: widget.cancel,
            icon: const Icon(Icons.stop_rounded, size: 20),
          )
        : ValueListenableBuilder<TextEditingValue>(
            valueListenable: draft,
            builder: (_, value, _) => GestureDetector(
              onLongPress: widget.inbox == null ? null : sendOptions,
              child: IconButton.filled(
                onPressed:
                    widget.blocked ||
                        sending ||
                        value.text.trim().isEmpty && attachments.isEmpty
                    ? null
                    : send,
                tooltip: '发送消息',
                style: IconButton.styleFrom(
                  disabledBackgroundColor: c.surfaceContainerHigh,
                  disabledForegroundColor: c.onSurfaceVariant.withValues(
                    alpha: .65,
                  ),
                ),
                icon: const Icon(Icons.arrow_upward_rounded, size: 20),
              ),
            ),
          );
    if (phone) return phoneComposer(space, field, sendButton);
    final dark = c.brightness == Brightness.dark;
    return ListenableBuilder(
      listenable: input,
      builder: (context, child) => AnimatedContainer(
        key: const ValueKey('message-surface'),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        margin: compact
            ? const EdgeInsets.symmetric(vertical: 3)
            : EdgeInsets.only(bottom: desktop ? 20 : 10, top: 8),
        padding: compact
            ? const EdgeInsets.symmetric(horizontal: 6)
            : EdgeInsets.fromLTRB(
                desktop ? 12 : 7,
                desktop ? 10 : 5,
                desktop ? 12 : 7,
                desktop ? 10 : 6,
              ),
        decoration: BoxDecoration(
          color: dark ? c.surfaceContainerLow : c.surface,
          borderRadius: BorderRadius.circular(
            compact
                ? 16
                : workbench
                ? 17
                : 20,
          ),
          border: Border.all(
            color: input.hasFocus
                ? c.primary.withValues(alpha: .85)
                : Color.alphaBlend(
                    c.onSurface.withValues(alpha: .10),
                    c.outlineVariant,
                  ),
            width: 1.2,
          ),
          boxShadow: [
            if (input.hasFocus)
              BoxShadow(
                color: c.primary.withValues(alpha: .085),
                spreadRadius: 3,
              ),
            BoxShadow(
              color: c.shadow.withValues(alpha: dark ? .11 : .055),
              blurRadius: 18,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: child,
      ),
      child: Flex(
        direction: compact ? Axis.horizontal : Axis.vertical,
        mainAxisSize: MainAxisSize.min,
        children: [
          Expanded(flex: compact ? 1 : 0, child: field),
          Row(
            mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
            children: [
              if (!compact && widget.book != null) ...[
                KeyedSubtree(
                  key: addKey,
                  child: icon('添加内容', Icons.add, addMenu),
                ),
                icon('引用设备、文件或智能体', Icons.alternate_email, mention),
              ],
              if (workbench && !compact) ...[
                const SizedBox(height: 18, child: VerticalDivider(width: 12)),
                Expanded(
                  flex: 3,
                  child: Row(
                    children: [
                      Flexible(
                        child: Align(
                          widthFactor: 1,
                          alignment: Alignment.centerLeft,
                          heightFactor: 1,
                          child: TextButton(
                            key: widget.agentKey,
                            onPressed: widget.chooseAgent,
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              minimumSize: const Size(0, 34),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.smart_toy_outlined, size: 17),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    topic.route?['label'] ??
                                        topic.agentName ??
                                        '通用对话',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: c.onSurface,
                                    ),
                                  ),
                                ),
                                const Icon(Icons.expand_more, size: 15),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (widget.device == '自动选择' &&
                          topic.target.isEmpty &&
                          topic.filePeers.isEmpty)
                        Tooltip(
                          key: widget.targetKey,
                          message: '选择目标设备',
                          child: IconButton(
                            onPressed: widget.chooseDevice,
                            icon: Icon(
                              topic.autoTools
                                  ? Icons.devices_outlined
                                  : Icons.chat_bubble_outline,
                              size: 17,
                            ),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (compact)
                icon('选择目标设备', Icons.devices_outlined, widget.chooseDevice)
              else if (!workbench ||
                  widget.device != '自动选择' ||
                  topic.target.isNotEmpty ||
                  topic.filePeers.isNotEmpty)
                Expanded(
                  flex: desktop ? 3 : 1,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Tooltip(
                      key: widget.targetKey,
                      message: '选择目标设备',
                      child: TextButton(
                        onPressed: widget.chooseDevice,
                        style: TextButton.styleFrom(
                          backgroundColor: topic.target.isEmpty
                              ? Colors.transparent
                              : c.primaryContainer,
                          foregroundColor: topic.target.isEmpty
                              ? c.onSurfaceVariant
                              : c.primary,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          padding: EdgeInsets.symmetric(
                            horizontal: narrow ? 6 : 8,
                          ),
                          minimumSize: const Size(0, 34),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!narrow) ...[
                              Icon(
                                topic.target.isEmpty && topic.autoTools
                                    ? Icons.auto_awesome_outlined
                                    : widget.deviceIcon,
                                size: 16,
                              ),
                              const SizedBox(width: 5),
                            ],
                            Flexible(
                              child:
                                  MediaQuery.sizeOf(context).width >= 900 &&
                                      !widget.device.endsWith('离线')
                                  ? DeviceLabel(
                                      widget.device,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    )
                                  : Text(
                                      widget.device,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                            ),
                            if (space.maxWidth >= 340)
                              const Icon(Icons.expand_more, size: 14),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (!compact && widget.model != null && !topic.busy)
                Expanded(
                  flex: desktop ? 2 : 1,
                  child: Align(
                    alignment: Alignment.centerRight,
                    heightFactor: 1,
                    child: Tooltip(
                      key: widget.modelKey,
                      message: '切换当前模型',
                      child: TextButton(
                        onPressed: widget.chooseModel,
                        style: TextButton.styleFrom(
                          foregroundColor: c.onSurfaceVariant,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9),
                          ),
                          padding: EdgeInsets.symmetric(
                            horizontal: desktop ? 8 : 2,
                          ),
                          minimumSize: const Size(0, 34),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                widget.model!.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: desktop ? 13 : 12),
                              ),
                            ),
                            const SizedBox(width: 3),
                            const Icon(Icons.expand_more, size: 14),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (!compact && widget.book != null && !topic.busy && !roomy)
                icon('对话选项', Icons.more_horiz, contextOptions),
              if (topic.busy && !compact)
                icon(
                  queued == null ? '当前回答结束后发送' : '撤回排队消息',
                  queued == null ? Icons.playlist_add : Icons.undo,
                  queueDraft,
                ),
              sendButton,
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: workbench ? 920 : 802),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: phoneLayout(context)
              ? 15
              : workbench && MediaQuery.sizeOf(context).width >= 1350
              ? 48
              : 24,
        ),
        child: LayoutBuilder(
          builder: (context, space) => Column(
            children: [
              if (queued != null && space.maxHeight > 355)
                const Text('已排队 · 修改输入即可取消'),
              Expanded(
                child: topic.messages.isEmpty
                    ? Center(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.model == null)
                                TextButton.icon(
                                  icon: const Icon(Icons.tune, size: 17),
                                  onPressed: widget.chooseModel,
                                  label: const Text('配置模型'),
                                ),
                              if (space.maxHeight >= 420) const _Welcome(),
                              if (widget.book != null) ...[
                                quickGrid(),
                                if (widget.deviceStrip != null) ...[
                                  const SizedBox(height: 26),
                                  widget.deviceStrip!,
                                ],
                              ],
                              if (topic.filePeers.isNotEmpty)
                                const Text('搜索、查重、批量接收或按类型整理'),
                            ],
                          ),
                        ),
                      )
                    : messages(),
              ),
              if (attachments.isNotEmpty && space.maxHeight >= 260)
                attachmentRow(),
              DropCard(
                peer: null,
                child: composer(
                  attachments.isNotEmpty && space.maxHeight >= 260
                      ? space.deflate(const EdgeInsets.only(top: 52))
                      : space,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Never fetch model-provided images, files or links while rendering a reply.
class AnswerMarkdown extends StatelessWidget {
  const AnswerMarkdown(this.source, {super.key});
  final String source;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return cu.CupertinoTheme(
      data: cu.CupertinoThemeData(brightness: colors.brightness),
      child: MarkdownBody(
        styleSheetTheme: MarkdownStyleSheetBaseTheme.cupertino,
        data: source,
        selectable: true,
        softLineBreak: true,
        imageBuilder: (_, _, alt) =>
            Text(alt?.isNotEmpty == true ? '[图片 · $alt]' : '[图片]'),
        styleSheet: MarkdownStyleSheet(
          p: theme.textTheme.bodyLarge?.copyWith(fontSize: 15, height: 1.6),
          code: TextStyle(
            fontFamily: 'monospace',
            fontSize: 13,
            color: colors.onSurface,
            backgroundColor: colors.surfaceContainer,
          ),
          codeblockDecoration: BoxDecoration(
            color: colors.surfaceContainer,
            borderRadius: BorderRadius.circular(10),
          ),
          blockquoteDecoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            border: Border(left: BorderSide(width: 3, color: colors.primary)),
          ),
          blockSpacing: 10,
        ),
      ),
    );
  }
}
