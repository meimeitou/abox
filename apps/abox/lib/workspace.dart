import 'dart:convert' show jsonEncode, jsonDecode;
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart'
    show MissingPluginException, MethodChannel, LogicalKeyboardKey;

import 'task_pages.dart';
import 'directories.dart'
    show
        DirectoryService,
        ExecutorTools,
        OpenTools,
        OpenInstruction,
        SyncCenter,
        SkillSync,
        FlowSpec,
        TaskPlan,
        Continuity,
        UndoTasks,
        conversationPairs;
import 'assist_router.dart';
import 'agent_runtime.dart';

import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'input_fields.dart';
import 'mobile_picker.dart';

import 'chat.dart';
import 'services_panel.dart';
import 'linux_management.dart';
import 'result_card.dart';
import 'agent_center.dart';
import 'information_center.dart';
import 'transfer_center.dart';
import 'receive_center.dart';
import 'receipt_versions.dart';
import 'file_manager.dart';
import 'core.dart';
import 'conversations.dart';

import 'model_services.dart';
import 'tool_center.dart';
import 'tool_registry.dart';
import 'clipboard.dart';
import 'lan.dart';
import 'relay_port.dart' show directAddresses;
import 'share_inbox.dart';
import 'storage_center.dart';

import 'settings_layout.dart';
part 'settings_page.dart';
part 'desktop.dart';
part 'desktop_preview.dart';
part 'device_detail.dart';
part 'assistant_actions.dart';
part 'route_picker.dart';
part 'agent_execution.dart';
part 'assistant_clipboard.dart';
part 'assistant_share.dart';
part 'quick_start.dart';

