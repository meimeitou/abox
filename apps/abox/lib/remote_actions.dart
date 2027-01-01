part of 'conversations.dart';

/// An open request is identified by the authenticated executor and an opaque
/// step id. Immutable arguments and the OS dispatch barrier live in SQLite.
extension RemoteActions on ExecutionLocation {
  static final _key = RegExp(r'^[a-zA-Z0-9_-]{16,80}$');
  static final _digest = RegExp(r'^[a-f0-9]{64}$');
  static const terminal = {
    'delivered',
    'opened',
    'saved',
    'failed',
    'revoked',
    'unknown',
    'expired',
    'cancelled',
    'interrupted',
  };
  static const labels = {
    'delivered': '文件已送达',
    'sending': '正在发送',
    'paused': '等待设备重连续传',
    'pending': '等待目标设备确认',
    'checking': '正在核对回执',
    'dispatching': '正在请求系统打开',
    'opened': '系统已接受打开请求',
    'saved': '仅保存，未打开',
    'failed': '无法打开',
    'revoked': '打开权限已关闭',
    'unknown': '打开结果待核对',
    'expired': '确认已过期',
    'cancelled': '已取消打开',
    'interrupted': '传输中断，请核对收件箱',
  };
  static String outcome(Json job) {
    final sent = job['kind'] == 'file' && job['submitted'] == true;
    return '${sent ? "已送达 · " : ""}${labels[job["state"]] ?? "处理中"}';
  }

  List<String> get localApps => [if (Platform.isIOS) '地图' else '计算器'];
  bool sharesApp(String peer) => _appPeers.contains(peer);
  void shareApp(String peer, bool enabled) {
    if (enabled) {
      _appPeers.add(peer);
    } else {
      _appPeers.remove(peer);
    }
    setOpenPolicy(peer, openPolicy(peer));
  }

  String openPolicy(String id) => policies[id] ?? 'ask';
  void setOpenPolicy(String id, String value) {
    if (!{'ask', 'deny', 'images'}.contains(value)) return;
    policies[id] = value;
    _advertised.remove(id);
    final revoked = <Json>[];
    if (value == 'deny' || !sharesApp(id)) {
      for (final job in actions.values) {
        if (job['incoming'] == true &&
            job['peer'] == id &&
            (value == 'deny' || job['kind'] == 'app') &&
            job['state'] == 'pending') {
          job['state'] = 'revoked';
          revoked.add(job);
        }
      }
    }
    unawaited(
      book.save().then((_) async {
        for (final job in revoked) {
          await _publishDecision(job);
        }
      }),
    );
  }

  static String? https(String raw) {
    final u = Uri.tryParse(raw);
    if (u == null ||
        u.scheme != 'https' ||
        u.host.isEmpty ||
        u.userInfo.isNotEmpty ||
        raw.length > 2048 ||
        !RegExp(r'^https://[a-zA-Z0-9.-]+(?::[0-9]{1,5})?(?:[/?#]|$)')
            .hasMatch(raw) ||
        RegExp(r'[\s\\\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]')
            .hasMatch(raw)) {
      return null;
    }
    return u.toString();
  }

  static bool validFile(String name) =>
      name.length <= 240 &&
      !name.startsWith('.') &&
      !RegExp(r'[/\\:\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]')
          .hasMatch(name) &&
      RegExp(r'\.(png|jpg|jpeg|pdf)$', caseSensitive: false).hasMatch(name);
  int get _now => DateTime.now().millisecondsSinceEpoch;
  bool _expired(Json j) => _now - (j['time'] as int) > 600000;
  void _room() {
    actions.removeWhere(
      (_, j) => terminal.contains(j['state']) && _now - j['time'] > 86400000,
    );
    if (actions.length >= 256) throw '任务记录已满';
  }

  Future<void> _persist() async {
    if (book._closed || book.storageUnavailable || book.loading) throw '存储不可用';
    await book.save();
    if (book.warning != null || book._closed) throw '未能保存任务';
  }

