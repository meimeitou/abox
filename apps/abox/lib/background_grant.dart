import 'dart:async';

enum BackgroundState { idle, requesting, running, denied, expired }

/// Host confirmation is independent of the progress key. Stale replies cannot
/// release a newer task, and denial never causes a busy start loop.
class BackgroundGrant {
  BackgroundGrant(this.changed);
  final void Function() changed;
  BackgroundState state = BackgroundState.idle;
  bool get restricted =>
      state == BackgroundState.denied || state == BackgroundState.expired;
  String? _last;
  int _generation = 0;

  void reset() {
    ++_generation;
    _last = null;
    state = BackgroundState.idle;
  }

  void expire() {
    ++_generation;
    _last = null;
    state = BackgroundState.expired;
    changed();
  }

  Future<void> publish(
    bool active,
    String key,
    Future<bool?> Function() report,
  ) async {
    if (active && restricted || _last == key) return;
    _last = key;
    final epoch = ++_generation;
    if (!active) {
      state = BackgroundState.idle;
    } else if (state != BackgroundState.running) {
      state = BackgroundState.requesting;
    }
    bool granted = false;
    try {
      granted = await report().timeout(const Duration(seconds: 6)) == true;
    } catch (_) {
      if (epoch == _generation) _last = null;
    }
    if (epoch != _generation || !active) return;
    final next = granted ? BackgroundState.running : BackgroundState.denied;
    if (next != state) {
      state = next;
      changed();
    }
  }
}
