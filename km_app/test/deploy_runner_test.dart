/// One deploy pass: `[k/N]` progress, retries, quota marking and timers.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/errors.dart';
import 'package:km_app/models/account.dart';
import 'package:km_app/models/gap.dart';
import 'package:km_app/models/pipeline_config.dart';
import 'package:km_app/services/deploy_runner.dart';
import 'package:km_app/services/quota_store.dart';

import 'support/fakes.dart';

void main() {
  late Directory dir;
  late FakeClock clock;
  late QuotaStore quota;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('km-deploy-test');
    clock = FakeClock();
    quota = QuotaStore.inDirectory(dir.path, clock);
  });

  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  test('reports ok and failed accounts and schedules a timer each', () async {
    final api = FakeApi(current: codespace(name: 'cs1', idle: 30))
      ..findErrors['bad'] = StateError('ssh died');
    final log = <String>[];
    final progress = <String>[];
    final results = <String>[];

    final runner = DeployRunner(
      api: api,
      gh: FakeGh(),
      probe: FakeProbe(),
      quota: quota,
      config: const PipelineConfig(
        repo: 'o/r',
        clone: '',
        stopAfter: StopAfter.codespace,
        retries: 1,
        retryDelay: Duration(seconds: 1),
        parallel: 1,
        gap: Gap.zero,
      ),
      runtime: fakeRuntime(clock: clock),
      log: log.add,
      onProgress: ({
        required int done,
        required int total,
        required int ok,
        required int failed,
        required int quota,
      }) =>
          progress.add('$done/$total ok=$ok failed=$failed quota=$quota'),
      onResult: (account, result) =>
          results.add('${account.key}:${result.ok}'),
    );

    final summary = await runner.runPass(const [
      Account(key: 'good', token: 'good', login: 'good'),
      Account(key: 'bad', token: 'bad', login: 'bad'),
    ]);

    expect(summary.total, 2);
    expect(summary.ok, 1);
    expect(summary.failed, 1);
    expect(summary.quota, 0);
    expect(summary.scheduled, hasLength(1));
    expect(summary.scheduled.single.codespace, 'cs1');
    expect(
      summary.scheduled.single.due,
      DateTime.utc(2026, 12, 17, 9, 40),
      reason: 'due = enteredAt + --stop-delay (40 min by default)',
    );

    expect(progress, ['1/2 ok=1 failed=0 quota=0', '2/2 ok=1 failed=1 quota=0']);
    expect(results, ['good:true', 'bad:false']);
    expect(log.any((line) => line.startsWith('[0/2] deploying 2 account(s)')),
        isTrue);
    expect(log.any((line) => line.contains('[1/2] good: ok')), isTrue);
    expect(log.any((line) => line.contains('[2/2] bad: FAILED')), isTrue);
    expect(log.any((line) => line.contains('codespace timer: check at')), isTrue);

    // The failing account was retried exactly once.
    final finds = api.calls.where((call) => call == 'find').length;
    expect(finds, 3);
  });

  test('a quota refusal marks the journal and is counted separately', () async {
    final api = FakeApi()
      ..createError = const ApiError(402, '/user/codespaces', 'out of monthly');
    final log = <String>[];

    final runner = DeployRunner(
      api: api,
      gh: FakeGh(),
      probe: FakeProbe(),
      quota: quota,
      config: const PipelineConfig(
        repo: 'o/r',
        clone: '',
        stopAfter: StopAfter.codespace,
        parallel: 1,
        gap: Gap.zero,
      ),
      runtime: fakeRuntime(clock: clock),
      log: log.add,
    );

    final summary = await runner.runPass(const [
      Account(key: 'mapi299', token: 't', login: 'mapi299'),
    ]);

    expect(summary.ok, 0);
    expect(summary.failed, 0);
    expect(summary.quota, 1);
    expect(summary.scheduled, isEmpty);

    expect(quota.blockedUntil('mapi299'), '2027-01-01');
    expect(quota.entry('mapi299')!.quota, 'blocked');
    expect(log.any((line) => line.contains('no quota left; skipped until')),
        isTrue);
  });

  test('an empty list does nothing', () async {
    final summary = await DeployRunner(
      api: FakeApi(),
      gh: FakeGh(),
      probe: FakeProbe(),
      quota: quota,
      config: const PipelineConfig(),
      runtime: fakeRuntime(),
      log: (_) {},
    ).runPass(const []);

    expect(summary.total, 0);
    expect(summary.scheduled, isEmpty);
  });
}
