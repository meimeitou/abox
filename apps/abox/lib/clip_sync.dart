part of 'clipboard.dart';

/// Observe versions without reading the pre-grant clipboard. A remote write
/// is remembered before invoking native code so it cannot start another push.
class ClipSync {
  ClipSync(this.book);
  final Conversations book;
  static const channel = MethodChannel('abox/clipboard');
  Lan? lan;
  int? _version;
  String? _last;
  bool _busy = false, closed = false;
  String _scope = '';
  int _serial = 0;
  final _manual = <String, String>{};
  final _offers = <String, int>{};
  Map<String, String> targets() {
    if (closed || book.loading || book.storageUnavailable || lan == null) {
      return {};
    }
    return {
      for (final p in lan!.read().peers)
        if (p.trusted &&
            p.connected &&
            p.clipboard != 'block' &&
            book.tools.canSync(p.id, p.session))
          p.id: p.session,
    };
  }

  Future<Json> state() async =>
      await channel.invokeMapMethod<String, dynamic>('state') ?? {};
  static bool safe(String text) =>
      text.trim().isNotEmpty &&
      !sensitiveText(text) &&
      utf8.encode(text).length <= 65536;
  void pulled(String peer, String text) {
    _last = text;
    if (safe(text) && (book.info.history || targets().containsKey(peer))) {
      book.info.add(text, peer: peer, clip: true);
    }
  }

  Future<void> tick() async {
    if (closed || _busy || book.loading || book.storageUnavailable) return;
    _busy = true;
    try {
      final live = targets();
      _offers.removeWhere((k, v) => !live.containsValue(k));
      final scope = '${book.info.history}/${live.values.join(",")}';
      if (live.isEmpty && !book.info.history) {
        _version = null;
        _last = null;
        _scope = '';
        return;
      }
      final s = await state();
      if (closed) return;
      if (s['ready'] != true || s['locked'] == true) {
        _version = null;
        return;
      }
      final v = s['version'] as int;
      final before = _version;
      _version = v;
      final reset = scope != _scope;
      _scope = scope;
      if (reset || before == null || before == v || s['mirrored'] == true) {
        return;
      }
      final data = await channel.invokeMapMethod<String, dynamic>('read');
      if (closed || data?['status'] != 'text') return;
      final text = data!['text'] as String;
      if (!safe(text) || text == _last) return;
      final after = await state();
      if (closed || after['ready'] != true || after['version'] != v) return;
      final still = targets();
      live.removeWhere((peer, session) => still[peer] != session);
      if (!book.info.history && live.isEmpty) return;
      // Device Hub and Android emulator clipboard bridges can copy a mobile
      // value to the host before its authenticated push arrives. Let that
      // push win, and never publish a superseded host version.
      if (Platform.isMacOS && live.isNotEmpty) {
        unawaited(_settleHost(text, v, live));
        return;
      }
      _last = text;
      book.info.add(text, clip: true);
      for (final entry in live.entries) {
        send(entry.key, entry.value, text);
      }
    } catch (_) {
      _version = null;
    } finally {
      _busy = false;
    }
  }

  Future<void> _settleHost(
    String text,
    int version,
    Map<String, String> live,
  ) async {
    await Future<void>.delayed(const Duration(milliseconds: 950));
    if (closed || _last == text || _version != version) return;
    try {
      final now = await state();
      if (closed ||
          now['ready'] != true ||
          now['version'] != version ||
          _last == text) {
        return;
      }
      final current = targets();
      live.removeWhere((peer, epoch) => current[peer] != epoch);
      if (!book.info.history && live.isEmpty) return;
      _last = text;
      book.info.add(text, clip: true);
      for (final entry in live.entries) {
        send(entry.key, entry.value, text);
      }
    } catch (_) {
      return;
    }
  }

  bool send(String peer, String session, String text, {bool manual = false}) {
    if (!safe(text) || targets()[peer] != session) return false;
    final id = (++_serial).toString();
    final ok = lan!.clip({
      'op': 'share',
      'peer': peer,
      'session': session,
      'id': id,
      'text': text,
    });
    if (ok && manual) _manual[id] = text;
    return ok;
  }

  void sent(Json event, void Function(String) message) {
    final text = _manual.remove(event['id']);
    final ok = event['ok'] == true;
    if (text != null) {
      if (ok) book.info.add(text, peer: event['peer'], outgoing: true);
      message(ok ? '对端已接收' : '未送达，请检查双端授权与前台状态');
    }
    book.audit(ToolSpec.clipboard, event['peer'], ok ? '同步成功' : '对端未接收');
  }

  Future<void> incoming(Lan service, Json event) async {
    final peer = event['peer'] as String;
    final session = event['session'] as String;
    bool valid() => !closed && lan == service && targets()[peer] == session;
    bool ok = false;
    bool writing = false;
    try {
      if (!valid()) return;
      final s = await state();
      if (!valid() || s['ready'] != true || s['locked'] == true) return;
      final v = s['version'] as int;
      if (event['outgoing'] == true) {
        ok = true;
        return;
      }
      final text = event['text'] as String?;
      if (text == null) {
        _offers[session] = v;
        ok = true;
        return;
      }
      if (!safe(text)) return;
      final original = _offers.remove(session);
      if (original == null) return;
      if (original != v) {
        // A platform mirror may have delivered this exact value already.
        // Never overwrite an unrelated copy made during the handshake.
        final current = await channel.invokeMapMethod<String, dynamic>('read');
        if (!valid() || current?['text'] != text) return;
        _last = text;
        book.info.add(text, peer: peer, clip: true);
        book.audit(ToolSpec.clipboard, peer, '已同步到本机');
        ok = true;
        return;
      }
      for (int attempt = 0; attempt < 10 && _busy; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      if (_busy || !valid()) return;
      _busy = writing = true;
      _last = text;
      ok =
          await channel.invokeMethod<bool>('write', {
            'text': text,
            'version': v,
          }) ==
          true;
      if (ok && valid()) {
        book.info.add(text, peer: peer, clip: true);
        book.audit(ToolSpec.clipboard, peer, '已同步到本机');
      }
    } catch (_) {
      ok = false;
    } finally {
      if (writing) _busy = false;
      if (!closed && lan == service) {
        service.clip({'op': 'confirm', 'id': event['id'], 'ok': ok});
      }
    }
  }
}
