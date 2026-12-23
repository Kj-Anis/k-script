/// Turso/libSQL implementation of [FleetSource].
///
/// All wall-clock calculations happen inside Turso (`strftime(..., 'now')`),
/// so PCs with different local clocks or timezones still agree on claim times,
/// the 70-minute auto-release and quota resets.
library;

import '../core/errors.dart';
import '../models/fleet_claim.dart';
import '../models/fleet_row.dart';
import '../models/fleet_snapshot.dart';
import '../models/turso_config.dart';
import 'fleet_source.dart';
import 'tls_service.dart';
import 'turso_client.dart';

class TursoFleetSource extends FleetSource {
  TursoFleetSource({
    required this.tls,
    this.staleAfter = const Duration(hours: 4),
  });

  final TlsService tls;
  Duration staleAfter;

  static const _now = "strftime('%Y-%m-%dT%H:%M:%fZ','now')";
  static const _plus70 =
      "strftime('%Y-%m-%dT%H:%M:%fZ','now','+70 minutes')";

  static const _columns = <String>[
    'id',
    'userId',
    'login',
    'name',
    'avatarUrl',
    'email',
    'publicRepos',
    'scopes',
    'tokenId',
    'tokenExpiresAt',
    'token',
    'firstVerifiedAt',
    'lastVerifiedAt',
    'status',
    'quota',
    'resetAt',
    'claimedBy',
    'claimedAt',
    'lastRunAt',
    'lastResult',
    'autoReleaseAt',
    'updatedAt',
  ];

  static final _selectColumns = _columns.join(', ');

  static final _writable = <String>{
    'userId',
    'login',
    'name',
    'avatarUrl',
    'email',
    'publicRepos',
    'scopes',
    'tokenId',
    'tokenExpiresAt',
    'token',
    'firstVerifiedAt',
    'lastVerifiedAt',
    'status',
    'quota',
    'resetAt',
    'claimedBy',
    'claimedAt',
    'lastRunAt',
    'lastResult',
    'autoReleaseAt',
  };

  static final _iso = RegExp(r'^\d{4}-\d{2}-\d{2}T');

  TursoClient _client(TursoConfig config) {
    final errors = config.validate();
    if (errors.isNotEmpty) {
      throw PipelineException(errors.first);
    }
    return TursoClient(
      databaseUrl: config.databaseUrl,
      authToken: config.authToken,
      tls: tls,
    );
  }

