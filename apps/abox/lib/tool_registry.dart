/// The model cannot choose a peer or provide paths for these operations.
enum ToolSpec {
  devices(
    'list_devices',
    '在线设备',
    '向本轮模型提供已配对在线设备的数量和短标识。',
    '请调用 list_devices 列出当前在线设备的短标识和数量。',
  ),
  remote(
    'remote_device_info',
    '查询设备',
    '查询本机系统类型和当前 Unix 时间。允许后这两项会发给对方及其模型。',
    '请查询所选设备的系统类型和当前 Unix 时间，原样告诉我。',
  ),
  clipboard(
    'clipboard_sync',
    '剪贴板同步',
    '本次连接双向同步新复制的普通文本与链接，写入系统剪贴板和本机历史。两端均需授权，可能包含未识别的隐私内容。',
    '',
  ),
  space(
    'space_search',
    '搜索信息空间',
    '允许对方按关键词或类型查找并读取匹配的文本、链接、已收藏剪贴板、分类与收件名称。不会读取实时剪贴板或发送文件内容。',
    '',
  ),
  retrieve('space_download', '获取空间文件', '允许对方获取信息空间中的已收文件和完整文件夹。可能消耗流量。', ''),
  notes('shared_note', '接收文本和链接', '对方可向本机时间线发送文本和链接，不会覆盖剪贴板。', ''),
  receive(
    'receive_files',
    '自动接收文件',
    '仅控制对方主动发来的文件和文件夹。自动保存到收件箱，同名保留两份。拒绝将拦截新邀请。',
    '',
  ),
  folders(
    'remote_directory',
    '授权目录',
    '只读访问所有已授权的系统目录，包括浏览、搜索、预览和下载。内容不提供给模型。',
    '',
  ),
  tasks(
    'file_tasks',
    '文件任务',
    '仅限单独授权的任务目录，允许搜索、读取、下载、复制、移动和改名。移入回收站仍需单独确认。',
    '',
  ),
  workspace(
    'workspace_files',
    '多设备文件',
    '在已授权目录内搜索、核对内容摘要和批量发送副本。整理只分类接收端副本。文件与列表不发给模型。',
    '查找授权目录里的 PDF 文件',
  ),
  files(
    'remote_files',
    '跨设备文件',
    '允许列出共享目录、按名称搜索和发送共享副本。文件内容不上传模型。',
    '请查询所选设备的授权目录。',
  );

  const ToolSpec(this.id, this.title, this.disclosure, this.prompt);
  final String id, title, disclosure, prompt;
  bool get isRemote => this != devices;
  static ToolSpec? byId(String? id) =>
      values.where((v) => v.id == id).firstOrNull;
}

String taskScopeLabel(String key) {
  final parts = key.split('/');
  final op = const {
    'search': '搜索',
    'collect': '下载',
    'read': '预览',
    'content': '正文检索',
    'summary': '摘要',
    'watch': '查看任务进度',
    'forward': '转发至',
    'receive': '接收自',
  }[parts[2]];
  return '${shortId(parts[4])} · $op ${parts[3] == '-' ? '' : shortId(parts[3])} · ${parts[2] == 'watch'
      ? shortId(parts[1])
      : parts[1] == 'inbox'
      ? '收件箱'
      : '授权目录'}';
}

String shortId(String id) =>
    id.length >= 10 ? id.substring(0, 10).toUpperCase() : id;

enum Access {
  ask('每次询问'),
  deny('始终拒绝'),
  session('本次连接允许'),
  local('仅局域网模式自动接收'),
  always('所有网络自动接收');

  bool get persistent => this == local || this == always;

  const Access(this.label);
  final String label;
}

class ApprovalRecord {
  ApprovalRecord(this.id, this.tool, this.peer, this.outcome, this.time);
  final String id, tool, peer, outcome;
  final int time;
}

