/// The fleet policy: claiming free rows, skipping the ones another PC holds,
/// taking over abandoned claims and writing each outcome back.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/clock.dart';
import 'package:km_app/models/account.dart';
import 'package:km_app/models/turso_config.dart';
import 'package:km_app/models/fleet_outcome.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/services/fleet_ledger.dart';

import 'support/fakes.dart';
import 'support/memory_fleet_source.dart';

/// A table whose claim writes take a moment, so overlapping workers show up
/// in [peak]. Used to prove the claim pool is actually parallel.
class SlowFleetSource extends MemoryFleetSource {
  SlowFleetSource(super.rows);

  int active = 0;
  int peak = 0;

  @override
  Future<FleetRow?> claimRow(
    TursoConfig config,
    String id,
    Map<String, dynamic> data,
    String machine,
  ) async {
    active += 1;
    if (active > peak) {
      peak = active;
    }
    try {
      await Future<void>.delayed(const Duration(milliseconds: 25));
      return await super.claimRow(config, id, data, machine);
    } finally {
      active -= 1;
    }
  }
}

const config = TursoConfig(
  databaseUrl: 'libsql://test', authToken: 'token',
);

FleetRow row(
  String login, {
  FleetStatus status = FleetStatus.inactive,
  bool quota = true,
  DateTime? resetAt,
  String claimedBy = '',
  DateTime? claimedAt,
  DateTime? lastRunAt,
}) {
  return FleetRow(
    id: login,
    login: login,
    token: 'ghp_$login',
    status: status,
    quotaAvailable: quota,
    resetAt: resetAt,
    claimedBy: claimedBy,
    claimedAt: claimedAt,
    lastRunAt: lastRunAt,
  );
}

/// The ledger under test: machine `DESKTOP-1`, a four hour stale window.
({
  FleetLedger ledger,
  MemoryFleetSource source,
  FakeClock clock,
  List<String> log,
})
build(List<FleetRow> rows) {
  final source = MemoryFleetSource(rows);
  final clock = FakeClock();
  final log = <String>[];
  final ledger = FleetLedger(
    source: source,
    clock: clock,
    log: log.add,
    machine: 'DESKTOP-1',
    staleAfter: const Duration(hours: 4),
  );
  return (ledger: ledger, source: source, clock: clock, log: log);
}

