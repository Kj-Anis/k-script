/// The deploy cycle writes back to the shared table: after the session hour
/// and the rest, the claim is released as inactive so the next scan can claim
/// it again; quota exhaustion and dead tokens are parked immediately.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/controllers/logs_controller.dart';
import 'package:km_app/controllers/run_controller.dart';
import 'package:km_app/core/clock.dart';
import 'package:km_app/core/errors.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_claim.dart';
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

PipelineConfig cycleConfig({int loops = 1, int accountLimit = 2}) =>
    PipelineConfig(
      repo: 'o/r',
      clone: '',
      stopAfter: StopAfter.codespace,
      retries: 0,
      parallel: 1,
      gap: Gap.zero,
      noStop: false,
      loops: loops,
      accountLimit: accountLimit,
      stopDelayMinutes: 0,
      stopBreakMinutes: 0,
    );

Future<({
  RunController run,
  MemoryFleetSource source,
  LogsController logs,
  FakeApi api,
})> startCycle(
  Directory dir,
  List<FleetRow> rows, {
  required FakeApi api,
  PipelineConfig? pipeline,
  Future<void> Function(FleetClaim claim, DateTime enteredAt)?
  onAccountStarted,
}) async {
  final clock = FakeClock();
  final source = MemoryFleetSource(rows);
  final ledger = FleetLedger(
    source: source,
    clock: clock,
    log: (_) {},
    machine: 'DESKTOP-1',
  );
  final p = pipeline ?? cycleConfig(accountLimit: rows.length);
  final initial = await ledger.acquire(
    config,
    limit: p.accountLimit > 0 ? p.accountLimit : rows.length,
  );
  expect(initial.claims, isNotEmpty);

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
  run.onAccountStarted = onAccountStarted;

  final error = await run.start(
    mode: RunMode.deploy,
    accounts: initial.claims.map((claim) => claim.account).toList(),
    config: p,
    ghPath: 'gh',
    fleetClaims: initial.claims,
  );
  expect(error, isNull);
  return (run: run, source: source, logs: logs, api: api);
}

Future<void> waitUntil(bool Function() check) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!check()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for the fleet row');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('km-cycle');
  });

  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  test('a completed session cycle releases the claim back to inactive',
      () async {
    final api = FakeApi(current: codespace(name: 'cs1', idle: 30));
    final setup = await startCycle(
      dir,
      [FleetRow(id: 'a', login: 'a', token: 'ghp_a')],
      api: api,
    );
    await setup.run.finished;

    expect(setup.logs.text, contains('session cycle complete'));
    expect(api.calls, contains('stop'));
    final stored = setup.source.rows.single;
    expect(stored.status, FleetStatus.inactive);
    expect(stored.claimedBy, isEmpty);
    expect(stored.claimedAt, isNull);
    expect(stored.quotaAvailable, isTrue);
    expect(stored.lastResult, contains('session cycle complete'));
  });

  test('schedules the server release when each codespace is entered',
      () async {
    final calls = <String>[];
    final api = FakeApi(current: codespace(name: 'cs1', idle: 30));
    final setup = await startCycle(
      dir,
      [
        FleetRow(id: 'a', login: 'a', token: 'ghp_a'),
        FleetRow(id: 'b', login: 'b', token: 'ghp_b'),
      ],
      api: api,
      onAccountStarted: (claim, enteredAt) async {
        calls.add('${claim.id}@${enteredAt.toIso8601String()}');
      },
    );
    await setup.run.finished;

    expect(calls, hasLength(2));
    expect(calls.any((item) => item.startsWith('a@')), isTrue);
    expect(calls.any((item) => item.startsWith('b@')), isTrue);
  });

  test('loops: 2 releases the first cycle and rescans for the next', () async {
    final api = FakeApi(current: codespace(name: 'cs1', idle: 30));
    final setup = await startCycle(
      dir,
      [
        FleetRow(id: 'a', login: 'a', token: 'ghp_a'),
        FleetRow(id: 'b', login: 'b', token: 'ghp_b'),
      ],
      api: api,
      pipeline: cycleConfig(loops: 2, accountLimit: 2),
    );
    await setup.run.finished;

    expect(setup.logs.text, contains('starting loop 2/2'));
    expect(
      setup.logs.text,
      contains('claimed 2 accounts more as DESKTOP-1 for the next cycle'),
    );
    final finds = api.calls.where((call) => call == 'find').length;
    expect(finds, 4, reason: 'two accounts deployed in each of the two cycles');
    expect(
      setup.source.rows.every((row) => row.status == FleetStatus.inactive),
      isTrue,
    );
    expect(setup.source.rows.every((row) => row.claimedBy.isEmpty), isTrue);
    expect(
      setup.source.rows.every((row) => row.lastResult.contains('session cycle')),
      isTrue,
    );
  });

  test('quota exhaustion on the deploy pass parks the row until next month',
      () async {
    final api = FakeApi()
      ..createError = const ApiError(402, '/user/codespaces', 'out of monthly');
    final setup = await startCycle(
      dir,
      [FleetRow(id: 'a', login: 'a', token: 'ghp_a')],
      api: api,
    );
    await setup.run.finished;

    await waitUntil(
      () => setup.source.rows.single.status == FleetStatus.inactive,
    );
    final stored = setup.source.rows.single;
    expect(stored.claimedBy, isEmpty);
    expect(stored.quotaAvailable, isFalse);
    expect(stored.resetAt, DateTime.utc(2027, 1, 1));
    expect(stored.lastResult, contains('no quota'));
  });

  test('a dead token on the deploy pass is suspended, not released as done',
      () async {
    final api = FakeApi()
      ..createError = const ApiError(401, '/user/codespaces', 'Bad credentials');
    final setup = await startCycle(
      dir,
      [FleetRow(id: 'a', login: 'a', token: 'ghp_a')],
      api: api,
    );
    await setup.run.finished;

    await waitUntil(
      () => setup.source.rows.single.status == FleetStatus.suspended,
    );
    final stored = setup.source.rows.single;
    expect(stored.claimedBy, isEmpty);
    expect(stored.lastResult, contains('suspended'));
  });
}
