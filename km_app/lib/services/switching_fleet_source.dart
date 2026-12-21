/// Picks the Appwrite or Turso implementation from the connection object.
///
/// [FleetLedger] keeps accepting an [AppwriteConfig]; a [TursoConfig] is a
/// subtype of it, so every existing controller and test stays unchanged while
/// the right database driver is selected per call.
library;

import '../models/appwrite_config.dart';
import '../models/fleet_row.dart';
import '../models/fleet_snapshot.dart';
import '../models/turso_config.dart';
import 'appwrite_source.dart';
import 'fleet_source.dart';
import 'turso_fleet_source.dart';

class SwitchingFleetSource extends FleetSource {
  SwitchingFleetSource({
    required this.appwrite,
    required this.turso,
  });

  final AppwriteSource appwrite;
  final TursoFleetSource turso;

  FleetSource _pick(AppwriteConfig config) =>
      config is TursoConfig ? turso : appwrite;

  @override
  Future<FleetSnapshot> fetch(AppwriteConfig config, {String? status}) =>
      _pick(config).fetch(config, status: status);

  @override
  Future<FleetRow?> getRow(AppwriteConfig config, String id) =>
      _pick(config).getRow(config, id);

  @override
  Future<FleetRow> updateRow(
    AppwriteConfig config,
    String id,
    Map<String, dynamic> data,
  ) =>
      _pick(config).updateRow(config, id, data);

  @override
  Future<FleetRow> createRow(
    AppwriteConfig config,
    Map<String, dynamic> data, {
    String? rowId,
  }) =>
      _pick(config).createRow(config, data, rowId: rowId);

  @override
  Future<FleetRow?> claimRow(
    AppwriteConfig config,
    String id,
    Map<String, dynamic> data,
    String machine,
  ) =>
      _pick(config).claimRow(config, id, data, machine);
}
