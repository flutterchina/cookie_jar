import 'dart:async';

/// A lightweight non-reentrant FIFO asynchronous mutex.
class AsyncLock {
  Future<void> _tail = Future<void>.value();

  /// Executes [action] exclusively once all previously queued actions finish.
  Future<T> synchronized<T>(FutureOr<T> Function() action) {
    final completer = Completer<void>();
    final previous = _tail;
    _tail = completer.future;

    return previous.then((_) async {
      try {
        return await action();
      } finally {
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    });
  }
}
