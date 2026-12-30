part of 'directories.dart';

// Snapshots are inert. Only a source-authorized owner has a runnable journal.
// Revocation must finish before a replacement owner can request its own grant.
class Dispatch {
  Dispatch(this.engine);
  final FileTasks engine;
  Automation get auto => engine.automation;
  final state = <String, dynamic>{
    'kind': 'dispatch',
    'id': 'dispatch',
    'inbox': <Entry>[],
    'copies': <String, dynamic>{},
    'sent': <String, dynamic>{},
  };
  List get inbox => state['inbox'];
  Map get copies => state['copies'];
  Map get sent => state['sent'];
  final capabilities = <String, Entry>{};
  int get unread => inbox.where((n) => n['read'] != true).length;
  int _nextHint = 0;
  int _nextSuccess = 0;
  int _nextReminder = 0;
  bool shouldNotify(String key, String title, int now) {
    if (title.endsWith('· 已完成')) {
      if (state['exceptionsOnly'] != false || now < _nextSuccess) return false;
      _nextSuccess = now + 60000;
    } else if (key.startsWith('expiry/') || key.startsWith('review/')) {
      if (now < _nextReminder) return false;
      _nextReminder = now + 60000;
    }
    return true;
  }

  int get attention => inbox
      .where(
        (n) => n['read'] != true && !n['title'].toString().endsWith('· 已完成'),
      )
      .length;
  // Drafts are transient, scoped to the active topic and one linked peer.
  final sharing = <String, String>{}, drafts = <String, String>{};
  static bool plainDraft(dynamic v) =>
      v is String &&
      v.trim().isNotEmpty &&
      v.length <= 1200 &&
      !sensitiveText(v) &&
      !v.contains('file://') &&
      !v.startsWith('> ') &&
      !v.startsWith('引用');
  String? draftFor(String peer) {
    if (!sharing.containsKey(peer) ||
        capabilities[peer]?['acceptDraft'] != true ||
        !engine.collaboration.allowed(peer)) {
      return null;
    }
    final t = engine.book.current;
    if (t.localDraft ||
        sharing[peer] != t.id ||
        engine.book.replica.privateTopics.contains(t.id) ||
        t.filePeers.isNotEmpty ||
        t.target.isNotEmpty ||
        !plainDraft(t.draft)) {
      return null;
    }
    return t.draft;
  }

  void suggest() {
    if (state['suggestions'] == false || auto.now < _nextHint) return;
    _nextHint = auto.now + 60000;
    final prior = inbox.firstOrNull;
    for (final f in auto.flows.values) {
      if (!auto.valid(f) || f['enabled'] != true) continue;
      if (f['expires'] - auto.now < 86400000) {
        log(
          'expiry/${f['id']}',
          '授权即将到期',
          '${FlowSpec.read(f['spec']).label} · 请核对是否需要续期',
        );
      }
      final j = auto.history(f).firstOrNull;
      if (j != null && j['state'] == '需复核' && engine.live(f['peer']) != null) {
        log(
          'review/${j["id"]}',
          '设备已在线，可复核任务',
          FlowSpec.read(f['spec']).label,
          job: j['id'],
        );
      }
    }
    if (prior != inbox.firstOrNull) unawaited(flush());
  }

  void log(String key, String title, String body, {String? job}) {
    if (inbox.any((n) => n['key'] == key)) return;
    inbox.insert(0, {
      'key': key,
      'title': title,
      'body': body,
      'time': auto.now,
      'job': ?job,
    });
    if (inbox.length > 100) inbox.removeLast();
    if (state['system'] == true && shouldNotify(key, title, auto.now)) {
      unawaited(notifyIfNeeded());
    }
  }

