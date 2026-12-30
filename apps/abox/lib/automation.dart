part of 'directories.dart';

const flowActions = {
  'sort': '在来源按类型整理',
  'collect': '增量备份到本机收件箱',
  'duplicates': '重复文件检查',
  'summary': '文档要点摘录',
  'organize': '备份并分类收件',
  'search': '生成新增文件清单',
};
const flowTriggers = {
  'connect': '设备连接时',
  'change': '目录有变化时',
  'daily': '每天',
  'weekly': '每周',
  'monthly': '每月',
  'manual': '仅手动',
  'hour': '每小时',
};

class FlowSpec {
  const FlowSpec(
    this.action,
    this.keyword,
    this.trigger,
    this.minute,
    this.days, [
    this.pipeline = const Pipeline(),
  ]);
  final Pipeline pipeline;
  final String action, keyword, trigger;
  final int minute, days;
  Entry get wire => {
    'action': action,
    'keyword': keyword,
    'trigger': trigger,
    'minute': minute,
    'days': days,
    'pipeline': pipeline.wire,
  };
  bool get timed => ['daily', 'weekly', 'monthly'].contains(trigger);
  String get when {
    if (!timed) return flowTriggers[trigger]!;
    final date = trigger == 'daily'
        ? '每天'
        : trigger == 'weekly'
        ? '每周${"一二三四五六日"[pipeline.day - 1]}'
        : '每月${pipeline.day}日';
    return '$date ${(minute ~/ 60).toString().padLeft(2, "0")}:${(minute % 60).toString().padLeft(2, "0")}';
  }

  String get label =>
      '${flowActions[action]} · ${keyword.isEmpty ? "全部文件" : keyword}';
  bool get portable =>
      !pipeline.review &&
      [
        'sort',
        'collect',
        'organize',
        'summary',
        'search',
        'duplicates',
      ].contains(action);
  bool get backup => action == 'collect' || action == 'organize';
  TaskPlan get plan => TaskPlan.parse({
    'steps': ['search', if (action != 'search') action],
    'keyword': keyword,
    'folder': '整理',
    'prefix': '归档-',
  });
  static Entry? repeat(Entry? job, {String schedule = '每天'}) {
    if (job == null ||
        job['state'] != '已完成' ||
        job['shared'] == true ||
        job['select'] == true ||
        job['repeatable'] != true && job['scopes'] == null ||
        job['target'] != null ||
        job['peers'].length != 1) {
      return null;
    }
    final plan = TaskPlan.parse(job['plan']);
    final action = plan.steps.last;
    if (!flowActions.containsKey(action)) return null;
    final String? scope = job['scopes']?[job['peers'].single];
    final rows = List<Entry>.from(job['rows'] ?? []);
    if (scope == null && (job['repeatable'] != true || job['scopes'] != null)) {
      return null;
    }
    if (scope != null &&
        (!_taskId.hasMatch(scope) ||
            rows.isEmpty ||
            rows.length > 512 ||
            rows.any(
              (r) => !_validTaskRow(r) || r['peer'] != job['peers'].single,
            ))) {
      return null;
    }
    final time = FlowSpec.parse(schedule);
    final spec = FlowSpec(
      action,
      plan.keyword,
      time.trigger,
      time.minute,
      7,
      Pipeline(
        day: time.pipeline.day,
        powered: time.pipeline.powered,
        wifi: time.pipeline.wifi,
        direct: time.pipeline.direct,
        unique: job['skipDuplicates'] == true,
        scope: scope,
        allowNewPaths: scope != null && job['repeatable'] == true,
        baseline: {
          if (scope != null)
            for (final r in rows) _hash(r['path']): r['hash'] as String,
        },
      ),
    );
    if (plan.steps.join(',') != spec.plan.steps.join(',') ||
        plan.term.isNotEmpty) {
      return null;
    }
    return {'peer': job['peers'].single, 'spec': spec.wire};
  }

