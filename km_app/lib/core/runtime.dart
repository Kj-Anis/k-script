/// Everything a pipeline step needs that is not the network: time, sleeping,
/// logging and cancellation. Tests substitute a fake sleeper and clock.
library;

import 'clock.dart';
import 'cancellation.dart';
import 'sleeper.dart';

/// One log line, already prefixed by the caller.
typedef LogSink = void Function(String message);

/// How long a single `sleep` slice may be; cancellation is checked between
/// slices, so a stop request is noticed within about a second.
const Duration _sleepSlice = Duration(seconds: 1);

class RunRuntime {
  RunRuntime({
    required this.clock,
    required this.sleeper,
    required this.cancellation,
    required this.log,
  });

  final Clock clock;
  final Sleeper sleeper;
  final CancellationToken cancellation;
  final LogSink log;

  DateTime nowUtc() => clock.nowUtc();

  bool get isCancelled => cancellation.isCancelled;

  void throwIfCancelled() => cancellation.throwIfCancelled();

  /// Sleep in small slices so Stop stays responsive; a fake sleeper makes this
  /// deterministic in tests.
  Future<void> sleep(Duration total) async {
    var remaining = total;
    while (remaining > Duration.zero) {
      throwIfCancelled();
      final slice = remaining > _sleepSlice ? _sleepSlice : remaining;
      await sleeper.sleep(slice);
      remaining -= slice;
    }
    throwIfCancelled();
  }

  /// A copy with a different log prefix, sharing clock and cancellation.
  RunRuntime withLog(LogSink sink) => RunRuntime(
        clock: clock,
        sleeper: sleeper,
        cancellation: cancellation,
        log: sink,
      );
}