  Future<Json> receiveOpen(String peer, Json q) async {
    final String id = q['step'];
    if (!_key.hasMatch(id)) throw '任务标识无效';
    final token = 'in/$peer/$id';
    final j = actions[token];
    if (j != null) {
      if (q['op'] == 'openRequest' &&
          ['kind', 'value', 'from', 'digest'].any((k) => q[k] != j[k])) {
        throw '任务参数冲突';
      }
      if (j['state'] == 'pending' && _expired(j)) {
        j['state'] = 'expired';
        await _persist();
      }
      if (q['op'] == 'openCancel' && j['state'] == 'pending') {
        j['state'] = 'cancelled';
        await _persist();
      }
      return {'state': j['state']};
    }
    if (q['op'] != 'openRequest') return {'state': 'missing'};
    final issued = q['issued'];
    if (issued is! int || issued > _now + 60000 || _now - issued > 600000) {
      return {'state': 'expired'};
    }
    final String kind = q['kind'], value = q['value'], from = q['from'];
    if (!ToolRegistry.deviceKey(from) ||
        openPolicy(peer) == 'deny' ||
        (kind == 'app' && !sharesApp(peer)) ||
        !book.tools.permitsAgent(ToolSpec.tasks, peer)) {
      return {'state': 'revoked'};
    }
    if (!switch (kind) {
      'file' =>
        validFile(value) &&
            q['digest'] is String &&
            _digest.hasMatch(q['digest']),
      'app' => localApps.contains(value),
      'link' => https(value) == value,
      _ => false,
    }) {
      throw '不支持的打开请求';
    }
    _room();
    if (actions.values
            .where(
              (r) =>
                  r['peer'] == peer &&
                  r['incoming'] == true &&
                  r['state'] == 'pending',
            )
            .length >=
        8) {
      throw '待确认请求过多';
    }
    final row = actions[token] = {
      'step': id,
      'incoming': true,
      'peer': peer,
      'kind': kind,
      'value': value,
      'from': from,
      'digest': q['digest'],
      'time': _now,
      'state': 'pending',
    };
    await _persist();
    if (_auto(row)) unawaited(decide(row, true, automatic: true));
    return {'state': row['state']};
  }

  bool _auto(Json j) {
    final p = mesh.online[j['peer']];
    return p != null &&
        p.id == j['from'] &&
        openPolicy(p.id) == 'images' &&
        j['kind'] == 'file' &&
        !j['value'].toString().toLowerCase().endsWith('.pdf') &&
        book.tools.allGranted(p.id, p.session);
  }

  Future<void> decide(Json row, bool accept, {bool automatic = false}) async {
    if (row['incoming'] != true ||
        row['state'] != 'pending' ||
        !actions.containsValue(row)) {
      return;
    }
    final String peer = row['peer'];
    final session = mesh.online[peer]?.session;
    bool live() =>
        !book._closed &&
        actions.containsValue(row) &&
        openPolicy(peer) != 'deny' &&
        (row['kind'] != 'app' || sharesApp(peer)) &&
        session != null &&
        mesh.online[peer]?.session == session &&
        book.tools.permitsAgent(ToolSpec.tasks, peer) &&
        !_expired(row) &&
        (!automatic || _auto(row));
    if (_expired(row)) {
      row['state'] = 'expired';
      await book.save();
      unawaited(_publishDecision(row));
      return;
    }
    if (!accept || !live()) {
      row['state'] = !accept
          ? (row['kind'] == 'file' ? 'saved' : 'cancelled')
          : 'revoked';
      await book.save();
      unawaited(_publishDecision(row));
      return;
    }
    row['state'] = 'dispatching';
    try {
      await _persist();
      final result = live() ? await dispatchOpen?.call(row, live) : false;
      row['state'] = result == true
          ? 'opened'
          : result == null
          ? 'pending'
          : live()
          ? 'failed'
          : 'revoked';
    } catch (_) {
      row['state'] = 'unknown';
    }
    if (!book._closed) {
      await book.save();
      unawaited(_publishDecision(row));
    }
  }

  Future<Json> beginOpen(
    String id,
    String peer,
    String from,
    String kind,
    String value, {
    String? digest,
  }) async {
    final key = 'out/$peer/$id';
    final old = actions[key];
    if (old != null) {
      if (old['value'] != value ||
          old['from'] != from ||
          old['kind'] != kind ||
          old['digest'] != digest) {
        throw '任务参数冲突';
      }
      return old;
    }
    _room();
    final row = actions[key] = {
      'step': id,
      'peer': peer,
      'from': from,
      'kind': kind,
      'value': value,
      'digest': digest,
      'time': _now,
      'state': kind == 'file' || kind == 'delivery' ? 'sending' : 'checking',
      'incoming': false,
    };
    await _persist();
    return row;
  }