  factory FlowSpec.read(Entry v) {
    final f = FlowSpec(
      v['action'],
      v['keyword'],
      v['trigger'],
      v['minute'],
      v['days'],
      Pipeline.read(v['pipeline'] ?? {}),
    );
    if (!flowActions.containsKey(f.action) ||
        !flowTriggers.containsKey(f.trigger) ||
        f.trigger == 'weekly' && f.pipeline.day > 7 ||
        f.minute < 0 ||
        f.minute >= 1440 ||
        ![1, 7, 30].contains(f.days)) {
      throw '工作流设置无效';
    }
    if (f.pipeline.unique && !['collect', 'organize'].contains(f.action)) {
      throw '仅备份可跳过重复内容';
    }
    if (f.pipeline.large && f.action != 'sort') throw '扩展批次仅用于整理';
    f.plan;
    return f;
  }
  factory FlowSpec.parse(String q) {
    if (RegExp('删除|覆盖|清空|执行命令|上传|不要|取消|禁止|不移动|只读').hasMatch(q)) {
      throw '自动化不支持删除、覆盖或外发模型';
    }
    if (RegExp('不动原件|不移动|别动|仅查看|不整理|不备份|排除|除了|不包含|不含').hasMatch(q)) {
      throw '请在步骤中明确设置筛选条件';
    }
    final action = RegExp('备份|下载(?!目录|文件夹)|收集').hasMatch(q)
        ? (q.contains('分类') ? 'organize' : 'collect')
        : RegExp('整理|归档|分类').hasMatch(q)
        ? 'sort'
        : RegExp('查重|重复').hasMatch(q)
        ? 'duplicates'
        : RegExp('摘要|总结|要点').hasMatch(q)
        ? 'summary'
        : 'search';
    // Normalize schedule words only outside file-name filters.
    final scheduleText = q
        .replaceAll(RegExp(r'(?:文件名(?:包含|含有|为)|关键词)\s*[^\s的，。]+'), ' ')
        .replaceAll('每星期', '每周')
        .replaceAll('每日', '每天')
        .replaceAll('每晚', '每天晚上')
        .replaceAll('每早', '每天早上');
    final weekly = RegExp(r'每周([一二三四五六日天1-7])?').firstMatch(scheduleText);
    final monthly = RegExp(r'每月\s*(\d{1,2})?').firstMatch(scheduleText);
    if (RegExp('每天|每小时|每周|每月|仅手动').allMatches(scheduleText).length > 1) {
      throw '请为每条自动化指定一个周期';
    }
    final weekday = weekly?[1]?.replaceAll('天', '日') ?? '一';
    final day = monthly != null
        ? int.parse(monthly[1] ?? '1')
        : int.tryParse(weekday) ?? '一二三四五六日'.indexOf(weekday) + 1;
    if (day < 1 || day > 31) throw '日期无效';
    final trigger = weekly != null
        ? 'weekly'
        : monthly != null
        ? 'monthly'
        : scheduleText.contains('每天')
        ? 'daily'
        : scheduleText.contains('每小时')
        ? 'hour'
        : RegExp(
            r'变化|新增|变动|有新文件|新文件出现|充电时|接通电源时|wi-?fi|无线局域网',
            caseSensitive: false,
          ).hasMatch(scheduleText)
        ? 'change'
        : RegExp('连接|上线').hasMatch(scheduleText)
        ? 'connect'
        : 'manual';
    const numerals = '零一二三四五六七八九';
    final timeText = scheduleText
        .replaceAll(RegExp(r'(?<=\d点)半'), '30')
        .replaceAllMapped(RegExp(r'([零一二两三四五六七八九十]{1,3})点(半)?'), (m) {
          final s = m[1]!.replaceAll('两', '二');
          final pieces = s.split('十');
          int digit(String v, int fallback) =>
              v.isEmpty ? fallback : numerals.indexOf(v);
          final hour = pieces.length == 1
              ? digit(s, 0)
              : 10 * digit(pieces.first, 1) + digit(pieces.last, 0);
          return '$hour点${m[2] == null ? "" : "30"}';
        });
    final clock = RegExp(r'(\d{1,2})(?:[:：点时](\d{1,2})?)').firstMatch(timeText);
    var hour = int.parse(clock?[1] ?? '9');
    if (hour < 12 && RegExp('下午|晚上|中午').hasMatch(scheduleText)) hour += 12;
    if (hour == 12 && RegExp('凌晨|午夜').hasMatch(scheduleText)) hour = 0;
    final min = int.parse(clock?[2] ?? '0');
    if (min > 59 || hour > 23) throw '时间无效';
    final key =
        RegExp(r'(?:文件名(?:包含|含有|为)|关键词)\s*([^\s的，。]+)').firstMatch(q)?[1] ?? '';
    return FlowSpec(
      action,
      key,
      trigger,
      hour * 60 + min,
      7,
      Pipeline(
        day: day,
        rules: [
          if (RegExp('当天|今天').hasMatch(scheduleText))
            const FileRule('recent', '1')
          else if (RegExp('最近一周|近七天|近7天').hasMatch(scheduleText))
            const FileRule('recent', '7'),
          if (RegExp('文档').hasMatch(scheduleText) &&
              !RegExp(
                r'\b(pdf|docx?|txt|xlsx?|pptx?|md|csv)\b',
                caseSensitive: false,
              ).hasMatch(scheduleText))
            const FileRule('group', '文档'),
        ],
        photos: RegExp('照片|图片|相册').hasMatch(q),
        direct: RegExp('仅直连|只在直连').hasMatch(q),
        review: RegExp('每批复核|每次确认').hasMatch(q),
        wifi: RegExp(r'wi-?fi|无线局域网', caseSensitive: false).hasMatch(q),
        powered: RegExp('充电|接通电源').hasMatch(q),
        savePower: RegExp('避开低电量|非低电量|电量充足').hasMatch(q),
        unique:
            ['collect', 'organize'].contains(action) &&
            RegExp('跳过重复|去重|重复的?跳过|略过重复|不重复|已经?备份的?跳过').hasMatch(q),
        ext:
            RegExp(
              r'\b(pdf|docx|txt|xlsx|pptx|md|csv)\b',
              caseSensitive: false,
            ).firstMatch(q)?[1]?.toLowerCase() ??
            '',
        large: action == 'sort' && RegExp(r'(?:10000|1万|一万)\s*个').hasMatch(q),
      ),
    );
  }
  String? event(DateTime now, String session) {
    final day = '${now.year}-${now.month}-${now.day}';
    return switch (trigger) {
      'weekly' when now.weekday != pipeline.day => null,
      'monthly' when now.day != pipeline.day => null,
      'daily' ||
      'weekly' ||
      'monthly' => now.hour * 60 + now.minute >= minute ? day : null,
      'hour' => '$day/${now.hour}',
      'connect' => session,
      'change' => 'scan/${now.millisecondsSinceEpoch ~/ 60000}',
      _ => null,
    };
  }
}

