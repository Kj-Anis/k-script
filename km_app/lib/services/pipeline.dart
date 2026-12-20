/// The deploy pipeline: codespace -> docker/webtop -> clone + deploy.
///
/// A line-by-line port of `run_pipeline()` and its helpers from
/// `cli/codespaces_cli.py`, with every external effect injected so the whole
/// sequence can be tested without GitHub or a real codespace.
library;

import 'dart:async';
import 'dart:convert';

import '../core/constants.dart';
import '../core/errors.dart';
import '../core/runtime.dart';
import '../core/shell.dart';
import '../models/account.dart';
import '../models/codespace.dart';
import '../models/codespace_state.dart';
import '../models/pipeline_config.dart';
import '../models/pipeline_result.dart';
import '../models/port_info.dart';
import 'codespace_api.dart';
import 'gh_runner.dart';
import 'web_probe.dart';

class Pipeline {
  Pipeline({
    required this.api,
    required this.gh,
    required this.probe,
    required this.config,
    required this.runtime,
    this.onEntered,
    this.compose = composeText,
    this.container = defaultContainer,
  });

  final CodespaceApi api;
  final GhRunner gh;
  final WebProbe probe;
  final PipelineConfig config;
  final RunRuntime runtime;
  final String compose;
  final String container;

  /// Called as soon as the codespace is running and the pipeline enters it,
  /// before the SSH/deploy steps; a later stop or failure must not hide that
  /// the codespace has already started.
  final void Function(DateTime enteredAt, String codespace)? onEntered;

  Future<PipelineResult> run(Account account) async {
    final token = account.token;

    var codespace = await api.findCodespace(
      token,
      name: config.codespaceName,
      repo: config.repo,
    );

    if (codespace == null) {
      if (config.noCreate) {
        throw PipelineException(
          'no codespace for "${config.repo}" and "no create" is set',
        );
      }
      runtime.log('creating a codespace from ${config.repo} ...');
      try {
        codespace = await api.createCodespace(
          token,
          repo: config.repo,
          machine: config.machine,
          idleTimeout: (config.idleTimeoutMinutes ?? 0) > 0
              ? config.idleTimeoutMinutes
              : null,
        );
      } on ApiError catch (error) {
        // GitHub refuses the creation too when the monthly quota is gone.
        if (isQuotaError(error)) {
          throw QuotaBlocked(error.message);
        }
        rethrow;
      }
      runtime.log('codespace created: ${codespace.name}');
    }

    final name = codespace.name;
    final repoLabel = codespace.repo.isEmpty ? 'unknown repo' : codespace.repo;
    runtime.log('codespace: $name ($repoLabel)');

    final idle = config.idleTimeoutMinutes;
    if (idle != null && idle > 0 && codespace.idleTimeoutMinutes != idle) {
      try {
        await api.setIdleTimeout(token, name, idle);
        codespace.setIdleTimeout(idle);
        runtime.log('idle timeout set to $idle min');
      } on ApiError catch (error) {
        runtime.log('could not change the idle timeout: ${error.message}');
      }
    }

    codespace = await _ensureAvailable(token, codespace);
    final enteredAt = runtime.nowUtc();
    onEntered?.call(enteredAt, name);
    runtime.log('codespace is ${codespace.state.label}; waiting for ssh ...');
    await _waitSsh(
      token,
      name,
      timeout: _min(config.startTimeout, const Duration(seconds: 300)),
    );

    if (config.stopAfter == StopAfter.codespace) {
      runtime.log('stopping after the codespace step.');
      return PipelineResult(ok: true, enteredAt: enteredAt, codespace: name);
    }

    await _writeCompose(token, name);
    await _dockerUp(token, name);

    if (config.stopAfter == StopAfter.terminal) {
      runtime.log('stopping after the terminal step.');
      return PipelineResult(ok: true, enteredAt: enteredAt, codespace: name);
    }

    runtime.log('looking for forwarded port ${config.port} ...');
    var url = '';
    PortInfo? item;
    try {
      item = await _waitPort(
        token,
        name,
        config.port,
        timeout: config.requirePort ? config.portTimeout : config.portWait,
      );
    } on PipelineException catch (_) {
      item = null;
    }

    if (item != null) {
      url = _portUrl(codespace, config.port, item);
      runtime.log('port ${config.port} is forwarded: $url');
      final answered = await _waitApp(url, config.portTimeout);
      if (!answered) {
        throw PipelineException('the forwarded app did not answer: $url');
      }
      runtime.log('webtop is up: $url');
    } else if (config.requirePort) {
      throw PipelineException(
        'port ${config.port} was not forwarded within '
        '${config.portTimeout.inSeconds}s',
      );
    } else {
      final status = await _localProbe(token, name, config.port);
      if (status == null || status < 200 || status >= 400) {
        throw PipelineException(
          'webtop on port ${config.port} does not answer inside the codespace '
          '(HTTP $status)',
        );
      }
      runtime.log(
        'webtop answers on 127.0.0.1:${config.port} inside the codespace '
        '(HTTP $status); GitHub is not forwarding the port without an editor '
        'client - continuing with the deploy.',
      );
      runtime.log('local access: gh codespace ports forward ${config.port}:'
          '${config.port} -c $name');
    }

    if (config.stopAfter == StopAfter.port) {
      runtime.log('stopping after the port step.');
      return PipelineResult(
        ok: true,
        enteredAt: enteredAt,
        codespace: name,
        url: url,
      );
    }

    await _cloneAndDeploy(token, name);
    runtime.log('done - $url');
    return PipelineResult(
      ok: true,
      enteredAt: enteredAt,
      codespace: name,
      url: url,
    );
  }