  static Object? _normValue(Object? value) {
    if (value is String && _iso.hasMatch(value)) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) {
        return parsed.toUtc().toIso8601String();
      }
    }
    return value;
  }

  static FleetRow? _mapRow(
    Map<String, dynamic> json, [
    List<String>? warnings,
  ]) {
    final row = FleetRow.fromJson(json);
    if (!row.hasToken) {
      final name = row.login.isEmpty ? row.id : row.login;
      warnings?.add('row $name has no token; skipped');
      return null;
    }
    return row;
  }

  /// Release rows whose `autoReleaseAt` deadline has passed. Runs before every
  /// snapshot/claim; the SQL uses Turso's UTC clock, never the PC clock.
  Future<int> sweepExpired(TursoConfig config) async {
    final client = _client(config);
    final result = await client.execute(
      '''
      UPDATE github_accounts
      SET status = 'inactive',
          claimedBy = '',
          claimedAt = NULL,
          autoReleaseAt = NULL,
          lastResult = 'auto-released after 70 min (server timer)',
          updatedAt = $_now
      WHERE status = 'active'
        AND autoReleaseAt IS NOT NULL
        AND autoReleaseAt <= $_now
      ''',
      wantRows: false,
    );
    return result.affected;
  }

  @override
  Future<FleetSnapshot> fetch(TursoConfig config, {String? status}) async {
    final client = _client(config);
    await sweepExpired(config);
    final args = <Object?>[];
    var where = '';
    if (status != null && status.trim().isNotEmpty) {
      where = ' WHERE status = ?';
      args.add(status.trim());
    }
    final result = await client.execute(
      'SELECT $_selectColumns FROM github_accounts$where',
      args: args,
    );
    final rows = <FleetRow>[];
    final warnings = <String>[];
    for (final item in result.rows) {
      final row = _mapRow(item, warnings);
      if (row != null) {
        rows.add(row);
      }
    }
    return FleetSnapshot(rows: rows, total: rows.length, warnings: warnings);
  }

  @override
  Future<FleetRow?> getRow(TursoConfig config, String id) async {
    final client = _client(config);
    final result = await client.execute(
      'SELECT $_selectColumns FROM github_accounts WHERE id = ?',
      args: [id],
    );
    if (result.rows.isEmpty) {
      return null;
    }
    return _mapRow(result.rows.first);
  }

  static ({List<String> sets, List<Object?> args}) _assignments(
    Map<String, dynamic> data,
  ) {
    final sets = <String>[];
    final args = <Object?>[];
    for (final entry in data.entries) {
      final key = entry.key;
      if (key == 'updatedAt') {
        continue;
      }
      if (key == 'lastRunAt') {
        // Claim/release timestamps come from Turso's server clock.
        sets.add('"lastRunAt" = $_now');
        continue;
      }
      if (!_writable.contains(key)) {
        continue;
      }
      sets.add('"$key" = ?');
      args.add(_normValue(entry.value));
    }
    if (data.containsKey('status') &&
        data['status'] != 'active' &&
        !data.containsKey('autoReleaseAt')) {
      sets.add('"autoReleaseAt" = NULL');
    }
    sets.add('"updatedAt" = $_now');
    return (sets: sets, args: args);
  }

  @override
  Future<FleetRow> updateRow(
    TursoConfig config,
    String id,
    Map<String, dynamic> data,
  ) async {
    final client = _client(config);
    final update = _assignments(data);
    final result = await client.execute(
      'UPDATE github_accounts SET ${update.sets.join(', ')} '
      'WHERE id = ? RETURNING $_selectColumns',
      args: [...update.args, id],
    );
    if (result.rows.isEmpty) {
      return FleetRow(id: id, login: '', token: '');
    }
    return _mapRow(result.rows.first) ??
        FleetRow(id: id, login: '', token: '');
  }

  /// Conditional release: only the active owner with the same claim timestamp
  /// may write. An auto-released row that another PC re-claimed is untouched.
  @override
  Future<FleetRow?> releaseRow(
    TursoConfig config,
    String id,
    Map<String, dynamic> data, {
    required String machine,
    required String claimStamp,
  }) async {
    if (machine.trim().isEmpty || claimStamp.isEmpty) {
      return null;
    }
    final client = _client(config);
    final update = _assignments(data);
    final result = await client.execute(
      'UPDATE github_accounts SET ${update.sets.join(', ')} '
      "WHERE id = ? AND status = 'active' AND claimedBy = ? "
      'AND lastRunAt = ? RETURNING $_selectColumns',
      args: [...update.args, id, machine.trim(), claimStamp],
    );
    if (result.rows.isEmpty) {
      return null;
    }
    return _mapRow(result.rows.first);
  }

  @override
  Future<FleetRow> createRow(
    TursoConfig config,
    Map<String, dynamic> data, {
    String? rowId,
  }) async {
    final client = _client(config);
    final id = rowId?.trim().isNotEmpty == true
        ? rowId!.trim()
        : (data['\$id'] ?? data['id'] ?? '').toString().trim();
    final rowData = Map<String, dynamic>.from(data);
    final now = DateTime.now().toUtc().toIso8601String();
    rowData['id'] = id;
    rowData['userId'] = rowData['userId'] ?? rowData['login'] ?? id;
    rowData['login'] = rowData['login'] ?? rowData['userId'] ?? id;
    rowData['firstVerifiedAt'] = rowData['firstVerifiedAt'] ?? now;
    rowData['lastVerifiedAt'] =
        rowData['lastVerifiedAt'] ?? rowData['firstVerifiedAt'];
    rowData['status'] = rowData['status'] ?? 'inactive';
    rowData['quota'] = rowData['quota'] ?? 'yes';

    final cols = <String>[];
    final values = <String>[];
    final args = <Object?>[];
    for (final key in _writable) {
      if (!rowData.containsKey(key)) {
        continue;
      }
      cols.add('"$key"');
      values.add('?');
      args.add(_normValue(rowData[key]));
    }
    cols
      ..add('"id"')
      ..add('"updatedAt"');
    values
      ..add('?')
      ..add(_now);
    args.add(id);
    final result = await client.execute(
      'INSERT INTO github_accounts (${cols.join(', ')}) '
      'VALUES (${values.join(', ')}) RETURNING $_selectColumns',
      args: args,
    );
    if (result.rows.isEmpty) {
      throw ApiError(400, '/v2/pipeline', 'could not create the Turso row');
    }
    return _mapRow(result.rows.first) ?? FleetRow(id: id, login: '', token: '');
  }

  /// Atomic compare-and-set claim. Only one of several PCs racing for the same
  /// row receives a row back; everyone else gets an empty result.
  @override
  Future<FleetRow?> claimRow(
    TursoConfig config,
    String id,
    Map<String, dynamic> data,
    String machine,
  ) async {
    final client = _client(config);
    final stale = '-${staleAfter.inSeconds} seconds';
    final result = await client.execute(
      '''
      UPDATE github_accounts
      SET status = 'active',
          claimedBy = ?,
          claimedAt = $_now,
          lastRunAt = $_now,
          autoReleaseAt = NULL,
          updatedAt = $_now
      WHERE id = ?
        AND token <> ''
        AND (
          (status = 'inactive'
            AND (quota = 'yes'
              OR (resetAt IS NOT NULL AND resetAt <= $_now)))
          OR (status = 'active'
            AND autoReleaseAt IS NOT NULL
            AND autoReleaseAt <= $_now)
          OR (status = 'active'
            AND (claimedBy = ?
              OR claimedAt IS NULL
              OR claimedAt <= strftime('%Y-%m-%dT%H:%M:%fZ','now', ?)))
        )
      RETURNING $_selectColumns
      ''',
      args: [machine, id, machine, stale],
    );
    if (result.rows.isEmpty) {
      return null;
    }
    return _mapRow(result.rows.first);
  }

  /// Set the per-account 70-minute auto-release timer, but only while the row
  /// is still owned by the same machine on the same claim stamp.
  Future<bool> scheduleAutoRelease(
    TursoConfig config,
    FleetClaim claim,
  ) async {
    final client = _client(config);
    final machine = claim.row.claimedBy.trim();
    final stamp = claim.row.lastRunAt?.toUtc().toIso8601String() ?? '';
    final result = await client.execute(
      '''
      UPDATE github_accounts
      SET autoReleaseAt = $_plus70,
          updatedAt = $_now
      WHERE id = ?
        AND status = 'active'
        AND claimedBy = ?
        AND lastRunAt = ?
      RETURNING id
      ''',
      args: [claim.id, machine, stamp],
    );
    return result.rows.isNotEmpty || result.affected > 0;
  }
}
