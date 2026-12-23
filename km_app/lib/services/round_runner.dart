/// The session-hour round: check, stop, rest, deploy again; plus `--refresh`
/// and the keepalive loop. A port of `check_account()`, `recycle_round()`,
/// `refresh_round()` and `keepalive_loop()`.
library;

import 'dart:async';
import 'dart:math';

import '../core/clock.dart';
import '../core/constants.dart';
import '../core/errors.dart';
import '../core/format.dart';
import '../core/pool.dart';
import '../core/runtime.dart';
import '../core/shell.dart';
import '../models/account.dart';
import '../models/codespace.dart';
import '../models/codespace_state.dart';
import '../models/outcome.dart';
import '../models/pipeline_config.dart';
import '../models/pipeline_result.dart';
import '../models/round_row.dart';
import '../models/scheduled_check.dart';
import 'codespace_api.dart';
import 'gh_runner.dart';
import 'pipeline.dart';
import 'quota_store.dart';
import 'web_probe.dart';

class RoundRunner {
  RoundRunner({
    required this.api,
    required this.gh,
    required this.probe,
    required this.quota,
    required this.config,
    required this.runtime,
    required this.log,
    required this.onRow,
    this.writeQuotaJournal = true,
  });

  final CodespaceApi api;
  final GhRunner gh;
  final WebProbe probe;
  final QuotaStore quota;
  final PipelineConfig config;
  final RunRuntime runtime;
  final LogSink log;

  /// Called after every merged check so the UI table updates live.
  final void Function(AccountRoundRow row) onRow;

  /// False for the Turso fleet source: do not read/write local quota JSON.
  final bool writeQuotaJournal;

  Duration get _stopDelay =>
      Duration(milliseconds: (config.stopDelayMinutes * 60000).round());

  Duration get _restTime =>
      Duration(milliseconds: (config.stopBreakMinutes * 60000).round());

  /// True when GitHub rejected the token (401, or a 403 that says suspended /
  /// blocked), the same rule the deploy pass uses.
  bool _tokenDead(Object error) => PipelineResult(
    ok: false,
    error: '$error',
    status: error is ApiError ? error.status : 0,
  ).suspended;

  // -------------------------------------------------------------------------
  // Recycle: the endless session-hour round
  // -------------------------------------------------------------------------

