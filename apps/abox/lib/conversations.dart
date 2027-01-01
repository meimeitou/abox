import 'dart:async';

import 'package:crypto/crypto.dart' show sha256;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'package:sqflite/sqflite.dart';

import 'tool_registry.dart';
import 'sensitive.dart';
import 'agent.dart';
import 'lan.dart';

part 'conversation_store.dart';
part 'conversation_sync.dart';
part 'information.dart';
part 'agent_settings.dart';
part 'agent_mesh.dart';
part 'execution_location.dart';
part 'execution_events.dart';
part 'remote_actions.dart';
part 'shared_services.dart';
part 'execution_advice.dart';
part 'file_planner.dart';
part 'library.dart';
part 'workspace_index.dart';

typedef Json = Map<String, dynamic>;

String _id() {
  final rng = Random.secure();
  return base64UrlEncode(List.generate(18, (_) => rng.nextInt(256)));
}

enum ModelApi {
  chat('OpenAI 兼容', 'chat/completions'),
  responses('OpenAI Responses', 'responses'),
  anthropic('Anthropic Messages', 'messages');

  const ModelApi(this.label, this.path);
  final String label, path;
  String root(String base) =>
      this == anthropic && !base.endsWith('/v1') ? '$base/v1' : base;
}

// A connection can be saved before the first successful model listing.
// A provider owns its credential, independent of the number of models.
class ModelService {
  ModelService(this.service, this.url, this.providerApi, {String? id})
    : providerId = id ?? _id();
  final String service, url, providerId;
  final ModelApi providerApi;
  bool get local => Uri.parse(url).scheme == 'http';
}

class Profile implements ModelService {
  static const windows = {
    262144: '256K',
    524288: '512K',
    1048576: '1M',
    2097152: '2M',
  };
  @override
  final ModelApi providerApi;
  final ModelApi? overrideApi;
  ModelApi get api => overrideApi ?? providerApi;
  final int window;

  Profile(
    this.label,
    this.url,
    this.model, {
    String? id,
    this._providerId,
    this.providerLabel = '',
    this.providerApi = ModelApi.chat,
    this.overrideApi,
    this.window = 262144,
  }) : id = id ?? _id();
  final String? _providerId;
  @override
  String get providerId => _providerId ?? id;
  final String providerLabel;
  @override
  String get service => providerLabel.isNotEmpty
      ? providerLabel
      : (local ? '本机 OMP' : Uri.parse(url).host);
  final String id, label, model;
  @override
  final String url;
  @override
  bool get local => Uri.parse(url).scheme == 'http';
  static const ompUrl = 'http://127.0.0.1:18765/v1';
  static const ompModel = 'qwen/qwen3-vl-30b-a3b-instruct';
  static bool validUrl(String text) {
    final url = Uri.tryParse(text);
    return url != null &&
        url.host.isNotEmpty &&
        url.userInfo.isEmpty &&
        !url.hasFragment &&
        !url.hasQuery &&
        text.length <= 1024 &&
        RegExp(r'^[!-~]+$').hasMatch(text) &&
        !text.contains('\\') &&
        (url.scheme == 'https' ||
            (url.scheme == 'http' && ['127.0.0.1', '::1'].contains(url.host)));
  }

  Json toJson() => {
    'id': id,
    'label': label,
    'url': url,
    'model': model,
    'provider': providerId,
    'service': service,
    'provider_api': providerApi.name,
    if (overrideApi != null) 'override_api': overrideApi!.name,
    'window_size': window,
  };
  factory Profile.read(Json j) {
    if (!validUrl(j['url']) ||
        j['provider_api'] == null ||
        [
          j['provider_api'],
          j['override_api'],
        ].any((v) => v != null && !ModelApi.values.any((a) => a.name == v)) ||
        !windows.containsKey(j['window_size'])) {
      throw const FormatException();
    }
    return Profile(
      j['label'],
      j['url'],
      j['model'],
      id: j['id'],
      providerApi: ModelApi.values.byName(j['provider_api']),
      overrideApi: j['override_api'] == null
          ? null
          : ModelApi.values.byName(j['override_api']),
      window: j['window_size'],
      providerId: j['provider'],
      providerLabel: j['service'],
    );
  }
}