  Future<bool> native(String op) async {
    try {
      return await folders.invokeMethod<bool>('assistant$op') == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> notifyIfNeeded() async {
    if (state['system'] != true || state['quiet'] == true) return;
    final hour = DateTime.now().hour;
    if (state['night'] == true && (hour >= 22 || hour < 8)) return;
    await native('Notify');
  }

  Future<void> flush() async {
    if (unread == 0 && state['system'] == true) await native('Clear');
    await engine.save(state);
  }

  String? receipt(Entry n, String peer) {
    if (n['read'] != true) return null;
    if (n['from'] == peer) return n['receipt'];
    final j = engine.jobs.where((j) => j['id'] == n['job']).firstOrNull;
    final f = auto.flows[j?['flow']];
    if (f == null || f['origin'] != peer && f['share'] != true) return null;
    return n['receipt'];
  }

  void forget(String id) {
    capabilities.remove(id);
    sharing.remove(id);
    drafts.remove(id);
    copies.remove(id);
    remoteSkills.remove(id);
    for (final list in publications.values) {
      (list as List).remove(id);
    }
    if (!engine.loading && !engine.closed) {
      unawaited(engine.save(auto.settings));
    }
    sent.removeWhere((k, v) => v['worker'] == id);
    if (!engine.loading && !engine.closed) unawaited(flush());
  }

  Future<void> record(Entry job) async {
    final status = job['state'];
    if (!['已完成', '已取消', '需复核', '等待重连', '已撤销', '已暂停'].contains(status)) return;
    final key = '${job["id"]}/$status/${job["index"]}';
    final n = inbox.firstOrNull;
    log(
      key,
      '${job["flow"] == null ? "文件任务" : "自动化"} · $status',
      '${TaskPlan.parse(job["plan"]).label} · ${job["rows"].length} 项${job["error"] == null ? "" : "\n${job["error"]}"}',
      job: job['id'],
    );
    if (inbox.firstOrNull != n) {
      inbox.first['receipt'] = _hash('${job["id"]}/$status');
      await flush();
    }
  }

  Entry describe() {
    final me = engine.service.lan.read();
    return {
      'platform': Platform.isMacOS
          ? 'macOS'
          : Platform.isIOS
          ? 'iOS'
          : 'Android',
      'root': engine.host.root != null,
      'busy': engine.busy,
      'low': engine.service.sync.conditions?['low'] == true,
      'cpus': Platform.numberOfProcessors,
      'models': engine.book.profiles.isNotEmpty,
      'v': 1,
      'connected': [
        for (final p
            in me.peers.where((p) => p.trusted && p.connected).take(24))
          shortId(p.id),
      ],
    };
  }

  Entry snapshot(String peer) {
    final list = <Entry>[];
    final enabled = engine.book.replica.sharedAutomation.contains(peer);
    if (enabled) {
      for (final f in auto.flows.values.toList().reversed) {
        if (f['share'] != true && f['origin'] != peer) continue;
        final j = auto.history(f).firstOrNull;
        list.add({
          'id': f['id'],
          'spec': f['spec'],
          'source': shortId(f['peer']),
          'version': f['version'] ?? 1,
          'status': !auto.valid(f)
              ? '已失效'
              : !f['enabled'] || auto.paused
              ? '已停用'
              : f['status'],
          'enabled': auto.canRun(f['id']),
          'job': ?j?['id'],
          'state': ?j?['state'],
          'count': j?['rows']?.length ?? 0,
          'history': [
            for (final t in auto.history(f).take(4))
              {
                'state': t['state'],
                'time': t['created'],
                'count': t['rows'].length,
              },
          ],
        });
        if (list.length >= 24) break;
      }
    }
    return {
      'caps': {
        ...describe(),
        if (sharing.containsKey(peer)) 'acceptDraft': true,
      },
      'draft': ?draftFor(peer),
      'skills': enabled ? publishedSkills(peer) : <Entry>[],
      'flows': list,
      'read': [for (final n in inbox) ?receipt(n, peer)],
    };
  }

  Future<void> receive(String peer, Entry update) async {
    if (update['caps']?['v'] != 1) return;
    final Entry cap = update['caps'];
    if (cap['connected'] is! List || (cap['connected'] as List).length > 24) {
      throw '无效设备能力';
    }
    capabilities[peer] = cap;
    final enabled = engine.book.replica.sharedAutomation.contains(peer);
    final flows = enabled ? List<Entry>.from(update['flows']) : <Entry>[];
    if (flows.length > 24 || utf8.encode(jsonEncode(flows)).length > 56000) {
      throw '远端工作流数据过大';
    }
    for (final f in flows) {
      if (!_taskId.hasMatch(f['id']) ||
          f['enabled'] is! bool ||
          f['source'] is! String ||
          f['history'] is! List ||
          (f['history'] as List).length > 4 ||
          (f['history'] as List).any(
            (r) =>
                r is! Entry ||
                r['time'] is! int ||
                (r['time'] as int).abs() > 8640000000000000 ||
                r['state'] is! String ||
                r['count'] is! int,
          ) ||
          f['version'] is! int ||
          f['status'] is! String) {
        throw '工作流快照无效';
      }
      FlowSpec.read(f['spec']);
    }
    final incoming = update['draft'];
    final oldDraft = drafts[peer];
    if (sharing.containsKey(peer) &&
        engine.collaboration.allowed(peer) &&
        cap['acceptDraft'] == true &&
        plainDraft(incoming)) {
      drafts[peer] = incoming;
    } else {
      drafts.remove(peer);
    }
    if (oldDraft != drafts[peer]) engine.changed();
    if (enabled && update.containsKey('skills')) {
      await mergeSkills(peer, update['skills']);
    }
    final read = update['read'];
    final changed = read is List && read.length <= 100
        ? applyReceipts(peer, read)
        : false;
    if (jsonEncode(copies[peer]) == jsonEncode(flows)) {
      if (changed) await flush();
      return;
    }
    for (final f in flows) {
      if (f['job'] != null && ['已完成', '已撤销', '需复核'].contains(f['state'])) {
        final first = inbox.firstOrNull;
        log(
          '$peer/${f["job"]}/${f["state"]}',
          '远端 · ${f["state"]}',
          '${shortId(peer)} · ${FlowSpec.read(f["spec"]).label} · ${f["count"]} 项',
        );
        if (first != inbox.firstOrNull) {
          inbox.first['from'] = peer;
          inbox.first['receipt'] = _hash('${f["job"]}/${f["state"]}');
          if (read is List && read.contains(inbox.first['receipt'])) {
            inbox.first['read'] = true;
          }
        }
      }
    }
    copies[peer] = flows;
    await flush();
  }

  bool applyReceipts(String peer, List read) {
    var changed = false;
    for (final n in inbox) {
      if (n['read'] == true ||
          n['receipt'] == null ||
          !read.contains(n['receipt'])) {
        continue;
      }
      if (receipt({...n as Entry, 'read': true}, peer) != null) {
        n['read'] = true;
        changed = true;
      }
    }
    return changed;
  }

  List<Peer> candidates(String source) {
    final peers = engine.service.online
        .where(
          (p) =>
              p.id != source &&
              engine.collaboration.allowed(p.id) &&
              capabilities[p.id]?['connected'] is List &&
              (capabilities[p.id]!['connected'] as List).contains(
                shortId(source),
              ),
        )
        .toList();
    peers.sort(
      (a, b) => score(
        a,
        capabilities[a.id]!,
      ).compareTo(score(b, capabilities[b.id]!)),
    );
    return peers;
  }

  static int score(Peer p, Entry c) =>
      (c['busy'] == true ? 5000 : 0) +
      (c['low'] == true ? 2000 : 0) +
      (p.path == 'relay' ? 1000 : 0) +
      (c['platform'] == 'macOS'
          ? 0
          : c['platform'] == 'Android'
          ? 200
          : 400) +
      (p.rtt ?? 150).clamp(0, 800).toInt();

  Future<void> send(
    String worker,
    String source,
    FlowSpec spec, {
    Entry? prior,
    String? original,
  }) async {
    if (!candidates(source).any((p) => p.id == worker)) throw '执行端尚未与来源连接';
    if (original != null && !spec.portable) throw '该计划需要人工复核';
    if (prior != null) {
      final job = auto.history(prior).firstOrNull;
      if (!auto.valid(prior) ||
          auto.locks.contains(prior['id']) ||
          job != null && !['已完成', '已撤销', '已取消'].contains(job['state'])) {
        throw '请先结束未完成的任务';
      }
      await auto.retire(prior);
    }
    final id = _nonce();
    final offer = <String, dynamic>{
      'id': id,
      'worker': worker,
      'original': ?original,
      'source': source,
      'spec': spec.wire,
      'version': (prior?['version'] ?? (prior == null ? 0 : 1)) + 1,
      'event': ?prior?['event'],
    };
    sent[id] = offer;
    await flush();
    await deliver(offer);
  }

  Future<void> deliver(Entry offer) async {
    final String worker = offer['worker'];
    if (!engine.collaboration.allowed(worker)) throw '请先开启执行端的会话同步';
    final r = await engine.chatRpc(worker, {
      ...offer,
      'op': 'takeover',
      'link': engine.book.replica.peers[worker],
    });
    if (r['done'] != true) throw '尚未确认接管';
    sent.remove(offer['id']);
    log(
      offer['id'],
      offer['original'] == null ? '已委托执行' : '已设置备用设备',
      '${shortId(worker)} · ${FlowSpec.read(offer["spec"]).label}',
    );
    await flush();
  }

  Future<void> request(String peer, Entry flow, String action) async {
    if (!engine.collaboration.allowed(peer)) throw '协作已关闭';
    await engine.chatRpc(peer, {
      'op': 'manageFlow',
      'id': flow['id'],
      'command': action,
      'link': engine.book.replica.peers[peer],
    });
  }

  Future<Entry> serve(String peer, Entry q, bool Function() pending) async {
    final String id = q['id'];
    bool live() =>
        pending() &&
        engine.collaboration.allowed(peer) &&
        q['link'] == engine.book.replica.peers[peer];
    if (!live()) throw '协作未授权';
    final f = auto.flows[id];
    if (q['op'] == 'takeover') {
      final spec = FlowSpec.read(q['spec']);
      final String source = q['source'];
      if (f != null) {
        if (f['origin'] != peer ||
            f['original'] != q['original'] ||
            source != f['peer'] ||
            jsonEncode(spec.wire) != jsonEncode(f['spec'])) {
          throw '委托标识冲突';
        }
        return {'done': true};
      }
      final p = engine.live(source);
      if (source == peer ||
          p == null ||
          q['worker'] != engine.service.lan.read().id ||
          q['version'] is! int) {
        throw '来源未连接';
      }
      final event = q['event'];
      if (event != null && (event is! String || event.length > 128)) {
        throw '触发标识无效';
      }
      await engine.host.review(
        peer,
        '${q["original"] == null ? "" : "备用执行端 · 主设备离线后接管原任务。备份文件将在此设备重新接收。\n"}委托本机接管工作流\n来源 · ${p.cardName}\n${spec.label} · ${spec.when} · ${spec.days} 天\n${spec.pipeline.stages(spec).join(" → ")}\n本机负责执行并接收备份。发起端退出后仍然运行。将向发起端共享定义和执行状态，需来源端另行批准。',
        live,
        once: true,
        acceptLabel: '确认接管',
      );
      if (!live()) throw '协作已关闭';
      await auto.create(
        source,
        spec,
        idempotency: id,
        origin: peer,
        original: q['original'],
        version: q['version'],
        event: event,
      );
      return {'done': true};
    }
    if (f == null ||
        !auto.valid(f) ||
        f['share'] != true && f['origin'] != peer) {
      throw '无权管理';
    }
    final cmd = q['command'];
    final verb = const {'run': '立即运行', 'pause': '停用', 'enable': '启用'}[cmd];
    if (verb == null) throw '操作无效';
    await engine.host.review(
      peer,
      '请求$verb · ${FlowSpec.read(f["spec"]).label}\n使用本机现有范围，结果保存在本机。',
      () =>
          live() &&
          auto.valid(f) &&
          (f['share'] == true || f['origin'] == peer),
      once: true,
    );
    if (cmd == 'run') {
      if (!auto.canRun(id) || engine.busy) throw '任务不可运行';
      unawaited(auto.run(f).catchError((_) {}));
    } else if (f['enabled'] != (cmd == 'enable')) {
      await auto.toggle(f);
    }
    return {'done': true};
  }
}
