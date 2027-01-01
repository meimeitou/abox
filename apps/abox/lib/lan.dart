import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' show Random;

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' show MethodChannel;

import 'core.dart';
import 'agent.dart';

part 'device_names.dart';

String? localFileDigest(String path) {
  if (libraryPath.isEmpty || path.contains('\u0000')) return null;
  final lib = DynamicLibrary.open(libraryPath);
  if (!lib.providesSymbol('abox_file_sha256')) return null;
  final hash = lib
      .lookupFunction<
        Pointer<Utf8> Function(Pointer<Utf8>),
        Pointer<Utf8> Function(Pointer<Utf8>)
      >('abox_file_sha256');
  final free = lib
      .lookupFunction<
        Void Function(Pointer<Utf8>),
        void Function(Pointer<Utf8>)
      >('abox_string_free');
  final p = path.toNativeUtf8();
  try {
    final result = hash(p);
    if (result == nullptr) throw FileSystemException('无法校验文件', path);
    try {
      return result.toDartString();
    } finally {
      free(result);
    }
  } finally {
    malloc.free(p);
  }
}

// Self-reported display metadata. Never use these fields as identity or authority.
class DeviceInfo {
  const DeviceInfo(
    this.model,
    this.platform,
    this.system,
    this.app, {
    this.battery,
    this.freeBytes,
    this.powered,
    this.timestamp,
  });
  final int? battery, freeBytes, timestamp;
  final bool? powered;
  final String model, platform, system, app;
  String get summary => '$platform $system · ABox $app';

  static DeviceInfo? parse(Map data) {
    final platform = data['platform'];
    if (!const {'Android', 'iOS', 'macOS', 'Windows', 'Linux'}.contains(platform)) {
      return null;
    }
    for (final k in ['model', 'system', 'app']) {
      final v = data[k];
      if (v is! String ||
          v.length > 64 ||
          v.trim().isEmpty ||
          RegExp(r'[\x00-\x1f\x7f-\x9f\u200b-\u200f\u2028-\u202e\u2066-\u2069]')
              .hasMatch(v)) {
        return null;
      }
    }
    return DeviceInfo(
      data['model'].trim(),
      platform,
      data['system'].trim(),
      data['app'].trim(),
      battery: switch (data['battery']) {
        int b when b >= 0 && b <= 100 => b,
        _ => null,
      },
      freeBytes: switch (data['freeBytes']) {
        int b when b >= 0 => b,
        _ => null,
      },
      powered: data['powered'] is bool ? data['powered'] : null,
      timestamp: switch (data['timestamp']) {
        int v when v > 0 && v < 8640000000000000 => v,
        _ => null,
      },
    );
  }
}

class Peer {
  Peer(Map<String, dynamic> data)
    : clipboard = data['clipboard'] as String? ?? 'ask',
      id = data['id'] as String,
      code = data['code'] as String,
      initiated = data['initiated'] == true,
      direction = data['route']?['direction'] ?? 'auto',
      addresses = (data['route']?['addresses'] as List? ?? []).cast<String>(),
      nearby = data['nearby'] as bool,
      trusted = data['trusted'] as bool,
      path = data['path'] as String?,
      relayHost = data['relay_host'] as String?,
      rtt = data['rtt_ms'] as int?,
      session = data['session'] ?? '',
      connected = data['connected'] as bool;
  final String? path, relayHost;
  final String direction;
  final List<String> addresses;
  final bool initiated;
  final int? rtt;
  final String id, code, clipboard;
  final String session;
  final bool nearby, trusted, connected;
  DeviceInfo? info;
  String get modelName => info != null
      ? DeviceNames.model(info!)
      : trusted
      ? DeviceNames.models[id] ?? ''
      : '';
  String get name => DeviceNames.primary(
    alias,
    !connected && trusted && modelName.isEmpty ? '未命名设备' : modelName,
  );
  String get suffix => DeviceNames.suffix(id);
  String get cardName => '$name · $suffix';
  String get cardStatus => info == null
      ? availability
      : '$availability · ${info!.platform} ${info!.system}';
  String? alias;
  String get label => id.substring(0, 10).toUpperCase();
  String get displayName => cardName;
  String get availability => connected
      ? '在线'
      : !trusted
      ? '待配对'
      : nearby
      ? '正在连接'
      : '离线';
  String get status {
    if (connected) {
      final route = switch (path) {
        'relay' => relayHost == null ? '加密中继' : '加密中继 · $relayHost',
        'internet' => '公网直连',
        'lan' => '局域网直连',
        'direct' => 'IP 直连',
        _ => '路径确认中',
      };
      return '已连接 · $route${rtt == null ? "" : " · $rtt ms"}';
    }
    if (!nearby) return '已信任 · 离线';
    return trusted ? '已信任 · 等待对方确认或重连' : '附近设备 · 未配对';
  }
}