/// Capability names are protocol constants. No paths, credentials, connection
/// ids or free-form executable strings are accepted in model proposals.
enum AgentTool {
  info('设备信息', ToolSpec.devices, '查看设备状态、电量、系统和可用空间'),
  roots('授权目录', ToolSpec.folders, '列出已共享的文件夹名称'),
  search('检索清单', ToolSpec.tasks, '按文件名查找，文件操作必须先搜索'),
  unique('去重', ToolSpec.tasks, '按内容保留一份，不删除原件'),
  largest('从大到小', ToolSpec.tasks, '按大小降序'),
  smallest('从小到大', ToolSpec.tasks, '按大小升序'),
  newest('从新到旧', ToolSpec.tasks, '按修改时间降序'),
  oldest('从旧到新', ToolSpec.tasks, '按修改时间升序'),
  duplicates('按内容查重', ToolSpec.tasks, '检查内容相同的文件'),
  collect('下载并校验', ToolSpec.tasks, '下载到本机，须明确要求收件'),
  forward('设备直传', ToolSpec.tasks, '发送至用户指定的另一台设备'),
  organize('分类收件', ToolSpec.tasks, '下载后在本机分类'),
  clipboard('剪贴板', ToolSpec.clipboard),
  workflow('自动化', ToolSpec.tasks),
  read('文本预览', ToolSpec.tasks),
  summary('提取文本摘要', ToolSpec.tasks),
  content('检索正文', ToolSpec.tasks),
  sort('在来源按类型移动', ToolSpec.tasks),
  copy('复制', ToolSpec.tasks),
  move('移动', ToolSpec.tasks),
  rename('加前缀', ToolSpec.tasks),
  mkdir('创建目录', ToolSpec.tasks),
  trash('移入回收站', ToolSpec.tasks);

  const AgentTool(this.title, this.permission, [this.description]);
  final String title;
  final ToolSpec permission;
  final String? description;
  bool get ordering => const {largest, smallest, newest, oldest}.contains(this);
  bool get mutates =>
      const {copy, move, rename, mkdir, trash, sort}.contains(this);
  static AgentTool from(String id) =>
      values.where((v) => v.name == id).singleOrNull ?? (throw '未知工具，未执行');
}

class ToolRegistry {
  ToolRegistry(this.changed, {this.connectionsChanged});
  final void Function()? connectionsChanged;
  final void Function() changed;
  final Set<String> blocked = {};

  // Shared by model plans, direct commands and the receiving task endpoint.
  bool permitsAgent(ToolSpec spec, [String peer = '']) =>
      access(spec, peer) != Access.deny &&
      (spec != ToolSpec.tasks || fileToolsEnabled(peer));

  bool needsReview(
    List<String> steps, {
    required bool exact,
    required bool trustedSingle,
    required bool inferred,
  }) {
    if (steps
        .map(AgentTool.from)
        .any((op) => op.mutates || op == AgentTool.organize)) {
      return true;
    }
    return steps.contains('collect') && (inferred || !exact && !trustedSingle);
  }

  bool ordinaryTask(
    String peer,
    String session, {
    required bool shared,
    required bool scoped,
    required bool excerpts,
    String? target,
    String? targetSession,
  }) =>
      scoped &&
      !excerpts &&
      permitsAgent(ToolSpec.tasks, peer) &&
      (shared || allGranted(peer, session)) &&
      folderAllowed(peer, session) &&
      (target == null ||
          targetSession != null &&
              permitsAgent(ToolSpec.tasks, target) &&
              folderAllowed(target, targetSession) &&
              (shared || allGranted(target, targetSession)) &&
              allGranted(peer, session));

  // Authorizations are bound to a directory grant, operation set, counterparty
  // and requesting device. A new grant or new peer never inherits them.
  final taskPolicies = <String>{}, taskSessions = <String>{};
  static bool validScope(String scope) => RegExp(
    r'^scope/([0-9a-f]{32}|inbox)/(search|content|summary|watch|read|collect|forward|receive)/(-|[0-9a-f]{64})/[0-9a-f]{64}$',
  ).hasMatch(scope);
  bool permits(String key) =>
      validScope(key) &&
      (taskPolicies.contains(key) || taskSessions.contains(key));
  void remember(String key, bool persistent) {
    if (!validScope(key)) throw '授权范围无效';
    (persistent ? taskPolicies : taskSessions).add(key);
    changed();
  }

  Set<String> scopes(String id) => {
    ...taskPolicies,
    ...taskSessions,
  }.where((k) => k.split('/').contains(id)).toSet();
  void forgetScope(String key) {
    taskPolicies.remove(key);
    taskSessions.remove(key);
    for (final p in key.split('/').where(deviceKey)) {
      _invalidate(p);
    }
    changed();
  }

