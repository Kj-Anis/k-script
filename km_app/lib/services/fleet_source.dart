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

  /// Claim one row for [machine]: write [data] and return the row as stored
  /// when this instance still owns it, or null when another KM instance won.
  ///
  /// The default is "write, then read back", which is enough for a test double
  /// that runs one call at a time. [AppwriteSource] overrides it with a
  /// transaction, so on the real table the loser of a race is told by the
  /// server instead of having to notice afterwards.
  Future<FleetRow?> claimRow(
    AppwriteConfig config,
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