class LanState {
  LanState(Map<String, dynamic> data)
    : id = data['id'] as String,
      listenPort = data['listen_port'] ?? 0,
      bound = (data['bound'] as List? ?? []).cast<String>(),
      interfaces = data['interfaces'] as int,
      pairingPeer = data['pairing_peer'] as String?,
      pairingFailed = data['pairing_failed'] == true,
      relayReady = data['relay_ready'] == true,
      transfers = (data['transfers'] as List? ?? [])
          .cast<Map<String, dynamic>>()
          .map(Transfer.new)
          .toList(),
      error = data['error'] as String?,
      peers = (data['devices'] as List)
          .cast<Map<String, dynamic>>()
          .map(Peer.new)
          .toList();
  final String id;
  final int interfaces, listenPort;
  final List<String> bound;
  final bool relayReady, pairingFailed;
  final String? pairingPeer;
  final List<Transfer> transfers;
  final String? error;
  final List<Peer> peers;
}

class Transfer {
  Transfer(Map<String, dynamic> data)
    : id = data['id'] as String,
      session = data['session'] ?? '',
      peer = data['peer'] as String,
      name = data['name'] as String,
      incoming = data['incoming'] as bool,
      size = data['size'] as int,
      done = data['done'] as int,
      digest = data['digest'] ?? '',
      payload = data['payload'] ?? 0,
      parallel = data['parallel'] ?? 0,
      sources = Map<String, int>.from(data['sources'] ?? {}),
      resumed = data['resumed'] ?? 0,
      token = data['token'] ?? '',
      tree = data['tree'],
      protocol = data['protocol'] as int? ?? 0,
      bytesPerSecond = data['bytes_per_sec'] as int? ?? 0,
      elapsedMs = data['elapsed_ms'] as int? ?? 0,
      status = data['status'] as String,
      error = data['error'] as String?;
  final String session, id, peer, name, status;
  final String? error;
  final bool incoming;
  final String token, digest;
  final Map<String, dynamic>? tree;
  bool get directory => tree != null;
  String get suffix => directory ? 'tree' : 'data';
  final int resumed, payload, parallel;
  final Map<String, int> sources;
  bool get blockPull => protocol == 4 && incoming;
  String get blockSummary => [
    if (parallel > 1) '峰值 $parallel 路并行',
    if (sources.isNotEmpty) '${sources.length} 个来源',
    if (resumed > 0) '复用 ${sizeText(resumed)}',
    '接收 ${sizeText(payload)}',
  ].join(' · ');
  final int size, done, protocol, bytesPerSecond, elapsedMs;
  bool get active => const {
    'preparing',
    'waiting',
    'transferring',
    'verifying',
  }.contains(status);
  String get label => switch (status) {
    'preparing' => '正在计算文件摘要',
    'waiting' => incoming ? '等待你接收' : '等待对方接收',
    'transferring' => '传输中',
    'verifying' => '正在确认完整性',
    'complete' => incoming ? '已校验，保存在收件箱' : '对方已校验并接收',
    'skipped' => '已跳过同名目录',
    'duplicate' => '已有相同收件，未重复保存',
    'rejected' => '已拒绝',
    _ => error ?? '传输失败',
  };
}

