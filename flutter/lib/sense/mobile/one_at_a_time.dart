// Sense Remote: one refresh of the iPhone's list at a time, without losing one a person asked for.
import 'dart:async';

class SenseOneAtATime {
  Future<void>? _running;
  Future<void>? _next;

  /// Runs [job], or waits for the one that is running. With [again] a job that is already running
  /// does not count: [job] runs once more after it, however often it was asked for meanwhile.
  Future<void> run(Future<void> Function() job, {bool again = false}) {
    final running = _running;
    if (running == null) return _running = job().whenComplete(() => _running = null);
    if (!again) return running;
    return _next ??= running.catchError((Object _) {}).then((_) {
      _next = null;
      return run(job);
    });
  }
}
