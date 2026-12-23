/// A manually-driven one-shot timer factory for tests.
library;

import 'dart:async';

class ManualTimer implements Timer {
  bool _active = true;
  int _tick = 0;

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;

  void fire() {
    if (!_active) {
      return;
    }
    _active = false;
    _tick += 1;
  }

  @override
  void cancel() {
    _active = false;
  }
}

class ManualTimerEntry {
  ManualTimerEntry(this.duration, this.callback, this.timer);

  final Duration duration;
  final void Function() callback;
  final ManualTimer timer;
}

class ManualTimers {
  final List<ManualTimerEntry> items = <ManualTimerEntry>[];

  Timer create(Duration duration, void Function() callback) {
    final timer = ManualTimer();
    items.add(ManualTimerEntry(duration, callback, timer));
    return timer;
  }

  /// Fire the first still-active timer whose [duration] matches, or the first
  /// active timer when [duration] is omitted.
  bool fire({Duration? duration}) {
    for (final item in items) {
      if (!item.timer.isActive) {
        continue;
      }
      if (duration != null && item.duration != duration) {
        continue;
      }
      item.timer.fire();
      item.callback();
      return true;
    }
    return false;
  }

  int get activeCount => items.where((item) => item.timer.isActive).length;
}
