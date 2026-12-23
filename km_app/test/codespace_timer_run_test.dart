/// Per-account 40-minute codespace timers run beside the deploy pass: each
/// account stops its own codespace with its own token, and a timer firing for
/// one account never blocks the other accounts' work.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/controllers/logs_controller.dart';
import 'package:km_app/controllers/run_controller.dart';
import 'package:km_app/core/clock.dart';
import 'package:km_app/models/codespace.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/models/gap.dart';
import 'package:km_app/models/pipeline_config.dart';
import 'package:km_app/models/run_mode.dart';
import 'package:km_app/models/turso_config.dart';
import 'package:km_app/services/fleet_ledger.dart';
import 'package:km_app/services/quota_store.dart';

import 'support/fakes.dart';
import 'support/manual_timers.dart';
import 'support/memory_fleet_source.dart';

const config = TursoConfig(databaseUrl: 'libsql://test', authToken: 'token');

PipelineConfig timerConfig({int accountLimit = 2}) => PipelineConfig(
      repo: 'o/r',
      clone: '',
      stopAfter: StopAfter.codespace,
      retries: 0,
      parallel: 1,
      gap: Gap.zero,
      noStop: false,
      loops: 1,
      accountLimit: accountLimit,
      stopDelayMinutes: 40,
      stopBreakMinutes: 0,
      keepaliveMinutes: 0,
    );

/// A FakeApi whose `findCodespace` for [blockedToken] waits for [gate].
class GatedApi extends FakeApi {
  GatedApi({super.current, required this.blockedToken});

  final String blockedToken;
  final Completer<void> gate = Completer<void>();

  @override
  Future<Codespace?> findCodespace(
    String token, {
    String? name,
    String repo = '',
  }) async {
    if (token == blockedToken) {
      await gate.future;
    }
    return super.findCodespace(token, name: name, repo: repo);
  }
}

Future<({
  RunController run,
  MemoryFleetSource source,
  LogsController logs,
  FakeApi api,
  ManualTimers timers,
})> startTimedRun(
  Directory dir,
  List<FleetRow> rows, {
  required FakeApi api,
}) async {
  final clock = FakeClock();
  final source = MemoryFleetSource(rows);
  final ledger = FleetLedger(
    source: source,
    clock: clock,
    log: (_) {},
    machine: 'DESKTOP-1',
  );
  final initial = await ledger.acquire(config, limit: rows.length);
  expect(initial.claims, isNotEmpty);

  final logs = LogsController(clock: clock);
  final run = RunController(
    api: api,
    probe: FakeProbe(),
    quota: QuotaStore.inDirectory(dir.path, clock),
    logs: logs,
    clock: InternetClock(clock),
  );
  final timers = ManualTimers();
  run.fleet = ledger;
  run.fleetConfig = () => config;
  run.ghRunnerFactory = (_, _) => FakeGh();
  run.timerFactory = timers.create;

  final error = await run.start(
    mode: RunMode.deploy,
    accounts: initial.claims.map((claim) => claim.account).toList(),
    config: timerConfig(accountLimit: rows.length),
    ghPath: 'gh',
    fleetClaims: initial.claims,
  );
  expect(error, isNull);
  return (run: run, source: source, logs: logs, api: api, timers: timers);
}

Future<void> waitFor(bool Function() check, String what) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!check()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('km-timer-run');
  });

  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  test('each account stops its own codespace after its 40-minute timer',
      () async {
    final api = FakeApi(current: codespace(name: 'cs1'));
    final setup = await startTimedRun(
      dir,
      [
        FleetRow(id: 'a', login: 'a', token: 'ghp_a'),
        FleetRow(id: 'b', login: 'b', token: 'ghp_b'),
      ],
      api: api,
    );

    await waitFor(() => setup.timers.activeCount == 2, 'two account timers');
    for (final item in setup.timers.items) {
      expect(
        item.duration.inSeconds,
        inInclusiveRange(2399, 2401),
        reason: 'timer is started from codespace entry + 40 min',
      );
    }
    expect(api.stopCalls, isEmpty, reason: 'nothing stops before the timer');

    // Fire only account a's timer while account b is still waiting.
    expect(setup.timers.fire(), isTrue);
    await waitFor(
      () => setup.source.rows
          .firstWhere((row) => row.id == 'a')
          .status == FleetStatus.inactive,
      'account a release',
    );
    expect(api.stopCalls, [(token: 'ghp_a', name: 'cs1')]);
    final rowB = setup.source.rows.firstWhere((row) => row.id == 'b');
    expect(rowB.status, FleetStatus.active);
    expect(rowB.claimedBy, 'DESKTOP-1');
    expect(setup.run.isRunning, isTrue);

    // Now fire account b's timer.
    expect(setup.timers.fire(), isTrue);
    await setup.run.finished;
    expect(api.stopCalls, [
      (token: 'ghp_a', name: 'cs1'),
      (token: 'ghp_b', name: 'cs1'),
    ]);
    expect(
      setup.source.rows.every((row) => row.status == FleetStatus.inactive),
      isTrue,
    );
    expect(
      setup.source.rows.every((row) => row.lastResult.contains('session cycle')),
      isTrue,
    );
  });

  test('a timer firing for account a does not stall account b deploy',
      () async {
    final api = GatedApi(
      current: codespace(name: 'cs1'),
      blockedToken: 'ghp_b',
    );
    final setup = await startTimedRun(
      dir,
      [
        FleetRow(id: 'a', login: 'a', token: 'ghp_a'),
        FleetRow(id: 'b', login: 'b', token: 'ghp_b'),
      ],
      api: api,
    );

    // a has entered and its timer is running, but b is still blocked inside
    // the deploy pass.
    await waitFor(() => setup.timers.activeCount == 1, 'account a timer');
    await waitFor(
      () => setup.logs.text.contains('[1/2] a: ok'),
      'account a deploy result',
    );
    expect(setup.run.isRunning, isTrue);

    // Stop a through its independent timer while b is still blocked.
    expect(setup.timers.fire(), isTrue);
    await waitFor(
      () => api.stopCalls.length == 1,
      'account a codespace stop',
    );
    await waitFor(
      () => setup.source.rows
          .firstWhere((row) => row.id == 'a')
          .status == FleetStatus.inactive,
      'account a release',
    );
    expect(api.stopCalls.single, (token: 'ghp_a', name: 'cs1'));

    // b was blocked in the deploy pass and still finishes normally after a's
    // timer has already fired.
    api.gate.complete();
    await waitFor(() => setup.timers.activeCount == 1, 'account b timer');
    expect(
      api.stopCalls.single,
      (token: 'ghp_a', name: 'cs1'),
      reason: 'b is not stopped before its own timer fires',
    );

    expect(setup.timers.fire(), isTrue);
    await setup.run.finished;
    expect(api.stopCalls.last, (token: 'ghp_b', name: 'cs1'));
  });
}
