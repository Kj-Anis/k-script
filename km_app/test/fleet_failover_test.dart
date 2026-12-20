/// Multi-project fallback: when one Appwrite project answers with a plan,
/// quota or rate limit the ledger moves to the cloned fallback project, and
/// each claim remembers which project it came from for heartbeat/release.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/errors.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_outcome.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_snapshot.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/services/fleet_ledger.dart';
import 'package:km_app/services/fleet_source.dart';

import 'support/fakes.dart';
import 'support/memory_fleet_source.dart';

class MultiProjectFleetSource implements FleetSource {
  MultiProjectFleetSource(this.tables);

  final Map<String, MemoryFleetSource> tables;
  final List<String> calls = <String>[];
  final Set<String> failFetch = <String>{};
  final Map<String, Object> fetchErrors = <String, Object>{};
  final Set<String> failClaimKeys = <String>{};
  final Set<String> failUpdate = <String>{};
  final Set<String> failGet = <String>{};

  MemoryFleetSource _table(AppwriteConfig config) => tables[config.projectId]!;

  @override
  Future<FleetSnapshot> fetch(AppwriteConfig config, {String? status}) async {
    calls.add('fetch:${config.projectId}');
    final specific = fetchErrors[config.projectId];
    if (specific != null) {
      throw specific;
    }
    if (failFetch.contains(config.projectId)) {
      throw const ApiError(429, '/tablesdb', 'Too many requests');
    }
    return _table(config).fetch(config, status: status);
  }

  @override
  Future<FleetRow?> getRow(AppwriteConfig config, String id) async {
    calls.add('get:${config.projectId}:$id');
    if (failGet.contains(config.projectId)) {
      throw const ApiError(429, '/tablesdb', 'Too many requests');
    }
    return _table(config).getRow(config, id);
  }

  @override
  Future<FleetRow> updateRow(
    AppwriteConfig config,
    String id,
    Map<String, dynamic> data,
  ) async {
    calls.add('update:${config.projectId}:$id');
    if (failUpdate.contains(config.projectId)) {
      throw const ApiError(402, '/tablesdb', 'Quota exceeded');
    }
    return _table(config).updateRow(config, id, data);
  }

  @override
  Future<FleetRow> createRow(
    AppwriteConfig config,
    Map<String, dynamic> data, {
    String? rowId,
  }) async {
    calls.add('create:${config.projectId}:${rowId ?? ''}');
    return _table(config).createRow(config, data, rowId: rowId);
  }

  @override
  Future<FleetRow?> claimRow(
    AppwriteConfig config,
    String id,
    Map<String, dynamic> data,
    String machine,
  ) async {
    calls.add('claim:${config.projectId}:$id');
    if (failClaimKeys.contains('${config.projectId}:$id')) {
      throw const ApiError(
        403,
        '/tablesdb',
        'The maximum number of rows allowed for the selected plan has '
            'reached. Upgrade to increase the limit.',
      );
    }
    return _table(config).claimRow(config, id, data, machine);
  }
}

FleetRow row(String login) => FleetRow(
  id: login,
  login: login,
  token: 'ghp_$login',
  status: FleetStatus.inactive,
  quotaAvailable: true,
);

AppwriteConfig connection(String project) => AppwriteConfig(
  endpoint: 'https://sgp.cloud.appwrite.io/v1',
  projectId: project,
  apiKey: 'key-$project',
  databaseId: 'git_token',
  collectionId: 'github_accounts',
);

AppwriteConfig withFallback(String primary, String fallback) =>
    connection(primary).copyWith(fallback: connection(fallback));

({
  FleetLedger ledger,
  MultiProjectFleetSource source,
  FakeClock clock,
  List<String> log,
})
setup() {
  final source = MultiProjectFleetSource({
    'proj1': MemoryFleetSource([row('a'), row('b')]),
    'proj2': MemoryFleetSource([row('a'), row('b'), row('c')]),
    'proj3': MemoryFleetSource([row('x'), row('y')]),
  });
  final clock = FakeClock();
  final log = <String>[];
  final ledger = FleetLedger(
    source: source,
    clock: clock,
    log: log.add,
    machine: 'DESKTOP-1',
    claimWorkers: 1,
  );
  return (ledger: ledger, source: source, clock: clock, log: log);
}

