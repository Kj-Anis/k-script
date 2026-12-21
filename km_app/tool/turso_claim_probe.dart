/// End-to-end probe of the direct Turso fleet path (no Wispbyte endpoint).
///
/// Run with:
///   TURSO_DATABASE_URL=libsql://... TURSO_AUTH_TOKEN=... \
///     dart run tool/turso_claim_probe.dart
///
/// It creates a temporary row, races two claims for it, checks that only one
/// wins, schedules and sweeps a 70-minute auto-release, then deletes the row.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:km_app/services/tls_service.dart';
import 'package:km_app/services/turso_client.dart';

String stamp(DateTime value) => value.toUtc().toIso8601String();

Future<void> main() async {
  final url = Platform.environment['TURSO_DATABASE_URL'] ??
      'libsql://km-fleet-thegame.aws-ap-southeast-1.turso.io';
  final token = Platform.environment['TURSO_AUTH_TOKEN'] ?? '';
  if (token.trim().isEmpty) {
    stderr.writeln('TURSO_AUTH_TOKEN is required');
    exitCode = 2;
    return;
  }
  final client = TursoClient(
    databaseUrl: url,
    authToken: token,
    tls: TlsService(),
  );
  final now = DateTime.now().toUtc();
  final nowIso = stamp(now);
  final id = 'kmprobe_${now.millisecondsSinceEpoch}';
  final login = 'km-probe-${now.millisecondsSinceEpoch}';
  final tokenValue = 'ghp_probe_${now.millisecondsSinceEpoch}';
  final stampValue = nowIso;

  var created = false;
  try {
    await client.execute(
      '''
      INSERT INTO github_accounts
        (id, userId, login, token, firstVerifiedAt, lastVerifiedAt,
         status, quota, claimedBy, claimedAt, lastRunAt, lastResult,
         autoReleaseAt, updatedAt)
      VALUES (?, ?, ?, ?, ?, ?, 'inactive', 'yes', '', NULL, NULL, '', NULL, ?)
      ''',
      args: [id, login, login, tokenValue, nowIso, nowIso, nowIso],
    );
    created = true;

    // Two concurrent compare-and-set claims: exactly one may win.
    Future<TursoResult> claim(String machine) => client.execute(
          '''
          UPDATE github_accounts
          SET status = 'active', claimedBy = ?, claimedAt = ?, lastRunAt = ?,
              autoReleaseAt = NULL, updatedAt = ?
          WHERE id = ? AND status = 'inactive' AND token <> ''
            AND (quota = 'yes' OR (resetAt IS NOT NULL AND resetAt <= ?))
          RETURNING id, status, claimedBy
          ''',
          args: [machine, stampValue, stampValue, nowIso, id, nowIso],
        );
    final race = await Future.wait([claim('PC-A'), claim('PC-B')]);
    final winners = race.where((r) => r.rows.isNotEmpty).toList();
    final winner = winners.length == 1 ? race.indexOf(winners.single) : -1;
    final winnerMachine = winner < 0
        ? ''
        : (winner == 0 ? 'PC-A' : 'PC-B');

    // Simulate codespace entry: set the 70-minute timer (only the owner can).
    final releaseAt = now.add(const Duration(minutes: 70));
    final scheduled = await client.execute(
      '''
      UPDATE github_accounts
      SET autoReleaseAt = ?, updatedAt = ?
      WHERE id = ? AND status = 'active' AND claimedBy = ? AND lastRunAt = ?
      ''',
      args: [
        stamp(releaseAt),
        nowIso,
        id,
        winnerMachine,
        stampValue,
      ],
      wantRows: false,
    );
    // Wrong claim stamp must not schedule/overwrite the timer.
    final wrongStamp = await client.execute(
      '''
      UPDATE github_accounts
      SET autoReleaseAt = ?, updatedAt = ?
      WHERE id = ? AND status = 'active' AND claimedBy = ? AND lastRunAt = ?
      ''',
      args: [
        stamp(now),
        nowIso,
        id,
        winnerMachine,
        stamp(now.subtract(const Duration(minutes: 5))),
      ],
      wantRows: false,
    );

    // Sweep before the deadline: must not release yet.
    final early = await client.execute(
      '''
      UPDATE github_accounts
      SET status = 'inactive', claimedBy = '', claimedAt = NULL,
          autoReleaseAt = NULL,
          lastResult = 'auto-released after 70 min (server timer)',
          updatedAt = ?
      WHERE status = 'active' AND autoReleaseAt IS NOT NULL
        AND autoReleaseAt <= ?
      RETURNING id
      ''',
      args: [nowIso, nowIso],
    );

    // Move the timer into the past and sweep: must release the row.
    final past = stamp(now.subtract(const Duration(minutes: 1)));
    await client.execute(
      'UPDATE github_accounts SET autoReleaseAt = ? WHERE id = ?',
      args: [past, id],
      wantRows: false,
    );
    final swept = await client.execute(
      '''
      UPDATE github_accounts
      SET status = 'inactive', claimedBy = '', claimedAt = NULL,
          autoReleaseAt = NULL,
          lastResult = 'auto-released after 70 min (server timer)',
          updatedAt = ?
      WHERE status = 'active' AND autoReleaseAt IS NOT NULL
        AND autoReleaseAt <= ?
      RETURNING id
      ''',
      args: [nowIso, nowIso],
    );

    final after = await client.query(
      'SELECT id, status, claimedBy, claimedAt, autoReleaseAt, lastResult '
      'FROM github_accounts WHERE id = ?',
      args: [id],
    );
    final row = after.isEmpty ? null : after.first;

    final result = {
      'claimRaceWinners': winners.length,
      'winner': winnerMachine,
      'timerScheduledAffected': scheduled.affected,
      'wrongStampAffected': wrongStamp.affected,
      'earlySweepReleased': early.rows.length,
      'dueSweepReleased': swept.rows.length,
      'finalStatus': row?['status'],
      'finalClaimedBy': row?['claimedBy'],
      'finalAutoReleaseAt': row?['autoReleaseAt'],
      'finalLastResult': row?['lastResult'],
    };
    // The live probe is network-backed.
    // ignore: avoid_print
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(result));
    final ok = winners.length == 1 &&
        winnerMachine.isNotEmpty &&
        scheduled.affected == 1 &&
        wrongStamp.affected == 0 &&
        early.rows.isEmpty &&
        swept.rows.length == 1 &&
        row?['status'] == 'inactive' &&
        row?['claimedBy'] == '' &&
        row?['lastResult'] == 'auto-released after 70 min (server timer)';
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