void main() {
  group('acquire', () {
    test(
      'claims free rows and skips busy, parked and out-of-quota ones',
      () async {
        final now = DateTime.utc(2026, 12, 17, 9);
        final setup = build([
          row('free1'),
          row('free2', lastRunAt: DateTime.utc(2026, 12, 10)),
          row(
            'busy',
            status: FleetStatus.active,
            claimedBy: 'DESKTOP-2',
            claimedAt: now.subtract(const Duration(minutes: 5)),
          ),
          row('parked', status: FleetStatus.suspended),
          row('empty', quota: false, resetAt: DateTime.utc(2027, 1, 1)),
        ]);

        final result = await setup.ledger.acquire(config);

        expect(result.claims.map((claim) => claim.key), ['free1', 'free2']);
        expect(result.takenByOthers, 1);
        expect(result.outOfQuota, 1);
        expect(result.claims.first.account.token, 'ghp_free1');
        expect(result.claims.first.account.key, 'free1');
        // Only the two claimed rows were written.
        expect(setup.source.updates, hasLength(2));
        final stored = setup.source.rows.firstWhere(
          (item) => item.login == 'free1',
        );
        expect(stored.status, FleetStatus.active);
        expect(stored.claimedBy, 'DESKTOP-1');
        expect(stored.claimedAt, now);
        expect(
          setup.log.where((line) => line.contains('claimed')),
          hasLength(2),
        );
      },
    );

    test('respects the account limit', () async {
      final setup = build([row('a'), row('b'), row('c')]);
      final result = await setup.ledger.acquire(config, limit: 2);
      expect(result.claims, hasLength(2));
    });

    test('out-of-quota rows do not use up the limit; spare rows fill it', () async {
      final reset = DateTime.utc(2027, 1, 1);
      final setup = build([
        row('empty1', quota: false, resetAt: reset),
        row('empty2', quota: false, resetAt: reset),
        row('free1'),
        row('free2'),
        row('free3'),
        row('free4'),
      ]);

      final result = await setup.ledger.acquire(config, limit: 4);

      // The two parked rows come first in the scan order and are skipped; the
      // next two usable rows are taken so the run still gets its four.
      expect(
        result.claims.map((claim) => claim.key),
        containsAll(['free1', 'free2', 'free3', 'free4']),
      );
      expect(result.claims, hasLength(4));
      expect(result.outOfQuota, 2);
    });

    test('a limit of zero claims every usable row', () async {
      final reset = DateTime.utc(2027, 1, 1);
      final setup = build([
        row('empty', quota: false, resetAt: reset),
        row('a'),
        row('b'),
        row('c'),
      ]);

      final result = await setup.ledger.acquire(config, limit: 0);

      expect(result.claims.map((claim) => claim.key), ['a', 'b', 'c']);
      expect(result.outOfQuota, 1);
    });

    test('claims run in parallel with a bounded worker pool', () async {
      final source = SlowFleetSource([
        for (var i = 0; i < 12; i++) row('r${i.toString().padLeft(2, '0')}'),
      ]);
      final ledger = FleetLedger(
        source: source,
        clock: FakeClock(),
        log: (_) {},
        machine: 'DESKTOP-1',
        claimWorkers: 4,
      );

      final result = await ledger.acquire(config, limit: 6);

      expect(result.claims, hasLength(6));
      expect(source.peak, greaterThan(1), reason: 'claims overlap in flight');
      expect(source.peak, lessThanOrEqualTo(4), reason: 'bounded pool');
      expect(
        result.claims.map((claim) => claim.key),
        ['r00', 'r01', 'r02', 'r03', 'r04', 'r05'],
        reason: 'result order stays the scan order',
      );
    });

    test('held rows are skipped and do not use up the limit', () async {
      final mineAt = DateTime.utc(2026, 12, 17, 8, 55);
      final setup = build([
        row(
          'mine',
          status: FleetStatus.active,
          claimedBy: 'DESKTOP-1',
          claimedAt: mineAt,
        ),
        row('new1'),
        row('new2'),
      ]);

      final result = await setup.ledger.acquire(
        config,
        limit: 1,
        heldIds: {'mine'},
      );

      expect(result.claims.map((claim) => claim.key), ['new1']);
      expect(result.takenByOthers, 0);
      // The held row was not written again: its claim time is untouched.
      final mine = setup.source.rows.firstWhere((item) => item.login == 'mine');
      expect(mine.claimedAt, mineAt);
      expect(setup.source.updates, hasLength(1));
    });

    test('takes over a claim left behind by a crashed PC', () async {
      final setup = build([
        row(
          'stale',
          status: FleetStatus.active,
          claimedBy: 'DEAD-PC',
          claimedAt: DateTime.utc(2026, 12, 17, 1),
        ),
      ]);

      final result = await setup.ledger.acquire(config);

      expect(result.claims.single.key, 'stale');
      expect(result.claims.single.row.claimedBy, 'DESKTOP-1');
      expect(
        setup.log.any(
          (line) => line.contains('the claim from DEAD-PC is stale'),
        ),
        isTrue,
      );
    });

    test('reclaims its own stale leftovers after a restart', () async {
      final setup = build([
        row(
          'mine',
          status: FleetStatus.active,
          claimedBy: 'DESKTOP-1',
          claimedAt: DateTime.utc(2026, 12, 17, 4),
        ),
      ]);

      final result = await setup.ledger.acquire(config);
      expect(result.claims.single.key, 'mine');
      expect(
        setup.log.any((line) => line.contains('this PC left it behind')),
        isTrue,
      );
    });

    test('does not reclaim a fresh claim held by a second instance', () async {
      final setup = build([
        row(
          'mine',
          status: FleetStatus.active,
          claimedBy: 'DESKTOP-1',
          claimedAt: DateTime.utc(2026, 12, 17, 8, 55),
        ),
      ]);

      final result = await setup.ledger.acquire(config);
      expect(result.claims, isEmpty);
      expect(result.takenByOthers, 1);
      final stored = setup.source.rows.single;
      expect(stored.status, FleetStatus.active);
      expect(stored.claimedBy, 'DESKTOP-1');
    });

    test('an expired quota is cleared and the row is claimed again', () async {
      final setup = build([
        row('reset', quota: false, resetAt: DateTime.utc(2026, 11, 1)),
      ]);

      final result = await setup.ledger.acquire(config);

      expect(result.claims.single.key, 'reset');
      expect(result.claims.single.row.quotaAvailable, isTrue);
      expect(result.claims.single.row.resetAt, isNull);
      expect(
        setup.log.any(
          (line) => line.contains('usable again after the monthly reset'),
        ),
        isTrue,
      );
    });

    test('a lost race counts as taken by someone else', () async {
      final setup = build([row('race')]);
      setup.source.dropNextRead = true;

      final result = await setup.ledger.acquire(config);

      expect(result.claims, isEmpty);
      expect(result.takenByOthers, 1);
    });

    test('a row lost to another PC does not stop the next one', () async {
      final setup = build([row('a'), row('b')]);
      setup.source.loseClaim.add('a');

      final result = await setup.ledger.acquire(config);

      expect(result.claims.map((claim) => claim.key), ['b']);
      expect(result.takenByOthers, 1);
      expect(
        setup.log.any((line) => line.contains('was taken by another KM')),
        isTrue,
      );
      // The row it lost is left alone: the winner's claim is untouched.
      final lost = setup.source.rows.firstWhere((item) => item.login == 'a');
      expect(lost.claimedBy, isEmpty);
    });

    test('rows without a token are never claimed', () async {
      final setup = build([
        const FleetRow(id: 'blank', login: 'blank', token: ''),
        row('real'),
      ]);

      final result = await setup.ledger.acquire(config);
      expect(result.claims.single.key, 'real');
    });
  });

  group('release', () {
    test('a finished account goes back free with its quota intact', () async {
      final setup = build([row('done')]);
      final acquired = await setup.ledger.acquire(config);

      final ok = await setup.ledger.release(
        config,
        acquired.claims.single,
        FleetOutcome.done,
      );

      expect(ok, isTrue);
      final stored = setup.source.rows.single;
      expect(stored.status, FleetStatus.inactive);
      expect(stored.quotaAvailable, isTrue);
      expect(stored.resetAt, isNull);
      expect(stored.claimedBy, isEmpty);
      expect(stored.claimedAt, isNull);
      expect(stored.lastResult, contains('done'));
    });

    test('quota exhaustion is parked until the first of next month', () async {
      final setup = build([row('empty')]);
      final acquired = await setup.ledger.acquire(config);

      await setup.ledger.release(
        config,
        acquired.claims.single,
        FleetOutcome.quota,
        detail: 'until 2027-01-01',
      );

      final stored = setup.source.rows.single;
      expect(stored.status, FleetStatus.inactive);
      expect(stored.quotaAvailable, isFalse);
      expect(stored.resetAt, DateTime.utc(2027, 1, 1));
      expect(stored.lastResult, contains('no quota'));
      expect(stored.lastResult, contains('until 2027-01-01'));
    });

    test('a dead token is suspended for good', () async {
      final setup = build([row('dead')]);
      final acquired = await setup.ledger.acquire(config);

      await setup.ledger.release(
        config,
        acquired.claims.single,
        FleetOutcome.suspended,
        detail: 'HTTP 401',
      );

      final stored = setup.source.rows.single;
      expect(stored.status, FleetStatus.suspended);
      expect(stored.claimedBy, isEmpty);
    });

    test('a late release leaves a newer claim untouched', () async {
      final setup = build([row('a')]);
      final acquired = await setup.ledger.acquire(config);
      final oldClaim = acquired.claims.single;

      // The row auto-released and another PC claimed it with a newer stamp.
      final later = DateTime.utc(2026, 12, 17, 10);
      await setup.source.updateRow(config, 'a', {
        FleetColumns.status: FleetStatus.active.wire,
        FleetColumns.claimedBy: 'DESKTOP-2',
        FleetColumns.claimedAt: isoStamp(later),
        FleetColumns.lastRunAt: isoStamp(later),
        FleetColumns.lastResult: 'PC-2 is working',
      });

      final ok = await setup.ledger.release(
        config,
        oldClaim,
        FleetOutcome.done,
        detail: 'late finish',
      );

      expect(ok, isFalse);
      final stored = setup.source.rows.single;
      expect(stored.status, FleetStatus.active);
      expect(stored.claimedBy, 'DESKTOP-2');
      expect(stored.lastRunAt, later);
      expect(stored.lastResult, 'PC-2 is working');
      expect(
        setup.log.any(
          (line) => line.contains('left the newer owner untouched'),
        ),
        isTrue,
      );
    });

    test('the run stop gives every claim back', () async {
      final setup = build([row('a'), row('b')]);
      final acquired = await setup.ledger.acquire(config);

      await setup.ledger.releaseAll(
        config,
        acquired.claims,
        FleetOutcome.stopped,
      );

      expect(
        setup.source.rows.every((item) => item.status == FleetStatus.inactive),
        isTrue,
      );
      expect(
        setup.source.rows.every((item) => item.lastResult.contains('stopped')),
        isTrue,
      );
    });
  });

  group('publish', () {
    test('adds a local token once and reuses the row afterwards', () async {
      final setup = build([]);
      const account = Account(
        key: 'mapi500',
        token: 'ghp_new',
        login: 'mapi500',
        source: AccountSource.file,
      );

      final created = await setup.ledger.publish(config, account);
      final again = await setup.ledger.publish(config, account);

      expect(created!.login, 'mapi500');
      expect(created.token, 'ghp_new');
      expect(created.id, 'mapi500');
      expect(again!.id, created.id);
      expect(setup.source.creates, 1);
      expect(setup.source.rows, hasLength(1));
    });
  });

  group('reset date', () {
    test('is midnight on the first of next month', () {
      expect(
        nextQuotaResetMoment(DateTime.utc(2026, 12, 18)),
        DateTime.utc(2027, 1, 1),
      );
      expect(
        nextQuotaResetMoment(DateTime.utc(2026, 6, 30)),
        DateTime.utc(2026, 7, 1),
      );
    });
  });
}
