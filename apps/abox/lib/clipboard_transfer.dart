part of 'clipboard.dart';

/// A prepare only checks readiness and the OS change counter. It never
/// reads the destination. The ticket is consumed before any async work.
class _ClipboardWrite {
  _ClipboardWrite(this.ticket, this.session, this.version, this.automatic);
  final String ticket, session;
  final int version;
  final bool automatic;
  final age = Stopwatch()..start();
}

extension ClipboardTransfer on ClipboardController {
  bool _canUse(String id, String session) =>
      !_closed &&
      !sync.book.loading &&
      !sync.book.storageUnavailable &&
      session.isNotEmpty &&
      sync.book.tools.access(ToolSpec.clipboard, id) != Access.deny &&
      lan.read().peers.any(
        (p) =>
            p.id == id &&
            p.connected &&
            p.trusted &&
            p.session == session &&
            p.clipboard != 'block',
      );

  Future<String> readForTransfer() async {
    final start = await _state();
    if (start['ready'] != true || start['locked'] == true) throw '请解锁并打开 ABox';
    final value = await ClipboardController._native
        .invokeMapMethod<String, dynamic>('read');
    if ((await _state())['version'] != start['version']) throw '剪贴板已变化，请重新选择';
    final text = value?['text'];
    if (text is! String || !ClipSync.safe(text)) {
      throw '没有可发送的普通文本，已拦截空白、敏感或过长内容';
    }
    return text;
  }

  Future<void> writeOnce(
    Peer target,
    String text, {
    required Future<bool> Function() confirm,
    required bool Function() active,
  }) async {
    if (!ClipSync.safe(text)) throw '仅支持 64 KiB 内的非敏感文本';
    void check() {
      if (!active() || !_canUse(target.id, target.session)) {
        throw '已取消，设备连接或权限可能已改变';
      }
    }

    Future<Entry> request(Entry q) async {
      check();
      return directories.request(target, {
        'action': 'agent_rpc',
        'root': '',
        'path': <String>[],
        'query': jsonEncode(q),
      });
    }

    final offer = await request({'op': 'clipPrepare'});
    check();
    final token = offer['ticket'];
    if (token is! String || !RegExp('^[a-f0-9]{32}\$').hasMatch(token)) {
      throw '对方暂不支持单次写入';
    }
    if (!await confirm()) throw '已取消';
    check();
    final r = await request({
      'op': 'clipCommit',
      'ticket': token,
      'text': text,
    });
    if (r['written'] != token) throw '未收到写入回执，请检查对方剪贴板';
    sync.book.audit(ToolSpec.clipboard, target.id, '单次写入已确认');
  }

  Future<Entry> _receiveWrite(
    String id,
    String session,
    Entry q,
    bool Function() pending,
  ) async {
    final tools = sync.book.tools;
    void check() {
      if (!_canUse(id, session) || !pending()) throw '剪贴板权限或连接已改变';
    }

    check();
    if (_committing || this.pending || _offer != null) {
      throw '对方剪贴板正忙';
    }
    // Only manual writes need the shared approval dialog. A file request
    // can be under review while an already authorized peer writes once.
    void checkDialog(bool automatic) {
      if (!automatic && directories.asking) {
        throw '对方正在审批其他请求，请稍后重试';
      }
    }

    if (q['op'] == 'clipPrepare') {
      final automatic = tools.allGranted(id, session);
      checkDialog(automatic);
      final s = await _state();
      check();
      if (s['ready'] != true || s['locked'] == true || s['version'] is! int) {
        throw '请先解锁对方设备并打开 ABox';
      }
      final random = Random.secure();
      final ticket = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      _writes.removeWhere((_, v) => v.age.elapsed.inSeconds >= 60);
      _writes[id] = _ClipboardWrite(ticket, session, s['version'], automatic);
      return {'ticket': ticket};
    }
    final offer = _writes[id];
    if (offer == null ||
        offer.ticket != q['ticket'] ||
        offer.session != session ||
        offer.age.elapsed.inSeconds >= 60) {
      throw '本次请求已失效，请重新选择';
    }
    _writes.remove(id);
    checkDialog(offer.automatic);
    final text = q['text'];
    if (text is! String || !ClipSync.safe(text)) throw '不支持此剪贴板内容';
    _committing = true;
    try {
      if (!offer.automatic) {
        bool valid() =>
            context.mounted &&
            offer.age.elapsed.inSeconds < 60 &&
            _canUse(id, session) &&
            pending();
        if (!valid()) throw '本次请求已失效';
        directories.asking = true;
        try {
          final decision = await reviewTool(
            context,
            id,
            valid,
            '仅本次替换本机剪贴板中的内容。',
            null,
            null,
            '允许写入',
            false,
            false,
            '允许写入剪贴板？',
          );
          if (decision != Access.ask || !valid()) throw '对方已拒绝或请求已过期';
        } finally {
          directories.asking = false;
        }
      }
      final s = await _state();
      check();
      if (offer.automatic && !tools.allGranted(id, session)) throw '授权已撤销';
      if (offer.age.elapsed.inSeconds >= 60 ||
          s['ready'] != true ||
          s['locked'] == true ||
          s['version'] != offer.version) {
        throw '对方剪贴板或前台状态已有变化，未覆盖';
      }
      if (sync._busy || this.pending) throw '剪贴板正在使用';
      sync._busy = true;
      try {
        final ok = await ClipboardController._native.invokeMethod<bool>(
          'write',
          {'text': text, 'version': offer.version},
        );
        if (ok != true) throw '对方未写入，请重新核对';
        sync.pulled(id, text);
        tools.log(
          ApprovalRecord(
            offer.ticket,
            ToolSpec.clipboard.id,
            id,
            '已允许单次写入',
            DateTime.now().millisecondsSinceEpoch,
          ),
        );
        if (!_closed && context.mounted) {
          _notice.show(context, '已从 ${DeviceNames.text(id)} 复制');
        }
        return {'written': offer.ticket};
      } finally {
        sync._busy = false;
      }
    } finally {
      _committing = false;
    }
  }
}