class Turn {
  Turn(this.question, this.target, {int? time, String? id, this.parent})
    : time = time ?? DateTime.now().millisecondsSinceEpoch,
      id = id ?? _id();
  final String id;
  String? parent;
  // Immutable provenance. Never treat replicated metadata as authorization.
  Json? origin;
  String? summary;
  String? get sender => origin?['sender'];
  String? get executor => origin?['executor'];
  int? firstMs, tokens, outputTokens;
  int elapsedMs = 0;
  String toolName = '';
  bool preferred = true;
  final String question, target;
  final int time;
  String answer = '', status = 'starting', tool = '';
  int chunks = 0;
  Json? result;
  String? error;
  bool get active => const {
    'starting',
    'reconnecting',
    'streaming',
    'approval',
    'thinking',
    'transferring',
  }.contains(status);
  String get label => switch (status) {
    'reconnecting' => '等待执行设备重新连接',
    'starting' => '正在连接模型',
    'streaming' => '正在生成',
    'thinking' => '已获批准，正在整理结果',
    'transferring' => '正在接收文件',
    'approval' => '等待对端审批',
    'denied' => '对端拒绝或请求已过期',
    'cancelled' => '已取消',
    'error' => error ?? '请求失败',
    _ => '已完成',
  };
  String? analysisInput;
  String? memoryPrompt;
  void update(Json run) {
    status = run['status'];
    answer = run['text'];
    chunks = run['chunks'];
    tool = run['tool'];
    result = run['result'];
    error = run['error'];
    firstMs = run['first_ms'];
    elapsedMs = run['elapsed_ms'] ?? 0;
    tokens = run['tokens'];
    outputTokens = run['output_tokens'];
    toolName = run['tool_name'] ?? '';
    if (tool.isNotEmpty && toolName.isEmpty) toolName = ToolSpec.remote.id;
    if (analysisInput != null) {
      toolName = ToolSpec.tasks.id;
      tool = 'analysis';
      result = {'analysis': true};
    }
  }

  factory Turn.read(Json j) {
    final t =
        Turn(
            j['question'],
            j['target'],
            time: j['time'],
            id: j['id'],
            parent: j['parent'],
          )
          ..update(j)
          ..preferred = j['preferred'] ?? true
          ..origin = j['origin']
          ..summary = j['summary'];
    if (t.active && t.executor != null && t.sender != t.executor) {
      t.status = 'reconnecting';
    } else if (t.active) {
      t.status = 'cancelled';
      if (t.tool == 'pending') t.tool = 'interrupted';
    }
    return t;
  }
}

class Topic {
  Topic({this.title = '新对话', this.target = '', this.profileId = '', String? id})
    : id = id ?? _id();
  final String id;
  Json? route;
  String creator = '', creatorName = '', execution = '';
  String? agentId, agentName;
  bool automatic = false;
  String? lastChoice;
  Json? sharedModel;
  Json? get modelRoute => sharedModel == null
      ? route
      : {
          'peer': sharedModel!['peer'],
          'service': sharedModel!['id'],
          'system': ExecutionLocation.render(route?['system'] ?? ''),
        };
  bool explicitExecutor = false;
  String? remoteModel;
  String? remoteLabel;
  Json get location => {
    'creator': creator,
    'name': creatorName,
    'execution': execution,
    'explicit': explicitExecutor,
    'agent': agentId,
    'agentName': agentName,
    'model': remoteModel,
    'label': remoteLabel,
  };
  void restoreLocation(Json? j) {
    if (j == null) return;
    creator = j['creator'] ?? '';
    creatorName = j['name'] ?? '';
    execution = j['execution'] ?? '';
    explicitExecutor = j['explicit'] == true;
    agentId = j['agent'];
    agentName = j['agentName'];
    remoteModel = j['model'];
    remoteLabel = j['label'];
  }

  List<Peer> filePeers = const [];
  bool autoTools = true;
  bool localDraft = false;
  bool restoreDraft = false;
  bool pinned = false, customTitle = false;
  final alternatives = <Turn>[];
  // Synced history contains completed answers only. Remember the leading
  // run so the task tab can skip it without scanning every answer on build.
  int _historyLength = 0;
  void _recordHistory() {
    if (messages.length == _historyLength + 1 &&
        messages.last.status == 'complete' &&
        messages.last.result == null) {
      _historyLength++;
    }
  }

