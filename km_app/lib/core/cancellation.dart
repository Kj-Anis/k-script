/// Cooperative cancellation for the long running pipeline.
library;

import 'dart:async';

import 'errors.dart';

class CancellationToken {
  bool _cancelled = false;
  final Completer<void> _cancelledDone = Completer<void>();

  bool get isCancelled => _cancelled;

  Future<void> get whenCancelled => _cancelledDone.future;

  void cancel() {
    _cancelled = true;
    if (!_cancelledDone.isCompleted) {
      _cancelledDone.complete();
    }
  }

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
