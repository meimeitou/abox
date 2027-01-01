import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';
import 'lan.dart';
import 'windows_clipboard.dart';
import 'directories.dart';
import 'conversations.dart';
import 'tool_registry.dart';
import 'tool_approval.dart';
import 'sensitive.dart';
export 'sensitive.dart';
part 'clip_sync.dart';
part 'clipboard_transfer.dart';

const _errors = {
  'denied': '对方或系统已拒绝访问',
  'empty': '对方剪贴板没有可用的纯文本',
  'large': '文本超过 64 KiB',
  'locked': '请解锁对方设备并打开 ABox',
  'sensitive': '已拦截敏感内容',
  'expired': '请求已超时',
  'busy': '对方正忙，请稍后重试',
  'unsupported': '对方未响应，请打开对方的 ABox 或检查版本',
  'failed': '剪贴板暂不可用，请重新获取',
};

class ClipboardController {
  ClipboardController(
    this.directories,
    this.context,
    this.changed,
    this.message,
    this.sync,
  ) {
    sync.lan = lan;
    directories.onClipboardWrite = _receiveWrite;
    if (Platform.isMacOS) {
      _native.setMethodCallHandler((call) async {
        if (call.method != 'pull' || _closed) return;
        final target =
            call.arguments as String? ??
            _last ??
            (_online.length == 1 ? _online.keys.first : null);
        if (target == null || !_online.containsKey(target)) {
          await _native.invokeMethod<void>('activate');
          message('请先选择一台在线设备');
          return;
        }
        await fetch(target);
      });
    }
  }
  static final MethodChannel _native = Platform.isWindows
      ? const WindowsClipboard()
      : const MethodChannel('abox/clipboard');
  static bool get supported =>
      Platform.isMacOS ||
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.isWindows;
  final DirectoryService directories;
  final _writes = <String, _ClipboardWrite>{};
  Completer<String>? _receipt;
  String? _readSession;
  bool _committing = false;
  final ClipSync sync;
  Lan get lan => directories.lan;
  final BuildContext context;
  final VoidCallback changed;
  final void Function(String) message;
  bool _closed = false;
  bool _background = false;
  Map<String, String> _online = {};
  String? _last, _request, _offer, peer;
  String status = '';
  int? _version;
  final _notice = TopNotice();
  Timer? _deadline;
  DialogRoute<bool>? _asking;
  DialogRoute<bool>? _overwrite;
  bool get pending => _request != null;

  void peers(List<Peer> peers) {
    if (_closed) return;
    final next = {
      for (final p in peers)
        if (p.connected && p.trusted && p.session.isNotEmpty) p.id: p.session,
    };
    final menuChanged = _online.keys.join() != next.keys.join();
    _online = next;
    if (Platform.isMacOS && menuChanged) {
      _native.invokeMethod<void>('menu', next.keys.toList());
    }
    if (pending && next[peer] != _readSession) cancel('设备连接已变化');
  }

  bool _currentRead(String id) {
    final session = _readSession;
    if (session == null || sync.book.loading || sync.book.storageUnavailable) {
      return false;
    }
    if (_receipt != null) return _canUse(id, session);
    // A manual pull must also belong to the session selected by the user.
    return lan.read().peers.any(
      (p) => p.id == id && p.trusted && p.connected && p.session == session,
    );
  }

