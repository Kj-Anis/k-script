/// Stops one GitHub codespace with that account's token.
///
/// Kept separate from [CodespaceTimerService] so stopping one account never
/// blocks the timers or the pipeline of another account.
library;

import '../core/runtime.dart';
import '../models/account.dart';
import 'codespace_api.dart';

class CodespaceStopResult {
  const CodespaceStopResult({
    required this.ok,
    required this.attempts,
    this.error = '',
  });

  final bool ok;
  final int attempts;
  final String error;
}

class CodespaceStopService {
  CodespaceStopService({
    required this.api,
    this.maxAttempts = 3,
    this.retryDelay = const Duration(seconds: 15),
    Future<void> Function(Duration duration)? wait,
  }) : _wait = wait ?? ((duration) => Future<void>.delayed(duration));

  final CodespaceApi api;
  final int maxAttempts;
  final Duration retryDelay;
  final Future<void> Function(Duration duration) _wait;

  /// Stop [codespace] using [account]'s own GitHub token.
  ///
  /// A failed stop is retried a few times so a transient GitHub/network error
  /// does not leave the codespace running for the rest of the day. Each call
  /// is independent: callers can run many of these at the same time.
  Future<CodespaceStopResult> stop(
    Account account,
    String codespace, {
    LogSink? log,
  }) async {
    Object? lastError;
    final attempts = maxAttempts < 1 ? 1 : maxAttempts;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      try {
        await api.stopCodespace(account.token, codespace);
        if (attempt > 1) {
          log?.call('${account.label}: stopped $codespace on attempt '
              '$attempt/$attempts.');
        }
        return CodespaceStopResult(ok: true, attempts: attempt);
      } on Object catch (error) {
        lastError = error;
        if (attempt < attempts) {
          log?.call('${account.label}: could not stop $codespace '
              '(attempt $attempt/$attempts): $error; retrying ...');
          await _wait(retryDelay);
        }
      }
    }
    return CodespaceStopResult(
      ok: false,
      attempts: attempts,
      error: lastError == null ? 'stop failed' : '$lastError',
    );
  }
}
