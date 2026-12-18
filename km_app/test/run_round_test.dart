/// What the session-hour round writes back to the shared table: a quota
/// refusal parks the row until the first of next month and a rejected token
/// parks it as suspend, instead of holding it active until the run ends.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/controllers/logs_controller.dart';
import 'package:km_app/controllers/run_controller.dart';
import 'package:km_app/core/clock.dart';
import 'package:km_app/core/errors.dart';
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

/// Starts available on the first deploy pass, then stops cleanly and fails
/// the restart with [failure] when the round tries to start it again.
class RoundRestartApi extends FakeApi {
  RoundRestartApi(this.failure)
    : super(current: codespace(name: 'cs1', idle: 30));

  final Object failure;
  int startAttempts = 0;

  @override
  Future<void> stopCodespace(String token, String name) async {
    calls.add('stop');
    current = codespace(name: 'cs1', state: 'Shutdown', idle: 30);
  }

  @override
  Future<void> startCodespace(String token, String name) async {
    startAttempts += 1;
    throw failure;
  }
}

Future<({
  RunController run,
  MemoryFleetSource source,
  LogsController logs,
  RoundRestartApi api,
})> startRunWithRound(Directory dir, Object failure) async {
  final clock = FakeClock();
  final source = MemoryFleetSource([
    FleetRow(id: 'a', login: 'a', token: 'ghp_a'),
  ]);
  final ledger = FleetLedger(
    source: source,
    clock: clock,
    log: (_) {},
    machine: 'DESKTOP-1',
  );
  final initial = await ledger.acquire(config, limit: 1);
  expect(initial.claims, hasLength(1));

  final api = RoundRestartApi(failure);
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

  final error = await run.start(
    mode: RunMode.deploy,
    accounts: initial.claims.map((claim) => claim.account).toList(),
    config: const PipelineConfig(
      repo: 'o/r',
      clone: '',
      stopAfter: StopAfter.codespace,
      retries: 0,
      parallel: 1,
      gap: Gap.zero,
      noStop: false,
      loops: 1,
      accountLimit: 1,
      stopDelayMinutes: 0,
      stopBreakMinutes: 0,
    ),
    ghPath: 'gh',
    fleetClaims: initial.claims,
  );
  expect(error, isNull);
  return (run: run, source: source, logs: logs, api: api);
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('km-round-writeback');
  });

  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  test('quota exhaustion in the round parks the row until next month',
      () async {
    final setup = await startRunWithRound(
      dir,
      const ApiError(402, '/start', 'out of monthly'),
    );
    await setup.run.finished;

    expect(setup.api.startAttempts, 1);
    final stored = setup.source.rows.single;
    expect(stored.status, FleetStatus.inactive);
    expect(stored.claimedBy, isEmpty);
    expect(stored.quotaAvailable, isFalse);
    expect(stored.resetAt, DateTime.utc(2027, 1, 1));
    expect(stored.lastResult, contains('no quota'));
  });

  test('a token rejected in the round is suspended, not released as done',
      () async {
    final setup = await startRunWithRound(
      dir,
      const ApiError(401, '/start', 'Bad credentials'),
    );
    await setup.run.finished;

    expect(setup.api.startAttempts, 1, reason: 'no retry for a dead token');
    final stored = setup.source.rows.single;
    expect(stored.status, FleetStatus.suspended);
    expect(stored.claimedBy, isEmpty);
    expect(stored.lastResult, contains('suspended'));
    expect(
      setup.logs.text,
      contains('no longer accepts the token'),
    );
  });
}