  void _remove(DialogRoute<bool>? route) {
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  void _endOffer() {
    _offer = null;
    _remove(_asking);
    _asking = null;
    if (Platform.isAndroid) _native.invokeMethod<void>('dismiss');
  }

  void dispose() {
    _notice.close();
    directories.onClipboardWrite = null;
    sync.lan = null;
    _closed = true;
    if (_background) _native.invokeMethod<bool>('background', false);
    _endOffer();
    cancel('');
    if (Platform.isMacOS) {
      _native.setMethodCallHandler(null);
      _native.invokeMethod<void>('menu', <String>[]);
    }
  }

  void cancel([String reason = '已取消']) {
    if (pending) lan.clip({'op': 'cancel', 'id': _request});
    _finish(reason.isEmpty && _receipt != null ? '已取消' : reason);
  }

  void _finish(String text) {
    _receipt?.complete(text.isEmpty && _closed ? '设备已断开' : text);
    _receipt = null;
    _readSession = null;
    _request = null;
    _deadline?.cancel();
    _remove(_overwrite);
    _overwrite = null;
    status = text;
    if (!_closed) changed();
  }

  Future<Map<String, dynamic>> _state() async =>
      await _native.invokeMapMethod<String, dynamic>('state') ?? {};

  Future<String> fetchReceipt(Peer target) {
    if (pending ||
        _committing ||
        _closed ||
        _online[target.id] != target.session ||
        !_canUse(target.id, target.session)) {
      return Future.value('设备繁忙、连接已变化或剪贴板权限已关闭');
    }
    final result = _receipt = Completer<String>();
    unawaited(fetch(target.id));
    return result.future;
  }

  Future<void> fetch(String target) async {
    if (_closed || _committing || !_online.containsKey(target)) return;
    _notice.close();
    if (pending) cancel();
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    _request = id;
    _readSession = _online[target];
    _last = peer = target;
    status = '正在获取…';
    changed();
    _deadline = Timer(const Duration(seconds: 30), () {
      if (_request == id) cancel('请求已超时');
    });
    try {
      final state = await _state();
      if (_request != id) return;
      if (state['ready'] != true) {
        _finish('请解锁并打开 ABox');
        return;
      }
      _version = state['version'] as int;
      if (!_currentRead(target)) {
        _finish('设备权限或连接已变化');
        return;
      }
      if (!lan.clip({'op': 'fetch', 'peer': target, 'id': id})) {
        _finish('无法请求，请重试');
      }
    } catch (_) {
      if (_request == id) _finish('本机剪贴板暂不可用');
    }
  }

  void handleEvent(Map<String, dynamic> event) {
    if (_closed) return;
    final id = event['id'] as String;
    switch (event['kind']) {
      case 'sync':
        unawaited(sync.incoming(lan, event));
      case 'sent':
        sync.sent(event, message);
      case 'ask':
        if (_committing) {
          lan.clip({
            'op': 'reply',
            'id': id,
            'reply': {'status': 'busy'},
          });
          return;
        }
        _offer = id;
        unawaited(
          _provide(id, event['peer'] as String, event['policy'] == 'allow'),
        );
      case 'end':
        if (_offer == id) _endOffer();
      case 'waiting':
        if (id == _request) {
          status = '等待对方授权，请在对方设备打开 ABox';
          changed();
        }
      case 'result':
        if (id == _request) {
          unawaited(_apply(id, event['reply'] as Map<String, dynamic>));
        }
    }
  }

  bool _active(String id) =>
      !_closed && _offer == id && lan.clip({'op': 'check', 'id': id});

  Future<bool> _confirm(
    String title,
    String body,
    String button, {
    bool incoming = true,
  }) async {
    final route = DialogRoute<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(incoming ? '拒绝' : '取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(button),
          ),
        ],
      ),
    );
    if (incoming) {
      _asking = route;
    } else {
      _overwrite = route;
    }
    final answer = await Navigator.of(context).push(route);
    return answer == true;
  }

  Future<void> _provide(String id, String sender, bool automatic) async {
    var reply = <String, dynamic>{'status': 'denied'};
    try {
      final book = sync.book;
      final tools = book.tools;
      Peer? source() => lan
          .read()
          .peers
          .where(
            (p) =>
                p.trusted &&
                p.connected &&
                p.id == sender &&
                p.session.isNotEmpty &&
                p.clipboard != 'block',
          )
          .firstOrNull;
      final session = source()?.session;
      if (session == null) return;
      bool valid() =>
          _active(id) &&
          !book.loading &&
          !book.storageUnavailable &&
          tools.access(ToolSpec.clipboard, sender) != Access.deny &&
          source()?.session == session;
      if (!valid()) return;
      var state = await _state();
      if (!_active(id)) return;
      if (state['locked'] == true) {
        reply = {'status': 'locked'};
        return;
      }
      if (Platform.isAndroid && state['ready'] != true) {
        automatic = false;
        await _native.invokeMethod<bool>('notify');
        while (_active(id) && state['ready'] != true) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (!_active(id)) return;
          state = await _state();
          if (state['locked'] == true) {
            reply = {'status': 'locked'};
            return;
          }
        }
        if (!_active(id)) return;
        await _native.invokeMethod<void>('dismiss');
      }
      if (!_active(id)) return;
      final label = DeviceNames.text(sender);
      final byPolicy = !automatic && tools.allGranted(sender, session);
      bool permitted() =>
          valid() && (!byPolicy || tools.allGranted(sender, session));
      if (!automatic && !byPolicy) {
        if (Platform.isMacOS) await _native.invokeMethod<void>('activate');
        if (!_active(id) ||
            !await _confirm(
              '允许获取剪贴板？',
              '$label 请求读取本机当前的纯文本。请确保没有密码、验证码或其他隐私内容。',
              '允许一次',
            )) {
          return;
        }
      }
      if (!permitted()) return;
      final value = await _native.invokeMapMethod<String, dynamic>('read');
      if (!permitted() || value == null) return;
      if (value['status'] == 'text') {
        final text = value['text'] as String;
        if (text.isEmpty || utf8.encode(text).length > 65536) {
          reply = {'status': 'large'};
          return;
        }
        if (sensitiveText(text)) {
          reply = {'status': 'sensitive'};
          if (Platform.isMacOS) await _native.invokeMethod<void>('activate');
          if (!_active(id) ||
              !await _confirm(
                '可能包含敏感信息',
                '检测到可能的验证码或凭据。确认要将这条文本发送给 $label 吗？',
                '仍然发送',
              )) {
            return;
          }
          if (!_active(id)) return;
          final again = await _native.invokeMapMethod<String, dynamic>('read');
          if (again?['text'] != text) return;
        }
      }
      if (permitted()) reply = value;
    } catch (_) {
      reply = {'status': 'failed'};
    } finally {
      if (_offer == id) {
        if (_active(id)) lan.clip({'op': 'reply', 'id': id, 'reply': reply});
        _endOffer();
      }
    }
  }

  Future<void> _apply(String id, Map<String, dynamic> reply) async {
    try {
      if (reply['status'] != 'text') {
        _finish(_errors[reply['status']] ?? '请求失败');
        return;
      }
      final value = reply['text'] as String;
      var state = await _state();
      if (_request != id) return;
      if (state['locked'] == true) {
        _finish('设备已锁定，获取已取消');
        return;
      }
      if (state['ready'] != true || state['version'] != _version) {
        if (!await _confirm(
          '收到远端文本',
          '焦点或本机剪贴板已变化，是否覆盖当前内容？',
          '复制到本机',
          incoming: false,
        )) {
          if (_request == id) _finish('已保留本机剪贴板');
          return;
        }
        if (_request != id) return;
        state = await _state();
      }
      if (_request != id) return;
      if (state['ready'] != true || !_currentRead(peer!)) {
        _finish('设备不可用，未复制');
        return;
      }
      final ok = await _native.invokeMethod<bool>('write', {
        'text': value,
        'version': state['version'],
      });
      if (_request != id) return;
      if (ok == true) {
        sync.pulled(peer!, value);
        _finish('');
        if (!_closed && context.mounted) {
          _notice.show(
            context,
            '已复制 · ${utf8.encode(value).length} 字节，可直接粘贴',
            icon: Icons.check_circle_outline,
          );
        }
      } else {
        const result = '本机剪贴板已变化或无法写入，请重试';
        _finish(result);
        message(result);
      }
    } catch (_) {
      if (_request == id) _finish('本机剪贴板写入失败');
    }
  }

  Future<void> settings(Peer p) async {
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('向 ${p.cardName} 提供剪贴板'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 12),
            child: Text('仅提供纯文本。免确认允许这台设备在已连接时主动读取，包括跨网连接。敏感内容检测可能漏判。'),
          ),
          for (final item in const {
            'ask': '每次询问',
            'allow': '解锁时允许普通文本',
            'block': '禁止访问',
          }.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, item.key),
              child: Row(
                children: [
                  Icon(
                    p.clipboard == item.key
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  const SizedBox(width: 12),
                  Flexible(child: Text(item.value)),
                ],
              ),
            ),
          if (Platform.isAndroid) ...[
            SimpleDialogOption(
              onPressed: () async {
                Navigator.pop(ctx);
                try {
                  final want = !_background;
                  _background =
                      await _native.invokeMethod<bool>('background', want) ==
                      true;
                  if (_closed) return;
                  message(
                    _background
                        ? '本次连接已启用后台提醒，关闭设备连接时停止'
                        : want
                        ? '请先允许通知并确保应用在前台'
                        : '已停止保持后台连接',
                  );
                } catch (_) {
                  if (!_closed) message('系统暂不允许后台连接');
                }
              },
              child: Text(_background ? '停止保持后台连接' : '本次保持后台连接（可能增加耗电）'),
            ),
            SimpleDialogOption(
              onPressed: () async {
                Navigator.pop(ctx);
                final ok = await _native.invokeMethod<bool>('permission');
                if (!_closed) {
                  message(ok == true ? '通知已开启' : '请在系统中允许 ABox 通知，后台请求才会提醒');
                }
              },
              child: const Text('允许后台请求通知'),
            ),
          ],
        ],
      ),
    );
    if (_closed || selected == null) return;
    if (selected == 'block' &&
        sync.book.tools.access(ToolSpec.clipboard, p.id) == Access.session) {
      sync.book.tools.set(ToolSpec.clipboard, p.id, Access.ask);
    }
    if (!lan.clip({'op': 'policy', 'peer': p.id, 'policy': selected})) {
      message('无法更新剪贴板权限');
    }
  }
}