  /// Wait out an asynchronous shutdown, then start a stopped codespace.
  Future<Codespace> _ensureAvailable(String token, Codespace input) async {
    var codespace = input;
    var state = codespace.state;

    // GitHub stops codespaces asynchronously; a start request during the
    // shutdown is answered with 409 "already running".
    if (state.isShuttingDown) {
      runtime.log('codespace is ${state.label}; waiting for the shutdown to '
          'finish ...');
      final deadline = runtime.nowUtc().add(const Duration(seconds: 300));
      while (state.isShuttingDown && runtime.nowUtc().isBefore(deadline)) {
        await runtime.sleep(const Duration(seconds: 10));
        codespace = await api.getCodespace(token, codespace.name);
        state = codespace.state;
      }
    }

    if (state.isStopped || state.isDead) {
      runtime.log('codespace ${codespace.name} is '
          '${state == CodespaceState.unknown ? 'stopped' : state.label}; '
          'starting it ...');
      try {
        await api.startCodespace(token, codespace.name);
        codespace = await api.getCodespace(token, codespace.name);
      } on ApiError catch (error) {
        if (isQuotaError(error)) {
          throw QuotaBlocked(error.message);
        }
        if (error.status == 409 &&
            error.message.toLowerCase().contains('already running')) {
          codespace = await api.getCodespace(token, codespace.name);
        } else {
          rethrow;
        }
      }
    }

    final deadline = runtime.nowUtc().add(config.startTimeout);
    final startedAt = runtime.nowUtc();
    while (true) {
      state = codespace.state;
      if (state.isRunning) {
        return codespace;
      }
      if (state.isDead) {
        throw PipelineException('codespace is ${state.label}');
      }
      final now = runtime.nowUtc();
      if (!now.isBefore(deadline)) {
        throw PipelineException(
          'codespace stayed '
          '${state == CodespaceState.unknown ? 'unknown' : state.label} for '
          '${config.startTimeout.inSeconds}s',
        );
      }
      final elapsed = now.difference(startedAt).inSeconds;
      if (elapsed % 30 < 6) {
        runtime.log('codespace is '
            '${state == CodespaceState.unknown ? 'unknown' : state.label}; '
            'waiting ...');
      }
      await runtime.sleep(const Duration(seconds: 6));
      codespace = await api.getCodespace(token, codespace.name);
    }
  }

  Future<void> _waitSsh(
    String token,
    String name, {
    Duration timeout = const Duration(seconds: 300),
  }) async {
    final deadline = runtime.nowUtc().add(timeout);
    var attempt = 0;
    while (runtime.nowUtc().isBefore(deadline)) {
      attempt += 1;
      final result = await gh.ssh(
        token,
        name,
        'echo ready',
        timeout: const Duration(seconds: 40),
      );
      if (result.ok && result.stdout.contains('ready')) {
        return;
      }
      if (attempt == 1 || attempt % 6 == 0) {
        final reason = result.messageUpTo(160).replaceAll('\n', ' ').trim();
        runtime.log(
          'waiting for ssh ($attempt) ...${reason.isEmpty ? '' : ' [$reason]'}',
        );
      }
      await runtime.sleep(const Duration(seconds: 5));
    }
    throw PipelineException('ssh did not answer within ${timeout.inSeconds}s');
  }

  Future<void> _writeCompose(String token, String name) async {
    final encoded = base64Encode(utf8.encode(compose));
    await gh.ssh(
      token,
      name,
      'echo $encoded | base64 -d > docker-compose.yml && '
      'wc -c < docker-compose.yml',
      check: true,
    );
    runtime.log('docker-compose.yml written');
  }