void main() {
  test('snapshot falls back on a 429 and cools down the limited project', () async {
    final t = setup();
    t.source.failFetch.add('proj1');
    final config = withFallback('proj1', 'proj2');

    final first = await t.ledger.snapshot(config);
    expect(
      first.rows.map((item) => item.id),
      ['a', 'b', 'c'],
      reason: 'the fallback clone served the read',
    );
    expect(t.source.calls, ['fetch:proj1', 'fetch:proj2']);
    expect(
      t.log.single,
      contains('project proj1 hit an Appwrite limit'),
    );
    expect(t.log.single, contains('switching to project proj2'));

    t.source.calls.clear();
    final second = await t.ledger.snapshot(config);
    expect(second.rows, hasLength(3));
    expect(
      t.source.calls,
      ['fetch:proj2'],
      reason: 'the limited project is skipped during the cooldown',
    );

    t.source.calls.clear();
    t.clock.advance(const Duration(minutes: 16));
    await t.ledger.snapshot(config);
    expect(
      t.source.calls,
      ['fetch:proj1', 'fetch:proj2'],
      reason: 'after the cooldown the primary is tried again',
    );
  });

  test('a 403 plan limit message is treated as a limit error', () async {
    final t = setup();
    t.source.fetchErrors['proj1'] = const ApiError(
      403,
      '/tablesdb',
      'The maximum number of requests allowed for the selected plan has '
          'reached. Upgrade to increase the limit.',
    );

    final snapshot = await t.ledger.snapshot(withFallback('proj1', 'proj2'));
    expect(snapshot.rows, isNotEmpty);
    expect(t.source.calls, ['fetch:proj1', 'fetch:proj2']);
  });

  test('acquire continues on the fallback clone when a claim hits a limit', () async {
    final t = setup();
    t.source.failClaimKeys.add('proj1:b');

    final result = await t.ledger.acquire(
      withFallback('proj1', 'proj2'),
      limit: 3,
    );

    expect(result.claims.map((claim) => claim.key), ['a', 'b', 'c']);
    expect(result.claims.first.connection?.projectId, 'proj1');
    expect(result.claims[1].connection?.projectId, 'proj2');
    expect(result.claims[2].connection?.projectId, 'proj2');
    // a was already claimed on proj1, so the clone must not claim it again.
    final fallbackA = t.source.tables['proj2']!.rows.firstWhere(
      (item) => item.id == 'a',
    );
    expect(fallbackA.status, FleetStatus.inactive);
    expect(
      t.source.tables['proj1']!.rows
          .firstWhere((item) => item.id == 'a')
          .status,
      FleetStatus.active,
    );
    expect(
      t.log.any((line) => line.contains('project proj1 hit an Appwrite limit')),
      isTrue,
    );
  });

  test('heartbeat and release go back to the project each claim came from', () async {
    final t = setup();
    t.source.failClaimKeys.add('proj1:b');
    final config = withFallback('proj1', 'proj2');
    final acquired = await t.ledger.acquire(config, limit: 3);
    expect(acquired.claims, hasLength(3));
    t.source.calls.clear();
    t.clock.advance(const Duration(hours: 1));

    final lost = await t.ledger.heartbeat(config, acquired.claims);
    expect(lost, isEmpty);
    expect(t.source.calls, contains('update:proj1:a'));
    expect(t.source.calls, contains('update:proj2:b'));
    expect(t.source.calls, contains('update:proj2:c'));

    t.source.calls.clear();
    await t.ledger.releaseAll(config, acquired.claims, FleetOutcome.done);
    expect(t.source.calls, contains('update:proj1:a'));
    expect(t.source.calls, contains('update:proj2:b'));
    expect(t.source.calls, contains('update:proj2:c'));
    for (final project in ['proj1', 'proj2']) {
      final rows = t.source.tables[project]!.rows;
      expect(
        rows.where((item) => item.status == FleetStatus.active),
        isEmpty,
        reason: '$project claims were released on their own table',
      );
    }
    // proj2's untouched copy of a did not become active by a release write.
    expect(
      t.source.tables['proj2']!.rows
          .firstWhere((item) => item.id == 'a')
          .status,
      FleetStatus.inactive,
    );
  });

  test('a three-level fallback chain reaches the last readable project', () async {
    final t = setup();
    t.source.failFetch.addAll(['proj1', 'proj2']);
    final config = withFallback(
      'proj1',
      'proj2',
    ).copyWith(fallback: connection('proj2').copyWith(fallback: connection('proj3')));

    final snapshot = await t.ledger.snapshot(config);
    expect(snapshot.rows.map((item) => item.id), ['x', 'y']);
    expect(t.source.calls, ['fetch:proj1', 'fetch:proj2', 'fetch:proj3']);

    t.source.calls.clear();
    final acquired = await t.ledger.acquire(config, limit: 2);
    expect(acquired.claims.map((claim) => claim.key), ['x', 'y']);
    expect(
      acquired.claims.every((claim) => claim.connection?.projectId == 'proj3'),
      isTrue,
    );
  });

  test('non-limit errors never switch projects', () async {
    final t = setup();
    t.source.fetchErrors['proj1'] = const ApiError(
      401,
      '/tablesdb',
      'missing scope: rows.read',
    );

    await expectLater(
      t.ledger.snapshot(withFallback('proj1', 'proj2')),
      throwsA(
        isA<ApiError>()
            .having((error) => error.status, 'status', 401)
            .having((error) => error.message, 'message', contains('scope')),
      ),
    );
    expect(t.source.calls, ['fetch:proj1']);
  });

  test('throws when every project is at its limit', () async {
    final t = setup();
    t.source.failFetch.addAll(['proj1', 'proj2']);

    await expectLater(
      t.ledger.acquire(withFallback('proj1', 'proj2'), limit: 2),
      throwsA(isA<ApiError>().having((error) => error.status, 'status', 429)),
    );
    expect(t.source.calls, ['fetch:proj1', 'fetch:proj2']);
  });

  test('publish moves to the fallback project when the primary is limited', () async {
    final t = setup();
    t.source.failFetch.add('proj1');

    final created = await t.ledger.publish(
      withFallback('proj1', 'proj2'),
      row('new').toAccount(),
    );

    expect(created?.login, 'new');
    expect(t.source.calls, contains('create:proj2:new'));
    expect(
      t.source.tables['proj1']!.rows.any((item) => item.login == 'new'),
      isFalse,
    );
    expect(
      t.source.tables['proj2']!.rows.any((item) => item.login == 'new'),
      isTrue,
    );
  });
}