class Automation {
  Automation(this.engine);
  final FileTasks engine;
  final flows = <String, Entry>{}, permits = <String, Entry>{};
  final settings = <String, dynamic>{
    'kind': 'automationSettings',
    'id': 'automations',
    'paused': false,
  };
  final locks = <String>{};
  bool runningChain = false;
  final _checked = <String, (String, int)>{};

  // A revocation notification can be missed while the controller is offline.
  // The source also revalidates the grant on every operation.
  Future<void> _checkGrant(Entry flow) async {
    try {
      final result = await engine.chatRpc(flow['peer'], {
        'op': 'flowStatus',
        'id': flow['id'],
      });
      if (!engine.closed && valid(flow) && result['allowed'] == false) {
        await disable(flow);
      }
    } catch (_) {
      // No response is never treated as a grant.
    }
  }

  bool get paused => settings['paused'] == true;
  void load(Entry item) {
    if (item['kind'] == 'automationSettings') {
      settings.addAll(item);
      return;
    }
    (item['kind'] == 'permit' ? permits : flows)[item['id']] = item;
  }

  int get now => DateTime.now().millisecondsSinceEpoch;
  bool valid(Entry? v) =>
      v != null && v['revoked'] != true && v['expires'] > now;
  bool canRun(String id) =>
      !paused && valid(flows[id]) && flows[id]!['enabled'] == true;
  bool permitted(String peer, String flow, TaskPlan plan) {
    final grant = permits['permit/$peer/$flow'];
    return valid(grant) &&
        grant!['root'] == engine.host.root?['plan'] &&
        engine.enabled(peer) &&
        jsonEncode(FlowSpec.read(grant['spec']).plan.wire) ==
            jsonEncode(plan.wire);
  }

