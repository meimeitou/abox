/// Serializes confirmation, journal writes and execution for one file engine.
/// A nested operation is part of the caller's run and must not release its lane.
class TaskLane {
  bool _busy = false;
  bool get busy => _busy;

  Future<T> run<T>(Future<T> Function() work) async {
    if (_busy) throw StateError('已有运行中的任务');
    _busy = true;
    try {
      return await work();
    } finally {
      _busy = false;
    }
  }
}