  void clearScopes(String peer, {bool saved = true}) {
    bool matches(String k) => peer.isEmpty || k.split('/').contains(peer);
    if (saved) taskPolicies.removeWhere(matches);
    taskSessions.removeWhere(matches);
  }

  final _fileChanges = <String, int>{};
  (int, int) fileRevision(String peer) =>
      (_fileChanges[''] ?? 0, _fileChanges[peer] ?? 0);
  void _invalidate(String peer) =>
      _fileChanges[peer] = (_fileChanges[peer] ?? 0) + 1;
  bool fileToolsEnabled(String peer) => [
    ToolSpec.workspace,
    ToolSpec.files,
    ToolSpec.folders,
  ].every((s) => !_blocked(s, peer));
  final receipts = <String, Access>{};
  static bool deviceKey(String id) => RegExp(r'^[0-9a-f]{64}$').hasMatch(id);
  void revokeDevice(String peer) {
    clearScopes(peer);
    _invalidate(peer);
    _epochs.remove(peer);
    askPeers.remove(peer);
    _once.remove(peer);
    _session.removeWhere((k) => k.endsWith('/$peer'));
    receipts.remove(peer);
    if (peer.isNotEmpty) blocked.removeWhere((k) => k.endsWith('/$peer'));
    changed();
  }

  // Session grants never go to disk. They end on disconnect or trust loss.
  final Set<String> _session = {};
  // Only the preference to ask is durable. The caller supplies authenticated
  // peers, never discovery results. A receipt may grant a one-session exception.
  final askPeers = <String>{};
  final _once = <String>{};
  bool _allowAll(String peer) =>
      (_epochs[peer]?.isNotEmpty ?? false) &&
      (_once.contains(peer) || (deviceKey(peer) && !askPeers.contains(peer)));

  final List<ApprovalRecord> records = [];
  String _key(ToolSpec spec, String peer) => '${spec.id}/$peer';

  bool _blocked(ToolSpec spec, String peer) =>
      blocked.contains(_key(spec, '')) || blocked.contains(_key(spec, peer));

  Access access(ToolSpec spec, [String peer = '']) {
    final key = _key(spec, peer);
    if (_blocked(spec, peer)) return Access.deny;
    if (spec == ToolSpec.receive && receipts.containsKey(peer)) {
      return receipts[peer]!;
    }
    if (_session.contains(key)) return Access.session;
    // A pull permission does not start continuous clipboard mirroring.
    if (!_allowAll(peer) ||
        !spec.isRemote ||
        spec == ToolSpec.tasks ||
        spec == ToolSpec.clipboard ||
        (spec == ToolSpec.receive &&
            access(ToolSpec.files, peer) == Access.deny) ||
        (spec == ToolSpec.workspace && !fileToolsEnabled(peer))) {
      return Access.ask;
    }
    return Access.session;
  }

  void set(ToolSpec spec, String peer, Access next) {
    if (spec == ToolSpec.receive) {
      _invalidate(peer);
    }
    if ([
              ToolSpec.files,
              ToolSpec.receive,
              ToolSpec.workspace,
              ToolSpec.tasks,
              ToolSpec.folders,
            ].contains(spec) &&
            next == Access.deny ||
        spec == ToolSpec.tasks && next == Access.ask) {
      clearScopes(peer);
    }
    if ([
      ToolSpec.folders,
      ToolSpec.workspace,
      ToolSpec.files,
      ToolSpec.tasks,
    ].contains(spec)) {
      _invalidate(peer);
      if (next == Access.deny) {
        _session.removeWhere(
          (key) => peer.isEmpty
              ? key.startsWith('workspace_files/') ||
                    key.startsWith('file_tasks/')
              : key == _key(ToolSpec.workspace, peer) ||
                    key == _key(ToolSpec.tasks, peer),
        );
      }
    }
    final key = _key(spec, peer);
    if (next.persistent &&
        (spec != ToolSpec.receive ||
            !deviceKey(peer) ||
            access(spec) == Access.deny ||
            access(ToolSpec.files, peer) == Access.deny)) {
      throw ArgumentError('仅能为已启用文件权限的指定设备设置自动接收');
    }
    if (spec == ToolSpec.receive ||
        (spec == ToolSpec.files && next == Access.deny)) {
      if (peer.isEmpty) {
        receipts.clear();
      } else {
        receipts.remove(peer);
      }
    }
    if (next.persistent) receipts[peer] = next;
    if (next == Access.session && (!spec.isRemote || peer.isEmpty)) {
      throw ArgumentError('需要已连接的设备');
    }
    if (spec.isRemote && spec != ToolSpec.tasks && spec != ToolSpec.clipboard) {
      if (peer.isEmpty) {
        _once.clear();
      } else {
        _once.remove(peer);
        if (next == Access.ask && deviceKey(peer)) askPeers.add(peer);
      }
    }
    if (peer.isEmpty) {
      _session.removeWhere((id) => id.startsWith('${spec.id}/'));
    }
    _session.remove(key);
    if (spec == ToolSpec.files && next == Access.deny) {
      _session.removeWhere(
        (k) => peer.isEmpty
            ? k.startsWith('${ToolSpec.receive.id}/')
            : k == _key(ToolSpec.receive, peer),
      );
    }
    blocked.remove(key);
    if (next == Access.deny) blocked.add(key);
    if (next == Access.session) _session.add(key);
    changed();
  }