// Both endpoints can see a nearby peer while QUIC is still backing off.
// Give it two chances to refresh its paths. A recheck affects the entire
// endpoint, so stagger the two sides and defer it during active transfers.
class NearbyRecovery {
  final _waiting = <String, ({int since, int attempts})>{};
  int _next = 0;
  bool due(LanState state, int seconds) {
    final stalled = {
      for (final p in state.peers)
        if (p.trusted &&
            p.direction != 'listen' &&
            (p.nearby || p.addresses.isNotEmpty) &&
            !p.connected)
          p.id,
    };
    _waiting.removeWhere((id, _) => !stalled.contains(id));
    for (final id in stalled) {
      _waiting.putIfAbsent(id, () => (since: seconds, attempts: 0));
    }
    if (seconds < _next || state.transfers.any((t) => t.active)) return false;
    var refresh = false;
    for (final id in stalled) {
      final item = _waiting[id]!;
      if (item.attempts >= 2) continue;
      final threshold =
          (item.attempts == 0 ? 8 : 20) + (state.id.compareTo(id) < 0 ? 0 : 4);
      if (seconds - item.since < threshold) continue;
      _waiting[id] = (since: item.since, attempts: item.attempts + 1);
      refresh = true;
    }
    if (refresh) _next = seconds + 8;
    return refresh;
  }
}

/// Explicit wire values in crates/ffi/include/abox.h.
enum Admission { accepted, busy, invalid, duplicate, closed }

class Lan implements AgentPort {
  final _recovery = NearbyRecovery();
  final _uptime = Stopwatch()..start();
  bool checkNearby(LanState snapshot) {
    if (!_recovery.due(snapshot, _uptime.elapsed.inSeconds)) return false;
    retry();
    return true;
  }

