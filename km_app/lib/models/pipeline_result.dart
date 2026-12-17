/// What one pipeline pass reports back to the caller.
library;

class PipelineResult {
  const PipelineResult({
    required this.ok,
    this.enteredAt,
    this.codespace = '',
    this.url = '',
    this.error = '',
    this.status = 0,
  });

  final bool ok;

  /// When the codespace became `available`; the round queues
  /// `enteredAt + stopDelay`.
  final DateTime? enteredAt;
  final String codespace;
  final String url;

  /// The last failure, kept so the fleet can tell a lost token from a timeout.
  final String error;

  /// The HTTP status of that failure, 0 when it was not an HTTP answer.
  final int status;

  /// GitHub stopped accepting this token, or the account itself is suspended:
  /// no point retrying, and the fleet row should be parked.
  ///
  /// A 403 is only trusted when the message says so: the same status also
  /// means "missing scope" or "rate limited", which are not about the account.
  bool get suspended {
    final text = error.toLowerCase();
    if (status == 401) {
      return true;
    }
    if (status != 403 || text.contains('rate limit')) {
      return false;
    }
    return text.contains('suspend') ||
        text.contains('blocked') ||
        text.contains('disabled');
  }
}
