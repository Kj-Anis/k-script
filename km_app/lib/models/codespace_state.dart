/// The `state` field GitHub reports for a codespace.
library;

enum CodespaceState {
  available('available'),
  created('created'),
  queued('queued'),
  provisioning('provisioning'),
  starting('starting'),
  rebuilding('rebuilding'),
  updating('updating'),
  exporting('exporting'),
  awaiting('awaiting'),
  shuttingDown('shuttingdown'),
  stopping('stopping'),
  shutdown('shutdown'),
  unavailable('unavailable'),
  stopped('stopped'),
  deleted('deleted'),
  failed('failed'),
  archived('archived'),
  moved('moved'),
  unknown('unknown');

  const CodespaceState(this.raw);

  final String raw;

  static CodespaceState parse(Object? value) {
    final raw = (value ?? '').toString().trim().toLowerCase();
    for (final state in CodespaceState.values) {
      if (state.raw == raw) {
        return state;
      }
    }
    return CodespaceState.unknown;
  }

  /// `shutting down` reads better than `shuttingdown` in the UI.
  String get label => this == shuttingDown ? 'shutting down' : raw;

  bool get isRunning => this == available;

  bool get isPending => const {
        CodespaceState.created,
        CodespaceState.queued,
        CodespaceState.provisioning,
        CodespaceState.starting,
        CodespaceState.rebuilding,
        CodespaceState.updating,
        CodespaceState.exporting,
        CodespaceState.awaiting,
      }.contains(this);

  bool get isShuttingDown => const {
        CodespaceState.shuttingDown,
        CodespaceState.stopping,
      }.contains(this);

  bool get isStopped => const {
        CodespaceState.shutdown,
        CodespaceState.unavailable,
        CodespaceState.stopped,
      }.contains(this);

  bool get isDead => const {
        CodespaceState.deleted,
        CodespaceState.failed,
        CodespaceState.archived,
        CodespaceState.moved,
      }.contains(this);

  /// Running or starting: the codespace still owns its session hour.
  bool get isAlive => isRunning || isPending;
}