  final Map<String, String> _epochs = {};

  void sync(Map<String, String> live) {
    if (live.length == _epochs.length &&
        live.keys.every((id) => live[id] == _epochs[id])) {
      return;
    }
    for (final id in _epochs.keys) {
      if (live[id] != _epochs[id]) {
        clearScopes(id, saved: false);
        _invalidate(id);
      }
    }
    retainConnections(live.keys.where((id) => live[id] == _epochs[id]));
    _epochs
      ..clear()
      ..addAll(live);
    connectionsChanged?.call();
  }

  bool grantSession(ToolSpec spec, String peer, String epoch) {
    if (spec == ToolSpec.workspace && !fileToolsEnabled(peer) ||
        !spec.isRemote ||
        epoch.isEmpty ||
        _epochs[peer] != epoch ||
        access(spec, peer) != Access.ask) {
      return false;
    }
    set(spec, peer, Access.session);
    return true;
  }

  bool authorized(ToolSpec spec, String peer, String session) =>
      session.isNotEmpty &&
      _epochs[peer] == session &&
      access(spec, peer) == Access.session;
  bool folderAllowed(String peer, String session) =>
      session.isNotEmpty &&
      _epochs[peer] == session &&
      access(ToolSpec.folders, peer) == Access.session;
  bool canSync(String peer, String session) =>
      session.isNotEmpty &&
      _epochs[peer] == session &&
      access(ToolSpec.clipboard, peer) == Access.session;
  Access reception(String peer, String session, {required bool internet}) {
    if (session.isEmpty || _epochs[peer] != session) return Access.ask;
    final value = access(ToolSpec.receive, peer);
    if (value == Access.deny) return Access.deny;
    if (access(ToolSpec.files, peer) == Access.deny ||
        (value == Access.local && internet)) {
      return Access.ask;
    }
    return value;
  }

  bool automatic(String peer, String session, {bool internet = false}) {
    final value = reception(peer, session, internet: internet);
    return value == Access.session || value.persistent;
  }

  bool allGranted(String peer, String epoch) =>
      epoch.isNotEmpty && _epochs[peer] == epoch && _allowAll(peer);

  void grantAll(String peer, String epoch, bool allow, {bool once = false}) {
    if (epoch.isEmpty || _epochs[peer] != epoch) return;
    _invalidate(peer);
    _once.remove(peer);
    if (once || !deviceKey(peer)) {
      if (allow) _once.add(peer);
    } else if (allow) {
      askPeers.remove(peer);
    } else {
      askPeers.add(peer);
    }
    changed();
  }

  void retainConnections(Iterable<String> live) {
    final ids = live.toSet();

    final allowed = {
      for (final id in ids)
        for (final s in ToolSpec.values) _key(s, id),
    };
    _session.retainAll(allowed);
    _once.retainAll(ids);
  }

  void log(ApprovalRecord record) {
    records.insert(0, record);
    if (records.length > 500) records.removeLast();
    changed();
  }

  /// Dispatch one named capability. The caller must freshly authorize a
  /// local snapshot; remote calls are independently gated by the recipient.
  Map<String, dynamic> route(String peer, List<String>? devices) {
    if (devices != null) {
      if (peer.isNotEmpty || access(ToolSpec.devices) == Access.deny) {
        throw StateError('本机工具不可用');
      }
      return {'local_devices': devices};
    }
    return {};
  }
}