  Future<void> sendOpen(Json row) async {
    if (row['submitted'] == true || terminal.contains(row['state'])) return;
    if (row['kind'] == 'delivery') {
      row['state'] = 'delivered';
      await _persist();
      return;
    }
    row['time'] = row['issued'] = _now;
    row['submitted'] = true;
    row['state'] = 'checking';
    // Prevent a watchdog status query from overtaking the initial durable write.
    final String step = row['step'];
    _checking.add(step);
    try {
      await _persist();
    } catch (_) {
      row['state'] = 'interrupted';
      row['submitted'] = false;
      rethrow;
    } finally {
      _checking.remove(step);
    }
    await _query(row, first: true);
  }

  Future<void> _query(Json j, {bool first = false}) async {
    final String id = j['step'];
    final peer = mesh.online[j['peer']];
    if (peer == null || !_checking.add(id)) return;
    try {
      if (first && j['cancel'] == true) {
        j['state'] = 'cancelled';
        await _persist();
        return;
      }
      final r = await mesh.call(peer, {
        'op': first
            ? 'openRequest'
            : j['cancel'] == true
            ? 'openCancel'
            : 'openStatus',
        'step': id,
        if (first)
          for (final k in ['kind', 'from', 'value', 'digest', 'issued'])
            k: j[k],
      });
      final s = r['state'];
      if (terminal.contains(j['state'])) return;
      final next = s == 'missing'
          ? 'unknown'
          : s == 'dispatching'
          ? 'pending'
          : s;
      if ((terminal.contains(next) || next == 'pending') &&
          j['state'] != next) {
        j['state'] = next;
        await book.save();
      }
    } catch (_) {
      /* Never resend a possibly dispatched OS operation. */
    } finally {
      _checking.remove(id);
    }
  }

  Future<Json> onReceipt(String peer, Json message) async {
    final j = actions['out/$peer/${message["step"]}'];
    if (j == null ||
        j['submitted'] != true ||
        !terminal.contains(message['state'])) {
      return {};
    }
    if (!terminal.contains(j['state'])) {
      j['state'] = message['state'];
      await _persist();
    }
    return {'received': true};
  }

  Future<void> _publishDecision(Json j) async {
    final peer = mesh.online[j['peer']];
    if (peer == null ||
        !terminal.contains(j['state']) ||
        book.warning != null) {
      return;
    }
    try {
      await mesh.call(peer, {
        'op': 'openReceipt',
        'step': j['step'],
        'state': j['state'],
      });
    } catch (_) {
      /* Offline executors reconcile by step id. */
    }
  }

  Future<void> refreshReceipt(Json job) async {
    if (job['incoming'] != false ||
        job['state'] != 'unknown' ||
        job['submitted'] != true ||
        !actions.containsValue(job)) {
      return;
    }
    job['state'] = 'checking';
    try {
      await _query(job);
    } finally {
      if (job['state'] == 'checking') job['state'] = 'unknown';
      await book.save();
    }
  }

  Future<void> cancelOpen(Json job) async {
    if (job['incoming'] == true || terminal.contains(job['state'])) return;
    job['cancel'] = true;
    if (job['submitted'] != true) job['state'] = 'cancelled';
    await book.save();
    if (job['submitted'] == true) await _query(job);
  }

  void tickActions() {
    final now = DateTime.now();
    if (_nextCheck.isAfter(now)) return;
    _nextCheck = now.add(const Duration(seconds: 5));
    for (final j in actions.values.toList()) {
      if (terminal.contains(j['state']) ||
          j['state'] == 'sending' ||
          j['state'] == 'dispatching') {
        continue;
      }
      if (_expired(j)) {
        j['state'] = j['incoming'] == true
            ? 'expired'
            : j['submitted'] == true
            ? 'unknown'
            : 'interrupted';
        book.save();
      } else if (j['state'] == 'paused' &&
          recoverFile != null &&
          mesh.online.containsKey(j['peer']) &&
          (j['from'] == self || mesh.online.containsKey(j['from']))) {
        if (!actions.values.any((other) => other['state'] == 'sending')) {
          unawaited(recoverFile!(j));
        }
      } else if (j['incoming'] == false && j['submitted'] == true) {
        unawaited(_query(j));
      }
    }
  }
}