  Future<bool> recycle(List<ScheduledCheck> scheduled) async {
    if (scheduled.isEmpty) {
      log('no codespace was entered; nothing to check.');
      return true;
    }
    final workers = config.parallel < 1 ? 1 : config.parallel;
    final queue = List<ScheduledCheck>.from(scheduled)
      ..sort((a, b) => a.due.compareTo(b.due));

    log('recycling ${queue.length} codespace(s) every '
        '${number(config.stopDelayMinutes)} min: a session GitHub stopped '
        'early is deployed again, one that is still running has its hour, is '
        'stopped, rests ${number(config.stopBreakMinutes)} min and is then '
        'started as a fresh session; the round runs until the quota is used up '
        '(Stop cancels'
        '${config.maxCycles > 0 ? ', max ${config.maxCycles} cycles' : ''}).');
    if (workers > 1) {
      log('checking up to $workers account(s) at a time, starts '
          '${config.gap.label} apart.');
    }
    final first = queue.first;
    final now = runtime.nowUtc();
    if (first.due.isAfter(now.add(const Duration(seconds: 60)))) {
      final minutes = first.due.difference(now).inMinutes;
      log('first check at ${formatClock(first.due.toLocal())} (in $minutes '
          'min); the others follow when their hour is up.');
    }

    var okAll = true;
    var checks = 0;
    var redeployed = 0;
    var stopped = 0;
    var skipped = 0;
    final stats = <String, AccountRoundRow>{};
    final inFlight = <String, String>{};
    final running = <int, Future<_RoundDone>>{};
    final announced = <String>{};
    final random = Random();
    DateTime? lastStart;
    var nextGap = Duration.zero;

    try {
      while (queue.isNotEmpty || running.isNotEmpty) {
        var slept = false;

        while (queue.isNotEmpty && running.length < workers) {
          if (config.maxCycles > 0 && checks >= config.maxCycles) {
            break;
          }
          final clockNow = runtime.nowUtc();
          final head = queue.first;

          if (head.due.isAfter(clockNow)) {
            final wait = head.due.difference(clockNow);
            if (wait.inSeconds >= 60 && announced.add(head.codespace)) {
              log('waiting ${(wait.inSeconds / 60).toStringAsFixed(1)} min '
                  'before checking ${head.codespace} ...');
            }
            await runtime.sleep(_minDuration(
              wait,
              const Duration(milliseconds: 500),
            ));
            slept = true;
            break;
          }

          if (lastStart != null) {
            final gapDue = lastStart.add(nextGap);
            if (clockNow.isBefore(gapDue)) {
              await runtime.sleep(_minDuration(
                gapDue.difference(clockNow),
                const Duration(milliseconds: 500),
              ));
              slept = true;
              break;
            }
          }

          final check = queue.removeAt(0);
          checks += 1;
          inFlight[check.codespace] = check.account.label;
          lastStart = clockNow;
          nextGap = Duration(
            milliseconds: (config.gap.pick(random) * 1000).round(),
          );
          running[checks] = _guardCheck(checks, check);
        }

        if (running.isEmpty) {
          if (queue.isEmpty) {
            break;
          }
          if (config.maxCycles > 0 && checks >= config.maxCycles) {
            break;
          }
          if (!slept) {
            await runtime.sleep(const Duration(milliseconds: 50));
          }
          continue;
        }

        final done = await Future.any(running.values);
        running.remove(done.id);
        inFlight.remove(done.check.codespace);

        okAll = okAll && done.outcome.ok;
        redeployed += done.outcome.deploys;
        stopped += done.outcome.stops;
        if (done.outcome.skipped) {
          skipped += 1;
        }
        _merge(stats, done.check.account, done.outcome);

        if (done.outcome.next != null) {
          queue.add(ScheduledCheck(
            due: done.outcome.next!,
            codespace: done.outcome.codespace,
            account: done.check.account,
          ));
          queue.sort((a, b) => a.due.compareTo(b.due));
        }
      }

      if (config.maxCycles > 0 &&
          checks >= config.maxCycles &&
          queue.isNotEmpty) {
        log('max cycles (${config.maxCycles}) reached; ${queue.length} '
            'codespace(s) still queued.');
      }
    } finally {
      log('round: $checks check(s), $redeployed deployed again, $stopped '
          'stopped, $skipped skipped.');
      if (inFlight.isNotEmpty) {
        final names = inFlight.keys.toList()..sort();
        log('${inFlight.length} check(s) were still running when the round '
            'ended (${names.join(', ')}); their stop/deploy is not in the '
            'report.');
      }
      _report(stats);
    }
    return okAll;
  }

  // -------------------------------------------------------------------------
  // One session-hour cycle: touch, stop, rest, release (no redeploy)
  // -------------------------------------------------------------------------

