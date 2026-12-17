/// What one successful pipeline pass reports back to the caller.
library;

class PipelineResult {
  const PipelineResult({
    required this.ok,
    this.enteredAt,
    this.codespace = '',
    this.url = '',
  });

  final bool ok;

  /// When the codespace became `available`; the round queues
  /// `enteredAt + stopDelay`.
  final DateTime? enteredAt;
  final String codespace;
  final String url;
}