  /// (Re)create the webtop container, clearing a leftover [container] first.
  Future<void> _dockerUp(String token, String name) async {
    await gh.ssh(
      token,
      name,
      'docker compose down >/dev/null 2>&1 || true',
      timeout: const Duration(seconds: 120),
    );
    // `compose down` only removes containers of this compose project. A
    // container started elsewhere still holds the fixed name and `up` dies
    // with "Conflict. The container name ... is already in use".
    await gh.ssh(
      token,
      name,
      'docker rm -f $container >/dev/null 2>&1 || true',
      timeout: const Duration(seconds: 60),
    );

    var result = await gh.ssh(
      token,
      name,
      'docker compose up -d',
      timeout: const Duration(seconds: 180),
    );
    if (!result.ok && '${result.stderr}${result.stdout}'.toLowerCase().contains('already in use')) {
      // A container that restarts itself can take the name back between the
      // removal and `up`; remove it once more and give compose a second go.
      await gh.ssh(
        token,
        name,
        'docker rm -f $container >/dev/null 2>&1 || true',
        timeout: const Duration(seconds: 60),
      );
      result = await gh.ssh(
        token,
        name,
        'docker compose up -d',
        timeout: const Duration(seconds: 180),
      );
    }
    if (!result.ok) {
      throw PipelineException(
        'docker compose up failed: ${result.messageUpTo(600)}',
      );
    }
    runtime.log('docker compose up -d');
    await _ensureContainer(token, name);

    final status = await gh.ssh(
      token,
      name,
      "docker ps --filter name=$container --format '{{.Status}}'",
      timeout: const Duration(seconds: 40),
    );
    if (status.stdout.trim().isNotEmpty) {
      runtime.log('container: ${status.stdout.trim()}');
    }
  }

  Future<void> _ensureContainer(
    String token,
    String name, {
    Duration timeout = const Duration(seconds: 240),
  }) async {
    final info = await gh.ssh(
      token,
      name,
      "docker info --format '{{.ServerVersion}}'",
      timeout: const Duration(seconds: 60),
    );
    if (!info.ok) {
      throw PipelineException(
        'docker is not ready in the codespace: '
        '${info.message.isEmpty ? 'no output' : info.messageUpTo(400)}',
      );
    }
    final deadline = runtime.nowUtc().add(timeout);
    while (runtime.nowUtc().isBefore(deadline)) {
      final inspect = await gh.ssh(
        token,
        name,
        "docker inspect -f '{{.State.Running}}' $container 2>/dev/null "
        '|| echo missing',
        timeout: const Duration(seconds: 40),
      );
      if (inspect.stdout.trim().endsWith('true')) {
        return;
      }
      await runtime.sleep(const Duration(seconds: 5));
    }
    throw PipelineException(
      'container $container did not start within ${timeout.inSeconds}s',
    );
  }

  Future<List<PortInfo>> _ports(String token, String name) async {
    final result = await gh.run(
      token,
      [
        'codespace',
        'ports',
        '-c',
        name,
        '--json',
        'sourcePort,visibility,browseUrl,label',
      ],
      timeout: const Duration(seconds: 60),
    );
    if (!result.ok || result.stdout.trim().isEmpty) {
      return const [];
    }
    try {
      final data = jsonDecode(result.stdout);
      if (data is! List) {
        return const [];
      }
      final ports = <PortInfo>[];
      for (final item in data) {
        final port = PortInfo.fromJson(item);
        if (port != null) {
          ports.add(port);
        }
      }
      return ports;
    } on FormatException {
      return const [];
    }
  }

  Future<void> _setPortVisibility(
    String token,
    String name,
    int port,
  ) async {
    await gh.run(
      token,
      [
        'codespace',
        'ports',
        'visibility',
        '$port:public',
        '-c',
        name,
      ],
      timeout: const Duration(seconds: 60),
    );
  }

  Future<PortInfo> _waitPort(
    String token,
    String name,
    int port, {
    Duration timeout = const Duration(seconds: 900),
  }) async {
    final deadline = runtime.nowUtc().add(timeout);
    final startedAt = runtime.nowUtc();
    var attempt = 0;
    while (runtime.nowUtc().isBefore(deadline)) {
      attempt += 1;
      for (final item in await _ports(token, name)) {
        if (item.sourcePort == port) {
          if (!item.isPublic) {
            try {
              await _setPortVisibility(token, name, port);
            } on Object catch (error) {
              runtime.log('could not make port $port public: $error');
            }
          }
          return item;
        }
      }
      final elapsed = runtime.nowUtc().difference(startedAt).inSeconds;
      if (attempt == 1 || elapsed % 30 < 6) {
        runtime.log('waiting for forwarded port $port '
            '(${elapsed}s/${timeout.inSeconds}s) ...');
      }
      await runtime.sleep(const Duration(seconds: 5));
    }
    throw PipelineException(
      'port $port did not appear within ${timeout.inSeconds}s',
    );
  }

