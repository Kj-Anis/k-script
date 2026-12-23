/// What one read of the shared `github_accounts` table found, ready for the
/// accounts page and the dashboard.
library;

import 'fleet_row.dart';
import 'fleet_status.dart';

class FleetSnapshot {
  const FleetSnapshot({
    required this.rows,
    this.total = 0,
    this.warnings = const [],
    this.error,
  });

  final List<FleetRow> rows;

  /// `total` as reported by the table query (may exceed [rows] if pages fail).
  final int total;
  final List<String> warnings;
  final String? error;

  static const empty = FleetSnapshot(rows: []);

  List<FleetRow> get free => [
    for (final row in rows)
      if (row.status == FleetStatus.inactive && row.hasToken) row,
  ];

  List<FleetRow> get inUse => [
    for (final row in rows)
      if (row.status == FleetStatus.active) row,
  ];

  List<FleetRow> get suspended => [
    for (final row in rows)
      if (row.status == FleetStatus.suspended) row,
  ];

  /// Free accounts whose quota is gone until the next monthly reset.
  /// Rows whose resetAt has already passed are claimable again.
  List<FleetRow> outOfQuotaAt(DateTime now) => [
    for (final row in free)
      if (!row.quotaUsableAt(now)) row,
  ];

  List<FleetRow> get outOfQuota => outOfQuotaAt(DateTime.now().toUtc());

  /// Free accounts that may run right now.
  List<FleetRow> readyAt(DateTime now) => [
    for (final row in free)
      if (row.quotaUsableAt(now)) row,
  ];

  List<FleetRow> get ready => readyAt(DateTime.now().toUtc());
}
