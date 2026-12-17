/// The lifecycle of one GitHub account in the shared fleet table.
///
/// `active` means a KM instance has claimed the account and is driving it right
/// now, so every other PC must leave it alone. `inactive` is free for the next
/// claim. `suspend` is a token GitHub no longer accepts (revoked, blocked or a
/// suspended account) and is never picked again.
library;

enum FleetStatus {
  active('active', 'in use'),
  inactive('inactive', 'free'),
  suspended('suspend', 'suspended');

  const FleetStatus(this.wire, this.label);

  /// The value stored in the `status` column.
  final String wire;

  /// Short human wording for the tables.
  final String label;

  /// Parse a column value; anything unknown counts as [inactive] so a typo in
  /// the table cannot park an account forever.
  static FleetStatus parse(Object? value) {
    final text = value?.toString().trim().toLowerCase() ?? '';
    if (text.startsWith('active')) {
      return FleetStatus.active;
    }
    if (text.startsWith('suspend') || text.startsWith('blocked')) {
      return FleetStatus.suspended;
    }
    return FleetStatus.inactive;
  }
}
