/// The fleet policy: claiming free rows, skipping the ones another PC holds,
/// taking over abandoned claims and writing each outcome back.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/clock.dart';
import 'package:km_app/models/account.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_outcome.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_snapshot.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/services/fleet_ledger.dart';
import 'package:km_app/services/fleet_source.dart';

import 'support/fakes.dart';

/// The table, in memory. Applies a PATCH the way the server does, so a test
/// that claims or releases a row sees the same stored values.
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

const config = AppwriteConfig(
  endpoint: 'https://cloud.appwrite.io/v1',
  projectId: 'proj',
  apiKey: 'key',
  databaseId: 'main',
  collectionId: 'github_accounts',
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

    test('reclaims its own leftovers after a restart', () async {
      final setup = build([
        row(
          'mine',
          status: FleetStatus.active,
          claimedBy: 'DESKTOP-1',
          claimedAt: DateTime.utc(2026, 12, 17, 5),
        ),
      ]);

      final result = await setup.ledger.acquire(config);
      expect(result.claims.single.key, 'mine');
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

  group('heartbeat', () {
    test('re-stamps the claim so a long run is not stolen', () async {
      final setup = build([row('long')]);
      final acquired = await setup.ledger.acquire(config);
      final first = setup.source.rows.single.claimedAt;

      setup.clock.advance(const Duration(hours: 2));
      final lost = await setup.ledger.heartbeat(config, acquired.claims);

      expect(lost, isEmpty);
      final stored = setup.source.rows.single;
      expect(stored.claimedAt!.isAfter(first!), isTrue);
      expect(stored.claimedBy, 'DESKTOP-1');
    });

    test('never writes over a claim another PC took over', () async {
      final setup = build([row('stolen')]);
      final acquired = await setup.ledger.acquire(config);

      // Another PC decided this claim was stale and started using the account.
      final index = setup.source.rows.indexWhere(
        (item) => item.login == 'stolen',
      );
      setup.source.rows[index] = setup.source.rows[index].copyWith(
        claimedBy: 'DESKTOP-2',
        claimedAt: setup.clock.nowUtc(),
      );

      final lost = await setup.ledger.heartbeat(config, acquired.claims);

      expect(lost, ['stolen']);
      expect(setup.source.rows[index].claimedBy, 'DESKTOP-2');
    });

    test('reports a claim whose row disappeared', () async {
      final setup = build([row('gone')]);
      final acquired = await setup.ledger.acquire(config);
      setup.source.rows.clear();

      final lost = await setup.ledger.heartbeat(config, acquired.claims);

      expect(lost, ['gone']);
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