  /// One session-hour cycle for a claimed batch.
  ///
  /// While a codespace runs its hour it is touched every
  /// [PipelineConfig.keepaliveMinutes] when that is set, so GitHub's default
  /// idle timeout (30 min, left untouched) never fires. After
  /// [PipelineConfig.stopDelayMinutes] the codespace is stopped, then after
  /// [PipelineConfig.stopBreakMinutes] [onRelease] is called so the caller can
  /// give the shared row back as inactive. Nothing is redeployed here: the
  /// next cycle or Run scans the table and claims again.
  Future<bool> cycle(
    List<ScheduledCheck> scheduled, {
    required Future<void> Function(Account account) onRelease,
  }) async {
    if (scheduled.isEmpty) {
      log('no codespace was entered; nothing to cycle.');
      return true;
    }
    final workers = config.parallel < 1 ? 1 : config.parallel;
    final keepalive = config.keepaliveMinutes > 0
        ? Duration(milliseconds: (config.keepaliveMinutes * 60000).round())
        : Duration.zero;
    final rest = _restTime;
    final stopDelay = _stopDelay;
    var sequence = 0;
    final queue = <_CycleTask>[];
    final now = runtime.nowUtc();
    for (final check in scheduled) {
      final start = check.due.subtract(stopDelay);
      if (keepalive > Duration.zero) {
        var when = start.add(keepalive);
        while (when.isBefore(check.due)) {
          if (when.isAfter(now)) {
            queue.add(_CycleTask(when, _CycleKind.touch, check, sequence++));
          }
          when = when.add(keepalive);
        }
      }
      queue.add(_CycleTask(check.due, _CycleKind.stop, check, sequence++));
    }
    int order(_CycleTask a, _CycleTask b) {
      final byDue = a.due.compareTo(b.due);
      if (byDue != 0) {
        return byDue;
      }
      final byKind = a.kind.index.compareTo(b.kind.index);
      if (byKind != 0) {
        return byKind;
      }
      return a.sequence.compareTo(b.sequence);
    }

    queue.sort(order);
    log('session cycle for ${scheduled.length} codespace(s): stop after '
        '${number(config.stopDelayMinutes)} min, release '
        '${number(config.stopBreakMinutes)} min later'
        '${keepalive > Duration.zero ? '; touching every ${number(config.keepaliveMinutes)} min' : ''}.');

    final stats = <String, AccountRoundRow>{};
    final running = <int, Future<_CycleDone>>{};
    var taskId = 0;
    var stopped = 0;
    var touched = 0;
    var released = 0;
    var failures = 0;

    Future<_CycleDone> runTask(int id, _CycleTask task) async {
      try {
        if (task.kind == _CycleKind.touch) {
          await _touch(task.check.account, task.check.codespace);
          return _CycleDone(id, task, null);
        }
        if (task.kind == _CycleKind.stop) {
          return _CycleDone(id, task, await _stopForCycle(task.check));
        }
        await onRelease(task.check.account);
        return _CycleDone(id, task, null);
      } on CancelledException {
        rethrow;
      } on Object catch (error) {
        log('${task.check.codespace}: ${task.kind.name} failed: $error');
        return _CycleDone(
          id,
          task,
          task.kind == _CycleKind.stop
              ? CheckOutcome(
                  name: task.check.codespace,
                  ok: false,
                  error: '$error',
                )
              : null,
        );
      }
    }

    try {
      while (queue.isNotEmpty || running.isNotEmpty) {
        var launched = false;
        while (queue.isNotEmpty && running.length < workers) {
          final head = queue.first;
          final clockNow = runtime.nowUtc();
          if (head.due.isAfter(clockNow)) {
            final wait = head.due.difference(clockNow);
            await runtime.sleep(
              _minDuration(wait, const Duration(milliseconds: 500)),
            );
            break;
          }
          queue.removeAt(0);
          final id = taskId++;
          running[id] = runTask(id, head);
          launched = true;
        }
        if (running.isEmpty) {
          if (queue.isEmpty) {
            break;
          }
          if (!launched) {
            await runtime.sleep(const Duration(milliseconds: 50));
          }
          continue;
        }
        final done = await Future.any(running.values);
        running.remove(done.id);
        final task = done.task;
        final check = task.check;
        if (task.kind == _CycleKind.touch) {
          touched += 1;
        } else if (task.kind == _CycleKind.stop) {
          final outcome = done.outcome;
          if (outcome != null) {
            if (outcome.stops > 0) {
              stopped += 1;
            }
            if (!outcome.ok) {
              failures += 1;
            }
            _merge(stats, check.account, outcome, endless: false);
          }
          queue.add(_CycleTask(
            runtime.nowUtc().add(rest),
            _CycleKind.release,
            check,
            sequence++,
          ));
          queue.sort(order);
        } else {
          released += 1;
          log('${check.account.label}: session cycle complete; releasing the '
              'claim.');
        }
      }
    } finally {
      log('cycle: $stopped stopped, $touched touched, $released released'
          '${failures > 0 ? ', $failures failure(s)' : ''}.');
      _report(stats);
    }
    return failures == 0;
  }

