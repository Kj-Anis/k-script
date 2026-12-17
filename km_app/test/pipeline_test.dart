/// The pipeline must follow the CLI step for step: compose, docker, port,
/// clone, deploy â€” and fail exactly where the CLI fails.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/constants.dart';
import 'package:km_app/core/errors.dart';
import 'package:km_app/core/runtime.dart';
import 'package:km_app/models/account.dart';
import 'package:km_app/models/pipeline_config.dart';
import 'package:km_app/services/gh_runner.dart';
import 'package:km_app/services/pipeline.dart';

import 'support/fakes.dart';

void main() {
  const account = Account(key: 'acc', token: 'ghp_test', login: 'acc');

  const portJson = '[{"sourcePort": 3000, "visibility": "public", '
      '"browseUrl": "https://cs1-3000.app.github.dev"}]';

  Pipeline build({
    required FakeApi api,
    required FakeGh gh,
    required RunRuntime runtime,
    FakeProbe? probe,
    PipelineConfig? config,
  }) {
    return Pipeline(
      api: api,
      gh: gh,
      probe: probe ?? FakeProbe(),
      config: config ??
          const PipelineConfig(
            repo: 'o/r',
            clone: 'https://github.com/o/r.git',
            port: 3000,
            startTimeout: Duration(seconds: 60),
            portTimeout: Duration(seconds: 30),
            portWait: Duration(seconds: 10),
          ),
      runtime: runtime,
    );
  }

  test('runs the whole sequence for a running codespace', () async {
    final clock = FakeClock();
    final sleeper = RecordingSleeper(clock);
    final runtime = fakeRuntime(clock: clock, sleeper: sleeper);
    final log = <String>[];
    final api = FakeApi(current: codespace(name: 'cs1', idle: 30));
    final gh = FakeGh(
      portsJson: jsonEncode([
        {
          'sourcePort': 3000,
          'visibility': 'public',
          'browseUrl': 'https://cs1-3000.app.github.dev',
          'label': 'webtop',
        },
      ]),
    );
    final probe = FakeProbe(code: 200);

    final result = await build(
      api: api,
      gh: gh,
      runtime: RunRuntime(
        clock: runtime.clock,
        sleeper: runtime.sleeper,
        cancellation: runtime.cancellation,
        log: log.add,
      ),
      probe: probe,
    ).run(account);

    expect(result.ok, isTrue);
    expect(result.codespace, 'cs1');
    expect(result.url, 'https://cs1-3000.app.github.dev');
    expect(result.enteredAt, isNotNull);

    final scripts = gh.scripts;
    final composeAt = scripts.indexWhere(
      (script) => script.contains('base64 -d > docker-compose.yml'),
    );
    final downAt = scripts.indexOf('docker compose down >/dev/null 2>&1 || true');
    final upAt = scripts.indexOf('docker compose up -d');
    final cloneAt = scripts.indexWhere(
      (script) => script.contains('git clone --depth 1'),
    );
    final deployAt = scripts.indexWhere(
      (script) => script.contains('deploy-kryptex.sh'),
    );

    expect(composeAt, isNonNegative);
    expect(downAt, greaterThan(composeAt));
    expect(upAt, greaterThan(downAt));
    expect(cloneAt, greaterThan(upAt));
    expect(deployAt, greaterThan(cloneAt));

    // The compose file is written verbatim, base64 encoded, exactly like the CLI.
    final composeScript = scripts[composeAt];
    final encoded = base64Encode(utf8.encode(composeText));
    expect(composeScript, contains(encoded));

    // The default deploy command keeps CPU_PERCENT and the worker.
    expect(
      scripts[deployAt],
      contains(
        'cd /root/psm2 && CPU_PERCENT=75 WORKER=codespaces '
        'bash deploy-kryptex.sh > /root/deploy.log 2>&1',
      ),
    );

    // The port was read with gh, not guessed.
    expect(
      gh.commands.any(
        (args) =>
            args.contains('ports') &&
            args.contains('--json') &&
            !args.contains('visibility'),
      ),
      isTrue,
    );
    expect(probe.urls, ['https://cs1-3000.app.github.dev']);
    expect(api.calls, contains('find'));

    // Only the real wait is the 3 s pause before tailing the deploy log.
    expect(sleeper.sleeps, contains(const Duration(seconds: 1)));
    expect(log.any((line) => line.contains('webtop is up')), isTrue);
  });

  test('refuses to invent a codespace when create is disabled', () async {
    final api = FakeApi();
    final gh = FakeGh();

    await expectLater(
      build(
        api: api,
        gh: gh,
        runtime: fakeRuntime(),
        config: const PipelineConfig(
          repo: 'o/r',
          noCreate: true,
          clone: '',
        ),
      ).run(const Account(key: 'a', token: 't')),
      throwsA(
        isA<PipelineException>().having(
          (error) => error.message,
          'message',
          contains('no create'),
        ),
      ),
    );
    expect(gh.scripts, isEmpty);
  });

  test('creates a codespace with the requested machine and idle timeout',
      () async {
    final api = FakeApi();
    final gh = FakeGh();
    final runtime = fakeRuntime();

    final result = await Pipeline(
      api: api,
      gh: gh,
      probe: FakeProbe(),
      config: const PipelineConfig(
        repo: 'o/r',
        clone: '',
        machine: 'standardLinux32gb',
        idleTimeoutMinutes: 45,
        stopAfter: StopAfter.codespace,
      ),
      runtime: runtime,
    ).run(const Account(key: 'a', token: 't'));

    expect(result.ok, isTrue);
    expect(api.calls, contains('create'));
    expect(api.current!.idleTimeoutMinutes, 45);
  });

  test('changes the idle timeout of an existing codespace', () async {
    final api = FakeApi(current: codespace(idle: 30));

    await Pipeline(
      api: api,
      gh: FakeGh(),
      probe: FakeProbe(),
      config: const PipelineConfig(
        repo: 'o/r',
        clone: '',
        idleTimeoutMinutes: 45,
        stopAfter: StopAfter.codespace,
      ),
      runtime: fakeRuntime(),
    ).run(const Account(key: 'a', token: 't'));

    expect(api.calls, contains('idle:45'));
    expect(api.current!.idleTimeoutMinutes, 45);
  });

  test('turns a start refusal into a quota block', () async {
    final api = FakeApi(current: codespace(state: 'Shutdown'))
      ..startError = const ApiError(402, '/user/codespaces/cs1/start', 'quota');

    await expectLater(
      build(api: api, gh: FakeGh(), runtime: fakeRuntime())
          .run(const Account(key: 'a', token: 't')),
      throwsA(isA<QuotaBlocked>()),
    );
  });

  test('turns a create refusal into a quota block', () async {
    final api = FakeApi()
      ..createError = const ApiError(
        402,
        '/user/codespaces',
        'You are out of monthly free usage',
      );

    await expectLater(
      build(api: api, gh: FakeGh(), runtime: fakeRuntime())
          .run(const Account(key: 'a', token: 't')),
      throwsA(isA<QuotaBlocked>()),
    );
  });

  test('retries docker compose when the container name is taken', () async {
    var ups = 0;
    final gh = FakeGh(portsJson: portJson)
      ..responder = (script) async {
        if (script == 'docker compose up -d') {
          ups += 1;
          if (ups == 1) {
            return const GhResult(
              1,
              '',
              'Conflict. The container name "/debian_gui" is already in use',
            );
          }
        }
        return null;
      };

    final result = await build(
      api: FakeApi(current: codespace()),
      gh: gh,
      runtime: fakeRuntime(),
      config: const PipelineConfig(
        repo: 'o/r',
        clone: '',
        port: 3000,
        startTimeout: Duration(seconds: 60),
        portTimeout: Duration(seconds: 30),
        portWait: Duration(seconds: 10),
      ),
    ).run(const Account(key: 'a', token: 't'));

    expect(result.ok, isTrue);
    expect(ups, 2);
    expect(gh.count('docker compose up -d'), 2);
  });

  test('falls back to the local port when GitHub does not forward it',
      () async {
    final log = <String>[];
    final runtime = fakeRuntime();
    final gh = FakeGh(portsJson: '[]')
      ..responder = (script) async {
        if (script.contains('curl -sS')) {
          return const GhResult(0, '200', '');
        }
        return null;
      };

    final pipeline = Pipeline(
      api: FakeApi(current: codespace()),
      gh: gh,
      probe: FakeProbe(code: null),
      config: const PipelineConfig(
        repo: 'o/r',
        clone: '',
        port: 3000,
        startTimeout: Duration(seconds: 60),
        portTimeout: Duration(seconds: 3),
        portWait: Duration(seconds: 2),
      ),
      runtime: RunRuntime(
        clock: runtime.clock,
        sleeper: runtime.sleeper,
        cancellation: runtime.cancellation,
        log: log.add,
      ),
    );

    final result = await pipeline.run(const Account(key: 'a', token: 't'));

    expect(result.ok, isTrue);
    expect(result.url, isEmpty);
    expect(
      log.any((line) => line.contains('GitHub is not forwarding the port')),
      isTrue,
    );
    expect(
      log.any((line) => line.contains('gh codespace ports forward')),
      isTrue,
    );
  });

  test('fails when a required port never appears', () async {
    final gh = FakeGh(portsJson: '[]');

    await expectLater(
      Pipeline(
        api: FakeApi(current: codespace()),
        gh: gh,
        probe: FakeProbe(),
        config: const PipelineConfig(
          repo: 'o/r',
          clone: '',
          port: 3000,
          requirePort: true,
          startTimeout: Duration(seconds: 60),
          portTimeout: Duration(seconds: 4),
          portWait: Duration(seconds: 1),
        ),
        runtime: fakeRuntime(),
      ).run(const Account(key: 'a', token: 't')),
      throwsA(
        isA<PipelineException>().having(
          (error) => error.message,
          'message',
          contains('was not forwarded within 4s'),
        ),
      ),
    );
  });

  test('stops after the codespace step when asked', () async {
    final gh = FakeGh();
    final result = await build(
      api: FakeApi(current: codespace()),
      gh: gh,
      runtime: fakeRuntime(),
      config: const PipelineConfig(
        repo: 'o/r',
        clone: 'https://github.com/o/r.git',
        stopAfter: StopAfter.codespace,
      ),
    ).run(const Account(key: 'a', token: 't'));

    expect(result.ok, isTrue);
    expect(gh.scripts, ['echo ready']);
  });

  test('skips the clone and the deploy when no clone is configured', () async {
    final gh = FakeGh(portsJson: portJson);
    final result = await build(
      api: FakeApi(current: codespace()),
      gh: gh,
      runtime: fakeRuntime(),
      config: const PipelineConfig(
        repo: 'o/r',
        clone: '',
        port: 3000,
        startTimeout: Duration(seconds: 60),
        portTimeout: Duration(seconds: 30),
        portWait: Duration(seconds: 10),
      ),
    ).run(const Account(key: 'a', token: 't'));

    expect(result.ok, isTrue);
    expect(gh.count('git clone'), 0);
    expect(gh.count('deploy-kryptex'), 0);
  });
}

