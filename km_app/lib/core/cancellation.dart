/// Cooperative cancellation for the long running pipeline.
library;

import 'errors.dart';

class CancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;

  void throwIfCancelled() {
    if (_cancelled) {
      throw const CancelledException();
    }
  }
}

class CancellationTokenSource {
  final CancellationToken token = CancellationToken();

  void cancel() => token.cancel();
}