  String _portUrl(Codespace codespace, int port, PortInfo item) {
    if (item.browseUrl.isNotEmpty) {
      return item.browseUrl;
    }
    final base = codespace.webUrl;
    if (base != null) {
      return '${base.replaceFirst(RegExp(r'/+$'), '')}-$port.app.github.dev';
    }
    return 'https://${codespace.name}-$port.app.github.dev';
  }

  Future<bool> _waitApp(String url, Duration timeout) async {
    final deadline = runtime.nowUtc().add(timeout);
    int? last;
    while (runtime.nowUtc().isBefore(deadline)) {
      final status = await probe.status(url);
      if (status != null && status >= 200 && status < 400) {
        return true;
      }
      if (status != null && status != last) {
        runtime.log('forwarded app answers HTTP $status; still waiting ...');
        last = status;
      }
      await runtime.sleep(const Duration(seconds: 10));
    }
    return false;
  }

  Future<int?> _localProbe(String token, String name, int port) async {
    final result = await gh.ssh(
      token,
      name,
      "curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "
      'http://127.0.0.1:$port/ || true',
      timeout: const Duration(seconds: 60),
    );
    final lines = result.stdout.trim().split('\n');
    if (lines.isEmpty) {
      return null;
    }
    return int.tryParse(lines.last.trim());
  }

  Future<GhResult> _containerExec(
    String token,
    String name,
    String script, {
    bool detach = false,
    Duration timeout = const Duration(seconds: 300),
    bool check = false,
  }) {
    final flags = detach ? '-d ' : '';
    final remote = 'docker exec $flags-u root $container '
        'bash -lc ${shellQuote(script)}';
    return gh.ssh(token, name, remote, timeout: timeout, check: check);
  }

  Future<void> _cloneAndDeploy(String token, String name) async {
    if (config.clone.trim().isEmpty) {
      runtime.log('no clone repository configured; skipping the clone and the '
          'deploy.');
      return;
    }
    final quoted = shellQuote(config.clone);
    final prep = 'set -e\n'
        'if ! command -v git >/dev/null 2>&1; then\n'
        '  export DEBIAN_FRONTEND=noninteractive\n'
        '  apt-get update -qq && apt-get install -y -qq --no-install-recommends '
        'git ca-certificates\n'
        'fi\n'
        'if [ -d /root/psm2/.git ]; then cd /root/psm2 && git pull --ff-only '
        '|| true; else git clone --depth 1 $quoted /root/psm2; fi\n'
        'command -v git >/dev/null && echo clone-ok';
    final cloned = await _containerExec(
      token,
      name,
      prep,
      timeout: const Duration(seconds: 600),
    );
    if (!cloned.ok || !cloned.stdout.contains('clone-ok')) {
      throw PipelineException('clone failed: ${cloned.messageUpTo(600)}');
    }
    runtime.log('cloned ${config.clone} inside $container');

    if (config.skipDeploy) {
      return;
    }
    final command = 'cd /root/psm2 && ${config.deployCommand} '
        '> /root/deploy.log 2>&1';
    final started = await _containerExec(
      token,
      name,
      command,
      detach: true,
      timeout: const Duration(seconds: 60),
    );
    if (!started.ok) {
      throw PipelineException(
        'could not start the deploy: ${started.messageUpTo(600)}',
      );
    }
    await runtime.sleep(const Duration(seconds: 3));
    final tail = await _containerExec(
      token,
      name,
      'tail -n 15 /root/deploy.log 2>/dev/null; echo "---"; '
      "pgrep -af 'deploy-kryptex|xmrig|kryptex' || true",
      timeout: const Duration(seconds: 40),
    );
    runtime.log('started: ${config.deployCommand}');
    if (tail.stdout.trim().isNotEmpty) {
      for (final line in tail.stdout.trim().split('\n')) {
        runtime.log('  $line');
      }
    }
    if (config.debug) {
      runtime.log('deploy log: /root/deploy.log inside $name');
    }
  }

  /// Used by the keepalive loop when only the webtop container died.
  Future<void> restartContainer(Account account, String name) async {
    await _writeCompose(account.token, name);
    await _dockerUp(account.token, name);
  }

  /// Used by the keepalive loop when the miner is gone.
  Future<void> deployAgain(Account account, String name) =>
      _cloneAndDeploy(account.token, name);

  static Duration _min(Duration a, Duration b) => a < b ? a : b;
}
