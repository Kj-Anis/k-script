/// The fleet policy on top of the shared Turso table: who may run which
/// account, what happens when a run ends, and when a quota comes back.
///
/// Rules, in one place:
///  * a row is usable only while `status = inactive` and its quota is not used
///    up (or `resetAt`, the 1st of the next month, has passed);
///  * claiming goes through [FleetSource.claimRow]: one atomic conditional
///    update, so of two PCs racing for one account exactly one wins;
///  * releasing writes `status = inactive` again - `suspend` when GitHub no
///    longer accepts the token - with a guard on `claimedBy` + `lastRunAt`, so
///    a late release never overwrites a newer claim by another PC;
///  * a claim older than [staleAfter] is abandoned (the PC crashed) and is
///    taken over instead of blocking the account for good.
library;

import '../core/clock.dart';
import '../core/runtime.dart';
import '../models/account.dart';
import '../models/fleet_acquisition.dart';
import '../models/fleet_claim.dart';
import '../models/fleet_outcome.dart';
import '../models/fleet_row.dart';
import '../models/fleet_snapshot.dart';
import '../models/fleet_status.dart';
import '../models/turso_config.dart';
import 'fleet_source.dart';

class FleetLedger {
  FleetLedger({
    required this.source,
    required this.clock,
    required this.log,
    required this.machine,
    this.staleAfter = const Duration(hours: 4),
    this.claimWorkers = 6,
  });

  final FleetSource source;
  final Clock clock;
  final LogSink log;

  /// How many claim updates may be in flight at once. The conditional update
  /// still gives exactly one winner per row; parallel workers only shorten the
  /// scan when hundreds of rows are claimed.
  final int claimWorkers;

  /// Written into `claimedBy`; one name per PC, so a restart recognises its own
  /// rows and the other machines can tell who holds what. Mutable so renaming
  /// the PC in Settings applies without rebuilding the running controllers.
  String machine;

  /// A claim older than this is treated as abandoned.
  Duration staleAfter;

  /// Read the whole table for the UI. Throws on a connection problem.
  Future<FleetSnapshot> snapshot(TursoConfig config) => source.fetch(config);

  /// Pick free, in-quota accounts, claim them and return them as a batch.
  ///
  /// [limit] is the account count from the dashboard; 0 means "no limit".
  ///
  /// [heldIds] are rows this run already owns: a top-up between loops passes
  /// them so they are skipped instead of being claimed again and counted
  /// against the limit.
  Future<FleetAcquisition> acquire(
    TursoConfig config, {
    int limit = 100,
    Set<String> heldIds = const {},
  }) async {
    final claims = <FleetClaim>[];
    final warnings = <String>[];
    var outOfQuota = 0;
    var takenByOthers = 0;
    final now = clock.nowUtc();
    final claimedIds = <String>{...heldIds};
    final claimedLogins = <String>{};

    final page = await source.fetch(config);
    warnings.addAll(page.warnings);
    final candidates = [...page.rows]..sort(_oldestFirst);
    final indexedClaims = <({int order, FleetClaim claim})>[];
    final workers = claimWorkers < 1 ? 1 : claimWorkers;
    final workerCount = candidates.length < workers ? candidates.length : workers;
    var nextIndex = 0;
    var inFlight = 0;

    bool limitReached() =>
        limit > 0 && claims.length + indexedClaims.length + inFlight >= limit;

    Future<void> worker() async {
      while (true) {
        if (limitReached()) {
          return;
        }
        if (nextIndex >= candidates.length) {
          return;
        }
        final order = nextIndex++;
        final candidate = candidates[order];
        if (claimedIds.contains(candidate.id)) {
          continue;
        }
        final loginKey = candidate.login.trim().toLowerCase();
        if (loginKey.isNotEmpty && claimedLogins.contains(loginKey)) {
          continue;
        }
        if (candidate.status == FleetStatus.suspended) {
          continue;
        }
        if (!candidate.hasToken) {
          continue;
        }

        if (candidate.status == FleetStatus.active &&
            !candidate.isStale(now, staleAfter)) {
          // Held by another PC, or by a second run/instance on this same PC.
          // A fresh claim is never taken over; only a stale one is.
          takenByOthers += 1;
          continue;
        }
        if (candidate.status == FleetStatus.active) {
          final who = candidate.claimedBy.isEmpty
              ? 'nobody'
              : candidate.claimedBy;
          final why = candidate.claimedBy == machine
              ? 'this PC left it behind'
              : 'the claim from $who is stale';
          log('fleet: reclaiming ${candidate.login} ($why)');
        }

        if (!candidate.quotaUsableAt(now)) {
          outOfQuota += 1;
          continue;
        }

        // Reserve a slot before any await; a lost race frees it again and this
        // worker goes on to the next candidate.
        inFlight += 1;
        try {
          var row = candidate;
          if (!row.quotaAvailable) {
            // The monthly reset has passed: put the row back to quota = yes
            // first, so the table shows the truth even if claiming below fails.
            try {
              row = await source.updateRow(config, row.id, {
                FleetColumns.quota: 'yes',
                FleetColumns.resetAt: null,
              });
              log('fleet: ${row.login} is usable again after the monthly reset');
            } on Object catch (error) {
              warnings.add(
                '${candidate.login}: could not clear the old quota: $error',
              );
              row = candidate.copyWith(quotaAvailable: true, clearReset: true);
            }
          }

          final claimedRow = await _claim(config, row);
          if (claimedRow == null) {
            takenByOthers += 1;
            log('fleet: ${row.login} was taken by another KM instance.');
            continue;
          }
          claimedIds.add(row.id);
          if (loginKey.isNotEmpty) {
            claimedLogins.add(loginKey);
          }
          indexedClaims.add((
            order: order,
            claim: FleetClaim(row: claimedRow, connection: config),
          ));
        } on Object catch (error) {
          log('fleet: could not claim ${candidate.login}: $error');
        } finally {
          inFlight -= 1;
        }
      }
    }

    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
    indexedClaims.sort((a, b) => a.order.compareTo(b.order));
    for (final entry in indexedClaims) {
      claims.add(entry.claim);
    }

    return FleetAcquisition(
      claims: claims,
      outOfQuota: outOfQuota,
      takenByOthers: takenByOthers,
      warnings: warnings,
    );
  }

