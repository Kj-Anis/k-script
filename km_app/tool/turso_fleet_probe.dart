/// End-to-end probe of [TursoFleetSource] against the real Turso database.
///
/// Uses a temporary row and cleans it up; the sweep call also releases any
/// already-expired migrated snapshot rows (their autoReleaseAt is in the past).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:km_app/models/fleet_claim.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/models/turso_config.dart';
import 'package:km_app/services/tls_service.dart';
import 'package:km_app/services/turso_client.dart';
import 'package:km_app/services/turso_fleet_source.dart';

Future<void> main() async {
  final url = Platform.environment['TURSO_DATABASE_URL'] ??
      'libsql://km-fleet-thegame.aws-ap-southeast-1.turso.io';
  final token = Platform.environment['TURSO_AUTH_TOKEN'] ?? '';
  if (token.trim().isEmpty) {
    stderr.writeln('TURSO_AUTH_TOKEN is required');
    exitCode = 2;
    return;
  }
  final config = TursoConfig(databaseUrl: url, authToken: token);
  final tls = TlsService();
  final source = TursoFleetSource(tls: tls);
  final client = TursoClient(databaseUrl: url, authToken: token, tls: tls);
  final id = 'kmfleetprobe_${DateTime.now().millisecondsSinceEpoch}';
  final login = 'km-fleet-probe-$id';
  final tokenValue = 'ghp_probe_$id';

  var created = false;
  try {
    await client.execute(
      '''
      INSERT INTO github_accounts
        (id, userId, login, token, firstVerifiedAt, lastVerifiedAt,
         status, quota, claimedBy, claimedAt, lastRunAt, lastResult,
         autoReleaseAt, updatedAt)
      VALUES (?, ?, ?, ?,
              strftime('%Y-%m-%dT%H:%M:%fZ','now'),
              strftime('%Y-%m-%dT%H:%M:%fZ','now'),
              'inactive', 'yes', '', NULL, NULL, '', NULL,
              strftime('%Y-%m-%dT%H:%M:%fZ','now'))
      ''',
      args: [id, login, login, tokenValue],
      wantRows: false,
    );
    created = true;

    final before = await source.getRow(config, id);
    final race = await Future.wait([
      source.claimRow(config, id, const {}, 'PC-A'),
      source.claimRow(config, id, const {}, 'PC-B'),
    ]);
    final winners = [for (final row in race) ?row];
    final winner = winners.length == 1 ? winners.single : null;
    final claim = winner == null
        ? null
        : FleetClaim(row: winner, connection: config);
    final scheduled =
        claim == null ? false : await source.scheduleAutoRelease(config, claim);

    final wrong = claim == null
        ? null
        : FleetClaim(
            row: claim.row.copyWith(
              lastRunAt: DateTime.utc(2000),
            ),
            connection: config,
          );
    final wrongScheduled =
        wrong == null ? false : await source.scheduleAutoRelease(config, wrong);

    final timerRows = await client.query(
      '''
      SELECT autoReleaseAt,
             ABS((julianday(autoReleaseAt) - julianday('now')) * 1440 - 70)
               AS diffMin
      FROM github_accounts WHERE id = ?
      ''',
      args: [id],
    );
    final timerDiff = timerRows.isEmpty ? -1 : timerRows.first['diffMin'];

    final released = claim == null
        ? null
        : await source.updateRow(
            config,
            id,
            claim.row.releasePayload(
              now: DateTime.now().toUtc(),
              status: FleetStatus.inactive,
              quotaAvailable: true,
              result: 'probe release',
            ),
          );

    // Make the temporary row active with an expired timer, then test the lazy
    // sweep through the real source. This also cleans up expired migrated rows.
    await client.execute(
      '''
      UPDATE github_accounts
      SET status = 'active', claimedBy = 'PC-SWEEP',
          claimedAt = strftime('%Y-%m-%dT%H:%M:%fZ','now','-80 minutes'),
          autoReleaseAt = strftime('%Y-%m-%dT%H:%M:%fZ','now','-10 minutes'),
          updatedAt = strftime('%Y-%m-%dT%H:%M:%fZ','now')
      WHERE id = ?
      ''',
      args: [id],
      wantRows: false,
    );
    final swept = await source.sweepExpired(config);
    final afterSweep = await source.getRow(config, id);

    final result = {
      'beforeStatus': before?.status.wire,
      'claimRaceWinners': winners.length,
      'winnerClaimedBy': winner?.claimedBy,
      'winnerLastRunAt': winner?.lastRunAt?.toIso8601String(),
      'timerScheduled': scheduled,
      'wrongStampScheduled': wrongScheduled,
      'timerDeltaMinutes': timerDiff,
      'releasedStatus': released?.status.wire,
      'releasedClaimedBy': released?.claimedBy,
      'sweepAffected': swept,
      'afterSweepStatus': afterSweep?.status.wire,
      'afterSweepLastResult': afterSweep?.lastResult,
    };
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(result));
    final ok = before != null &&
        winners.length == 1 &&
        winner?.claimedBy != null &&
        scheduled &&
        !wrongScheduled &&
        timerDiff is num &&
        timerDiff < 1 &&
        released?.status == FleetStatus.inactive &&
        released?.claimedBy == '' &&
        afterSweep?.status == FleetStatus.inactive &&
        afterSweep?.lastResult == 'auto-released after 70 min (server timer)';
    if (!ok) {
      exitCode = 1;
    }
  } finally {
    if (created) {
      await client.execute(
        'DELETE FROM github_accounts WHERE id = ?',
        args: [id],
        wantRows: false,
      );
    }
  }
}