  Lan._(
    DynamicLibrary lib,
    this.path,
    bool internet,
    String? relayHost,
    bool relayOnly,
  ) {
    _admit = lib
        .lookupFunction<
          Uint8 Function(Pointer<Void>, Pointer<Uint8>, Size),
          int Function(Pointer<Void>, Pointer<Uint8>, int)
        >('abox_request_submit');
    _command = lib
        .lookupFunction<
          Bool Function(Pointer<Void>, Pointer<Uint8>, Size),
          bool Function(Pointer<Void>, Pointer<Uint8>, int)
        >('abox_clip_command');
    _listen = lib
        .lookupFunction<
          Void Function(
            Pointer<Void>,
            Pointer<NativeFunction<Void Function()>>,
          ),
          void Function(Pointer<Void>, Pointer<NativeFunction<Void Function()>>)
        >('abox_clip_listen');
    _next = lib
        .lookupFunction<
          Pointer<Utf8> Function(Pointer<Void>),
          Pointer<Utf8> Function(Pointer<Void>)
        >('abox_clip_next');
    _network = lib
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('abox_network_changed');
    _send = lib
        .lookupFunction<
          Bool Function(
            Pointer<Void>,
            Pointer<Utf8>,
            Pointer<Utf8>,
            Pointer<Utf8>,
          ),
          bool Function(
            Pointer<Void>,
            Pointer<Utf8>,
            Pointer<Utf8>,
            Pointer<Utf8>,
          )
        >('abox_send_file');
    _sendQueued = lib
        .lookupFunction<
          Bool Function(
            Pointer<Void>,
            Pointer<Utf8>,
            Pointer<Utf8>,
            Pointer<Utf8>,
            Pointer<Utf8>,
          ),
          bool Function(
            Pointer<Void>,
            Pointer<Utf8>,
            Pointer<Utf8>,
            Pointer<Utf8>,
            Pointer<Utf8>,
          )
        >('abox_send_queued_file');
    _mode = lib
        .lookupFunction<
          Bool Function(Pointer<Void>, Pointer<Utf8>, Uint8),
          bool Function(Pointer<Void>, Pointer<Utf8>, int)
        >('abox_respond_mode');
    _read = lib
        .lookupFunction<
          Pointer<Utf8> Function(Pointer<Void>),
          Pointer<Utf8> Function(Pointer<Void>)
        >('abox_lan_state');
    _free = lib
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('abox_string_free');
    _stop = lib
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('abox_lan_stop');
    _ticket = lib
        .lookupFunction<
          Bool Function(Pointer<Void>, Pointer<Utf8>),
          bool Function(Pointer<Void>, Pointer<Utf8>)
        >('abox_lan_ticket');
    _direct = lib
        .lookupFunction<
          Bool Function(Pointer<Void>, Pointer<Utf8>),
          bool Function(Pointer<Void>, Pointer<Utf8>)
        >('abox_lan_direct');
    _invite = lib
        .lookupFunction<
          Bool Function(Pointer<Void>, Pointer<Utf8>),
          bool Function(Pointer<Void>, Pointer<Utf8>)
        >('abox_lan_invite');
    _trust = lib
        .lookupFunction<
          Bool Function(Pointer<Void>, Pointer<Utf8>, Bool),
          bool Function(Pointer<Void>, Pointer<Utf8>, bool)
        >('abox_lan_trust');
    if (internet && relayHost != null) {
      if (relayHost.isEmpty || relayHost.contains('\x00')) {
        throw ArgumentError('无效的中继地址');
      }
      final start = lib
          .lookupFunction<
            Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, Bool),
            Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, bool)
          >('abox_start_private_v1');
      _handle = using(
        (arena) => start(
          path.toNativeUtf8(allocator: arena),
          relayHost.toNativeUtf8(allocator: arena),
          relayOnly,
        ),
      );
      if (_handle == nullptr) throw StateError('无法启动自建中继，请检查地址和证书配置');
    } else {
      if (relayOnly) throw ArgumentError('强制中继需要自建节点');
      final start = lib
          .lookupFunction<
            Pointer<Void> Function(Pointer<Utf8>, Bool),
            Pointer<Void> Function(Pointer<Utf8>, bool)
          >('abox_start');
      _handle = using(
        (arena) => start(path.toNativeUtf8(allocator: arena), internet),
      );
    }
    if (_handle == nullptr) throw StateError('无法启动局域网服务');
    _engine = NativeAgent.remote(lib, _handle);
  }
  static const _channel = MethodChannel('abox/lan');
  static Future<String> dataDirectory() async {
    final String? dir;
    if (Platform.isMacOS || Platform.isAndroid || Platform.isIOS) {
      dir = await _channel.invokeMethod<String>('directory');
    } else if (Platform.isWindows) {
      dir = Platform.environment['LOCALAPPDATA'];
    } else {
      dir =
          Platform.environment['XDG_DATA_HOME'] ??
          (Platform.environment['HOME'] == null
              ? null
              : "${Platform.environment['HOME']}/.local/share");
    }
    if (dir == null || dir.isEmpty) throw StateError('无法获取应用存储目录');
    return '$dir/abox';
  }

  static Future<Lan> open({
    bool internet = false,
    String? relayHost,
    bool relayOnly = false,
    void Function()? onNetworkChange,
  }) async {
    final dir = await dataDirectory();
    final lib = DynamicLibrary.open(libraryPath);
    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('multicast', true);
    }
    Lan? opened;
    try {
      final service = opened = Lan._(
        lib,
        '$dir/lan',
        internet,
        relayHost,
        relayOnly,
      );
      if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
        _channel.setMethodCallHandler((call) async {
          if (call.method == 'networkChanged' && service._handle != nullptr) {
            (onNetworkChange ?? service.retry)();
          }
        });
      }
      // The native worker publishes a default snapshot before it owns
      // the data directory. Never attach approvals or issue RPCs to it.
      final clock = Stopwatch()..start();
      while (true) {
        final snapshot = service.read();
        if (snapshot.id.isNotEmpty) return service;
        if (snapshot.error != null) throw StateError(snapshot.error!);
        if (clock.elapsed >= const Duration(seconds: 20)) {
          throw StateError('设备连接启动超时');
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    } catch (_) {
      if (opened != null) {
        opened.close();
      } else if (Platform.isAndroid) {
        await _channel.invokeMethod<void>('multicast', false);
      }
      rethrow;
    }
  }

  final String path;
  late final void Function(Pointer<Void>) _network;
  void retry() {
    if (_handle != nullptr) _network(_handle);
  }

  late final bool Function(
    Pointer<Void>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
  )
  _send;
  late final bool Function(
    Pointer<Void>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Pointer<Utf8>,
  )
  _sendQueued;
  bool sendQueued(String id, String token, String name, String queueKey) =>
      using(
        (arena) =>
            _handle != nullptr &&
            _sendQueued(
              _handle,
              id.toNativeUtf8(allocator: arena),
              token.toNativeUtf8(allocator: arena),
              name.toNativeUtf8(allocator: arena),
              queueKey.toNativeUtf8(allocator: arena),
            ),
      );
  bool send(String id, String token, String name) => using(
    (arena) => _send(
      _handle,
      id.toNativeUtf8(allocator: arena),
      token.toNativeUtf8(allocator: arena),
      name.toNativeUtf8(allocator: arena),
    ),
  );
  late final bool Function(Pointer<Void>, Pointer<Utf8>, int) _mode;
  bool resolveTree(String id, {required bool replace}) => using(
    (arena) =>
        _mode(_handle, id.toNativeUtf8(allocator: arena), replace ? 3 : 2),
  );
  bool answer(String id, bool yes) => using(
    (arena) => _mode(_handle, id.toNativeUtf8(allocator: arena), yes ? 1 : 0),
  );
  static Future<Map<String, dynamic>?> pick() =>
      _channel.invokeMapMethod<String, dynamic>('pick');
  static Future<List<Map<String, dynamic>>> pickBatch(String method) async {
    if (Platform.isWindows && method == 'pickFiles') {
      final paths = await _channel.invokeListMethod<String>('pickFilePaths');
      if (paths == null || paths.isEmpty) return [];
      final outbox = Directory('${await dataDirectory()}/lan/outbox');
      await outbox.create(recursive: true);
      final random = Random.secure();
      final staged = <File>[];
      final rows = <Map<String, dynamic>>[];
      try {
        for (final path in paths) {
          final source = File(path);
          final stat = await source.stat();
          if (stat.type != FileSystemEntityType.file ||
              await FileSystemEntity.isLink(path) ||
              stat.size > 16 << 30) {
            throw FileSystemException('文件不可用或超过 16 GiB', path);
          }
          final token = List.generate(
            16,
            (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
          ).join();
          final dest = File('${outbox.path}/$token');
          await dest.create(exclusive: true);
          staged.add(dest);
          await source.copy(dest.path);
          rows.add({
            'name': source.uri.pathSegments.last,
            'size': await dest.length(),
            'token': token,
          });
        }
        return rows;
      } catch (_) {
        for (final file in staged) {
          if (await file.exists()) await file.delete();
        }
        rethrow;
      }
    }
    final list = await _channel.invokeListMethod<Map>(method);
    return [
      for (final entry in list ?? const []) Map<String, dynamic>.from(entry),
    ];
  }

  static bool systemDocument(String name) => RegExp(
    r'\.(pdf|docx|xlsx|pptx|mp3|mp4|mov|m4a)$',
    caseSensitive: false,
  ).hasMatch(name);
  static Future<bool?> openDocument(Transfer t) => _channel.invokeMethod<bool>(
    'openDocument',
    {'id': t.id, 'ext': t.name.split('.').last.toLowerCase()},
  );

  static Future<bool?> exportFile(Transfer t) => _channel.invokeMethod<bool>(
    t.directory ? 'exportTree' : 'export',
    {'id': t.id, 'name': t.name},
  );
  late Pointer<Void> _handle;
  late final bool Function(Pointer<Void>, Pointer<Utf8>) _invite;
  late final bool Function(Pointer<Void>, Pointer<Utf8>) _ticket;
  late final bool Function(Pointer<Void>, Pointer<Utf8>) _direct;
  bool direct(Map<String, dynamic> edit) =>
      _handle != nullptr &&
      using(
        (arena) =>
            _direct(_handle, jsonEncode(edit).toNativeUtf8(allocator: arena)),
      );
  bool ticket(String command) =>
      _handle != nullptr &&
      using(
        (arena) => _ticket(_handle, command.toNativeUtf8(allocator: arena)),
      );
  bool invite(String id) =>
      using((arena) => _invite(_handle, id.toNativeUtf8(allocator: arena)));
  late final Pointer<Utf8> Function(Pointer<Void>) _read;
  late final void Function(Pointer<Utf8>) _free;
  late final void Function(Pointer<Void>) _stop;
  late final bool Function(Pointer<Void>, Pointer<Utf8>, bool) _trust;

  final deviceInfo = <String, (String, DeviceInfo)>{};
  Map<String, String> aliases = const {};
  LanState read() {
    final ptr = _read(_handle);
    if (ptr == nullptr) throw StateError('读取设备状态失败');
    try {
      final state = LanState(
        jsonDecode(ptr.toDartString()) as Map<String, dynamic>,
      );
      for (final p in state.peers) {
        p.alias = aliases[p.id];
        final record = deviceInfo[p.id];
        if (p.trusted &&
            p.connected &&
            record != null &&
            record.$1 == p.session) {
          p.info = record.$2;
        }
      }
      return state;
    } finally {
      _free(ptr);
    }
  }

  bool trust(String id, bool enabled) => using(
    (arena) => _trust(_handle, id.toNativeUtf8(allocator: arena), enabled),
  );

  late final bool Function(Pointer<Void>, Pointer<Uint8>, int) _command;
  late final Pointer<Utf8> Function(Pointer<Void>) _next;
  late final void Function(
    Pointer<Void>,
    Pointer<NativeFunction<Void Function()>>,
  )
  _listen;
  NativeCallable<Void Function()>? _listener;

  void listenEvents(void Function(Map<String, dynamic>) onEvent) {
    if (_listener != null || _handle == nullptr) throw StateError('设备事件监听不可用');
    _listener = NativeCallable<Void Function()>.listener(() {
      while (_handle != nullptr) {
        final ptr = _next(_handle);
        if (ptr == nullptr) break;
        try {
          onEvent(jsonDecode(ptr.toDartString()) as Map<String, dynamic>);
        } finally {
          _free(ptr);
        }
      }
    });
    _listen(_handle, _listener!.nativeFunction);
  }

  NativeAgent? _engine;
  bool get hasRig => _engine != null && _handle != nullptr;
  @override
  Map<String, dynamic>? agentState() => _engine?.agentState();
  @override
  bool agent(Map<String, dynamic> action) => _engine?.agent(action) ?? false;
  late final int Function(Pointer<Void>, Pointer<Uint8>, int) _admit;
  Admission submitRequest(Map<String, dynamic> action) {
    if (_handle == nullptr) return Admission.closed;
    final bytes = utf8.encode(jsonEncode(action));
    return using((arena) {
      final data = arena<Uint8>(bytes.length);
      data.asTypedList(bytes.length).setAll(0, bytes);
      final status = _admit(_handle, data, bytes.length);
      return status < Admission.values.length
          ? Admission.values[status]
          : Admission.invalid;
    });
  }

  bool clip(Map<String, dynamic> action) => _submit(_command, action);

  bool _submit(
    bool Function(Pointer<Void>, Pointer<Uint8>, int) command,
    Map<String, dynamic> action,
  ) {
    if (_handle == nullptr) return false;
    final bytes = utf8.encode(jsonEncode(action));
    return using((arena) {
      final data = arena<Uint8>(bytes.length);
      data.asTypedList(bytes.length).setAll(0, bytes);
      return command(_handle, data, bytes.length);
    });
  }

  void close() {
    if (_handle == nullptr) return;
    if (_listener != null) {
      _listen(_handle, nullptr);
      _listener!.close();
      _listener = null;
    }
    _engine?.close();
    _stop(_handle);
    _handle = nullptr;
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      _channel.setMethodCallHandler(null);
    }
    if (Platform.isAndroid) {
      _channel.invokeMethod<void>('multicast', false);
    }
  }
}

