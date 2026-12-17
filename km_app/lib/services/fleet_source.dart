/// The row store the fleet ledger works against.
///
/// The real implementation is [AppwriteSource]; tests substitute an in-memory
/// list, which keeps the claim/release policy testable without a network.
library;

import '../models/appwrite_config.dart';
import '../models/fleet_row.dart';
import '../models/fleet_snapshot.dart';

abstract class FleetSource {
  /// Read the table (every page). [status] narrows the query server-side.
  Future<FleetSnapshot> fetch(AppwriteConfig config, {String? status});

  /// Read one row; null when it disappeared.
  Future<FleetRow?> getRow(AppwriteConfig config, String id);

  /// PATCH one row and return what the server stored.
  Future<FleetRow> updateRow(
    AppwriteConfig config,
    String id,
    Map<String, dynamic> data,
  );

  /// POST a row and return what the server stored.
  Future<FleetRow> createRow(
    AppwriteConfig config,
    Map<String, dynamic> data, {
    String? rowId,
  });
}