  Future<CheckOutcome> _stopForCycle(ScheduledCheck scheduled) async {
    final account = scheduled.account;
    final name = scheduled.codespace;
    final rt = runtime.withLog((message) => log('${account.label}: $message'));
    final outcome = CheckOutcome(name: name);
    try {
      final settled = await _settle(rt, account, name);
      final state = settled.$2;
      final shown =
          state == CodespaceState.unknown ? CodespaceState.stopped : state;
      outcome.state = shown;
      if (state.isAlive) {
        rt.log('$name is still ${state.label} after '
            '${number(config.stopDelayMinutes)} min; stopping it for the '
            'cycle break.');
        try {
          await api.stopCodespace(account.token, name);
          outcome.stops += 1;
        } on CancelledException {
          rethrow;
        } on Object catch (error) {
          rt.log('could not stop $name: $error');
          outcome
            ..ok = false
            ..error = '$error';
        }
      } else {
        rt.log('$name is ${shown.label}; nothing to stop.');
      }
    } on ApiError catch (error) {
      rt.log('could not read $name: $error');
      outcome
        ..ok = false
        ..readError = true
        ..error = '$error';
    } on CancelledException {
      rethrow;
    } on Object catch (error) {
      rt.log('could not check $name: $error');
      outcome
        ..ok = false
        ..error = '$error';
    }
    return outcome;
  }

  // -------------------------------------------------------------------------
  // One check
  // -------------------------------------------------------------------------

  Future<CheckOutcome> checkAccount(ScheduledCheck scheduled) async {
    final account = scheduled.account;
    final name = scheduled.codespace;
    final rt = runtime.withLog((message) => log('${account.label}: $message'));
    final outcome = CheckOutcome(name: name);

    CodespaceState state = CodespaceState.unknown;
    try {
      try {
        final settled = await _settle(rt, account, name);
        state = settled.$2;
      } on ApiError catch (error) {
        rt.log('could not read $name: $error');
        outcome
          ..ok = false
          ..readError = true
          ..error = '$error';
        return outcome;
      }
      final shown =
          state == CodespaceState.unknown ? CodespaceState.stopped : state;
      outcome.state = shown;

      if (state.isDead) {
        rt.log('$name is ${state.label}; nothing can be deployed in it, '
            'dropped from the round.');
        outcome.skipped = true;
        return outcome;
      }

      if (state.isAlive) {
        rt.log('$name is still ${state.label} after '
            '${number(config.stopDelayMinutes)} min; stopping it.');
        try {
          await api.stopCodespace(account.token, name);
          outcome.stops += 1;
        } on CancelledException {
          rethrow;
        } on Object catch (error) {
          rt.log('could not stop $name: $error');
          outcome
            ..ok = false
            ..error = '$error';
        }

        if (outcome.stops > 0) {
          if (config.stopBreakMinutes > 0) {
            rt.log('resting ${number(config.stopBreakMinutes)} min before '
                'deploying $name again ...');
            await rt.sleep(_restTime);
          }
          rt.log('deploying $name again ...');
        }
      } else {
        rt.log('$name is ${shown.label}: the idle timeout closed it early; '
            'deploying again ...');
      }

      var attempt = 1;
      while (true) {
        attempt += 1;
        try {
          final result = await _pipeline(rt).run(account);
          if (result.ok) {
            if (writeQuotaJournal) {
              await quota.markOk(account.key, account: account.login);
            }
            outcome.deploys += 1;
            if (result.codespace.isNotEmpty) {
              outcome.codespace = result.codespace;
            }
            if (result.enteredAt != null) {
              outcome.next = result.enteredAt!.add(_stopDelay);
              rt.log('deployed again: ${outcome.codespace} (next check in '
                  '${number(config.stopDelayMinutes)} min)');
            } else {
              rt.log('deployed again: ${outcome.codespace}; no entry time, '
                  'dropped from the round.');
            }
          } else if (result.suspended) {
            outcome
              ..ok = false
              ..suspended = true
              ..error = result.error;
            rt.log('$name: GitHub no longer accepts the token; dropped from '
                'the round.');
          } else {
            outcome.failures += 1;
            outcome.ok = false;
          }
          break;
        } on QuotaBlocked catch (error) {
          if (writeQuotaJournal) {
            await quota.markBlocked(
              account.key,
              error.message,
              account: account.login,
            );
          }
          rt.log('$name: the monthly quota is used up; dropped from the '
              'round.');
          outcome
            ..quota = true
            ..error = error.message;
          break;
        } on CancelledException {
          rethrow;
        } on Object catch (error) {
          if (_tokenDead(error)) {
            outcome
              ..ok = false
              ..suspended = true
              ..error = '$error';
            rt.log('$name: GitHub no longer accepts the token; dropped from '
                'the round.');
            break;
          }
          rt.log('deploying $name again failed: $error');
          outcome.failures += 1;
          outcome.error = '$error';
          if (attempt <= config.retries) {
            rt.log('retry ${attempt - 1}/${config.retries} in '
                '${config.retryDelay.inSeconds}s ...');
            await rt.sleep(config.retryDelay);
            continue;
          }
          outcome.ok = false;
          break;
        }
      }
    } finally {
      // The caller merges the outcome; nothing to release here.
    }
    return outcome;
  }