String transferRate(Transfer t) {
  final complete = t.status == 'complete';
  final direction = t.incoming ? '接收' : '发送';
  final speed = t.bytesPerSecond;
  final rate = t.elapsedMs < 500 && !complete
      ? '测速中'
      : '${sizeText(speed)}/s · ${(speed * 8 / 1000000).toStringAsFixed(2)} Mbps';
  final duration = complete
      ? ' · ${(t.elapsedMs / 1000).toStringAsFixed(2)} 秒'
      : '';
  return '${complete ? "平均" : ""}$direction $rate$duration · ${t.directory ? "ABT1" : "ABF${t.protocol}"}';
}

String sizeText(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  if (bytes >= 1073741824) {
    return '${(bytes / 1073741824).toStringAsFixed(2)} GiB';
  }
  return '${(bytes / 1048576).toStringAsFixed(2)} MiB';
}

// Call the OS association directly, without a shell command or arguments.
// The path is constructed locally from a verified receipt, never from RPC.
bool _windowsOpen(String value) {
  final open = DynamicLibrary.open('shell32.dll')
      .lookupFunction<
        IntPtr Function(
          IntPtr,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Int32,
        ),
        int Function(
          int,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          int,
        )
      >('ShellExecuteW');
  return using(
    (arena) =>
        open(
          0,
          'open'.toNativeUtf16(allocator: arena),
          value.toNativeUtf16(allocator: arena),
          nullptr,
          nullptr,
          1,
        ) >
        32,
  );
}

