/// A rolling worker pool with spaced starts, the Dart equivalent of
/// `iter_jobs()` in `cli/codespaces_cli.py`.
///
/// At most `workers` jobs run at once; the first starts immediately and every
/// following start waits a random time from `gap` after the previous one, so
/// three accounts never hit GitHub in the same second. Events arrive in
/// completion order and a job failure is reported as an event, never thrown.
library;

import 'dart:async';
import 'dart:math';

import 'runtime.dart';

import '../models/gap.dart';

class PoolEvent<T> {
  const PoolEvent.done(this.index, T this.value) : error = null;

  const PoolEvent.failed(this.index, Object this.error) : value = null;

  final int index;
  final T? value;
  final Object? error;

  bool get isError => error != null;
}

/// Runs [jobs] and yields each finished one.
///
/// Cancellation ends the stream with [CancelledException] from `runtime.sleep`
/// as soon as a start is due; running jobs are not aborted by the stream.
Stream<PoolEvent<T>> runPool<T>(
  List<Future<T> Function()> jobs, {
  required int workers,
  required Gap gap,
  required RunRuntime runtime,
  Random? random,
}) async* {
  final total = jobs.length;
  if (total == 0) {
    return;
  }
  final rng = random ?? Random();

  if (workers <= 1) {
    for (var index = 0; index < total; index++) {
      runtime.throwIfCancelled();
      yield await _call(index, jobs[index]);
    }
    return;
  }

  final running = <int, Future<PoolEvent<T>>>{};
  var next = 0;
  DateTime? lastStart;
  var nextGap = Duration.zero;

  while (next < total || running.isNotEmpty) {
    // Fill free slots. A start waits out the gap that follows the previous one.
    while (next < total && running.length < workers) {
      runtime.throwIfCancelled();
      if (lastStart != null) {
        final due = lastStart.add(nextGap);
        final wait = due.difference(runtime.nowUtc());
        if (wait > Duration.zero) {
          await runtime.sleep(wait);
          runtime.throwIfCancelled();
        }
      }
      final index = next++;
      lastStart = runtime.nowUtc();
      nextGap = Duration(
        milliseconds: (gap.pick(rng) * 1000).round(),
      );
      running[index] = _call(index, jobs[index]);
    }

    if (running.isEmpty) {
      continue;
    }

    final event = await Future.any(running.values);
    running.remove(event.index);
    yield event;
  }
}

Future<PoolEvent<T>> _call<T>(int index, Future<T> Function() job) async {
  try {
    return PoolEvent<T>.done(index, await job());
  } catch (error) {
    return PoolEvent<T>.failed(index, error);
  }
}