  Future<CheckOutcome> refreshAccount(ScheduledCheck scheduled) async {
    final account = scheduled.account;
    final name = scheduled.codespace;
    final rt = runtime.withLog((message) => log('${account.label}: $message'));
    final outcome = CheckOutcome(name: name);

    CodespaceState state = CodespaceState.unknown;
    try {
      try {
        final settled = await _settle(rt, account, name);
        state = settled.$2;
      } on ApiError catch (error) {
        rt.log('could not read $name: $error');
        outcome
          ..ok = false
          ..readError = true
          ..error = '$error';
        return outcome;
      }
      final shown =
          state == CodespaceState.unknown ? CodespaceState.stopped : state;
      outcome.state = shown;

      if (state.isAlive) {
        rt.log('$name is still ${state.label}; leaving it running.');
        outcome.left = 1;
        return outcome;
      }

      rt.log('$name is ${shown.label}; starting and deploying again ...');
      final result = await _pipeline(rt).run(account);
      if (result.ok) {
        outcome.deploys += 1;
        if (result.codespace.isNotEmpty) {
          outcome.codespace = result.codespace;
        }
      } else if (result.suspended) {
        outcome
          ..ok = false
          ..suspended = true
          ..error = result.error;
        rt.log('$name: GitHub no longer accepts the token; dropped from the '
            'round.');
      } else {
        outcome
          ..ok = false
          ..failures = 1;
      }
    } on QuotaBlocked catch (error) {
      if (writeQuotaJournal) {
        await quota.markBlocked(
          account.key,
          error.message,
          account: account.login,
        );
      }
      outcome
        ..ok = false
        ..quota = true
        ..error = error.message;
    } on CancelledException {
      rethrow;
    } on Object catch (error) {
      if (_tokenDead(error)) {
        outcome
          ..ok = false
          ..suspended = true
          ..error = '$error';
        rt.log('$name: GitHub no longer accepts the token; dropped from the '
            'round.');
      } else {
        rt.log('refresh of $name failed: $error');
        outcome
          ..ok = false
          ..failures = 1
          ..error = '$error';
      }
    }
    return outcome;
  }

  // -------------------------------------------------------------------------
  // Refresh round
  // -------------------------------------------------------------------------

