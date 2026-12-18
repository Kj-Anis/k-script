/// The fleet table in memory, shared by the ledger and run-loop tests.
/// Applies a PATCH the way the server does, so a test that claims or releases
/// a row sees the same stored values.
library;

import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_snapshot.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/services/fleet_source.dart';

class MemoryFleetSource extends FleetSource {
  MemoryFleetSource(List<FleetRow> rows) : rows = [...rows];

  final List<FleetRow> rows;
  final List<String> updates = <String>[];
  int creates = 0;

  /// When set, the next [getRow] returns null (the row vanished mid-claim).
  bool dropNextRead = false;

  /// Rows whose claim loses the race, as if another PC committed first.
  final Set<String> loseClaim = <String>{};

  FleetRow? _find(String id) {
    for (final row in rows) {
      if (row.id == id) {
        return row;
      }
    }
    return null;
  }

  @override
  Future<FleetSnapshot> fetch(AppwriteConfig config, {String? status}) async {
    final matching = [
      for (final row in rows)
        if (status == null || row.status.wire == status) row,
    ];
    return FleetSnapshot(rows: matching, total: matching.length);
  }

  @override
  Future<FleetRow?> getRow(AppwriteConfig config, String id) async {
    if (dropNextRead) {
      dropNextRead = false;
      return null;
    }
    return _find(id);
  }

  @override
  Future<FleetRow> updateRow(
    AppwriteConfig config,
    String id,
    Map<String, dynamic> data,
  ) async {
    updates.add(data.entries.map((e) => '${e.key}=${e.value}').join(','));
    final index = rows.indexWhere((row) => row.id == id);
    if (index < 0) {
      throw StateError('row $id is gone');
    }
    final current = rows[index];
    final next = FleetRow(
      id: current.id,
      login: (data[FleetColumns.login] ?? current.login) as String,
      token: (data[FleetColumns.token] ?? current.token) as String,
      status: data.containsKey(FleetColumns.status)
          ? FleetStatus.parse(data[FleetColumns.status])
          : current.status,
      quotaAvailable: data.containsKey(FleetColumns.quota)
          ? (data[FleetColumns.quota] as String) == 'yes'
          : current.quotaAvailable,
      resetAt: data.containsKey(FleetColumns.resetAt)
          ? parseStamp(data[FleetColumns.resetAt])
          : current.resetAt,
      claimedBy: (data[FleetColumns.claimedBy] ?? current.claimedBy) as String,
      claimedAt: data.containsKey(FleetColumns.claimedAt)
          ? parseStamp(data[FleetColumns.claimedAt])
          : current.claimedAt,
      lastRunAt: data.containsKey(FleetColumns.lastRunAt)
          ? parseStamp(data[FleetColumns.lastRunAt])
          : current.lastRunAt,
      lastResult:
          (data[FleetColumns.lastResult] ?? current.lastResult) as String,
    );
    rows[index] = next;
    return next;
  }

  @override
  Future<FleetRow> createRow(
    AppwriteConfig config,
    Map<String, dynamic> data, {
    String? rowId,
  }) async {
    creates += 1;
    final row = FleetRow(
      id: rowId ?? 'row$creates',
      login: (data[FleetColumns.login] ?? '') as String,
      token: (data[FleetColumns.token] ?? '') as String,
      status: FleetStatus.parse(data[FleetColumns.status]),
      quotaAvailable: (data[FleetColumns.quota] ?? 'yes') == 'yes',
    );
    rows.add(row);
    return row;
  }

  @override
  Future<FleetRow?> claimRow(
    AppwriteConfig config,
    String id,
    Map<String, dynamic> data,
    String machine,
  ) async {
    if (loseClaim.contains(id)) {
      return null;
    }
    return super.claimRow(config, id, data, machine);
  }
}
