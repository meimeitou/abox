import 'dart:async';
import 'dart:io';

import 'clipboard.dart';
import 'conversations.dart';
import 'directories.dart' show DirectoryService;
import 'lan.dart';

/// A single event subscription for each native handle, even on a host
/// without clipboard access. Results can arrive after cancellation.
void bindDeviceEvents(DirectoryService files, ClipboardController? clipboard) {
  final lan = files.lan;
  lan.listenEvents((event) {
    if (files.closed) return;
    final id = event['id'];
    if (id is! String) return;
    switch (event['kind']) {
      case 'listed':
        files.listed(id, event['result']);
      case 'directory':
        if (files.book.storageUnavailable || files.book.loading) {
          lan.clip({
            'op': 'serve',
            'id': id,
            'result': {'error': '本机存储不可用'},
          });
        } else {
          unawaited(files.serve(event));
        }
      default:
        if (clipboard != null) {
          clipboard.handleEvent(event);
        } else if (event['kind'] == 'ask') {
          lan.clip({
            'op': 'reply',
            'id': id,
            'reply': {'status': 'denied'},
          });
        } else if (event['kind'] == 'sync') {
          lan.clip({'op': 'confirm', 'id': id, 'ok': false});
        }
    }
  });
}

/// Serializes native starts. A late open after stop must be closed before
/// another open can acquire the same identity or register platform handlers.
class ConnectionOwner<T extends Object> {
  ConnectionOwner(this.close);
  final void Function(T) close;
  int _generation = 0;
  T? value;
  Future<T?>? _opening;
  Future<void> _drained = Future.value();

  Future<T?> start(Future<T> Function() open) {
    if (value != null) return Future.value(value);
    if (_opening != null) return _opening!;
    final generation = _generation;
    final wait = _drained;
    final future =
        () async {
          await wait;
          if (generation != _generation) return null;
          final instance = await open();
          if (generation != _generation) {
            close(instance);
            return null;
          }
          return value = instance;
        }().whenComplete(() {
          if (generation == _generation) _opening = null;
        });
    _opening = future;
    _drained = future.then<void>((_) {}, onError: (Object _) {});
    return future;
  }

  void stop() {
    _generation++;
    _opening = null;
    final old = value;
    value = null;
    if (old != null) close(old);
  }
}

/// Application lifetime. Pages only consume the current session, never own
/// the Rust handle or the timer. UI-dependent approvals are supplied at attach.
class ConnectionRuntime {
  ConnectionRuntime(this.book);
  final Conversations book;
  final _owner = ConnectionOwner<Lan>((lan) => lan.close());
  Lan? get lan => _owner.value;
  DirectoryService? _files;
  ClipboardController? _clips;
  DirectoryService? get files => _files;
  ClipboardController? get clipboard => _clips;
  Timer? _timer;
  Timer? _watcher;
  Timer? _network;
  void Function()? _refresh;
  final _burst = Stopwatch();
  bool _active = false;

  Duration get refreshDelay {
    if (_burst.isRunning && _burst.elapsed < const Duration(seconds: 3)) {
      return const Duration(milliseconds: 300);
    }
    if (_active || !book.inBackground || book.active != null) {
      return const Duration(seconds: 1);
    }
    return Duration(seconds: book.powerLimited || book.memoryLimited ? 5 : 3);
  }

  // Use a single one-shot clock. A resume can bring a slow idle tick forward.
  void _poll() {
    _timer?.cancel();
    final service = _files;
    if (service == null) return;
    try {
      _refresh?.call();
    } finally {
      if (_files == service) _timer = Timer(refreshDelay, _poll);
    }
  }

  void _watchClipboard() {
    _watcher?.cancel();
    final clips = _clips;
    if (clips == null ||
        (book.inBackground && (Platform.isAndroid || Platform.isIOS))) {
      return;
    }
    _watcher = Timer(
      book.inBackground
          ? const Duration(seconds: 3)
          : const Duration(milliseconds: 600),
      () {
        if (clips != _clips) return;
        unawaited(clips.sync.tick());
        _watchClipboard();
      },
    );
  }

  void background(bool value) {
    if (book.inBackground == value) return;
    book.inBackground = value;
    _watchClipboard();
  }

  // A single switch can generate lost, available and resume together.
  // Do not restart the node or discard a healthy session during migration.
  void networkChanged() {
    if (_files == null || _network != null) return;
    _network = Timer(const Duration(milliseconds: 250), () {
      _network = null;
      if (_files == null) return;
      lan?.retry();
      unawaited(_files!.sync.refreshConditions(force: true));
      _burst
        ..reset()
        ..start();
      _poll();
    });
  }

  Future<void> start({
    required Future<Lan> Function() open,
    required DirectoryService Function(Lan) directories,
    required ClipboardController? Function(DirectoryService) attachClipboard,
    required void Function() refresh,
    required bool syncSupported,
  }) async {
    final current = await _owner.start(open);
    if (current == null || lan != current || _files != null) return;
    try {
      final service = _files = directories(current);
      final controller = _clips = attachClipboard(service);
      bindDeviceEvents(service, controller);
      if (syncSupported) service.sync.start();
      _refresh = refresh;
      _watchClipboard();
      _burst
        ..reset()
        ..start();
      _poll();
    } catch (_) {
      stop();
      rethrow;
    }
  }

  LanState snapshot({required bool syncSupported}) {
    final service = _files!;
    final current = service.lan;
    final next = current.read();
    current.checkNearby(next);
    if (next.id.length == 64) book.execution.identify(next.id);
    book.transferring = next.transfers.any((t) => t.active);
    _active =
        book.execution.hosting ||
        book.transferring ||
        service.inFlight != 0 ||
        service.tasks.busy ||
        service.sync.plans.values.any((p) => p.busy);
    final ready = !book.loading && !book.storageUnavailable;
    final peers = ready ? next.peers : const <Peer>[];
    book.tools.sync({
      for (final p in peers)
        if (p.trusted && p.connected && p.session.isNotEmpty) p.id: p.session,
    });
    service.pending.reconcile(peers);
    _clips?.peers(peers);
    if (ready) {
      service.workspace.expire(peers);
      if (syncSupported) service.sync.connections(peers);
      service.tasks.tick(peers);
      book.agents.mesh.connections(peers, service.request);
      for (final p in book.agents.mesh.online.values) {
        book.execution.announce(p);
      }
      book.execution.tickActions();
      service.exchangeInfo(peers);
      service.library.connections(peers);
    }
    return next;
  }

  void stop() {
    _network?.cancel();
    _network = null;
    _refresh = null;
    _active = false;
    book.transferring = false;
    _burst.stop();
    _timer?.cancel();
    _watcher?.cancel();
    _timer = null;
    _watcher = null;
    final old = _files;
    final clip = _clips;
    _files = null;
    _clips = null;
    try {
      if (old != null) book.tools.sync({});
      clip?.dispose();
    } finally {
      try {
        old?.dispose();
      } finally {
        _owner.stop();
      }
    }
  }
}