  Future<bool> refresh(List<ScheduledCheck> scheduled) async {
    if (scheduled.isEmpty) {
      log('no codespace was entered; nothing to refresh.');
      return true;
    }
    final workers = config.parallel < 1 ? 1 : config.parallel;
    final targets = List<ScheduledCheck>.from(scheduled)
      ..sort((a, b) => a.due.compareTo(b.due));
    log('refreshing ${targets.length} codespace(s)'
        '${workers > 1 ? ', $workers at a time' : ''}.');

    var okAll = true;
    final stats = <String, AccountRoundRow>{};
    final jobs = [
      for (final target in targets) () => refreshAccount(target),
    ];
    try {
      await for (final event in runPool(
        jobs,
        workers: workers,
        gap: config.gap,
        runtime: runtime,
      )) {
        final target = targets[event.index];
        CheckOutcome outcome;
        if (event.isError) {
          log('${target.codespace}: refresh crashed: ${event.error}');
          outcome = CheckOutcome(
            name: target.codespace,
            ok: false,
            failures: 1,
            error: '${event.error}',
          );
        } else {
          outcome = event.value!;
        }
        okAll = okAll && outcome.ok;
        _merge(stats, target.account, outcome, endless: false);
      }
    } finally {
      _report(stats);
    }
    return okAll;
  }

  // -------------------------------------------------------------------------
  // Keepalive
  // -------------------------------------------------------------------------

  Future<void> keepalive(List<ScheduledCheck> scheduled) async {
    final targets = [
      for (final check in scheduled) (check.account, check.codespace),
    ];
    final interval =
        Duration(milliseconds: (config.keepaliveMinutes * 60000).round());
    log('keepalive: touching ${targets.length} codespace(s) every '
        '${number(config.keepaliveMinutes)} min; Stop to stop.');

    while (true) {
      await runtime.sleep(interval);
      for (final target in targets) {
        runtime.throwIfCancelled();
        final (account, name) = target;
        await _touch(account, name);
      }
    }
  }

  /// Touch one codespace now (used by the deploy-pass keepalive timer).
  Future<void> touchOne(Account account, String codespace) =>
      _touch(account, codespace);

  /// Touch one codespace: restore it if GitHub stopped it, make sure the
  /// webtop container and the miner are running, and reset the idle timer.
  Future<void> _touch(Account account, String name) async {
    final rt = runtime.withLog((message) => log('keepalive: $name: $message'));
    try {
      final codespace = await api.getCodespace(account.token, name);
      if (!codespace.state.isRunning) {
        rt.log('${codespace.state.label}; starting and deploying again ...');
        final result = await _pipeline(rt).run(account);
        rt.log(result.ok ? 'running again' : 'could not restore');
        return;
      }

      final alive = await gh.ssh(
        account.token,
        name,
        'echo alive',
        timeout: const Duration(seconds: 60),
      );
      if (!alive.ok) {
        rt.log('ssh failed; will retry next tick');
        return;
      }

      final inspect = await gh.ssh(
        account.token,
        name,
        "docker inspect -f '{{.State.Running}}' $defaultContainer "
        '2>/dev/null || echo missing',
        timeout: const Duration(seconds: 60),
      );
      if (!inspect.stdout.trim().endsWith('true')) {
        rt.log('container $defaultContainer is not running; restarting '
            'it ...');
        await _pipeline(rt).restartContainer(account, name);
      }

      final miner = await gh.ssh(
        account.token,
        name,
        'docker exec -u root $defaultContainer bash -lc '
            '${shellQuote("pgrep -x xmrig >/dev/null && echo miner-ok || echo miner-missing")}',
        timeout: const Duration(seconds: 60),
      );
      if (!miner.stdout.contains('miner-ok')) {
        rt.log('the miner is not running; starting the deploy again');
        await _pipeline(rt).deployAgain(account, name);
      }
      rt.log('touched');
    } on QuotaBlocked catch (error) {
      if (writeQuotaJournal) {
        await quota.markBlocked(
          account.key,
          error.message,
          account: account.login,
        );
      }
      rt.log('quota-blocked: ${error.message}');
    } on CancelledException {
      rethrow;
    } on Object catch (error) {
      rt.log('$error');
    }
  }