Future<bool> windowsOpen(
  String kind,
  String value,
  Transfer? receipt,
  String root,
  bool Function() live,
) async {
  if (!Platform.isWindows) return false;
  if (kind == 'app' && value == '计算器') {
    return live() && _windowsOpen(r'C:\Windows\System32\calc.exe');
  }
  if (kind == 'link' && value.startsWith('https://')) {
    return live() && _windowsOpen(value);
  }
  if (kind != 'file' ||
      receipt == null ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(receipt.id)) {
    return false;
  }
  final ext = receipt.name.split('.').last.toLowerCase();
  if (!{'png', 'jpg', 'jpeg', 'pdf'}.contains(ext)) return false;
  final folder = await Directory('$root/preview').create(recursive: true);
  final target = '${folder.path}/${receipt.id}.$ext';
  if (await FileSystemEntity.type(target, followLinks: false) ==
      FileSystemEntityType.link) {
    return false;
  }
  final file = await File('$root/inbox/${receipt.id}.data').copy(target);
  return live() && _windowsOpen(file.absolute.path.replaceAll('/', r'\'));
}

bool windowsForeground() {
  if (!Platform.isWindows) return false;
  final user = DynamicLibrary.open('user32.dll');
  final window = user.lookupFunction<IntPtr Function(), int Function()>(
    'GetForegroundWindow',
  )();
  if (window == 0) return false;
  final owner = user
      .lookupFunction<
        Uint32 Function(IntPtr, Pointer<Uint32>),
        int Function(int, Pointer<Uint32>)
      >('GetWindowThreadProcessId');
  return using((arena) {
    final process = arena<Uint32>();
    return owner(window, process) != 0 && process.value == pid;
  });
}
