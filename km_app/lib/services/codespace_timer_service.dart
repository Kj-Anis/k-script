/// Independent per-account one-shot timers.
///
/// Each account gets its own [Timer] as soon as its codespace is entered. When
/// a timer fires its callback runs asynchronously, so a stop on one account
/// never stalls the deploy pass or the timer of another account.
library;

import 'dart:async';

import '../core/clock.dart';
import '../core/runtime.dart';
import '../models/account.dart';

typedef CodespaceTimerFactory = Timer Function(
  Duration duration,
  void Function() callback,
);

class CodespaceTimerTask {
  const CodespaceTimerTask({
    required this.id,
    required this.account,
    required this.codespace,
    required this.due,
  });

  /// Usually the fleet row id; unique for one scheduled account timer.
  final String id;
  final Account account;
  final String codespace;
  final DateTime due;
}

class CodespaceTimerService {
  CodespaceTimerService({
    required this.clock,
    required this.log,
    CodespaceTimerFactory? timerFactory,
  }) : _timerFactory = timerFactory ?? Timer.new;

  final Clock clock;
  final LogSink log;
  final CodespaceTimerFactory _timerFactory;

  final Map<String, _TimerEntry> _entries = <String, _TimerEntry>{};

  /// Number of timers waiting or callbacks currently running.
  int get pending => _entries.length;

  bool isScheduled(String id) => _entries.containsKey(id);

  /// Schedule (or replace) the timer for [id].
  ///
  /// [due] is an absolute UTC instant, normally `enteredAt + 40 min`. The
  /// callback runs on its own async chain when the timer expires.
  void schedule({
    required String id,
    required Account account,
    required String codespace,
    required DateTime due,
    required Future<void> Function() onExpired,
  }) {
    cancel(id);
    var wait = due.difference(clock.nowUtc());
    if (wait.isNegative) {
      wait = Duration.zero;
    }
    final entry = _TimerEntry(
      id: id,
      account: account,
      codespace: codespace,
      due: due,
      onExpired: onExpired,
    );
    _entries[id] = entry;
    entry.timer = _timerFactory(wait, () {
      unawaited(_fire(entry));
    });
    log('${account.label}: codespace timer set for $codespace at '
        '${formatClock(due.toLocal())} '
        '(in ${wait.inMinutes < 0 ? 0 : wait.inMinutes} min).');
  }

  Future<void> _fire(_TimerEntry entry) async {
    if (entry.fired || !identical(_entries[entry.id], entry)) {
      return;
    }
    entry.fired = true;
    log('${entry.account.label}: codespace timer expired for '
        '${entry.codespace}.');
    try {
      await entry.onExpired();
    } on Object catch (error) {
      log('${entry.account.label}: timer task for ${entry.codespace} failed: '
          '$error');
    } finally {
      if (identical(_entries[entry.id], entry)) {
        _entries.remove(entry.id);
      }
      if (!entry.done.isCompleted) {
        entry.done.complete();
      }
    }
  }

  /// Cancel one waiting timer. A timer whose callback is already running is
  /// left to finish.
  void cancel(String id) {
    final entry = _entries[id];
    if (entry == null || entry.fired) {
      return;
    }
    entry.timer?.cancel();
    _entries.remove(id);
    if (!entry.done.isCompleted) {
      entry.done.complete();
    }
  }

  /// Cancel all waiting timers (used when a run is stopped). Callbacks that
  /// already started are not interrupted.
  void cancelAll() {
    for (final entry in _entries.values.toList()) {
      cancel(entry.id);
    }
  }

  /// Wait until every scheduled timer has fired and its callback finished.
  Future<void> waitForIdle() async {
    while (_entries.isNotEmpty) {
      final pending = <Future<void>>[];
      for (final entry in _entries.values) {
        if (!entry.done.isCompleted) {
          pending.add(entry.done.future);
        }
      }
      if (pending.isEmpty) {
        break;
      }
      await Future.any(pending);
    }
  }
}

class _TimerEntry {
  _TimerEntry({
    required this.id,
    required this.account,
    required this.codespace,
    required this.due,
    required this.onExpired,
  });

  final String id;
  final Account account;
  final String codespace;
  final DateTime due;
  final Future<void> Function() onExpired;
  final Completer<void> done = Completer<void>();
  Timer? timer;
  bool fired = false;
}