  Iterable<Turn> get taskCandidates => _historyLength == messages.length
      ? const <Turn>[]
      : messages.reversed.take(max(0, messages.length - _historyLength));
  Iterable<Turn> get all => messages.followedBy(alternatives);
  List<Turn> versions(Turn turn) =>
      all.where((m) => m.parent == turn.parent).toList()
        ..sort((a, b) => a.time.compareTo(b.time));

  void _detach(int offset) {
    _historyLength = min(_historyLength, offset);
    alternatives.addAll(messages.skip(offset));
    messages.removeRange(offset, messages.length);
  }

  void selectVersion(Turn old, Turn version) {
    if (busy ||
        old == version ||
        !messages.contains(old) ||
        old.parent != version.parent ||
        !alternatives.contains(version)) {
      return;
    }
    old.preferred = false;
    version.preferred = true;
    _detach(messages.indexOf(old));
    final next = {
      for (final m in alternatives)
        if (m.preferred) m.parent: m,
    };
    Turn? cursor = version;
    while (cursor != null && alternatives.remove(cursor)) {
      messages.add(cursor);
      cursor = next[cursor.id];
    }
    if (version.parent == null) refreshTitle();
  }

  void refreshTitle() {
    if (!customTitle && messages.isNotEmpty) {
      title = String.fromCharCodes(
        messages.first.question.split('\n').first.runes.take(50),
      );
    }
  }

  void append(Turn turn, {Turn? replacing}) {
    if (replacing != null) {
      replacing.preferred = false;
      _detach(messages.indexOf(replacing));
    }
    turn.parent = messages.lastOrNull?.id;
    messages.add(turn);
    if (turn.parent == null) refreshTitle();
  }

  String? sharedThread;
  String title, target, profileId, draft = '';
  final messages = <Turn>[];
  bool get busy => messages.lastOrNull?.active ?? false;
  static const remoteHistoryLimit = 20;
  List<List<String>> history({
    Turn? before,
    int limit = remoteHistoryLimit,
    int budget = 65536,
  }) {
    final context = <List<String>>[];
    var available = budget;
    final end = before == null ? messages.length : messages.indexOf(before);
    for (int i = end - 1; i >= 0 && context.length < limit; i--) {
      final turn = messages[i];
      // Approval covers a single retrieval. Keep the tool turn on screen but
      // never replay its result as a fresh reading (even to the same model).
      if (turn.status != 'complete' ||
          turn.tool.isNotEmpty ||
          turn.result != null ||
          turn.summary != null ||
          turn.answer.trim().isEmpty) {
        continue;
      }
      final bytes =
          utf8.encode(turn.question).length + utf8.encode(turn.answer).length;
      available -= bytes + (budget > 65536 ? 16 : 0);
      if (available < 0 || context.length >= limit) break;
      context.add([turn.question, turn.answer]);
    }
    return context.reversed.toList();
  }
}

class Conversations extends ChangeNotifier {
  Conversations({this.file, this.plain, this.factory});
  void refreshAgents() {
    if (!_closed) notifyListeners();
  }

  late final services = SharedServices(this);
  late final execution = ExecutionLocation(this);
  late final agents = AgentSettings(this);
  late final replica = ConversationReplica(this);
  final DatabaseFactory? factory;
  // A conversation override must not update account defaults or create a topic.
  bool switchAssistant(String id) {
    if (current.busy || active == current) return false;
    final agent = agents.body(id);
    if (id.isNotEmpty && (agent == null || find(agent['model']) == null)) {
      return false;
    }
    current.profileId = agent?['model'] ?? defaultId;
    current.route = agent == null
        ? null
        : {...agent, 'id': id, 'profile': agent['model']};
    execution.configure(current);
    if (agent?['tools'] != true) {
      current.target = '';
      current.filePeers = [];
    }
    save();
    return true;
  }

  bool switchModel(String id) {
    if (current.busy ||
        active == current ||
        current.route?['peer'] != null ||
        find(id) == null) {
      return false;
    }
    current.sharedModel = null;
    current.profileId = id;
    if (current.route != null) {
      current.route = {...current.route!, 'profile': id, 'model': id};
    }
    save();
    return true;
  }

  void useAgent(Json route) {
    create(profile: route['profile'] ?? '');
    current.route = route;
    execution.configure(current);
    save();
  }