  /// Give the account back after the run.
  Future<bool> release(
    TursoConfig config,
    FleetClaim claim,
    FleetOutcome outcome, {
    String detail = '',
  }) {
    final now = clock.nowUtc();
    final quota = outcome != FleetOutcome.quota;
    final resetAt = quota ? null : nextQuotaResetMoment(now);
    final status = outcome.isSuspended
        ? FleetStatus.suspended
        : FleetStatus.inactive;
    final note = [
      formatStamp(now),
      outcome.label,
      if (detail.trim().isNotEmpty) detail.trim(),
    ].join(' ');
    final clipped = note.length > 480 ? note.substring(0, 479) : note;
    return _write(
      config,
      claim,
      claim.row.releasePayload(
        now: now,
        status: status,
        quotaAvailable: quota,
        resetAt: resetAt,
        result: clipped,
      ),
      what: outcome.label,
    );
  }

  /// Give every claim back (run stopped, failed or finished).
  Future<void> releaseAll(
    TursoConfig config,
    List<FleetClaim> claims,
    FleetOutcome outcome, {
    String detail = '',
  }) async {
    for (final claim in claims) {
      await release(config, claim, outcome, detail: detail);
    }
  }

  /// Add a token that only exists locally to the shared table.
  Future<FleetRow?> publish(TursoConfig config, Account account) async {
    final login = account.login.trim().isEmpty
        ? account.key.trim()
        : account.login.trim();
    if (login.isEmpty || account.token.trim().isEmpty) {
      return null;
    }
    final page = await source.fetch(config);
    for (final row in page.rows) {
      if (row.login.toLowerCase() == login.toLowerCase()) {
        log(
          'fleet: $login is already in the table (status '
          '${row.status.label})',
        );
        return row;
      }
    }
    final now = clock.nowUtc();
    final draft = FleetRow(
      id: '',
      login: login,
      token: account.token.trim(),
    );
    final created = await source.createRow(
      config,
      draft.createPayload(now),
      rowId: _rowId(login),
    );
    log('fleet: added $login to the shared table');
    return created;
  }

  /// Turn a login into a row id for the local token file / old imports.
  static String _rowId(String login) {
    final base = login.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_.-]'), '-');
    return base.length <= 32 ? base : base.substring(0, 32);
  }

  Future<bool> _write(
    TursoConfig config,
    FleetClaim claim,
    Map<String, dynamic> data, {
    required String what,
  }) async {
    final connection = claim.connection ?? config;
    final machine = claim.row.claimedBy.trim();
    final claimStamp =
        claim.row.lastRunAt?.toUtc().toIso8601String() ?? '';
    try {
      final fresh = await source.releaseRow(
        connection,
        claim.id,
        data,
        machine: machine,
        claimStamp: claimStamp,
      );
      if (fresh == null) {
        log('fleet: ${claim.key} was already released or reclaimed; '
            'left the newer owner untouched.');
        return false;
      }
      log('fleet: ${claim.key} released ($what)');
      return true;
    } on Object catch (error) {
      log('fleet: could not release ${claim.key}: $error');
      return false;
    }
  }

  Future<FleetRow?> _claim(TursoConfig config, FleetRow row) async {
    final now = clock.nowUtc();
    try {
      final fresh = await source.claimRow(
        config,
        row.id,
        row.claimPayload(machine, now),
        machine,
      );
      if (fresh == null) {
        return null;
      }
      log('fleet: claimed ${row.login}');
      return fresh;
    } on Object catch (error) {
      log('fleet: could not claim ${row.login}: $error');
      return null;
    }
  }

  /// Spread the work: accounts used longest ago come first, unused ones before
  /// everything else, and the login breaks ties so the order is stable.
  static int _oldestFirst(FleetRow left, FleetRow right) {
    final a = left.lastRunAt;
    final b = right.lastRunAt;
    if (a == null && b != null) {
      return -1;
    }
    if (a != null && b == null) {
      return 1;
    }
    if (a != null && b != null) {
      final byDate = a.compareTo(b);
      if (byDate != 0) {
        return byDate;
      }
    }
    return left.login.compareTo(right.login);
  }
}
