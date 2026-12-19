/// The session-hour decisions: stop a live session, restart a stopped one,
/// drop a dead one, and mark a quota refusal — the same branches as
/// `check_account()` and `refresh_account()`.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/errors.dart';
import 'package:km_app/models/account.dart';
import 'package:km_app/models/codespace_state.dart';
import 'package:km_app/models/gap.dart';
import 'package:km_app/models/pipeline_config.dart';
import 'package:km_app/models/scheduled_check.dart';
import 'package:km_app/services/quota_store.dart';
import 'package:km_app/services/round_runner.dart';

import 'support/fakes.dart';

void main() {
  const account = Account(key: 'mapi299', token: 't', login: 'mapi299');

  late Directory dir;
  late FakeClock clock;
  late QuotaStore quota;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('km-round-test');
    clock = FakeClock();
    quota = QuotaStore.inDirectory(dir.path, clock);
  });

  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  ScheduledCheck scheduled() => ScheduledCheck(
        due: DateTime.utc(2026, 12, 17, 9),
        codespace: 'cs1',
        account: account,
      );

  RoundRunner runner({
    required FakeApi api,
    required FakeGh gh,
    required List<String> log,
    PipelineConfig? config,
    void Function(Object row)? onRow,
  }) {
    return RoundRunner(
      api: api,
      gh: gh,
      probe: FakeProbe(),
      quota: quota,
      config: config ??
          const PipelineConfig(
            repo: 'o/r',
            clone: '',
            stopAfter: StopAfter.codespace,
            stopDelayMinutes: 60,
            stopBreakMinutes: 0,
          ),
      runtime: fakeRuntime(clock: clock),
      log: log.add,
      onRow: (row) => onRow?.call(row),
    );
  }

  test('a still running session is stopped, rested and deployed again',
      () async {
    final log = <String>[];
    final api = FakeApi(current: codespace(idle: 30));

    final outcome = await runner(api: api, gh: FakeGh(), log: log)
        .checkAccount(scheduled());

    expect(outcome.ok, isTrue);
    expect(outcome.stops, 1);
    expect(outcome.deploys, 1);
    expect(outcome.state, CodespaceState.available);
    expect(outcome.next, DateTime.utc(2026, 12, 17, 10));
    expect(api.calls, contains('stop'));
    expect(api.calls, contains('start'));
    expect(log.any((line) => line.contains('stopping it')), isTrue);
    expect(log.any((line) => line.contains('deployed again')), isTrue);
    expect(quota.blockedUntil('mapi299'), '');
  });

  test('a session GitHub stopped early is simply deployed again', () async {
    final log = <String>[];
    final api = FakeApi(current: codespace(state: 'Shutdown'));

    final outcome = await runner(api: api, gh: FakeGh(), log: log)
        .checkAccount(scheduled());

    expect(outcome.stops, 0);
    expect(outcome.deploys, 1);
    expect(api.calls, isNot(contains('stop')));
    expect(log.any((line) => line.contains('idle timeout closed it early')),
        isTrue);
  });

  test('a dead codespace is dropped from the round', () async {
    final log = <String>[];
    final api = FakeApi(current: codespace(state: 'Failed'));

    final outcome = await runner(api: api, gh: FakeGh(), log: log)
        .checkAccount(scheduled());

    expect(outcome.skipped, isTrue);
    expect(outcome.deploys, 0);
    expect(outcome.next, isNull);
    expect(api.calls, isNot(contains('start')));
    expect(log.any((line) => line.contains('dropped from the round')), isTrue);
  });

  test('a quota refusal on restart blocks the account', () async {
    final log = <String>[];
    final api = FakeApi(current: codespace(state: 'Shutdown'))
      ..startError = const ApiError(402, '/start', 'out of monthly');

    final outcome = await runner(api: api, gh: FakeGh(), log: log)
        .checkAccount(scheduled());

    expect(outcome.quota, isTrue);
    expect(outcome.deploys, 0);
    expect(quota.blockedUntil('mapi299'), '2027-01-01');
    expect(
      log.any((line) => line.contains('monthly quota is used up')),
      isTrue,
    );
  });

  test('a token GitHub rejects during the round is flagged suspended',
      () async {
    final log = <String>[];
    final api = FakeApi(current: codespace(state: 'Shutdown'))
      ..startError = const ApiError(401, '/start', 'Bad credentials');

    final outcome = await runner(api: api, gh: FakeGh(), log: log)
        .checkAccount(scheduled());

    expect(outcome.suspended, isTrue);
    expect(outcome.quota, isFalse);
    expect(outcome.failures, 0);
    expect(outcome.next, isNull);
    expect(log.any((line) => line.contains('no longer accepts the token')),
        isTrue);
  });

  test('cycle touches during the hour, stops, rests and releases', () async {
    final log = <String>[];
    final releases = <String>[];
    final api = FakeApi(current: codespace(idle: 30));
    final gh = FakeGh();
    final runnerInstance = RoundRunner(
      api: api,
      gh: gh,
      probe: FakeProbe(),
      quota: quota,
      config: const PipelineConfig(
        repo: 'o/r',
        clone: '',
        stopAfter: StopAfter.codespace,
        stopDelayMinutes: 60,
        stopBreakMinutes: 10,
        keepaliveMinutes: 20,
        parallel: 1,
        gap: Gap.zero,
      ),
      runtime: fakeRuntime(clock: clock),
      log: log.add,
      onRow: (_) {},
    );

    final ok = await runnerInstance.cycle(
      [
        ScheduledCheck(
          due: DateTime.utc(2026, 12, 17, 10),
          codespace: 'cs1',
          account: account,
        ),
      ],
      onRelease: (item) async {
        releases.add('${item.key}@${clock.nowUtc().toIso8601String()}');
      },
    );

    expect(ok, isTrue);
    expect(gh.count('echo alive'), 2, reason: 'touched at 09:20 and 09:40');
    expect(api.calls, contains('stop'));
    expect(releases, hasLength(1));
    expect(releases.single, startsWith('mapi299@2026-12-17T10:10:00'));
    final releasedAt = DateTime.parse(releases.single.split('@').last);
    expect(
      releasedAt.difference(DateTime.utc(2026, 12, 17, 10, 10)).inMilliseconds,
      inInclusiveRange(0, 1000),
    );
    expect(log.any((line) => line.contains('session cycle complete')), isTrue);
  });

  test('refresh leaves a running session alone', () async {
    final api = FakeApi(current: codespace());

    final outcome = await runner(api: api, gh: FakeGh(), log: <String>[])
        .refreshAccount(scheduled());

    expect(outcome.left, 1);
    expect(outcome.deploys, 0);
    expect(api.calls, isNot(contains('stop')));
    expect(api.calls, isNot(contains('start')));
  });

  test('refresh deploys a stopped session again', () async {
    final api = FakeApi(current: codespace(state: 'Shutdown'));

    final outcome = await runner(api: api, gh: FakeGh(), log: <String>[])
        .refreshAccount(scheduled());

    expect(outcome.deploys, 1);
    expect(outcome.ok, isTrue);
  });

  test('the round stops at max-cycles and reports the queue', () async {
    final log = <String>[];
    final rows = <Object>[];
    final api = FakeApi(current: codespace(state: 'Shutdown'));

    final ok = await runner(
      api: api,
      gh: FakeGh(),
      log: log,
      config: const PipelineConfig(
        repo: 'o/r',
        clone: '',
        stopAfter: StopAfter.codespace,
        stopDelayMinutes: 60,
        stopBreakMinutes: 0,
        maxCycles: 1,
        parallel: 1,
        gap: Gap.zero,
      ),
      onRow: rows.add,
    ).recycle([scheduled()]);

    expect(ok, isTrue);
    expect(api.calls.where((call) => call == 'find').length, 1);
    expect(rows, hasLength(1));
    expect(log.any((line) => line.contains('max cycles (1) reached')), isTrue);
    expect(log.any((line) => line.contains('round: 1 check(s)')), isTrue);
  });
}
