/// How a run ended for one fleet account, which decides what is written back
/// to the shared table.
library;

enum FleetOutcome {
  /// The pipeline finished (deployed or not); the account simply goes free.
  done('inactive', 'done'),

  /// The monthly Codespaces budget is gone: free, but `quota = no` and
  /// `resetAt` on the 1st of the next month.
  quota('inactive', 'no quota'),

  /// GitHub no longer accepts the token: park it so no PC tries again.
  suspended('suspend', 'suspended'),

  /// Stopped by the user before the account finished.
  stopped('inactive', 'stopped');

  const FleetOutcome(this.status, this.label);

  /// The `status` column value to write.
  final String status;
  final String label;

  bool get isSuspended => this == FleetOutcome.suspended;
}
