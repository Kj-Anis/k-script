/// The row store the fleet ledger works against.
///
/// The real implementation is [TursoFleetSource]; tests substitute an
/// in-memory list, which keeps the claim/release policy testable without a
/// network.
library;

import '../models/fleet_row.dart';
import '../models/fleet_snapshot.dart';
import '../models/turso_config.dart';

abstract class FleetSource {
  /// Read the table.
  Future<FleetSnapshot> fetch(TursoConfig config, {String? status});

  /// Read one row; null when it disappeared.
  Future<FleetRow?> getRow(TursoConfig config, String id);

  /// Update one row and return what the server stored.
  Future<FleetRow> updateRow(
    TursoConfig config,
    String id,
    Map<String, dynamic> data,
  );

  /// Insert a row and return what the server stored.
  Future<FleetRow> createRow(
    TursoConfig config,
    Map<String, dynamic> data, {
    String? rowId,
  });

  /// Claim one row for [machine]: return the row as stored when this instance
  /// won, or null when another KM instance won.
  Future<FleetRow?> claimRow(
    TursoConfig config,
    String id,
    Map<String, dynamic> data,
    String machine,
  ) async {
    await updateRow(config, id, data);
    final fresh = await getRow(config, id);
    if (fresh == null || fresh.claimedBy != machine) {
      return null;
    }
    return fresh;
  }
}
