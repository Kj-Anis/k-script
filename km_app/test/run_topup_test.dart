/// The running loop tops up from the table after each pass: a token uploaded
/// while the loop is going joins the next pass, within the account limit.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/controllers/logs_controller.dart';
import 'package:km_app/controllers/run_controller.dart';
import 'package:km_app/core/clock.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/models/gap.dart';
import 'package:km_app/models/pipeline_config.dart';
import 'package:km_app/models/run_mode.dart';
import 'package:km_app/services/fleet_ledger.dart';
import 'package:km_app/services/quota_store.dart';

import 'support/fakes.dart';
import 'support/memory_fleet_source.dart';

const config = AppwriteConfig(
  endpoint: 'https://cloud.appwrite.io/v1',
  projectId: 'proj',
  apiKey: 'key',
  databaseId: 'git_token',
  collectionId: 'github_accounts',
);

FleetRow row(String login) => FleetRow(
  id: login,
  login: login,
  token: 'ghp_$login',
);

/// A two-loop deploy run over [source], with the first [claimLimit] rows
/// already claimed the way the app claims them before `run.start`.
Future<({
  RunController run,
  LogsController logs,
  FakeApi api,
  int Function() refreshed,
})> startLoop({
  required Directory dir,
  required FakeClock clock,
  required MemoryFleetSource source,
  required int claimLimit,
  required PipelineConfig pipeline,
}) async {
  final ledger = FleetLedger(
    source: source,
    clock: clock,
    log: (_) {},
    machine: 'DESKTOP-1',
  );
  final initial = await ledger.acquire(config, limit: claimLimit);
  expect(initial.claims, isNotEmpty);

  final api = FakeApi(current: codespace(name: 'cs1', idle: 30));
  final logs = LogsController(clock: clock);
  var refreshed = 0;
  final run = RunController(
    api: api,
    probe: FakeProbe(),
    quota: QuotaStore.inDirectory(dir.path, clock),
    logs: logs,
    clock: InternetClock(clock),
  );
  run.fleet = ledger;
  run.fleetConfig = () => config;
  run.ghRunnerFactory = (_, _) => FakeGh();
  run.onFleetChanged = () => refreshed += 1;

  final error = await run.start(
    mode: RunMode.deploy,
    accounts: initial.claims.map((claim) => claim.account).toList(),
    config: pipeline,
    ghPath: 'gh',
    fleetClaims: initial.claims,
  );
  expect(error, isNull);
  return (run: run, logs: logs, api: api, refreshed: () => refreshed);
}

PipelineConfig pipeline({int accountLimit = 3}) => PipelineConfig(
  repo: 'o/r',
  clone: '',
  stopAfter: StopAfter.codespace,
  retries: 0,
  parallel: 1,
  gap: Gap.zero,
  noStop: true,
  loops: 2,
  accountLimit: accountLimit,
);

void main() {
  late Directory dir;
  late FakeClock clock;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('km-topup');
    clock = FakeClock();
  });

  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  test('a token uploaded during the loop joins the next pass', () async {
    final source = MemoryFleetSource([row('a'), row('b')]);

    // Claim the first two rows as the app does at Run, then upload a new
    // token before the loop gets to its second pass. (The test starts the run
    // immediately; `c` is the state a mid-run upload leaves behind.)
    final ledger = FleetLedger(
      source: source,
      clock: clock,
      log: (_) {},
      machine: 'DESKTOP-1',
    );
    final initial = await ledger.acquire(config, limit: 2);
    expect(initial.claims.map((claim) => claim.key), ['a', 'b']);
    source.rows.add(row('c'));

    final api = FakeApi(current: codespace(name: 'cs1', idle: 30));
    final logs = LogsController(clock: clock);
    var refreshed = 0;
    final run = RunController(
      api: api,
      probe: FakeProbe(),
      quota: QuotaStore.inDirectory(dir.path, clock),
      logs: logs,
      clock: InternetClock(clock),
    );
    run.fleet = ledger;
    run.fleetConfig = () => config;
    run.ghRunnerFactory = (_, _) => FakeGh();
    run.onFleetChanged = () => refreshed += 1;

    expect(
      await run.start(
        mode: RunMode.deploy,
        accounts: initial.claims.map((claim) => claim.account).toList(),
        config: pipeline(accountLimit: 3),
        ghPath: 'gh',
        fleetClaims: initial.claims,
      ),
      isNull,
    );
    await run.finished;

    expect(refreshed, 1);
    expect(logs.text, contains('claimed 1 account more as DESKTOP-1'));
    // Loop 1 deployed a,b; loop 2 deployed a,b and the new c.
    final finds = api.calls.where((call) => call == 'find').length;
    expect(finds, 5);
    expect(
      logs.text,
      contains('=== loop 2/2 ==='),
    );
    // Every claim, including the one taken mid-loop, went back free.
    expect(
      source.rows.every((item) => item.status == FleetStatus.inactive),
      isTrue,
    );
    expect(source.rows.every((item) => item.claimedBy.isEmpty), isTrue);
    expect(source.rows.firstWhere((item) => item.login == 'c').lastResult,
        isNotEmpty);
  });

  test('the top-up respects the account limit and leaves spares free', () async {
    final source = MemoryFleetSource([row('a'), row('b')]);
    final ledger = FleetLedger(
      source: source,
      clock: clock,
      log: (_) {},
      machine: 'DESKTOP-1',
    );
    final initial = await ledger.acquire(config, limit: 2);
    expect(initial.claims, hasLength(2));
    // Two new tokens arrive; the run limit is 3, so only one may join.
    source.rows
      ..add(row('c'))
      ..add(row('d'));

    final api = FakeApi(current: codespace(name: 'cs1', idle: 30));
    final logs = LogsController(clock: clock);
    final run = RunController(
      api: api,
      probe: FakeProbe(),
      quota: QuotaStore.inDirectory(dir.path, clock),
      logs: logs,
      clock: InternetClock(clock),
    );
    run.fleet = ledger;
    run.fleetConfig = () => config;
    run.ghRunnerFactory = (_, _) => FakeGh();

    await run.start(
      mode: RunMode.deploy,
      accounts: initial.claims.map((claim) => claim.account).toList(),
      config: pipeline(accountLimit: 3),
      ghPath: 'gh',
      fleetClaims: initial.claims,
    );
    await run.finished;

    expect(logs.text, contains('claimed 1 account more'));
    final finds = api.calls.where((call) => call == 'find').length;
    expect(finds, 5, reason: 'loop 1: 2 accounts, loop 2: 3 accounts');
    final spare = source.rows.firstWhere((item) => item.login == 'd');
    expect(spare.lastRunAt, isNull, reason: 'd was never claimed');
    expect(spare.claimedBy, isEmpty);
  });

  test('with nothing new free the loop runs the same accounts again',
      () async {
    final source = MemoryFleetSource([row('a'), row('b')]);
    final setup = await startLoop(
      dir: dir,
      clock: clock,
      source: source,
      claimLimit: 2,
      pipeline: pipeline(accountLimit: 2),
    );
    await setup.run.finished;

    expect(setup.refreshed(), 0);
    expect(setup.logs.text, isNot(contains('account more')));
    final finds = setup.api.calls.where((call) => call == 'find').length;
    expect(finds, 4, reason: 'two loops of two accounts, no additions');
    expect(
      source.rows.every((item) => item.status == FleetStatus.inactive),
      isTrue,
    );
  });
}