class Workspace extends StatefulWidget {
  const Workspace({
    super.key,
    required this.coreStatus,
    required this.onTheme,
    required this.peers,
    required this.running,
    required this.busy,
    required this.localId,
    required this.clips,
    this.directories,
    required this.onSend,
    required this.onPair,
    this.lan,
    this.shareBanner,
    this.inbox,
    this.onPickFiles,
    this.onPickMedia,
    this.onReview,
    this.onRename,
    this.onEnable,
    this.onAdd,
    this.pairing,
    this.relayStatus,
    this.connectionError,
    this.conversations,
    required this.transfers,
    required this.transferTile,
    required this.connectionSettings,
  });
  final Lan? lan;
  final Widget? shareBanner;
  final ShareInbox? inbox;
  final void Function(Peer, String)? onRename;
  final VoidCallback? onEnable, onAdd;
  final Widget Function(int, ValueChanged<String?>)? pairing;
  final String? relayStatus;
  final String? connectionError;
  final Conversations? conversations;
  final String coreStatus, localId;
  final ValueChanged<bool> onTheme;
  final List<Peer> peers;
  final bool running, busy;
  final ClipboardController? clips;
  final DirectoryService? directories;
  final ValueChanged<Peer> onSend, onPair;
  final ValueChanged<Peer>? onPickFiles;
  final ValueChanged<Transfer>? onReview;
  final void Function(Peer, String)? onPickMedia;
  final List<Transfer> transfers;
  final Widget Function(Transfer) transferTile;
  final List<Widget> connectionSettings;
  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> with WidgetsBindingObserver {
  static const labels = [
    '助手',
    '我的设备',
    '时间线',
    '设置',
    '设备',
    '收件箱',
    '任务中心',
    '全局搜索',
  ];
  static const glyphs = [
    Icons.chat_bubble_outline,
    Icons.devices_outlined,
    Icons.history,
    Icons.tune,
    Icons.devices_outlined,
    Icons.inbox_outlined,
    Icons.task_alt,
  ];
  _TargetQuestion? pendingTarget;
  bool settingsOpen = false;
  bool routing = false;
  final settingsUpdates = ValueNotifier(0);
  final scaffold = GlobalKey<ScaffoldState>();
  late final book = widget.conversations ?? Conversations();
  List<Topic> get topics => [
    for (final pinned in [true, false])
      ...book.topics.where(
        (t) => t.pinned == pinned && !book.replica.archived(t),
      ),
  ];

  void center() => Navigator.push<void>(
    context,
    settingsEditor<void>(
      context,
      width: 800,
      builder: (_) => ToolCenter(book, () => widget.peers),
    ),
  );

  List<(String, String, String, IconData)> topicActions(Topic t) => [
    ('name', '重命名', '', Icons.edit_outlined),
    ('pin', t.pinned ? '取消置顶' : '置顶话题', '', Icons.push_pin_outlined),
    ('archive', '归档对话', '可在任务中心的会话同步页恢复', Icons.archive_outlined),
    (
      'private',
      book.replica.privateTopics.contains(t.id) ? '允许同步' : '仅本机保留',
      '不会删除其他设备上已有的副本',
      Icons.lock_outline,
    ),
    ('delete', '删除对话', '', Icons.delete_outline),
  ];

  Future<void> topicOptions(Topic t, [String? action]) async {
    action ??= await sheet<String>(context, '话题选项', [
      for (final (id, title, description, icon) in topicActions(t))
        option(id, title, description, icon),
    ]);
    if (!mounted || action == null || t.busy || !book.topics.contains(t)) {
      return;
    }
    if (action == 'archive') {
      book.replica.touch(t, archive: true);
      if (t == current) create();
      return;
    }
    if (action == 'private') {
      book.replica.setPrivate(t, !book.replica.privateTopics.contains(t.id));
      return;
    }
    if (action == 'delete') {
      await forget(t);
      return;
    }
    if (action == 'pin') {
      t.pinned = !t.pinned;
      book.replica.touch(t);
      return;
    }
    String value = t.title;
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名话题'),
        content: TextFormField(
          initialValue: value,
          maxLength: 80,
          autofocus: true,
          onChanged: (v) => value = v,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, value.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (mounted && updated != null && updated.isNotEmpty) {
      t.title = updated;
      t.customTitle = true;
      book.replica.touch(t);
    }
  }

  Topic get current => book.current;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    book.addListener(redraw);
    if ((Platform.isMacOS || Platform.isWindows) && libraryPath.isNotEmpty) {
      restoreLayout();
    }
    if (widget.conversations == null && libraryPath.isNotEmpty) book.load();
  }

  @override
  void didHaveMemoryPressure() => book.memoryPressure();

  Turn? resumeSelection;

  @override
  void didUpdateWidget(Workspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Only resume a locally confirmed, immutable selection. Never replay
    // arbitrary chat, edits or an open-ended query on reconnect.
    if (tab == 0 &&
        !book.loading &&
        book.active == null &&
        widget.directories != null) {
      final waiting = current.messages.lastOrNull;
      if (waiting != null &&
          identical(waiting, resumeSelection) &&
          waiting.result?['waiting'] is List) {
        final ids = [
          ...waiting.result!['waiting'] as List,
          ?waiting.result?['destination'],
        ];
        if (ids.every(
          (id) => widget.peers.any(
            (p) =>
                p.id == id &&
                p.connected &&
                p.trusted &&
                book.tools.allGranted(p.id, p.session),
          ),
        )) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted ||
                tab != 0 ||
                book.active != null ||
                current.filePeers.isNotEmpty ||
                !current.autoTools ||
                current.messages.lastOrNull != waiting ||
                waiting.result?['waiting'] == null ||
                widget.directories?.tasks.busy != false ||
                current.route?['peer'] != null ||
                !identical(waiting, resumeSelection) ||
                settingsOpen ||
                ModalRoute.of(context)?.isCurrent != true ||
                WidgetsBinding.instance.lifecycleState !=
                    AppLifecycleState.resumed) {
              return;
            }
            resumeSelection = null;
            unawaited(submitAssistant(waiting.question, retry: waiting));
          });
        }
      }
    }
    if (settingsOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) settingsUpdates.value++;
      });
    }
  }

  void redraw() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    pendingTarget?.finish(null);
    settingsUpdates.dispose();

    searchFocus.dispose();
    book.removeListener(redraw);
    if (widget.conversations == null) book.dispose();
    super.dispose();
  }

  Future<void> chooseExecution({bool serviceOnly = false}) async {
    final t = current;
    if (t.busy || book.active == t || book.loading) return;
    final location = book.execution;
    final key = serviceOnly
        ? t.execution
        : wide
        ? await pickOne<String>(
            context,
            '对话执行设备',
            [
              PickItem(
                'local',
                DeviceNames.localName,
                Icons.computer,
                detail: '本机',
                online: true,
              ),
              const PickItem(
                'auto',
                '自动推荐',
                Icons.auto_awesome_outlined,
                detail: '按任务建议执行设备',
              ),
              for (final p in widget.peers.where((p) => p.trusted))
                PickItem(
                  p.id,
                  p.cardName,
                  _deviceIcon(p),
                  detail: p.availability,
                  enabled: p.connected,
                  online: p.connected,
                ),
            ],
            anchor: executionKey,
            selected: t.automatic
                ? 'auto'
                : location.remote(t)
                ? t.execution
                : 'local',
          )
        : await sheet<String>(context, '执行设备', [
            option('local', '本机', DeviceNames.localName, Icons.devices),
            option('auto', '自动推荐', '按任务建议执行设备', Icons.auto_awesome_outlined),
            for (final p in widget.peers.where((p) => p.trusted))
              option(p.id, p.cardName, p.availability, Icons.computer),
          ]);
    if (!mounted || key == null || current != t || t.busy) return;
    if (key == 'auto') {
      location.select(t, '');
      t.automatic = true;
      book.save();
      return;
    }
    if (key == 'local') {
      location.select(t, '');
      if (t.agentId != null && t.route == null) notice('本机缺少该智能体，请同步配置或切换智能体');
      return;
    }
    try {
      final offers = await location.offers(key);
      if (!mounted || current != t || t.busy) return;
      if (offers.isEmpty) {
        notice('该设备未配置模型或未允许执行');
        return;
      }
      final selected = wide
          ? await pickOne<String>(context, '在 ${location.name(key)} 执行', [
              for (final o in offers)
                PickItem(
                  o['id'],
                  o['label'],
                  Icons.smart_toy_outlined,
                  detail: o['model'],
                ),
            ], anchor: executionKey)
          : await sheet<String>(context, '在 ${location.name(key)} 执行', [
              for (final o in offers)
                option(
                  o['id'],
                  o['label'],
                  o['id'].startsWith('a:')
                      ? o['model']
                      : '通用对话 · ${o["model"]}',
                  Icons.smart_toy_outlined,
                ),
            ]);
      if (!mounted || selected == null || current != t || t.busy) return;
      location.select(
        t,
        key,
        offer: offers.firstWhere((o) => o['id'] == selected),
      );
    } catch (e) {
      if (mounted) notice(e is String ? e : '无法获取可用智能体');
    }
  }

  Future<void> switchAgent() async {
    if (book.execution.remote(current)) {
      return chooseExecution(serviceOnly: true);
    }
    final t = current;
    if (t.busy || book.loading) return;
    final key = await pickOne<String>(
      context,
      '切换智能体',
      [
        const PickItem(
          '',
          '通用对话',
          Icons.chat_bubble_outline,
          detail: '使用默认模型 · 支持设备工具',
        ),
        for (final id in book.agents.agents)
          PickItem(
            id,
            book.agents.body(id)!['label'],
            Icons.smart_toy_outlined,
            detail: [
              if (book.agents.defaultAgent == id) '默认',
              if (book.agents.body(id)!['tools'] != true) '仅对话',
              book.find(book.agents.body(id)!['model'])?.label ?? '请在设置中配置模型',
            ].join(' · '),
          ),
      ],
      selected: t.route?['id'] ?? '',
      anchor: agentKey,
      after: option('settings', '管理智能体', '', Icons.settings_outlined),
    );
    if (!mounted || key == null || current != t) return;
    if (key == 'settings') {
      await agents();
      return;
    }
    if (!book.switchAssistant(key)) notice('当前无法切换，请检查模型或等待回复结束');
  }

  Future<void> agents() => desktopSettings(1);

  Future<void> configure() async {
    if (book.loading || current.busy) return;
    if (book.execution.remote(current)) {
      return chooseExecution(serviceOnly: true);
    }
    final shared = {
      for (final v in book.services.available('model')) 'service/${v['id']}': v,
    };
    if (book.profiles.isEmpty && shared.isEmpty) {
      await desktopSettings(2);
      return;
    }
    if (current.route?['peer'] != null) {
      notice('远程智能体由运行设备指定模型');
      return;
    }
    final t = current;
    final id = await pickModel(
      context,
      [
        ...book.profiles,
        for (final e in shared.entries)
          Profile(
            book.services.title(e.value),
            Profile.ompUrl,
            'shared',
            id: e.key,
            providerLabel: '设备共享',
            providerId: '@shared',
          ),
      ],
      t.sharedModel == null ? t.profileId : 'service/${t.sharedModel!["id"]}',
      anchor: modelKey,
      after: option('settings', '管理模型服务', '', Icons.settings_outlined),
    );
    if (!mounted || current != t || id == null) return;
    if (id == 'settings') {
      await desktopSettings(2);
      return;
    }
    if (shared.containsKey(id)) {
      try {
        book.services.useModel(shared[id]);
      } catch (e) {
        notice(e.toString());
      }
      return;
    }
    if (!book.switchModel(id)) notice('当前无法切换模型');
  }

  Future<void> forget(Topic t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除对话？'),
        content: Text(
          book.replica.privateTopics.contains(t.id)
              ? '删除仅本机保留的对话。'
              : '删除本话题与全部问答。删除操作也会在开启同步的设备间传播。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) book.remove(t);
  }

  final lastPlatforms = <String, String>{};

  bool startFiles = false;

  int beforeTasks = 4;
  int tab = 0;
  static const mainTabs = [0, 4, 6];
  String initialFilter = '全部';
  final searchFocus = FocusNode();
  void findItems([String filter = '全部']) {
    if (tab == 7) {
      searchFocus.requestFocus();
      return;
    }
    initialFilter = filter;
    go(7);
  }

  String query = '';
  String? selected;
  double leftWidth = 248, rightWidth = 396;
  final executionKey = GlobalKey();
  ResultFile? selectedFile;
  Topic? previewTopic;
  ResultFile? get previewFile =>
      previewTopic == current && validResult(selectedFile)
      ? selectedFile
      : null;
  bool hideRight = false, showRecent = false;
  bool folded = false, fromList = false;
  bool get wide =>
      !Platform.isAndroid &&
      !Platform.isIOS &&
      MediaQuery.sizeOf(context).width >= 900 &&
      MediaQuery.sizeOf(context).height >= 540;
  ColorScheme get colors => Theme.of(context).colorScheme;
  bool get dark => colors.brightness == Brightness.dark;
  void showTransfer() {
    final invitation = widget.transfers
        .where((t) => t.incoming && t.status == 'waiting')
        .firstOrNull;
    if (invitation != null && widget.onReview != null) {
      widget.onReview!(invitation);
    } else {
      go(6);
    }
  }

  bool get hasOpenRequest => book.execution.actions.values.any(
    (j) => j['incoming'] == true && j['state'] == 'pending',
  );
  bool get waiting =>
      widget.transfers.any((t) => t.incoming && t.status == 'waiting');
  Peer? get peer =>
      widget.peers.where((p) => p.id == selected && p.trusted).firstOrNull;
  int? pairing;
  void setup(int step) {
    if (widget.pairing == null) {
      widget.onAdd?.call();
      return;
    }
    setState(() {
      tab = 1;
      pairing = step;
      selected = null;
      startFiles = false;
    });
  }

  bool get detail => tab == 1 && peer != null;
  void go(int index) {
    scaffold.currentState?.closeDrawer();
    if (index == 3) {
      desktopSettings();
      return;
    }
    setState(() {
      if (index == 6 && tab != 6) beforeTasks = tab;
      startFiles = false;
      if (index == 4 && wide) index = 1;
      pairing = null;
      tab = index;

      fromList = false;
      selected = null;
      if (index == 1 && wide) {
        selected = book.info
            .ranked(widget.peers.where((p) => p.trusted))
            .firstOrNull
            ?.id;
      }
    });
  }

  void open(Topic t) {
    if (t != current) {
      selectedFile = null;
      previewTopic = null;
      pendingTarget?.finish(null);
    }
    if (t.route == null &&
        book.find(t.profileId) == null &&
        t.target.isEmpty &&
        t.messages.isNotEmpty) {
      if (current.route?['peer'] != null) {
        t.route = Map.of(current.route!);
      } else {
        t.profileId = book.defaultId;
      }
    }
    go(0);
    setState(() {
      book.open(t);
      query = '';
    });
  }

  void create([Peer? p]) {
    selectedFile = null;
    previewTopic = null;
    pendingTarget?.finish(null);
    final id = book.agents.defaultAgent;
    final agent = book.agents.body(id);
    if (p == null && agent != null && book.find(agent['model']) != null) {
      book.useAgent({...agent, 'id': id, 'profile': agent['model']});
    } else {
      book.create(target: p?.id ?? '');
    }
    open(current);
  }

  Widget heading(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 20, 8, 8),
    child: Text(
      label,
      style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
    ),
  );
  Widget nav(int n, {bool drawer = false}) {
    if (drawer) {
      final active = tab == n || n == 4 && [1, 2, 5, 7].contains(tab);
      final label = n == 6 ? '任务' : labels[n];
      return Tooltip(
        message: label,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => go(n),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 57,
                  height: 29,
                  decoration: BoxDecoration(
                    color: active ? colors.primaryContainer : null,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Center(
                    child: Badge(
                      isLabelVisible:
                          n == 6 &&
                          (hasOpenRequest ||
                              waiting ||
                              widget.inbox?.jobs.isNotEmpty == true ||
                              widget.transfers.any((t) => t.active)),
                      child: Icon(
                        glyphs[n],
                        size: 22,
                        color: active
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: active ? colors.primary : colors.onSurfaceVariant,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return IconButton(
      tooltip: n == 6 ? '任务' : labels[n],
      onPressed: () => n == 3 && wide ? desktopSettings() : go(n),
      style: IconButton.styleFrom(
        backgroundColor: (tab == n || n == 4 && [1, 2, 5, 7].contains(tab))
            ? colors.primaryContainer
            : null,
        foregroundColor: tab == n ? colors.primary : colors.onSurfaceVariant,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      icon: Badge(
        isLabelVisible:
            n == 6 &&
            (hasOpenRequest ||
                waiting ||
                widget.inbox?.jobs.isNotEmpty == true),
        child: Icon(glyphs[n], size: 22),
      ),
    );
  }

  Widget themeButton() => IconButton(
    tooltip: '切换主题',
    onPressed: () => widget.onTheme(!dark),
    icon: Icon(dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
  );
  Widget local() => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 6),
    leading: Icon(
      (Platform.isAndroid || Platform.isIOS)
          ? Icons.smartphone
          : Icons.laptop_mac,
      size: 20,
    ),
    title: DeviceLabel(
      widget.localId.length >= 10
          ? '${DeviceNames.localName} · ${DeviceNames.suffix(widget.localId)}'
          : '本机',
      style: const TextStyle(fontSize: 13),
    ),
    subtitle: wide && widget.running
        ? null
        : Text(
            widget.running
                ? '已连接 ${widget.peers.where((p) => p.connected).length} 台'
                : '设备连接已关闭',
            style: const TextStyle(fontSize: 11),
          ),
    onTap: () => go(1),
  );
  Widget topicList() {
    final visible = topics;
    final now = DateTime.now();
    final today = DateUtils.dateOnly(now);
    int date(Topic t) =>
        t.messages.lastOrNull?.time ?? now.millisecondsSinceEpoch;
    String period(Topic t) {
      if (t.pinned) return '置顶';
      final day = DateUtils.dateOnly(
        DateTime.fromMillisecondsSinceEpoch(date(t)),
      );
      final days = DateTime.utc(
        today.year,
        today.month,
        today.day,
      ).difference(DateTime.utc(day.year, day.month, day.day)).inDays;
      return days <= 0
          ? '今天'
          : days == 1
          ? '昨天'
          : days <= 7
          ? '过去 7 天'
          : '更早';
    }

    if (wide) {
      visible.sort(
        (a, b) => a.pinned == b.pinned
            ? date(b).compareTo(date(a))
            : a.pinned
            ? -1
            : 1,
      );
    }
    final seen = <String>{};
    final firstRegular = visible.where((x) => !x.pinned).firstOrNull;
    return Column(
      children: [
        if (!wide)
          SearchInput(
            key: ValueKey(current),
            initialValue: query,
            hint: '搜索话题',
            onChanged: (v) => setState(() => query = v),
          ),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              for (final t in visible) ...[
                if (wide && seen.add(period(t))) heading(period(t)),
                if (!wide && query.isEmpty && t == visible.first && t.pinned)
                  heading('置顶'),
                if (!wide && query.isEmpty && !t.pinned && t == firstRegular)
                  heading(book.replica.peers.isEmpty ? '本机对话' : '全部对话'),
                if (wide ||
                    query.isEmpty ||
                    t.title.toLowerCase().contains(query.toLowerCase()) ||
                    t.messages.any(
                      (m) =>
                          m.question.toLowerCase().contains(
                            query.toLowerCase(),
                          ) ||
                          m.answer.toLowerCase().contains(query.toLowerCase()),
                    ))
                  _TopicRow(
                    key: ValueKey('topic-${t.id}'),
                    host: this,
                    topic: t,
                    desktop: wide,
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget sidebar({bool drawer = false}) => Material(
    color: drawer ? colors.surface : colors.surfaceContainerLow,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: LayoutBuilder(
        builder: (context, space) => Column(
          children: [
            SizedBox(
              height: space.maxHeight < 280 ? 48 : 66,
              child: Row(
                children: [
                  const SizedBox(width: 8),
                  Text(
                    drawer ? 'ABox' : labels[tab],
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: () => create(),
                    tooltip: '新建对话',
                    icon: const Icon(Icons.edit_square, size: 20),
                  ),
                ],
              ),
            ),
            if (drawer)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    for (final i in mainTabs)
                      Expanded(child: nav(i, drawer: true)),
                  ],
                ),
              ),
            Expanded(
              child: drawer || tab == 0
                  ? topicList()
                  : ListView(
                      children: [
                        local(),
                        ...peerList(),
                        TextButton.icon(
                          onPressed: () => go(3),
                          icon: const Icon(Icons.tune),
                          label: const Text('连接设置'),
                        ),
                      ],
                    ),
            ),
            if ((drawer || tab != 1) && space.maxHeight >= 280) ...[
              const Divider(),
              Row(
                children: [
                  Expanded(child: local()),
                  if (drawer) ...[
                    IconButton(
                      tooltip: '设置',
                      onPressed: () => go(3),
                      icon: const Icon(Icons.settings_outlined),
                    ),
                    themeButton(),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    ),
  );
  Widget devicePanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: peerList(),
  );

  Future<void> rename(Peer p) async {
    var text = p.alias ?? '';
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('修改设备备注'),
        scrollable: true,
        content: SizedBox(
          width: 360,
          child: TextFormField(
            initialValue: text,
            maxLength: 24,
            autofocus: true,
            onChanged: (v) => text = v.trim(),
            decoration: InputDecoration(
              labelText:
                  '原设备名　${p.modelName.isEmpty ? "设备" : p.modelName} · ${p.suffix}',
              hintText: '工作电脑、笔记本',
              helperText: '多个别名用顿号分隔，仅保存在本机',
              helperMaxLines: 2,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (!mounted || result == null) return;
    final live = widget.peers
        .where((e) => e.id == p.id && e.trusted)
        .firstOrNull;
    if (live != null) widget.onRename?.call(live, result);
  }

  List<Widget> peerList() => [
    if (!wide && widget.localId.length >= 4)
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(Platform.isMacOS ? Icons.laptop_mac : Icons.smartphone),
        title: Text('本机 · ${DeviceNames.suffix(widget.localId)}'),
        subtitle: Text(
          Platform.isAndroid
              ? 'Android'
              : Platform.isIOS
              ? 'iOS'
              : 'macOS',
        ),
      ),
    if (widget.connectionError != null)
      Text(widget.connectionError!, style: TextStyle(color: colors.error)),
    if (!widget.running)
      FilledButton.icon(
        icon: const Icon(Icons.wifi),
        label: const Text('开启设备连接'),
        onPressed: widget.onEnable,
      ),
    if (widget.running)
      FilledButton.icon(
        icon: const Icon(Icons.add),
        label: const Text('添加设备'),
        onPressed: () => setup(0),
      ),
    ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.public),
      title: const Text('跨网连接'),
      subtitle: Text(widget.relayStatus ?? '仅局域网'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => setup(1),
    ),
    for (final online in [true, false])
      if (widget.peers.any((p) => p.trusted && p.connected == online)) ...[
        heading(online ? '在线设备' : '离线设备'),
        for (final p in book.info.ranked(
          widget.peers.where((p) => p.trusted && p.connected == online),
        ))
          DropCard(
            peer: p,
            child: ListTile(
              key: ValueKey('home-${p.id}'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              selected: detail && p.id == selected,
              selectedTileColor: colors.primaryContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              leading: Icon(
                _deviceIcon(p),
                color: online ? colors.primary : colors.outline,
              ),
              title: DeviceLabel(
                p.cardName,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                p.cardStatus,
                style: const TextStyle(fontSize: 12),
              ),
              trailing: IconButton(
                key: ValueKey('quick-${p.id}'),
                tooltip: '快捷发送给 ${p.displayName}',
                onPressed: widget.busy ? null : () => widget.onSend(p),
                icon: const Icon(Icons.send_outlined, size: 19),
              ),
              onTap: () => setState(() {
                pairing = null;
                tab = 1;
                selected = p.id;
                startFiles = false;
                fromList = true;
              }),
            ),
          ),
      ],
    if (widget.running && !widget.peers.any((p) => p.trusted))
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Text('还没有配对设备，点击「添加设备」开始。'),
      ),
    const Divider(height: 24),
    InformationCenter(
      book,
      widget.lan,
      widget.directories,
      widget.peers,
      center,
      () => go(1),
      widget.onSend,
      shortcutsOnly: true,
      onSearch: findItems,
      onInbox: () => go(5),
    ),
  ];

  void back() {
    if (pairing != null) {
      go(4);
      return;
    }
    if (tab == 6) {
      go(beforeTasks);
      return;
    }
    if (detail && !wide && fromList) {
      go(4);
    } else {
      go(4);
    }
  }

  Widget page() {
    if (pairing != null && widget.pairing != null) {
      return widget.pairing!(pairing!, (id) {
        if (!mounted) return;
        if (id == null) {
          go(4);
          return;
        }
        setState(() {
          pairing = null;
          tab = 1;
          selected = id;
          fromList = true;
          startFiles = false;
        });
      });
    }
    final p = peer;
    if (tab == 1 && p != null) {
      return _DeviceDetail(
        key: ValueKey(p.id),
        peer: p,
        startFiles: startFiles,
        workspace: widget,
        book: book,
        rename: () => rename(p),
        assistant: () => create(p),
        center: center,
      );
    }
    // Keep the first pairing form mounted while only this side has confirmed.
    // Disposing it before the peer connects cancels its provisional trust.
    if (wide &&
        widget.running &&
        (selected == null || !widget.peers.any((p) => p.trusted)) &&
        widget.pairing != null) {
      return widget.pairing!(0, (id) {
        if (!mounted) return;
        if (id == null) {
          go(0);
          return;
        }
        setState(() {
          tab = 1;
          selected = id;
          startFiles = false;
        });
      });
    }
    final tiles = <Widget>[
      if (!wide) ...peerList(),
      if (wide && widget.peers.isNotEmpty)
        const ListTile(title: Text('选择左侧设备查看详情或配对')),
      heading('连接设置'),
      ...widget.connectionSettings,
    ];
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 748),
        child: ListView(
          key: ValueKey((tab, p?.id)),
          padding: const EdgeInsets.all(16),
          children: tiles,
        ),
      ),
    );
  }

  Future<void> chooseFiles() async {
    if (book.active != null) return;
    final topic = current;
    final peers = widget.peers
        .where(
          (p) => p.connected && p.trusted && book.tools.fileToolsEnabled(p.id),
        )
        .toList();
    final chosen = {
      for (final p in peers)
        if (topic.filePeers.isEmpty ||
            topic.filePeers.any((old) => old.id == p.id))
          p.id,
    };
    final list = await showDialog<List<Peer>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: const Text('选择搜索范围'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 12),
                if (peers.isEmpty) const Text('请连接已配对设备，并在权限审批中心启用文件工具。'),
                for (final p in peers)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    key: ValueKey('file-peer-${p.label}'),
                    value: chosen.contains(p.id),
                    title: Text(p.displayName),
                    onChanged: (on) => refresh(() {
                      if (on == true) {
                        chosen.add(p.id);
                      } else {
                        chosen.remove(p.id);
                      }
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            if (topic.filePeers.isNotEmpty)
              TextButton(
                onPressed: () => Navigator.pop(ctx, <Peer>[]),
                child: const Text('自动选择'),
              ),
            FilledButton(
              onPressed: chosen.isEmpty
                  ? null
                  : () => Navigator.pop(
                      ctx,
                      peers.where((p) => chosen.contains(p.id)).toList(),
                    ),
              child: const Text('使用选中设备'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || list == null || topic != current || book.active != null) {
      return;
    }
    topic.autoTools = true;
    topic.filePeers = list;
    topic.target = '';
    book.save();
  }

  final targetKey = GlobalKey(), modelKey = GlobalKey(), agentKey = GlobalKey();
  bool get canSelectTarget =>
      !current.busy &&
      current.route?['peer'] == null &&
      (current.route == null || current.route!['tools'] == true);

  void setTarget(String id) {
    if (!canSelectTarget) {
      notice('当前对话无法切换设备，请先结束生成或切换到支持工具的智能体');
      return;
    }
    if (id != 'auto' &&
        id.isNotEmpty &&
        !widget.peers.any((p) => p.id == id && p.connected && p.trusted)) {
      notice('设备已离线，请重新选择');
      return;
    }
    current.filePeers = const [];
    current.autoTools = id.isNotEmpty;
    current.target = id == 'auto' ? '' : id;
    book.save();
  }

  Future<String?> targetPicker({bool locked = false}) {
    final peers = widget.peers.where((p) => p.trusted);
    final online = book.info.ranked(peers.where((p) => p.connected));
    final offline = peers.where((p) => !p.connected);
    final choice = current.filePeers.isNotEmpty
        ? 'workspace'
        : !current.autoTools
        ? ''
        : current.target.isEmpty
        ? 'auto'
        : current.target;
    return pickOne<String>(
      context,
      '选择设备',
      [
        if (!locked)
          const PickItem(
            'auto',
            '自动选择',
            Icons.auto_awesome_outlined,
            detail: '根据对话自动选择设备',
          ),
        if (!locked)
          const PickItem(
            '',
            '仅对话',
            Icons.chat_bubble_outline,
            detail: '不调用设备工具',
          ),
        for (final p in online)
          PickItem(
            p.id,
            p.name,
            _deviceIcon(p),
            detail: [
              p.suffix,
              if (p.info != null) '${p.info!.platform} ${p.info!.system}',
              switch (p.path) {
                'lan' => '局域网',
                'relay' => '加密中继',
                'internet' => '公网直连',
                'direct' => 'IP 直连',
                _ => '在线',
              },
            ].join(' · '),
            online: true,
            enabled: !locked,
            group: '在线设备 · ${online.length}',
          ),
      ],
      anchor: targetKey,
      selected: locked ? null : choice,
      before: !locked
          ? null
          : option(
              'general',
              '切换到通用对话',
              current.route?['peer'] != null
                  ? '远程智能体由运行设备提供工具，切换后可选择本机已连接的设备'
                  : '当前智能体未启用设备工具，切换会保留草稿和附件',
              Icons.smart_toy_outlined,
            ),
      after: Column(
        children: [
          if (offline.isNotEmpty)
            ExpansionTile(
              title: Text('离线设备 · ${offline.length}'),
              children: [
                for (final p in offline)
                  ListTile(
                    enabled: false,
                    leading: Icon(_deviceIcon(p)),
                    title: Text(p.name),
                    subtitle: Text('${p.suffix} · ${p.availability}'),
                  ),
              ],
            ),
          if (!locked && online.length > 1 && widget.directories != null)
            option(
              'workspace',
              '选择多台设备',
              '限定当前对话的搜索范围',
              Icons.devices_outlined,
            ),

          option('manage', '管理设备', '配对、文件传输和剪贴板', Icons.devices_outlined),
        ],
      ),
    );
  }

  Future<void> chooseDevice() async {
    if (current.busy) return;
    final topic = current;
    if (book.execution.remote(topic)) {
      final key = await sheet<String>(context, '操作设备', [
        option('auto', '自动选择', '按指令或提示词选择', Icons.auto_awesome),
        option('', '仅对话', '不调用设备工具', Icons.chat_outlined),
        for (final p in widget.peers.where((p) => p.trusted && p.connected))
          option(p.id, p.cardName, p.availability, Icons.devices),
      ]);
      if (key != null && mounted && topic == current && !topic.busy) {
        topic.autoTools = key.isNotEmpty;
        topic.target = key == 'auto' ? '' : key;
        book.save();
      }
      return;
    }
    var picked = await targetPicker(locked: !canSelectTarget);
    if (!mounted || topic != current || picked == null) return;
    if (picked == 'general') {
      if (!book.switchAssistant('')) {
        notice('请等待当前回复结束');
        return;
      }
      picked = await targetPicker();
      if (!mounted || current != topic || picked == null) return;
    }
    if (picked == 'workspace') return chooseFiles();
    if (picked == 'manage') {
      go(1);
      return;
    }
    if (topic == current) setTarget(picked);
  }

  @override
  Widget build(BuildContext context) {
    lastPlatforms.removeWhere(
      (id, _) => !widget.peers.any((p) => p.trusted && p.id == id),
    );
    for (final p in widget.peers.where((p) => p.trusted && p.info != null)) {
      lastPlatforms[p.id] = p.info!.platform;
    }
    final screen = MediaQuery.sizeOf(context);
    final remaining =
        screen.height -
        MediaQuery.viewInsetsOf(context).bottom -
        MediaQuery.paddingOf(context).vertical;
    final short = remaining < 300;
    final left = panelLeft(screen);
    final right = panelRight(screen);
    final canInspect = splitPreview(screen);
    final inspect =
        canInspect &&
        !hideRight &&
        (previewFile != null ||
            current.messages.isEmpty ||
            showRecent ||
            waiting ||
            widget.transfers.any((t) => t.active));
    void toggleInspector() {
      setState(() {
        hideRight = inspect;
        showRecent = !inspect && previewFile == null;
      });
      saveLayout();
    }

    final showTransfers =
        !inspect &&
        tab != 6 &&
        (hasOpenRequest ||
            waiting ||
            widget.transfers.any((t) => t.active) ||
            widget.inbox?.jobs.isNotEmpty == true);
    final transferLabel = waiting ? '有文件等待接收' : '查看正在进行的传输';
    final target = widget.peers
        .where((p) => p.id == current.target && p.connected && p.trusted)
        .firstOrNull;
    final title = tab == 0
        ? DeviceNames.present(current.title, mentions: true)
        : pairing != null
        ? pairing == 1
              ? '跨网连接'
              : '添加设备'
        : detail
        ? '设备详情'
        : labels[tab];
    return CallbackShortcuts(
      bindings: {
        for (final mac in [true, false]) ...{
          if (wide && tab == 0)
            SingleActivator(
              LogicalKeyboardKey.keyB,
              meta: mac,
              control: !mac,
            ): () {
              setState(() => folded = !folded);
              saveLayout();
            },
          if (wide && tab == 0)
            SingleActivator(
              LogicalKeyboardKey.keyD,
              meta: mac,
              control: !mac,
              shift: true,
            ): chooseDevice,
          if (canInspect)
            SingleActivator(
              LogicalKeyboardKey.keyB,
              meta: mac,
              control: !mac,
              shift: true,
            ): toggleInspector,
          if (wide)
            SingleActivator(LogicalKeyboardKey.comma, meta: mac, control: !mac):
                desktopSettings,
          if (wide)
            for (final (n, key) in [
              LogicalKeyboardKey.digit1,
              LogicalKeyboardKey.digit2,
              LogicalKeyboardKey.digit3,
            ].indexed)
              SingleActivator(key, meta: mac, control: !mac): () =>
                  go(mainTabs[n]),
          SingleActivator(LogicalKeyboardKey.keyK, meta: mac, control: !mac):
              findItems,
          SingleActivator(
            LogicalKeyboardKey.keyN,
            meta: mac,
            control: !mac,
          ): () {
            if (!book.loading) create();
          },
        },
      },
      child: Focus(
        autofocus: true,
        child: PopScope(
          canPop: tab != 1 && tab != 2 && tab < 5,
          onPopInvokedWithResult: (ok, _) {
            if (!ok) back();
          },
          child: Scaffold(
            key: scaffold,
            bottomNavigationBar:
                !wide && !short && MediaQuery.viewInsetsOf(context).bottom == 0
                ? SafeArea(
                    top: false,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (final i in mainTabs)
                          Expanded(child: nav(i, drawer: true)),
                      ],
                    ),
                  )
                : null,
            drawer: wide
                ? null
                : Drawer(child: SafeArea(child: sidebar(drawer: true))),
            body: SafeArea(
              child: Column(
                children: [
                  if (wide) desktopBar(screen.width),
                  Expanded(
                    child: Row(
                      children: [
                        if (wide && left > 0) ...[
                          SizedBox(width: left, child: desktopNav()),
                          splitter(true),
                        ],
                        Expanded(
                          child: Column(
                            children: [
                              SizedBox(
                                height: short
                                    ? 48
                                    : wide
                                    ? screen.height < 890
                                          ? 60
                                          : 70
                                    : 54,
                                child: Row(
                                  children: [
                                    IconButton(
                                      tooltip: tab == 1 || tab == 2 || tab >= 5
                                          ? '返回'
                                          : '导航',
                                      icon: Icon(
                                        tab == 1 || tab == 2 || tab >= 5
                                            ? Icons.arrow_back
                                            : wide
                                            ? Icons.view_sidebar_outlined
                                            : detail
                                            ? Icons.arrow_back
                                            : Icons.menu,
                                      ),
                                      onPressed: () {
                                        if (tab == 1 || tab == 2 || tab >= 5) {
                                          back();
                                        } else if (wide) {
                                          setState(() => folded = !folded);
                                          saveLayout();
                                        } else if (detail) {
                                          setState(() => selected = null);
                                        } else {
                                          scaffold.currentState?.openDrawer();
                                        }
                                      },
                                    ),
                                    if (tab == 0 && !wide)
                                      Expanded(
                                        child: InkWell(
                                          key: agentKey,
                                          onTap: switchAgent,
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              if (current.messages.isNotEmpty &&
                                                  !short)
                                                Text(
                                                  title,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    fontSize: 16,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              Row(
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                children: [
                                                  Flexible(
                                                    child: Text(
                                                      current.route?['label'] ??
                                                          current.agentName ??
                                                          '通用对话',
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style:
                                                          current
                                                                  .messages
                                                                  .isEmpty ||
                                                              short
                                                          ? const TextStyle(
                                                              fontSize: 17,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600,
                                                            )
                                                          : TextStyle(
                                                              fontSize: 12,
                                                              color: colors
                                                                  .onSurfaceVariant,
                                                            ),
                                                    ),
                                                  ),
                                                  Icon(
                                                    Icons.expand_more,
                                                    size: 16,
                                                    color:
                                                        colors.onSurfaceVariant,
                                                  ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                      )
                                    else
                                      Expanded(
                                        child: Text(
                                          title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    if (!wide &&
                                        tab == 6 &&
                                        widget.directories != null)
                                      IconButton(
                                        tooltip: '消息中心',
                                        onPressed: () => openAutomation(
                                          context,
                                          widget.directories!.tasks,
                                          tab: 4,
                                        ),
                                        icon: ListenableBuilder(
                                          listenable: widget.directories!.tasks,
                                          builder: (_, child) {
                                            final count = widget
                                                .directories!
                                                .tasks
                                                .dispatch
                                                .attention;
                                            return Badge.count(
                                              count: count,
                                              isLabelVisible: count > 0,
                                              child: const Icon(
                                                Icons.notifications_none,
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                    if (tab == 6 && widget.directories != null)
                                      IconButton(
                                        tooltip: '任务目录与权限',
                                        onPressed: () => Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => FileTasksPage(
                                              widget.directories!.tasks,
                                              widget.peers
                                                  .where(
                                                    (p) =>
                                                        p.connected &&
                                                        p.trusted,
                                                  )
                                                  .toList(),
                                            ),
                                          ),
                                        ),
                                        icon: const Icon(
                                          Icons.folder_shared_outlined,
                                        ),
                                      ),
                                    if (tab == 0)
                                      ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: wide
                                              ? screen.width < 1150
                                                    ? 156
                                                    : 234
                                              : 96,
                                        ),
                                        child: KeyedSubtree(
                                          key: executionKey,
                                          child: TextButton(
                                            key: const ValueKey(
                                              'execution-device',
                                            ),
                                            onPressed: current.busy
                                                ? null
                                                : chooseExecution,
                                            style: TextButton.styleFrom(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 6,
                                                  ),
                                              minimumSize: const Size(40, 40),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                const Icon(
                                                  Icons.computer,
                                                  size: 17,
                                                ),
                                                const SizedBox(width: 6),
                                                if (wide &&
                                                    screen.width >= 1350) ...[
                                                  Text(
                                                    '执行设备',
                                                    style: TextStyle(
                                                      color: colors
                                                          .onSurfaceVariant,
                                                      fontSize: 13,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                ],
                                                Flexible(
                                                  child: Text(
                                                    current.automatic
                                                        ? '自动推荐'
                                                        : wide
                                                        ? book.execution.name(
                                                            current.execution,
                                                          )
                                                        : book.execution
                                                              .name(
                                                                current
                                                                    .execution,
                                                              )
                                                              .split(' · ')
                                                              .first,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: wide
                                                        ? TextStyle(
                                                            fontSize: 13,
                                                            color: colors
                                                                .onSurface,
                                                          )
                                                        : null,
                                                  ),
                                                ),
                                                if (wide)
                                                  const Icon(
                                                    Icons.expand_more,
                                                    size: 15,
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    if (tab == 0 && (!wide || folded)) ...[
                                      IconButton(
                                        tooltip: '新对话',
                                        onPressed: () => create(),
                                        icon: const Icon(
                                          Icons.edit_square,
                                          size: 20,
                                        ),
                                      ),
                                    ],
                                    if (canInspect)
                                      IconButton(
                                        tooltip: inspect ? '收起辅助栏' : '展开辅助栏',
                                        onPressed: toggleInspector,
                                        icon: const Icon(
                                          Icons.vertical_split_outlined,
                                        ),
                                      ),
                                    if (tab == 4 || tab == 1 && wide) ...[
                                      IconButton(
                                        tooltip: '活动',
                                        onPressed: () => go(2),
                                        icon: const Icon(Icons.history),
                                      ),
                                      if (!wide)
                                        IconButton(
                                          tooltip: '设置',
                                          onPressed: () => go(3),
                                          icon: const Icon(
                                            Icons.settings_outlined,
                                          ),
                                        ),
                                    ],
                                    if (tab == 1 &&
                                        !detail &&
                                        !wide &&
                                        pairing == null)
                                      IconButton(
                                        tooltip: '设置',
                                        onPressed: () => go(3),
                                        icon: const Icon(Icons.more_horiz),
                                      ),
                                  ],
                                ),
                              ),
                              if (tab == 0 &&
                                  current.creator.isNotEmpty &&
                                  current.creator != book.execution.self)
                                Text(
                                  '创建于 ${book.execution.name(current.creator, current.creatorName)}',
                                  style: Theme.of(context).textTheme.bodySmall,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              if (wide) const Divider(height: 1),
                              if (!short && widget.shareBanner != null)
                                Row(
                                  children: [
                                    Expanded(child: widget.shareBanner!),
                                    IconButton(
                                      tooltip: '带入助手',
                                      icon: const Icon(
                                        Icons.auto_awesome_outlined,
                                      ),
                                      onPressed: () {
                                        if (book.active != null) return;
                                        create();
                                        current.draft =
                                            widget.inbox?.rows
                                                .where((r) => r['text'] != null)
                                                .map((r) => r['text'])
                                                .join('\n') ??
                                            '';
                                        book.save();
                                      },
                                    ),
                                  ],
                                ),
                              if (showTransfers && !(short && tab == 0))
                                Material(
                                  color: colors.primaryContainer,
                                  child: ListTile(
                                    dense: true,
                                    leading: const Icon(Icons.swap_vert),
                                    title: Text(transferLabel),
                                    subtitle:
                                        !waiting &&
                                            widget.inbox?.jobs.isNotEmpty ==
                                                true
                                        ? Text(
                                            widget.inbox!.running.length > 1
                                                ? '正在向 ${widget.inbox!.running.map((j) => j.target).toSet().length} 台设备发送 · ${widget.inbox!.running.length} 个任务'
                                                : (widget.inbox!.active ??
                                                          widget
                                                              .inbox!
                                                              .jobs
                                                              .first)
                                                      .progress,
                                          )
                                        : null,
                                    onTap: showTransfer,
                                  ),
                                ),
                              if (book.warning != null)
                                Text(
                                  book.warning!,
                                  style: TextStyle(color: colors.error),
                                ),
                              if (tab == 0 &&
                                  book.active != null &&
                                  current != book.active)
                                TextButton(
                                  onPressed: () => open(book.active!),
                                  child: const Text('另一对话正在生成 · 返回查看'),
                                ),
                              Expanded(
                                child: book.loading
                                    ? const Center(
                                        child: CircularProgressIndicator(),
                                      )
                                    : Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          // Retain only the current, idle conversation. Leaving a draft or a
                                          // queued send must still dispose the editor and its pending callbacks.
                                          if (tab == 0 ||
                                              (current.messages.isNotEmpty &&
                                                  !current.busy &&
                                                  current.draft.isEmpty))
                                            Visibility(
                                              visible: tab == 0,
                                              maintainState: true,
                                              child: Chat(
                                                key: ObjectKey(current),
                                                topic: current,
                                                peers: widget.peers,
                                                book: book,
                                                taskCard: assistantCard,
                                                quick: quick,
                                                inbox: widget.inbox,
                                                deviceStrip: wide
                                                    ? null
                                                    : deviceStrip(),
                                                handoff:
                                                    widget.directories == null
                                                    ? null
                                                    : shareConversation,
                                                shortcuts:
                                                    widget.directories == null
                                                    ? null
                                                    : (tab) => openAutomation(
                                                        context,
                                                        widget
                                                            .directories!
                                                            .tasks,
                                                        tab: tab,
                                                      ),
                                                lastRows: () => lastRows(),
                                                localAsk: canRunLocally,
                                                chooseAgent: switchAgent,
                                                agentKey: wide
                                                    ? agentKey
                                                    : null,
                                                chooseDevice: chooseDevice,
                                                targetKey: targetKey,
                                                modelKey: modelKey,
                                                deviceIcon: target == null
                                                    ? Icons.devices_outlined
                                                    : _deviceIcon(target),
                                                chooseFiles:
                                                    widget.directories == null
                                                    ? null
                                                    : chooseFiles,
                                                device:
                                                    current.filePeers.isNotEmpty
                                                    ? '文件 · ${current.filePeers.length} 台'
                                                    : current.route?['peer'] !=
                                                          null
                                                    ? '远端对话'
                                                    : current.route != null &&
                                                          current.route?['tools'] !=
                                                              true
                                                    ? '仅对话'
                                                    : switch (current.target) {
                                                        '' =>
                                                          current.autoTools
                                                              ? '自动选择'
                                                              : '仅对话',

                                                        _ =>
                                                          target?.cardName ??
                                                              '${DeviceNames.text(current.target)} · 离线',
                                                      },
                                                model: book.selected,
                                                chooseModel: configure,
                                                submit: (text) {
                                                  routeQuestion(text);
                                                },
                                                blocked: book.active != null,
                                                cancel: book.cancel,
                                                version: book.version,
                                                replay: (turn, text) {
                                                  if (turn.summary != null) {
                                                    notice('历史操作不可重放，请重新输入指令');
                                                    return;
                                                  }
                                                  if (book.execution.remote(
                                                    current,
                                                  )) {
                                                    book.send(
                                                      text,
                                                      null,
                                                      replacing: turn,
                                                      plainOnly: true,
                                                    );
                                                    return;
                                                  }
                                                  if (turn.toolName ==
                                                          ToolSpec.devices.id ||
                                                      classifyAsk(text) ==
                                                          AskKind.devices) {
                                                    answerDevices(
                                                      text,
                                                      replacing: turn,
                                                    );
                                                    return;
                                                  }
                                                  if (classifyAsk(text) !=
                                                          AskKind.chat ||
                                                      turn.result?['job'] !=
                                                          null ||
                                                      turn.result?['clipboard'] ==
                                                          true) {
                                                    notice('请从原任务继续，或重新输入操作。');
                                                    return;
                                                  }
                                                  if (book.selected == null) {
                                                    configure();
                                                    return;
                                                  }
                                                  if (turn.target.isNotEmpty &&
                                                      turn.target !=
                                                          current.target) {
                                                    showAppNotice(
                                                      context,
                                                      '请先切回该消息原来的目标设备',
                                                    );
                                                    return;
                                                  }
                                                  book.send(
                                                    text,
                                                    target == null
                                                        ? null
                                                        : widget.lan,
                                                    replacing: turn,
                                                    plainOnly: true,
                                                  );
                                                },
                                              ),
                                            ),
                                          if (tab != 0)
                                            tab == 5
                                                ? ReceiveCenter(
                                                    book,
                                                    widget.inbox,
                                                    widget.peers,
                                                    widget.transfers,
                                                  )
                                                : tab == 6
                                                ? TransferCenter(
                                                    widget.inbox,
                                                    widget.peers,
                                                    widget.transfers,
                                                    book.info,
                                                    widget.transferTile,
                                                    service: widget.directories,
                                                    book: book,
                                                    open: open,
                                                    showAutomation:
                                                        !wide || folded,
                                                  )
                                                : tab == 4
                                                ? ListView(
                                                    padding:
                                                        const EdgeInsets.all(
                                                          16,
                                                        ),
                                                    children: peerList(),
                                                  )
                                                : tab == 2 || tab == 7
                                                ? InformationCenter(
                                                    book,
                                                    widget.lan,
                                                    widget.directories,
                                                    widget.peers,
                                                    center,
                                                    () => go(1),
                                                    widget.onSend,
                                                    key: ValueKey(tab),
                                                    compact: tab == 2,
                                                    searchFocus: tab == 7
                                                        ? searchFocus
                                                        : null,
                                                    initialFilter: tab == 7
                                                        ? initialFilter
                                                        : '全部',
                                                    onSearch: findItems,
                                                    onInbox: () => go(5),
                                                    inbox: widget.inbox,
                                                    transfers: widget.transfers,
                                                    transferTile:
                                                        widget.transferTile,
                                                    onOpen: open,
                                                  )
                                                : page(),
                                        ],
                                      ),
                              ),
                            ],
                          ),
                        ),
                        if (inspect) ...[
                          splitter(false),
                          SizedBox(
                            width: right,
                            child: previewFile == null
                                ? inspector()
                                : fileInspector(previewFile!),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TopicRow extends StatefulWidget {
  const _TopicRow({
    super.key,
    required this.host,
    required this.topic,
    required this.desktop,
  });
  final _WorkspaceState host;
  final Topic topic;
  final bool desktop;
  @override
  State<_TopicRow> createState() => _TopicRowState();
}

class _TopicRowState extends State<_TopicRow> {
  final menu = MenuController();
  bool hovered = false, keyboardFocus = false, showing = false;

  void showActions() {
    if (!widget.desktop) {
      widget.host.topicOptions(widget.topic);
    } else if (menu.isOpen) {
      menu.close();
    } else {
      menu.open();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.topic, host = widget.host, wide = widget.desktop;
    final button = IconButton(
      tooltip: '话题选项',
      onPressed: showActions,
      icon: const Icon(Icons.more_horiz, size: 18),
      visualDensity: wide ? VisualDensity.compact : null,
    );
    return MouseRegion(
      onEnter: wide ? (_) => setState(() => hovered = true) : null,
      onExit: wide ? (_) => setState(() => hovered = false) : null,
      child: FocusableActionDetector(
        enabled: wide && !t.busy,
        onShowFocusHighlight: (v) => setState(() => keyboardFocus = v),
        child: GestureDetector(
          onSecondaryTap: t.busy ? null : showActions,
          child: ListTile(
            onLongPress: t.busy ? null : showActions,
            dense: true,
            minLeadingWidth: 16,
            contentPadding: const EdgeInsets.symmetric(horizontal: 10),
            minTileHeight: wide ? 38 : null,
            titleTextStyle: wide
                ? TextStyle(
                    fontSize: 13.5,
                    color: t == host.current
                        ? host.colors.primary
                        : host.colors.onSurface,
                    fontWeight: t == host.current
                        ? FontWeight.w600
                        : FontWeight.w400,
                  )
                : null,
            horizontalTitleGap: wide ? 10 : null,
            leading: Icon(
              t.busy
                  ? Icons.hourglass_top
                  : t.pinned
                  ? Icons.push_pin
                  : Icons.chat_bubble_outline,
              size: 16,
            ),
            title: Text(
              DeviceNames.present(t.title, mentions: true),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            selected: t == host.current,
            selectedTileColor: host.colors.primaryContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(wide ? 8 : 12),
            ),
            subtitle: t.alternatives.isEmpty
                ? t.creator.isNotEmpty && t.creator != host.book.execution.self
                      ? Text(
                          host.book.execution.name(t.creator, t.creatorName),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        )
                      : null
                : Text('含 ${t.alternatives.length} 条其他版本'),
            onTap: () => host.open(t),
            trailing: t.busy
                ? null
                : !wide
                ? button
                : MenuAnchor(
                    controller: menu,
                    consumeOutsideTap: true,
                    style: const MenuStyle(
                      alignment: AlignmentDirectional.bottomStart,
                      shape: WidgetStatePropertyAll(
                        RoundedRectangleBorder(
                          borderRadius: BorderRadius.all(Radius.circular(12)),
                        ),
                      ),
                    ),
                    onOpen: () => setState(() => showing = true),
                    onClose: () => setState(() => showing = false),
                    menuChildren: [
                      for (final (id, label, description, icon)
                          in host.topicActions(t))
                        MenuItemButton(
                          onPressed: () => host.topicOptions(t, id),
                          leadingIcon: Icon(icon, size: 17),
                          style: MenuItemButton.styleFrom(
                            minimumSize: const Size(160, 38),
                            foregroundColor: id == 'delete'
                                ? host.colors.error
                                : null,
                          ),
                          child: Semantics(
                            hint: description,
                            child: Text(
                              label,
                              style: const TextStyle(fontSize: 14),
                            ),
                          ),
                        ),
                    ],
                    child: SizedBox.square(
                      dimension: 32,
                      child: hovered || keyboardFocus || showing
                          ? button
                          : null,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
