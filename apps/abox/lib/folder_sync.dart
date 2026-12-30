part of 'directories.dart';

final _objectId = RegExp(r'^[a-f0-9]{64}$');
final _taskId = RegExp(r'^[a-f0-9]{32}$');
String _nonce() {
  final rng = Random.secure();
  return List.generate(
    16,
    (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

bool validSyncRow(Entry row) {
  final path = row['path'], hash = row['hash'], size = row['size'];
  if (path is! String ||
      hash is! String ||
      size is! int ||
      size < 0 ||
      size > 16 << 30) {
    return false;
  }
  final names = path.split('/');
  bool counter(dynamic v) => v is int && v >= 0 && v < 1 << 60;
  return names.length <= 32 &&
      names.every(visibleName) &&
      (hash == '' || hash == 'dir' ? size == 0 : _objectId.hasMatch(hash)) &&
      counter(row['a']) &&
      counter(row['b']) &&
      (row['a'] + row['b'] > 0);
}

// a is the creator's sequence, b the joiner's. Compare content and causal
// ancestry independently of wall clocks. Empty hashes represent deletions.
enum SyncDecision { keep, merge, fetch, conflict }

SyncDecision reconcileSync(Entry? here, Entry there, {required bool backup}) {
  if (here == null) {
    return there['hash'] == '' ? SyncDecision.keep : SyncDecision.fetch;
  }
  if (here['hash'] == there['hash']) return SyncDecision.merge;
  final a = here['a'] as int, b = here['b'] as int;
  if (backup) {
    if (there['a'] <= a || there['hash'] == '') return SyncDecision.keep;
    if (b > 0) return SyncDecision.conflict;
  } else {
    if (a >= there['a'] &&
        b >= there['b'] &&
        (a != there['a'] || b != there['b'])) {
      return SyncDecision.keep;
    }
    if (there['a'] < a ||
        there['b'] < b ||
        there['hash'] == '' ||
        (a == there['a'] && b == there['b'])) {
      return SyncDecision.conflict;
    }
  }
  if (here['hash'] == 'dir' || (there['hash'] == 'dir' && here['hash'] != '')) {
    return SyncDecision.conflict;
  }
  return SyncDecision.fetch;
}

class SyncPlan {
  SyncPlan(this.config) {
    if (!_taskId.hasMatch(id)) throw '无效任务';
    for (final row in config.remove('rows') ?? []) {
      if (!validSyncRow(row)) throw '无效索引';
      rows[row['path']] = row;
    }
    history.addAll(List<Entry>.from(config.remove('history') ?? []));
  }
  final Entry config;
  final rows = <String, Entry>{}, conflicts = <String, Entry>{};
  final history = <Entry>[];
  String get id => config['id'];
  String get peer => config['peer'];
  String get name => config['name'];
  bool get host => config['host'];
  bool get backup => config['backup'];
  String? blockedBy(Entry? state) {
    if (config['wifiOnly'] == true && state?['wifi'] != true) return '等待 Wi-Fi';
    if (config['savePower'] == true && state?['low'] != false) {
      return '等待电量恢复或关闭低电量模式';
    }
    return null;
  }

  bool get paused => config['paused'] == true;
  String get component => host ? 'a' : 'b';
  String get mode => !backup
      ? '双向同步'
      : host
      ? '单向备份 · 源端'
      : '单向备份 · 接收端';
  Entry get args => {'root': config['root'], 'plan': id};
  Entry toJson() => {
    ...config,
    'rows': rows.values.toList(),
    'history': history,
  };
  String lastLocal = '', lastRemote = '';
  String revision = _nonce(), status = '准备同步';
  bool again = false;
  int pendingWrites = 0;
  String compacted = '';
  int savedBytes = 0;
  bool ready = false, busy = false;
  void Function()? cancel;
  int generation = 0;
  void setRow(Entry next) {
    final path = next['path'];
    final prev = rows[path];
    if (prev != null) {
      if (prev['hash'] == next['hash']) {
        if (prev['a'] == next['a'] && prev['b'] == next['b']) return;
      } else if (_objectId.hasMatch(prev['hash'])) {
        history.insert(0, {
          ...prev,
          'time': DateTime.now().millisecondsSinceEpoch,
        });
        var count = 0;
        history.removeWhere((v) => v['path'] == path && ++count > 10);
      }
    }
    rows[path] = next;
    revision = _nonce();
  }

  void scan(List<dynamic> files) {
    final seen = <String>{};
    final updates = <Entry>[];
    void record(Entry file) {
      final path = file['path'];
      final prior = rows[path];
      if (prior?['hash'] == file['hash']) return;
      final next = <String, dynamic>{
        'a': prior?['a'] ?? 0,
        'b': prior?['b'] ?? 0,
        ...file,
      };
      next[component]++;
      if (!validSyncRow(next)) throw '文件名、大小或层级超限';
      updates.add(next);
    }

    for (final f in files) {
      if (!seen.add(f['path'])) throw '重复路径';
      record(Entry.from(f));
    }
    for (final path in rows.keys.where((p) => !seen.contains(p))) {
      record({'path': path, 'hash': '', 'size': 0});
    }
    for (final update in updates) {
      conflicts.remove(update['path']);
      setRow(update);
    }
  }

  Entry merged(Entry content, Entry other, {bool resolve = false}) {
    final row = <String, dynamic>{...content};
    for (final c in ['a', 'b']) {
      row[c] = max<int>(content[c], other[c]);
    }
    if (backup && !host) {
      row['b'] = 0;
    } else if (resolve) {
      row[component]++;
    }
    return row;
  }

  // Only one authenticated counterpart reads a plan. Hold its paged
  // view while local changes continue. Rows are replaced, never mutated.
  (String, List<Entry>)? reading;
  Entry publishedPage(Entry q) {
    final offset = q['offset'] as int;
    if (offset == 0) reading = null;
    final snapshot = reading;
    if (offset > 0 && (snapshot == null || snapshot.$1 != q['query'])) {
      return {'error': '索引已更新'};
    }
    final response = page(q, snapshot);
    if (response['more'] == true) {
      reading ??= (revision, rows.values.toList(growable: false));
    } else {
      reading = null;
    }
    return response;
  }

  Entry page(Entry q, [(String, List<Entry>)? snapshot]) {
    final revision = snapshot?.$1 ?? this.revision;
    final values = snapshot?.$2 ?? rows.values;
    final offset = q['offset'] as int;
    if (offset == 0 && q['query'] == revision) {
      return {
        'unchanged': true,
        'rows': <Entry>[],
        'revision': revision,
        'more': false,
        'host': host,
        'backup': backup,
      };
    }
    if (offset > 0 && q['query'] != revision) throw '索引已更新';
    if (offset > values.length) throw '无效分页';
    final list = <Entry>[];
    var bytes = 0;
    for (final v in values.skip(offset)) {
      bytes += utf8.encode(jsonEncode(v)).length + 1;
      if (bytes > 240000 || list.length == 500) break;
      list.add(v);
    }
    return {
      'rows': list,
      'revision': revision,
      'more': offset + list.length < values.length,
      'backup': backup,
      'host': host,
    };
  }
}

class FolderSync extends ChangeNotifier {
  FolderSync(this.service);
  final DirectoryService service;
  final plans = <String, SyncPlan>{};
  Timer? timer;
  String? error;
  bool get closed => service.closed;
  Directory get base => Directory('${service.lan.path}/sync');
  File get db => File('${base.path}/tasks.json');
  Directory objects(SyncPlan p) => Directory('${base.path}/${p.id}/objects');
  List<Peer> get peers => service.online.where((p) => allowed(p.id)).toList();
  bool allowed(String peer) =>
      !closed &&
      error == null &&
      [
        ToolSpec.files,
        ToolSpec.folders,
        ToolSpec.receive,
      ].every((s) => service.book.tools.access(s, peer) != Access.deny);
  static const _native = MethodChannel('abox/sync');
  bool backgroundReady = true, suspended = false;
  bool? login;
  List<String> roots = [];
  final sessions = <String, String>{};
  final wakeups = <SyncPlan, Timer>{};

  Entry? conditions;
  DateTime? _conditionsRead;
  Entry? get workflowConditions {
    final time = _conditionsRead;
    if (checking || time == null) return null;
    final age = DateTime.now().difference(time);
    return age.isNegative || age > const Duration(seconds: 20)
        ? null
        : conditions;
  }

  bool checking = false;
  // Share one condition sample across transfers, sync plans and workflows.
  // Network/lifecycle transitions invalidate it immediately.
  Future<void> refreshConditions({bool force = false}) async {
    if (checking || closed) return;
    final age = _conditionsRead == null
        ? null
        : DateTime.now().difference(_conditionsRead!);
    if (!force &&
        age != null &&
        !age.isNegative &&
        age < const Duration(seconds: 12)) {
      return;
    }
    _conditionsRead = DateTime.now();
    checking = true;
    final previous = conditions;
    try {
      conditions = await _native.invokeMapMethod<String, dynamic>('conditions');
      _conditionsRead = DateTime.now();
    } catch (_) {
      conditions = null;
    } finally {
      checking = false;
    }
    if (closed) return;
    service.book.powerLimited =
        conditions?['low'] == true || conditions?['hot'] == true;
    for (final p in plans.values) {
      if (p.blockedBy(previous) == p.blockedBy(conditions)) continue;
      if (p.blockedBy(conditions) == null) {
        wake(p);
      } else {
        p.cancel?.call();
      }
      notifyListeners();
    }
  }

  void policy(SyncPlan p, String field, bool value) {
    if (closed || plans[p.id] != p) return;
    p.config[field] = value;
    save();
    if (p.blockedBy(conditions) != null) p.cancel?.call();
    unawaited(refreshConditions());
    wake(p);
    notifyListeners();
  }

  Future<void> loginSetting([bool? enable]) async {
    try {
      login = await _native.invokeMethod<bool>('login', enable);
    } catch (_) {
      login = false;
    }
    if (!closed) notifyListeners();
  }

  Future<void> watch({bool force = false}) async {
    final next = <String>[
      if (!closed)
        for (final p in plans.values)
          if (!p.paused && allowed(p.peer)) p.config['root'],
    ];
    if (!force && next.join() == roots.join()) return;
    roots = next;
    try {
      final ok = await _native.invokeMethod<bool>('observe', next);
      if (!closed && roots == next) {
        backgroundReady = ok == true || next.isEmpty;
        notifyListeners();
      }
    } catch (_) {
      if (!closed) backgroundReady = false;
    }
  }

  late final BackgroundGrant _grant = BackgroundGrant(() {
    if (closed) return;
    backgroundReady = !_grant.restricted;
    if (!backgroundReady &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      suspended = true;
      for (final plan in plans.values) {
        plan.cancel?.call();
      }
    }
    notifyListeners();
  });

  void working() {
    if (!Platform.isIOS) return;
    final active = !closed && plans.values.any((p) => p.busy);
    unawaited(
      _grant.publish(
        active,
        active.toString(),
        () => _native.invokeMethod<bool>('working', active),
      ),
    );
  }

  void resume() {
    suspended = false;
    if (Platform.isIOS) {
      _grant.reset();
      working();
    }
    if (!backgroundReady) unawaited(watch(force: true));
    for (final p in plans.values) {
      wake(p);
    }
  }

  void connections(List<Peer> peers) {
    if (closed) return;
    unawaited(refreshConditions());
    if (plans.isEmpty) return;
    unawaited(watch());
    final current = {
      for (final p in peers)
        if (p.connected && p.trusted) p.id: p.session,
    };
    for (final p in plans.values) {
      if (sessions[p.peer] != current[p.peer]) {
        p.lastLocal = '';
        if (current.containsKey(p.peer)) {
          wake(p);
        } else {
          p.cancel?.call();
          notifyListeners();
        }
      }
    }
    sessions
      ..clear()
      ..addAll(current);
  }

  void wake(SyncPlan p) {
    if (closed || suspended || p.paused || !allowed(p.peer)) return;
    if (p.busy) {
      p.again = true;
      return;
    }
    // At most one pending pass, even for a burst of thousands of writes.
    wakeups.putIfAbsent(
      p,
      () => Timer(const Duration(milliseconds: 350), () {
        wakeups.remove(p);
        if (p.busy) {
          p.again = true;
        } else if (plans[p.id] == p) {
          unawaited(run(p));
        }
      }),
    );
  }

  Future<void> announce(SyncPlan p) async {
    if (closed ||
        p.paused ||
        p.blockedBy(conditions) != null ||
        !allowed(p.peer) ||
        p.backup && !p.host) {
      return;
    }
    final peer = peers.where((e) => e.id == p.peer).firstOrNull;
    if (peer == null) return;
    try {
      await service.request(peer, {
        'action': 'sync_changed',
        'root': p.id,
        'query': '',
        'path': [],
      });
    } catch (_) {
      // The next periodic scan reconciles changes after a disconnect.
    }
  }

  void start() {
    _native.setMethodCallHandler((call) async {
      if (closed) return;
      if (call.method == 'directoryChanged') {
        for (final p in plans.values) {
          if (p.config['root'] == call.arguments) wake(p);
        }
      } else if (call.method == 'expired') {
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed) {
          resume();
        } else {
          _grant.expire();
        }
      }
    });
    if (Platform.isMacOS) unawaited(loginSetting());
    try {
      if (db.existsSync()) {
        for (final row in jsonDecode(db.readAsStringSync())) {
          final plan = SyncPlan(row);
          plans[plan.id] = plan;
        }
      }
      unawaited(refreshConditions());
      unawaited(watch(force: true));
      timer = Timer.periodic(const Duration(seconds: 20), (_) => tick());
      tick();
    } catch (_) {
      error = '无法读取同步索引，已停止同步。';
    }
  }

  void tick() {
    if (closed || service.book.deferMaintenance) return;
    for (final plan in plans.values) {
      if (!plan.paused && !plan.busy) unawaited(run(plan));
    }
    notifyListeners();
  }

  void stop() {
    timer?.cancel();
    _native.setMethodCallHandler(null);
    for (final t in wakeups.values) {
      t.cancel();
    }
    wakeups.clear();
    unawaited(watch(force: true));
    working();
    for (final p in plans.values) {
      p.cancel?.call();
    }
    scheduleMicrotask(notifyListeners);
  }

  void save() {
    if (closed || error != null) throw '同步已停止';
    try {
      base.createSync(recursive: true);
      File('${db.path}.new')
        ..writeAsStringSync(jsonEncode(plans.values.toList()), flush: true)
        ..renameSync(db.path);
    } catch (_) {
      error = '无法保存同步索引，请检查可用空间';
      notifyListeners();
      rethrow;
    }
  }

  void unpair(String peer) {
    for (final p in plans.values.where((p) => p.peer == peer)) {
      pause(p, true);
    }
  }

  void pause(SyncPlan p, bool value) {
    p.config['paused'] = value;
    wakeups.remove(p)?.cancel();
    unawaited(watch());
    p.generation++;
    p.lastLocal = '';
    p.reading = null;
    p.ready = false;
    p.cancel?.call();
    save();
    notifyListeners();
    if (!value) unawaited(run(p));
  }

  Future<void> remove(SyncPlan p) async {
    if (p.busy) return;
    pause(p, true);
    await folders.invokeMethod('syncForget', {'root': p.config['root']});
    plans.remove(p.id);
    save();
    notifyListeners();
    final dir = objects(p).parent;
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  Future<void> add(Peer peer, bool backup, [Entry? offer]) async {
    final grant = await folders.invokeMapMethod<String, dynamic>('syncPick');
    if (grant == null) return;
    final p = SyncPlan({
      'id': offer?['id'] ?? _nonce(),
      'peer': peer.id,
      'label': peer.displayName,
      'host': offer == null,
      'backup': backup,
      'name': grant['name'],
      'root': grant['id'],
    });
    try {
      // Android's system picker backgrounds ABox and can rotate the Iroh
      // session. Bind the durable grant to the paired key, then require a
      // live authenticated session on every network request and write.
      if (!allowed(peer.id) ||
          !service.lan.read().peers.any((e) => e.id == peer.id && e.trusted) ||
          plans.containsKey(p.id)) {
        throw '设备连接或授权已变化';
      }
      plans[p.id] = p;
      save();
    } catch (_) {
      await folders.invokeMethod('syncForget', {'root': grant['id']});
      rethrow;
    }
    unawaited(watch());
    service.book.audit(ToolSpec.folders, p.peer, '授权文件夹同步 · ${p.mode}');
    await run(p);
  }

  Entry reply(String peer, Entry q) {
    if (!allowed(peer)) throw '已拒绝';
    final action = q['action'];
    if (action == 'sync_offers') {
      return {
        'offers': [
          for (final p in plans.values)
            if (p.peer == peer &&
                p.host &&
                !p.paused &&
                p.blockedBy(conditions) == null)
              {'id': p.id, 'name': p.name, 'backup': p.backup},
        ],
      };
    }
    final p = plans[q['root']];
    if (p != null && p.blockedBy(conditions) != null) {
      return {'error': '等待对端恢复同步'};
    }
    if (action == 'sync_changed' &&
        p != null &&
        !p.paused &&
        p.peer == peer &&
        !(p.backup && p.host)) {
      wake(p);
      return {'notified': true};
    }
    if (p == null ||
        p.peer != peer ||
        p.paused ||
        !p.ready ||
        p.backup && !p.host) {
      return {'error': '等待对端加入或恢复任务'};
    }
    if (action == 'sync_index') {
      final page = p.publishedPage(q);
      if (p.host && p.config['joined'] != true) {
        p.config['joined'] = true;
        save();
        notifyListeners();
      }
      return page;
    }
    if ((action == 'sync_blob' || action == 'sync_delta') &&
        p.rows.values.any(
          (r) =>
              r['hash'] == q['path'].single &&
              r['size'].toString() == q['query'] &&
              _objectId.hasMatch(r['hash']),
        )) {
      return {'approved': true};
    }
    return {'error': '文件已变化，请重试'};
  }

  Future<List<Entry>> offers(Peer peer) async {
    final r = await service.request(peer, {
      'action': 'sync_offers',
      'root': '',
      'path': [],
      'query': '',
    });
    return List<Entry>.from(r['offers'])
        .where(
          (v) =>
              v['id'] is String &&
              _taskId.hasMatch(v['id']) &&
              !plans.containsKey(v['id']) &&
              v['backup'] is bool &&
              v['name'] is String &&
              visibleName(v['name']),
        )
        .toList();
  }

  Future<Map<String, Entry>> index(
    Peer peer,
    SyncPlan p,
    VoidCallback check,
  ) async {
    final result = <String, Entry>{};
    // Only reuse a successful comparison. Re-read both sides for any
    // unresolved conflicts, local edits, failed transfers or reconnects.
    final known = p.lastLocal == p.revision && p.conflicts.isEmpty
        ? p.lastRemote
        : '';
    p.lastLocal = '';
    var revision = '';
    while (true) {
      check();
      final page = await service.request(peer, {
        'action': 'sync_index',
        'root': p.id,
        'query': revision.isEmpty ? known : revision,
        'offset': result.length,
        'path': [],
      }, onCancel: (fn) => p.cancel = fn);
      if (page['backup'] != p.backup ||
          page['host'] != !p.host ||
          page['more'] is! bool ||
          !_taskId.hasMatch(page['revision']) ||
          revision.isNotEmpty && revision != page['revision']) {
        throw '对端任务已变化';
      }
      revision = page['revision'];
      final rows = List<Entry>.from(page['rows']);
      for (final row in rows) {
        if (!validSyncRow(row) ||
            result.containsKey(row['path']) ||
            result.length >= 100000 ||
            p.backup && row['b'] != 0) {
          throw '无效的对端索引';
        }
        result[row['path']] = row;
      }
      if (page['more'] == false) {
        p.lastRemote = revision;
        return result;
      }
      if (rows.isEmpty) throw '无效的对端分页';
    }
  }

  Future<void> apply(SyncPlan p, Entry next, VoidCallback check) async {
    final prior = p.rows[next['path']];
    if (prior?['hash'] == 'dir' ||
        next['hash'] == 'dir' && prior != null && prior['hash'] != '') {
      throw '目录与文件重名，请先手动重命名';
    }
    check();
    final ok = await folders.invokeMethod<bool>('syncApply', {
      ...p.args,
      'path': next['path'].split('/'),
      'expected': prior?['hash'] ?? '',
      'hash': next['hash'],
    });
    if (ok != true) throw '写入失败';
    p.setRow(next);
    // A rescan recovers any uncheckpointed writes by comparing their
    // hashes with the peer. Checkpoint deletions immediately.
    if (next['hash'] == '' || ++p.pendingWrites >= 32) {
      save();
      p.pendingWrites = 0;
    }
  }

  Future<void> prune(SyncPlan p) async {
    final keep = {
      for (final v in [...p.rows.values, ...p.history]) v['hash'],
    };
    final dir = objects(p);
    if (p.compacted != p.revision) {
      final history = <String, String>{
        for (final row in p.history)
          if (row['size'] >= 2 << 20)
            row['hash']: p.rows[row['path']]?['hash'] ?? '',
      };
      if (history.isNotEmpty ||
          p.savedBytes > 0 ||
          p.compacted.isEmpty && p.history.isNotEmpty) {
        final ok = await updateHistory({
          'dir': dir.path,
          'current': [
            for (final row in p.rows.values)
              if (row['size'] >= 2 << 20) row['hash'],
          ],
          'history': history,
        });
        // Never prune a possible parent when compaction/recovery fails.
        if (!ok) throw const FileSystemException('版本整理失败');
      }
      p.compacted = p.revision;
    }
    var saved = 0;
    await for (final file in dir.list(followLinks: false)) {
      if (closed || p.paused) return;
      final name = file.uri.pathSegments.last;
      if (file is File &&
          RegExp(r'^\.[a-f0-9]{64}\.resume$').hasMatch(name) &&
          DateTime.now().difference(await file.lastModified()).inDays >= 7) {
        await file.delete();
      }
      if (file is File && name.endsWith('.rev')) {
        final hash = name.substring(0, name.length - 4);
        final version = p.history.where((v) => v['hash'] == hash).firstOrNull;
        if (version != null) {
          saved += (version['size'] as int) - await file.length();
        }
      }
      if (file is File && _objectId.hasMatch(name) && !keep.contains(name)) {
        await file.delete();
      }
    }
    p.savedBytes = saved;
  }

  Future<void> run(
    SyncPlan p, {
    Entry? conflict,
    String? choice,
    Entry? restore,
  }) async {
    if (closed ||
        suspended ||
        p.busy ||
        p.paused ||
        p.blockedBy(conditions) != null) {
      return;
    }
    p.busy = true;
    wakeups.remove(p)?.cancel();
    working();
    final wasReady = p.ready;
    final original = p.revision;
    var scanned = false;
    final generation = p.generation;
    void check() {
      if (suspended ||
          p.paused ||
          p.blockedBy(conditions) != null ||
          generation != p.generation ||
          !allowed(p.peer)) {
        throw '任务暂停或权限被拒绝';
      }
    }

    void status(String value) {
      p.status = value;
      notifyListeners();
    }

    try {
      check();
      status('正在检查本机文件');
      final revision = p.revision;
      final files = await folders.invokeListMethod<dynamic>('syncScan', p.args);
      check();
      p.scan(files!);
      if (revision != p.revision) save();
      scanned = true;
      p.ready = true;
      if (!wasReady || revision != p.revision) unawaited(announce(p));
      if (restore != null) {
        if (!p.history.contains(restore)) throw '版本已失效';
        final hash = restore['hash'];
        if (!await File('${objects(p).path}/$hash').exists()) {
          status('正在重建历史版本');
          if (!await updateHistory({'dir': objects(p).path, 'restore': hash})) {
            throw '版本重建或完整性校验失败，原文件未更改';
          }
          p.compacted = '';
          check();
        }
        final prior = p.rows[restore['path']]!;
        final next = <String, dynamic>{
          ...prior,
          'hash': restore['hash'],
          'size': restore['size'],
        };
        next[p.component]++;
        await apply(p, next, check);
        unawaited(announce(p));
        status('已恢复 · ${next['path']}');
        return;
      }
      final peer = peers.where((e) => e.id == p.peer).firstOrNull;
      if (peer == null) {
        p.lastLocal = '';
        status('设备离线 · 连接后自动继续');
        return;
      }
      if (p.backup && p.host) {
        status(
          p.config['joined'] == true ? '备份源已就绪 · 对端已加入' : '备份源已就绪 · 等待对端拉取',
        );
        return;
      }
      void session() {
        check();
        if (!peers.any((e) => e.id == p.peer && e.session == peer.session)) {
          throw '正在等待重连';
        }
      }

      final remote = await index(peer, p, session);
      session();
      final old = conflict == null ? null : p.conflicts[conflict['path']];
      if (conflict != null &&
          (old != conflict ||
              !_sameVersion(conflict, remote[conflict['path']]))) {
        throw '文件已变化，请重新同步后处理';
      }
      p.conflicts.clear();
      var received = 0,
          bytes = 0,
          reused = 0,
          requested = 0,
          blocks = 0,
          metadata = 0;
      // Parents first, including empty directories.
      final paths = remote.keys.toList()..sort();
      final before = p.revision;
      for (final path in paths) {
        check();
        final there = remote[path]!;
        final here = p.rows[path];
        final decision = reconcileSync(here, there, backup: p.backup);
        if (decision == SyncDecision.keep) continue;
        if (decision == SyncDecision.merge) {
          p.setRow(p.merged(here!, there));
          continue;
        }
        if (decision == SyncDecision.conflict) {
          if (conflict?['path'] != path) {
            p.conflicts[path] = there;
            continue;
          }
          if (choice == '保留本机') {
            p.setRow(p.merged(here!, there, resolve: true));
            save();
            continue;
          }
          if (choice == '保留两份') {
            final copy = <String, dynamic>{
              ...here!,
              'path': '$path.副本-${_nonce().substring(0, 6)}',
              'a': 0,
              'b': 0,
              p.component: 1,
            };
            if (!validSyncRow(copy) || p.rows.containsKey(copy['path'])) {
              throw '无法生成副本名称';
            }
            await apply(p, copy, session);
          }
        }
        final hash = there['hash'];
        if (_objectId.hasMatch(hash)) {
          final object = File('${objects(p).path}/$hash');
          if (!await object.exists() &&
              await File('${object.path}.rev').exists()) {
            session();
            await updateHistory({'dir': objects(p).path, 'restore': hash});
            p.compacted = '';
          }
          if (!await object.exists() ||
              await object.length() != there['size']) {
            session();
            if (received % 16 == 0 || there['size'] >= 1048576) {
              status('正在接收 · $path');
            }
            final delta = there['size'] >= 1048576;
            final r = await service.request(peer, {
              'action': delta ? 'sync_delta' : 'sync_blob',
              'root': p.id,
              'path': [
                hash,
                if (delta && here != null && _objectId.hasMatch(here['hash']))
                  here['hash'],
              ],
              'query': there['size'].toString(),
            }, onCancel: (fn) => p.cancel = fn);
            if (r['verified'] != true) throw '校验失败';
            final n = there['size'] as int;
            if (delta) {
              final transferred = r['bytes'] as int;
              bytes += transferred;
              reused += n - transferred;
              requested += r['requested'] as int;
              blocks += r['blocks'] as int;
              metadata += r['metadata'] as int;
            } else {
              bytes += n;
            }
          } else {
            reused += there['size'] as int;
          }
        }
        await apply(
          p,
          decision == SyncDecision.conflict
              ? p.merged(there, here!, resolve: true)
              : there,
          session,
        );
        received++;
      }
      if (received > 0) {
        p.config['stats'] = {
          'bytes': bytes,
          'reused': reused,
          'requested': requested,
          'blocks': blocks,
          'metadata': metadata,
          'items': received,
        };
        p.config['last'] = '上次更新 $received 项 · 下载 ${sizeText(bytes)}';
      }
      if (before != p.revision) {
        save();
        p.pendingWrites = 0;
      }
      if (conflict != null) unawaited(announce(p));
      p.lastLocal = p.revision;
      status(
        p.conflicts.isNotEmpty
            ? '有 ${p.conflicts.length} 项冲突'
            : received == 0
            ? '检查完成 · 无需下载'
            : '已更新 $received 项',
      );
    } catch (e) {
      if (!scanned) p.ready = false;
      if (e == '索引已更新' || e == '文件已变化，请重试') {
        p.again = true;
        status('正在刷新变化');
      } else {
        status(e is String ? e : '请检查目录授权、空间或文件占用，将自动重试');
      }
    } finally {
      p.cancel = null;
      if (!closed &&
          error == null &&
          (p.pendingWrites > 0 || original != p.revision && !scanned)) {
        try {
          save();
          p.pendingWrites = 0;
        } catch (_) {
          p.ready = false;
        }
      }
      if (p.ready && !closed && !p.paused && error == null) {
        try {
          await prune(p);
        } catch (_) {
          status('历史版本整理失败，已暂停清理');
        }
      }
      p.busy = false;
      if (!closed) {
        working();
        if (p.again) {
          p.again = false;
          wake(p);
        }
        notifyListeners();
      }
    }
  }

  bool _sameVersion(Entry a, Entry? b) =>
      b != null &&
      a['a'] == b['a'] &&
      a['b'] == b['b'] &&
      a['hash'] == b['hash'];
}