  Future<Entry> request(String peer, Entry q, bool Function() pending) async {
    final id = 'permit/$peer/${q["id"]}';
    if (q['op'] == 'flowRevoked') {
      final v = flows[q['id']];
      if (v != null && v['peer'] == peer) {
        await disable(v);
      }
      return {'done': true};
    }
    final old = permits[id];
    if (q['op'] == 'dropFlow') {
      if (old != null) await revoke(old, notify: false);
      return {'done': true};
    }
    if (q['op'] == 'flowStatus') {
      return {
        'allowed': valid(old) && old!['root'] == engine.host.root?['plan'],
      };
    }
    final spec = FlowSpec.read(q['spec']);
    final String? primary = q['primary'], original = q['original'];
    if ((primary == null) != (original == null)) throw '备用授权不完整';
    if (primary != null &&
        (peer == primary || primaryPermit(primary, original, spec) == null)) {
      throw '主授权已失效';
    }
    final host = engine.host, root = host.root;
    if (spec.pipeline.scope != null && spec.pipeline.scope != root?['plan']) {
      throw '原目录已变化，请重新创建自动化';
    }
    if (old != null &&
        q['op'] == 'authorizeFlow' &&
        valid(old) &&
        old['original'] == original &&
        old['primary'] == primary &&
        old['root'] == root?['plan'] &&
        jsonEncode(FlowSpec.read(old['spec']).wire) == jsonEncode(spec.wire)) {
      return {'expires': old['expires'], 'name': root!['name']};
    }
    if (root == null || old != null) throw '请先授权任务目录或新建工作流';
    final rev = engine.book.tools.fileRevision(peer);
    bool live() =>
        pending() &&
        root == host.root &&
        rev == engine.book.tools.fileRevision(peer) &&
        engine.enabled(peer);
    if (q['op'] == 'previewFlow') {
      await host.review(
        peer,
        '只读试运行 · ${root["name"]}\n${spec.label}\n${spec.pipeline.stages(spec).join(' → ')}\n仅返回前 10 个匹配路径和大小，不写入、不传输。',
        live,
        once: true,
      );
      final sample = (await host.scan())
          .where(
            (r) =>
                r['hash'] != 'dir' &&
                (r['path'] as String)
                    .split('/')
                    .last
                    .toLowerCase()
                    .contains(spec.keyword.toLowerCase()) &&
                spec.pipeline.matches(r),
          )
          .take(min(10, spec.pipeline.limit))
          .toList();
      if (!live()) throw '权限失效';
      return {
        'sample': [
          for (final r in sample) {'path': r['path'], 'size': r['size']},
        ],
      };
    }
    await host.review(
      peer,
      '${primary == null ? "" : "故障接管 · 主设备 ${DeviceNames.text(primary)} 离线后，撤销主授权并接管原任务。若为备份，备用端将接收完整选定清单。\n"}独立授权自动化 · ${spec.days} 天\n目录 · ${root["name"]}\n${spec.label}\n触发 · ${spec.when}，也允许手动执行。\n${spec.pipeline.stages(spec).join(' → ')}\n批次上限和去重由执行端控制。来源授权允许读取全部匹配清单。\n${spec.action == "sort"
          ? "移动至整理/扩展名，保留可撤销记录。"
          : spec.plan.has("collect")
          ? "发送匹配文件到请求方收件箱，保留本机原件。"
          : "允许对方接收清单或指定的本地摘录。"}\n有效期内可以重复执行相同范围，不允许覆盖或额外操作。可随时撤销。',
      live,
      once: true,
      ongoing: true,
      changes: spec.plan.writes,
      acceptLabel: '授权 ${spec.days} 天',
    );
    if (!live() ||
        primary != null && primaryPermit(primary, original, spec) == null) {
      throw '授权失效';
    }
    final grant = <String, dynamic>{
      'kind': 'permit',
      if (primary != null) ...{'primary': primary, 'original': original},
      'id': id,
      'flow': q['id'],
      'root': root['plan'],
      'rootName': root['name'],
      'peer': peer,
      'spec': spec.wire,
      'expires': now + Duration(days: spec.days).inMilliseconds,
    };
    await engine.save(grant);
    permits[id] = grant;
    engine.book.audit(ToolSpec.tasks, peer, '授权自动化 · ${spec.label}');
    engine.changed();
    return {'expires': grant['expires'], 'name': root['name']};
  }

  Future<void> revoke(Entry g, {bool notify = true}) async {
    g['revoked'] = true;
    engine.host.expire();
    await engine.save(g);
    engine.dispatch.log(
      'revoke/${g["flow"]}',
      '已撤销工作流授权',
      FlowSpec.read(g['spec']).label,
    );
    await engine.dispatch.flush();
    engine.book.audit(
      ToolSpec.tasks,
      g['peer'],
      '撤销自动化 · ${g["flow"].substring(0, 8)}',
    );
    if (notify && engine.live(g['peer']) != null) {
      try {
        await engine.chatRpc(g['peer'], {'op': 'flowRevoked', 'id': g['flow']});
      } catch (_) {}
    }
  }

  Future<void> disable(Entry f) async {
    f['revoked'] = true;
    f['enabled'] = false;
    f['status'] = '授权已撤销';
    stopActive(f);
    await engine.save(f);
    for (final job in history(f).toList()) {
      if (closeRevoked(job)) await engine.save(job);
    }
    engine.dispatch.log(
      'disabled/${f["id"]}',
      '工作流已停用',
      FlowSpec.read(f['spec']).label,
    );
    await engine.dispatch.flush();
  }

  // A reconnect cannot revive the former owner after a takeover. Preserve
  // the journal and completed actions, but remove the invalid resume action.
  bool closeRevoked(Entry job) {
    if (flows[job['flow']]?['revoked'] != true ||
        !const ['等待重连', '已暂停', '需复核'].contains(job['state'])) {
      return false;
    }
    job['state'] = '已取消';
    job['error'] = '授权已撤销，本机已停止执行。此前完成的操作仍保留。';
    return true;
  }

  void stopActive(Entry f) {
    if (engine.jobs.any(
      (j) => j['flow'] == f['id'] && j['id'] == engine.active,
    )) {
      engine.pause();
    }
  }

  void forgetPeer(String peer) {
    engine.dispatch.forget(peer);
    for (final p in permits.values.where((v) => v['peer'] == peer)) {
      unawaited(revoke(p, notify: false));
    }
    for (final f in flows.values.where((v) => v['peer'] == peer)) {
      unawaited(disable(f));
    }
  }

  Future<void> toggleAll() async {
    settings['paused'] = !paused;
    if (paused) {
      for (final f in flows.values) {
        stopActive(f);
      }
    }
    await engine.save(settings);
  }

  Future<void> toggle(Entry f) async {
    f['enabled'] = f['enabled'] != true;
    if (!f['enabled']) stopActive(f);
    await engine.save(f);
  }

  Future<void> archive(Entry f) async {
    if (valid(f) || locks.contains(f['id'])) throw '请先撤销授权并等待任务结束';
    f['archived'] = true;
    await engine.save(f);
  }

  Future<void> retire(Entry f) async {
    await disable(f);
    final r = await engine.chatRpc(f['peer'], {
      'op': 'dropFlow',
      'id': f['id'],
    });
    if (r['done'] != true) throw '请在来源端核对授权';
  }

  Future<Entry> create(
    String peer,
    FlowSpec spec, {
    Entry? replacing,
    String? idempotency,
    String? origin,
    int? version,
    String? event,
    String? original,
    bool share = false,
  }) async {
    final id = idempotency ?? _nonce();
    final r = await engine.chatRpc(peer, {
      'op': 'authorizeFlow',
      if (original != null) ...{'primary': origin, 'original': original},
      'id': id,
      'spec': spec.wire,
    });
    if (r['expires'] is! int || r['expires'] <= now) throw '授权失败';
    final f = <String, dynamic>{
      'kind': 'flow',
      'id': id,
      'peer': peer,
      'spec': spec.wire,
      'expires': r['expires'],
      'rootName': r['name'],
      'enabled': true,
      'status': '等待触发',
      'previous': ?replacing?['id'],
      'origin': ?origin,
      'original': ?original,
      'share': share,
      'event': ?event,
      'version':
          version ??
          ((replacing?['version'] ?? (replacing == null ? 0 : 1)) + 1),
    };
    if (replacing != null && valid(replacing)) await retire(replacing);
    await engine.save(f);
    flows[id] = f;
    engine.changed();
    return f;
  }

  // The journaled job is the durable claim on its scheduled event. If the
  // process dies between the job and flow writes, replay this on startup.
  void reconcile(Entry job) {
    final flow = flows[job['flow']];
    if (flow == null || flow['revoked'] == true) return;
    final scheduled = job['scheduled'];
    if (scheduled != null) flow['event'] = scheduled;
    if ((flow['last'] ?? 0) <= job['created'] || job['id'] == flow['lastJob']) {
      flow['status'] = '${job["state"]} · ${job["rows"].length} 项';
      flow['lastJob'] = job['id'];
    }
  }

  Iterable<Entry> history(Entry f) =>
      engine.jobs.where((j) => j['flow'] == f['id']);
  final _missed = <String, int>{}, _poll = <String, int>{};
  void tick() {
    if (engine.closed) return;
    if (paused || runningChain || engine.busy || locks.isNotEmpty) return;
    if (startDueChain()) return;
    // One FFI snapshot per synchronous scheduling pass, never one per flow.
    // The RPC path still rechecks the actual session and permissions.
    late final online = {for (final p in engine.service.online) p.id: p};
    for (final f in flows.values) {
      if (!canRun(f['id'])) continue;
      final peer = online[f['peer']];
      if (peer == null) continue;
      final spec = FlowSpec.read(f['spec']);
      if (spec.pipeline.direct && (peer.path == null || peer.path == 'relay')) {
        continue;
      }
      final checked = _checked[f['id']];
      if (engine.service.inFlight < engine.book.backgroundLanes &&
          (checked == null ||
              checked.$1 != peer.session ||
              checked.$2 <= now)) {
        _checked[f['id']] = (peer.session, now + 60000);
        unawaited(_checkGrant(f));
      }
      if (f['original'] == null && spec.trigger == 'manual') continue;
      final previous = history(f).firstOrNull;
      if (previous != null &&
          !['已完成', '已撤销', '已取消'].contains(previous['state'])) {
        continue;
      }
      if (f['original'] != null) {
        final String key = f['id'];
        if (online.containsKey(f['origin'])) {
          _missed.remove(key);
          continue;
        }
        if (previous == null &&
            now - (_missed[key] ??= now) >= 8000 &&
            (_poll[key] ?? 0) <= now) {
          _poll[key] = now + 8000;
          unawaited(recover(f));
          return;
        }
        continue;
      }
      final event = spec.event(DateTime.now(), peer.session);
      if (event != null && event != f['event'] && spec.pipeline.conditional) {
        final reason = spec.pipeline.blocked(
          engine.service.sync.workflowConditions,
        );
        if (reason != null) {
          if (f['status'] != reason) {
            f['status'] = reason;
            engine.changed();
          }
          continue;
        }
      }
      if (event != null && event != f['event'] && (f['retry'] ?? 0) <= now) {
        unawaited(run(f, event: event).catchError((_) {}));
        return;
      }
    }
  }

  Future<void> run(Entry f, {String? event, String? node}) async {
    if (runningChain && node == null) throw '编排正在执行';
    final String flow = f['id'], id = f['peer'];
    if (!canRun(flow)) throw '自动化已停用或授权失效';
    if (f['original'] != null) throw '备用工作流仅在主设备离线时自动接管';
    if (event != null && f['event'] == event) return;
    if (engine.busy || locks.isNotEmpty) throw '已有运行中的任务';
    final peer = engine.live(id);
    if (peer == null) throw '来源离线';
    final spec = FlowSpec.read(f['spec']), plan = spec.plan;
    if (spec.pipeline.conditional) {
      final reason = spec.pipeline.blocked(
        engine.service.sync.workflowConditions,
      );
      if (reason != null) throw reason;
    }
    if (spec.pipeline.direct && (peer.path == null || peer.path == 'relay')) {
      throw '仅允许直连时运行';
    }
    final previous = history(f).firstOrNull;
    if (previous != null &&
        !['已完成', '已撤销', '已取消'].contains(previous['state'])) {
      if (event == null && previous['state'] == '已暂停') {
        await engine.execute(previous);
      } else if (event == null) {
        throw '请先在最近任务中复核或取消未完成的任务';
      }
      return;
    }
    await engine._run(() async {
      locks.add(flow);
      final validRun = engine._reviewGuard([id]);
      engine.halted = false;
      f['status'] = '正在核对来源';
      engine.changed();
      try {
        final Entry j = {
          'kind': 'job',
          'id': _nonce(),
          'question': spec.label,
          'plan': plan.wire,
          'peers': [id],
          'state': '草稿',
          'flow': flow,
          'scheduled': ?event,
          'node': ?node,
          'rows': <Entry>[],
          'stamps': <String, String>{},
          'results': <String>[],
          'created': now,
          'index': 0,
        };
        final response = await engine.openSource(j, id);
        if (!canRun(flow) || engine.halted || engine.closed) throw '授权已失效';
        j['stamps'][id] = response['stamp'];
        final completed = {
          for (final past in history(f))
            if (['已完成', '已撤销'].contains(past['state']))
              for (final row in past['rows']) _fingerprint(row),
        };
        final hashes = <String>{
          if (spec.pipeline.unique)
            for (final past in history(f))
              if (past['state'] == '已完成')
                for (final row in past['rows']) row['hash'] as String,
        };
        final rows = <Entry>[];
        for (final r in List<Entry>.from(response['rows'])) {
          if (!_validTaskRow(r)) throw '无效清单';
          if (spec.action != 'duplicates' &&
              completed.contains(_fingerprint(r))) {
            continue;
          }
          if (!spec.pipeline.matches(r) ||
              spec.pipeline.unique && !hashes.add(r['hash'])) {
            continue;
          }
          rows.add({...r, 'peer': id});
          if (rows.length >= spec.pipeline.capacity) break;
        }
        if (spec.action == 'summary' && rows.length > 10) {
          throw '摘要超过 10 项，请缩小文件名范围';
        }
        if (rows.isEmpty) {
          f.remove('lastJob');
          f['status'] = '没有新增文件，已跳过';
        } else {
          if (!validRun() || !canRun(flow)) throw '授权已失效';
          engine._reviews[j] = validRun;
          if (spec.pipeline.review) j['review'] = true;
          await engine._confirm(j, rows, false);
          if (!engine.closed && valid(f)) {
            f['status'] = '${j["state"]} · ${rows.length} 项';
          }
        }
        if (event != null) f['event'] = event;
        f.remove('retry');
        f['last'] = now;
      } catch (e) {
        if (valid(f)) f['status'] = taskProblem(e);
        f['retry'] = now + 30000;
        if (e == '工作流授权失效') await disable(f);
        rethrow;
      } finally {
        locks.remove(flow);
        if (!engine.closed) await engine.save(f);
      }
    });
  }
}