  Json modelArgs(Profile p, String secret) => {
    'name': p.model,
    'url': p.url,
    'key': secret,
    'protocol': p.api.name,
    'window': p.window,
  };
  FilePlanRun? fileRun;
  bool _remoteCancelled = false;
  String? _ticket;
  Peer? _remotePeer;
  Future<void> _invoke(
    Topic topic,
    Turn turn,
    Json route,
    List<List<String>> history,
  ) async {
    final mesh = agents.mesh;
    final peer = mesh.online[route['peer']];
    if (peer == null ||
        route['service'] != null &&
            !services
                .available('model', peer: peer.id)
                .any((v) => v['id'] == route['service'])) {
      _fail(turn, '模型服务不可用，请重新选择');
      _finish();
      return;
    }
    _remotePeer = peer;
    _remoteCancelled = false;
    try {
      final r = await mesh.call(peer, {
        'op': 'start',
        'prompt': turn.analysisInput ?? turn.memoryPrompt ?? turn.question,
        'history': history,
        if (route['service'] != null)
          'service': route['service']
        else ...{
          'id': route['id'],
          'rev': route['rev'],
        },
        'system': route['system'] ?? '',
      });
      _ticket = r['ticket'] as String;
      while (!_remoteCancelled && !_closed && active == topic) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        if (_remoteCancelled || _closed) break;
        final state = await mesh.call(peer, {
          'op': 'status',
          'ticket': _ticket,
        });
        if (_closed || _remoteCancelled) break;
        turn.update(state['run']);
        if (state['busy'] != true) {
          _ticket = null;
          return;
        }
        notifyListeners();
      }
    } catch (e) {
      if (!_closed) {
        turn.status = 'error';
        turn.error = e is String ? e : '远端执行失败';
      }
    } finally {
      if (_ticket != null) {
        unawaited(
          mesh
              .call(peer, {'op': 'cancel', 'ticket': _ticket})
              .catchError((_) => <String, dynamic>{}),
        );
      }
      if (_remoteCancelled) turn.status = 'cancelled';
      _remotePeer = null;
      _ticket = null;
      if (active == topic) _finish();
    }
  }

  final File? file;
  _ConversationStore? _store;
  late final Information info = Information(save, policies: () => tools);
  late final ToolRegistry tools = ToolRegistry(
    () {
      info.library.enforce();
      save();
    },
    connectionsChanged: () {
      scheduleMicrotask(() {
        if (!_closed) notifyListeners();
      });
    },
  );
  void audit(ToolSpec spec, String peer, String outcome) => tools.log(
    ApprovalRecord(
      _id(),
      spec.id,
      peer,
      outcome,
      DateTime.now().millisecondsSinceEpoch,
    ),
  );
  // Secrets live only in the providers table and its in-memory snapshot.
  final _keys = <String, String>{};
  ModelService? _provider(String id) =>
      emptyServices[id] ??
      profiles.where((p) => p.providerId == id).firstOrNull;

  Future<String?> token(ModelService p) async => p.local
      ? 'abox-loopback'
      : _provider(p.providerId)?.url == p.url
      ? _keys[p.providerId]
      : null;

  static final _validKey = RegExp(r'^[!-~]{1,4096}$');
  void _saveProvider(ModelService s, String input) {
    final id = s.providerId;
    final old = _provider(id);
    if (!Profile.validUrl(s.url) ||
        (old != null && old.url != s.url) ||
        input.isNotEmpty && (s.local || !_validKey.hasMatch(input))) {
      throw const FormatException('供应商地址或密钥无效');
    }
    final rotated = input.isNotEmpty && input != _keys[id];
    agents.captureProvider(s, rotated: rotated);
    if (rotated) _keys[id] = input;
  }

  AgentPort? plain;
  NativeAgent? _native;
  final profiles = <Profile>[];
  final emptyServices = <String, ModelService>{};
  bool currentService(ModelService s) =>
      s is Profile ? find(s.id) == s : emptyServices[s.providerId] == s;

  Future<void> saveService(
    ModelService s,
    String token, {
    ModelService? previous,
  }) async {
    if (!Profile.validUrl(s.url) ||
        s.service.trim().isEmpty ||
        s.service.length > 50 ||
        previous == null && emptyServices.containsKey(s.providerId) ||
        previous != null &&
            (!currentService(previous) ||
                previous.providerId != s.providerId) ||
        profiles.any((p) => p.providerId == s.providerId) ||
        (!s.local &&
            token.isEmpty &&
            (previous == null || previous.url != s.url))) {
      throw StateError('供应商配置已变化');
    }
    _saveProvider(s, token);
    emptyServices[s.providerId] = s;
    await save();
    if (warning != null) throw StateError('供应商未存储');
  }

  final topics = [Topic()];
  late Topic current = topics.first;
  String defaultId = '';
  String? warning;
  bool loading = false, _closed = false;
  bool get storageUnavailable => warning != null && _store == null;
  Topic? active;
  AgentPort? _port;
  Timer? _timer;
  Future<void> _writes = Future.value();
  bool _queued = false;
  bool powerLimited = false;
  bool transferring = false;
  bool inBackground = false;
  bool get deferMaintenance =>
      memoryLimited ||
      (inBackground && (powerLimited || transferring || active != null));
  final _pressure = Stopwatch();
  void memoryPressure() {
    _pressure
      ..reset()
      ..start();
    replica.releaseCache();
  }

  bool get memoryLimited =>
      _pressure.isRunning && _pressure.elapsed < const Duration(seconds: 45);
  int get backgroundLanes => powerLimited || memoryLimited || active != null
      ? 1
      : transferring || inBackground
      ? 2
      : 3;
  int get replicaPages => active != null || memoryLimited || powerLimited
      ? 1
      : inBackground
      ? 2
      : transferring
      ? 3
      : 5;
  Profile? find(String id) => profiles.where((m) => m.id == id).firstOrNull;
  Profile? get selected =>
      execution.remote(current) && current.remoteLabel != null
      ? Profile(current.remoteLabel!, Profile.ompUrl, 'remote', id: 'remote')
      : current.sharedModel != null && !execution.remote(current)
      ? Profile(
          services.title(current.sharedModel!),
          Profile.ompUrl,
          'shared',
          id: 'service/${current.sharedModel!['id']}',
        )
      : current.route?['peer'] != null
      ? Profile(current.route!['label'], Profile.ompUrl, 'remote', id: 'remote')
      : find(current.profileId);

  Future<void> load() async {
    if (loading || _store != null || _closed) return;
    loading = true;
    _ConversationStore? store;
    try {
      final database =
          file ?? File('${await Lan.dataDirectory()}/conversations.sqlite3');
      store = await _ConversationStore.open(
        database,
        factory ?? databaseFactory,
      );
      await store.restore(this);
      if (_closed) {
        await store.close();
        return;
      }
      final preferred = agents.body(agents.defaultAgent);
      if (preferred != null &&
          current.messages.isEmpty &&
          current.draft.isEmpty &&
          current.target.isEmpty &&
          current.route == null &&
          find(preferred['model']) != null) {
        current.route = {
          ...preferred,
          'id': agents.defaultAgent,
          'profile': preferred['model'],
        };
        current.profileId = preferred['model'];
        execution.configure(current);
      }
      _store = store;
    } catch (_) {
      await store?.close();
      warning = '本地记录打开失败，原文件已保留。当前仅使用内存。';
    } finally {
      loading = false;
      if (!_closed && warning == null) execution.resume();
      if (!_closed) notifyListeners();
    }
  }

  Future<void> save() => _saveLocal(null);

  Future<void> _saveLocal(Topic? plainAppend) {
    replica.dirty = true;
    replica._owners = null;
    return _queueSave(plainAppend == null ? null : {plainAppend.id});
  }

  Set<String>? _appendTopics;
  Future<void> _queueSave(Set<String>? appended) {
    if (!_closed) notifyListeners();
    final db = _store;
    if (db == null || loading || _closed) return Future.value();
    // At most one snapshot in flight and one pending flush. Clear the flag
    // before taking the snapshot so later changes get their own write barrier.
    if (_queued) {
      if (appended == null) {
        _appendTopics = null;
      } else {
        _appendTopics?.addAll(appended);
      }
      return _writes;
    }
    _appendTopics = appended;
    _queued = true;
    _writes = _writes
        .then((_) async {
          await Future<void>.delayed(Duration.zero);
          _queued = false;
          final subset = _appendTopics;
          _appendTopics = null;
          await db.commit(this, appended: warning == null ? subset : null);
        })
        .catchError((Object _) {
          warning = '本地保存失败，请检查可用空间';
          if (!_closed) notifyListeners();
        });
    return _writes;
  }

  void version(Turn old, Turn next) {
    current.selectVersion(old, next);
    save();
  }

  void setDefault(Profile model) {
    defaultId = model.id;
    agents.defaultModel(model);
    if (current.messages.isEmpty) current.profileId = model.id;
    save();
  }

  void create({String target = '', String? profile}) {
    current = Topic(target: target, profileId: profile ?? defaultId);
    topics.insert(0, current);
    topics.removeWhere(
      (t) => t != current && t.messages.isEmpty && t.draft.isEmpty,
    );
    notifyListeners();
  }

  void open(Topic t) {
    current = t;
    execution.bind(t);
    save();
  }

  void remove(Topic t) {
    if (active == t) return;
    replica.deleted(t);
    topics.remove(t);
    if (topics.isEmpty) topics.add(Topic(profileId: defaultId));
    if (t == current) current = topics.first;
    save();
  }

  void select(Profile p) {
    if (current.route != null) create(profile: p.id);
    if (find(defaultId) == null) defaultId = p.id;
    if (current != active && current.messages.isEmpty ||
        current.profileId == p.id) {
      current.profileId = p.id;
    } else {
      create(target: current.target, profile: p.id);
    }
    save();
  }

  Future<void> put(
    Profile profile,
    String key, {
    Profile? previous,
    bool activate = true,
  }) async {
    if (profiles.any(
      (p) => p.providerId == profile.providerId && p.url != profile.url,
    )) {
      throw StateError('服务地址已更改');
    }
    if (previous != null &&
        (previous.url != profile.url || previous.model != profile.model) &&
        previous.id == profile.id) {
      throw StateError('模型更换需要新标识');
    }
    final siblings = profiles
        .where((p) => p != previous && p.providerId == profile.providerId)
        .toList();
    if (previous != null && !currentService(previous)) {
      throw StateError('模型已变化');
    }
    _saveProvider(profile, key);
    emptyServices.remove(profile.providerId);
    if (previous != null) {
      if (previous.providerId != profile.providerId) _release(previous);
      profiles.remove(previous);
    }
    for (final item in siblings) {
      profiles[profiles.indexOf(item)] = Profile(
        item.label,
        item.url,
        item.model,
        id: item.id,
        providerId: profile.providerId,
        providerLabel: profile.service,
        providerApi: profile.providerApi,
        overrideApi: item.overrideApi,
        window: item.window,
      );
    }
    profiles.add(profile);
    if (previous != null && previous.id != profile.id) {
      agents.edit('m:${previous.id}', null);
    }
    agents.capture();
    if (find(defaultId) == null) agents.defaultModel(profile);
    if (activate) {
      select(profile);
    } else {
      await save();
    }
    await _writes;
  }

  Future<void> addModels(List<Profile> batch, String key) async {
    final first = batch.first;
    final pending = emptyServices[first.providerId];
    if (pending != null &&
        (pending.url != first.url ||
            pending.providerApi != first.providerApi)) {
      throw StateError('供应商已变化');
    }
    final existing = profiles.where((p) => p.providerId == first.providerId);
    final ids = existing.map((p) => p.model).toSet();
    if (existing.any(
          (p) => p.url != first.url || p.providerApi != first.providerApi,
        ) ||
        batch.any(
          (p) =>
              p.providerId != first.providerId ||
              p.url != first.url ||
              p.providerApi != first.providerApi ||
              !ids.add(p.model),
        )) {
      throw StateError('供应商配置已变化或模型重复');
    }
    _saveProvider(first, key);
    emptyServices.remove(first.providerId);
    profiles.addAll(batch);
    agents.capture();
    if (find(defaultId) == null) {
      agents.defaultModel(first);
      select(first);
    } else {
      await save();
    }
    await _writes;
    if (warning != null) throw StateError('配置未写入磁盘');
  }

  void _release(Profile p) {
    if (!profiles.any((m) => m != p && m.providerId == p.providerId)) {
      _removeProvider(p.providerId);
    }
  }

  void _removeProvider(String id) {
    emptyServices.remove(id);
    _keys.remove(id);
    if (agents.body('p:$id') != null) agents.edit('p:$id', null);
  }

  // Removing a whole service releases the single shared credential once.
  // Historical conversations and agent definitions retain their model IDs.
  Future<void> deleteProvider(ModelService source) async {
    final selected = profiles
        .where((p) => p.providerId == source.providerId)
        .toList();
    if (!currentService(source)) throw StateError('供应商已变化');
    _removeProvider(source.providerId);
    final ids = selected.map((p) => p.id).toSet();
    profiles.removeWhere(selected.contains);
    for (final id in ids) {
      agents.edit('m:$id', null);
    }
    if (ids.contains(defaultId)) {
      defaultId = profiles.firstOrNull?.id ?? '';
      if (profiles.isEmpty) {
        agents.edit('d:default', null);
      } else {
        agents.defaultModel(profiles.first);
      }
    }
    if (current.messages.isEmpty && ids.contains(current.profileId)) {
      current.profileId = defaultId;
    }
    await save();
  }

  Future<void> deleteProfile(Profile p, {bool keepProvider = false}) async {
    if (!profiles.contains(p)) throw StateError('模型已变化');
    if (keepProvider &&
        !profiles.any((q) => q != p && q.providerId == p.providerId)) {
      emptyServices[p.providerId] = ModelService(
        p.service,
        p.url,
        p.providerApi,
        id: p.providerId,
      );
    } else {
      _release(p);
    }
    profiles.remove(p);
    agents.edit('m:${p.id}', null);
    if (defaultId == p.id) {
      defaultId = profiles.firstOrNull?.id ?? '';
      if (profiles.isNotEmpty) {
        agents.defaultModel(profiles.first);
      } else {
        agents.edit('d:default', null);
      }
    }
    if (current.messages.isEmpty && current.profileId == p.id) {
      current.profileId = defaultId;
    }
    await save();
  }

  Json chatRequest(
    Profile profile,
    String secret,
    String question,
    List history,
    Json? agent, {
    String target = '',
    List<String>? devices,
  }) => {
    'action': 'start',
    'peer': target,
    'tool': target.isNotEmpty,
    'prompt': question,
    'context': {
      'model': modelArgs(profile, secret),
      if (agent != null)
        'system': ExecutionLocation.render(agent['system'] ?? ''),
      'history': history,
      ...tools.route(target, devices),
    },
  };

  Future<void> send(
    String text,
    AgentPort? remote, {
    Turn? replacing,
    List<String>? devices,
    String? analysisInput,
    bool plainOnly = false,
    ExecutionPick? runAt,
  }) async {
    final t = current;
    final profile = runAt == null
        ? selected
        : Profile(runAt.offer['model'], Profile.ompUrl, 'remote');
    if (active != null || loading || profile == null || text.trim().isEmpty) {
      return;
    }
    if (replacing != null && !t.messages.contains(replacing)) return;
    if (devices != null && tools.access(ToolSpec.devices) == Access.deny) {
      return;
    }
    final remoteExecution = runAt != null || execution.remote(t);
    final route = t.modelRoute;
    if (route != null &&
        (devices != null || t.target.isNotEmpty && !plainOnly) &&
        (route['peer'] != null || route['tools'] != true)) {
      return;
    }
    if (analysisInput != null &&
        (devices != null ||
            t.target.isNotEmpty && !plainOnly ||
            replacing != null)) {
      return;
    }
    final history = devices == null && analysisInput == null
        ? t.history(
            before: replacing,
            limit: remoteExecution || route?['peer'] != null
                ? Topic.remoteHistoryLimit
                : 4096,
            budget: remoteExecution || route?['peer'] != null
                ? 65536
                : profile.window - 32768,
          )
        : <List<String>>[];
    final turn = Turn(
      text.trim(),
      devices == null && !plainOnly ? t.target : '',
    );
    if (!remoteExecution &&
        t.sharedModel == null &&
        analysisInput == null &&
        devices == null &&
        t.target.isEmpty) {
      turn.memoryPrompt = replica.withMemory(turn.question, before: replacing);
    }
    if (analysisInput != null) {
      turn.analysisInput = analysisInput;
      turn.toolName = ToolSpec.tasks.id;
      turn.tool = 'analysis';
      turn.result = {'analysis': true};
    }
    if (replacing == null && devices == null && analysisInput == null) {
      t.draft = '';
    }
    execution.stamp(t, turn);
    if (runAt != null) {
      final String resource = runAt.offer['id'];
      turn.origin!.addAll({
        'executor': runAt.peer!.id,
        'executorName': runAt.peer!.name,
        'modelName': runAt.offer['model'],
        'model': resource,
        if (resource.startsWith('a:')) ...{
          'agent': resource,
          'agentName': runAt.offer['label'],
        },
      });
      turn.origin!.remove('modelPeer');
    }
    t.append(turn, replacing: replacing);
    topics
      ..remove(t)
      ..insert(0, t);
    active = t;
    _saveLocal(replacing == null && turn.tool.isEmpty ? t : null);
    if (remoteExecution) {
      try {
        await execution.submit(
          t,
          turn,
          history,
          expectedStamp: runAt?.offer['stamp'],
        );
      } finally {
        if (active == t) _finish();
      }
      return;
    }
    if (route?['peer'] != null) {
      await _invoke(t, turn, route!, history);
      return;
    }
    try {
      final secret = profile.local ? 'abox-loopback' : await token(profile);
      if (_closed || active != t || t.messages.last != turn) return;
      if (secret == null || secret.isEmpty) {
        _fail(turn, '请在模型配置里填写 API 密钥');
        return;
      }
      if (turn.target != '' && remote == null) {
        _fail(turn, '目标设备离线，请重新连接或切换为仅对话');
        return;
      }
      final port = turn.target.isEmpty
          ? (plain ?? (_native ??= NativeAgent.open()))
          : remote!;
      if (!port.agent(
        chatRequest(
          profile,
          secret,
          turn.analysisInput ?? turn.memoryPrompt ?? turn.question,
          history,
          route,
          target: turn.target,
          devices: devices,
        ),
      )) {
        _fail(turn, '请求未启动，请检查模型配置和设备连接');
        return;
      }
      _port = port;
      _timer = Timer.periodic(const Duration(milliseconds: 80), (_) {
        try {
          final state = port.agentState();
          if (state == null) {
            _fail(turn, '设备连接已关闭');
            return;
          }
          final run = state['run'] as Json;
          if (run['peer'] != turn.target) {
            _fail(turn, '设备会话已更改');
            return;
          }
          if (turn.status != 'transferring' &&
              turn.status == run['status'] &&
              turn.chunks == run['chunks'] &&
              state['busy'] == true) {
            return;
          }
          turn.update(run);
          if (state['busy'] == false) {
            _finish();
          } else {
            notifyListeners();
          }
        } catch (_) {
          _fail(turn, '读取模型状态失败');
        }
      });
    } catch (_) {
      _fail(turn, '无法读取密钥或启动 Rig，请检查模型配置和内核版本');
    }
  }

  void _fail(Turn turn, String error) {
    turn.status = 'error';
    turn.error = error;
    if (turn.tool == 'pending') turn.tool = 'interrupted';
    _finish();
  }

  void _finish() {
    _timer?.cancel();
    _port = null;
    final topic = active;
    active = null;
    if (!_closed) {
      _saveLocal(
        topic?.messages.lastOrNull?.tool.isEmpty == true ? topic : null,
      );
    }
  }

  void Function()? cancelTask;
  Turn beginTask(String text, void Function() cancel, {Turn? replacing}) {
    final t = Turn(text, '')
      ..toolName = ToolSpec.tasks.id
      ..tool = 'pending'
      ..status = 'thinking';
    execution.stamp(current, t);
    current.append(t, replacing: replacing);
    if (replacing == null) current.draft = '';
    topics
      ..remove(current)
      ..insert(0, current);
    cancelTask = cancel;
    active = current;
    save();
    return t;
  }

  void finishTask() {
    cancelTask = null;
    final m = active?.messages.lastOrNull;
    if (m != null &&
        m.status == 'complete' &&
        m.tool.isNotEmpty &&
        m.result?['notice'] != true &&
        m.result?['clipboard'] != true) {
      m.summary = m.result?['listedPeers'] != null
          ? '设备查询已完成'
          : m.result?['job'] != null
          ? '文件操作已完成'
          : '设备操作已完成';
    }
    _finish();
  }

  void cancel() {
    if (cancelTask != null) {
      cancelTask!();
      return;
    }
    if (active == null) return;
    if (fileRun != null) {
      fileRun!.cancel();
      return;
    }
    if (execution.cancel()) return;
    if (_remotePeer != null) {
      _remoteCancelled = true;
      return;
    }
    if (_port == null) {
      active!.messages.last.status = 'cancelled';
      _finish();
    } else {
      _port!.agent({'action': 'cancel'});
    }
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    cancel();
    execution.close();
    agents.mesh.stop();
    _native?.close();
    unawaited(
      _writes.whenComplete(() async {
        _keys.clear();
        await _store?.close();
      }),
    );
    super.dispose();
  }
}