  // -------------------------------------------------------------------------
  // Helpers
  // -------------------------------------------------------------------------

  Pipeline _pipeline(RunRuntime rt) => Pipeline(
        api: api,
        gh: gh,
        probe: probe,
        config: config,
        runtime: rt,
      );

  Future<(Codespace, CodespaceState)> _settle(
    RunRuntime rt,
    Account account,
    String name, {
    Duration timeout = const Duration(seconds: 300),
  }) async {
    var codespace = await api.getCodespace(account.token, name);
    var state = codespace.state;
    if (state.isShuttingDown) {
      rt.log('$name is ${state.label}; waiting for the shutdown to finish ...');
      final deadline = rt.nowUtc().add(timeout);
      while (state.isShuttingDown && rt.nowUtc().isBefore(deadline)) {
        await rt.sleep(const Duration(seconds: 5));
        codespace = await api.getCodespace(account.token, name);
        state = codespace.state;
      }
    }
    return (codespace, state);
  }

  Future<_RoundDone> _guardCheck(int id, ScheduledCheck check) async {
    try {
      return _RoundDone(id, check, await checkAccount(check));
    } on CancelledException {
      rethrow;
    } on Object catch (error) {
      log('${check.codespace}: the check crashed: $error');
      return _RoundDone(
        id,
        check,
        CheckOutcome(name: check.codespace, ok: false, error: '$error'),
      );
    }
  }

  AccountRoundRow _row(Map<String, AccountRoundRow> stats, Account account) {
    final key = account.key.isNotEmpty
        ? account.key
        : (account.login.isNotEmpty ? account.login : '?');
    return stats.putIfAbsent(
      key,
      () => AccountRoundRow(
        key: key,
        login: account.login.isEmpty ? key : account.login,
      ),
    );
  }

  void _merge(
    Map<String, AccountRoundRow> stats,
    Account account,
    CheckOutcome outcome, {
    bool endless = true,
  }) {
    final row = _row(stats, account)..merge(outcome, endless: endless);
    onRow(row);
  }

  void _report(Map<String, AccountRoundRow> stats) {
    if (stats.isEmpty) {
      return;
    }
    log('round report:');
    log('  ${_pad('account', 16)} ${_pad('codespace', 30)} '
        '${_padLeft('checks', 6)} ${_padLeft('deploy', 6)} '
        '${_padLeft('fail', 4)} ${_padLeft('stop', 4)}  result');
    for (final row in stats.values) {
      final name = row.codespace.isEmpty ? '-' : row.codespace;
      log('  ${_pad(row.login, 16)} ${_pad(name, 30)} '
          '${_padLeft('${row.checks}', 6)} ${_padLeft('${row.deploys}', 6)} '
          '${_padLeft('${row.failures}', 4)} ${_padLeft('${row.stops}', 4)}  '
          '${row.result}');
    }
  }

  static String _pad(String value, int width) {
    final text = value.length <= width ? value : value.substring(0, width);
    return text.padRight(width);
  }

  static String _padLeft(String value, int width) => value.padLeft(width);

  static Duration _minDuration(Duration a, Duration b) => a < b ? a : b;
}

class _RoundDone {
  const _RoundDone(this.id, this.check, this.outcome);

  final int id;
  final ScheduledCheck check;
  final CheckOutcome outcome;
}

enum _CycleKind { touch, stop, release }

class _CycleTask {
  const _CycleTask(this.due, this.kind, this.check, this.sequence);

  final DateTime due;
  final _CycleKind kind;
  final ScheduledCheck check;
  final int sequence;
}

class _CycleDone {
  const _CycleDone(this.id, this.task, this.outcome);

  final int id;
  final _CycleTask task;
  final CheckOutcome? outcome;
}
