/// One pass over the account list: the Dart port of `deploy_account()` plus the
/// `[k/N]` progress reporting from `main()`.
library;

import '../core/clock.dart';
import '../core/errors.dart';
import '../core/pool.dart';
import '../core/runtime.dart';
import '../models/account.dart';
import '../models/pipeline_config.dart';
import '../models/pipeline_result.dart';
import '../models/scheduled_check.dart';
import 'codespace_api.dart';
import 'gh_runner.dart';
import 'pipeline.dart';
import 'quota_store.dart';
import 'web_probe.dart';

class DeploySummary {
  const DeploySummary({
    required this.total,
    required this.ok,
    required this.failed,
    required this.quota,
    required this.scheduled,
  });

  final int total;
  final int ok;
  final int failed;
  final int quota;
  final List<ScheduledCheck> scheduled;

  bool get allOk => failed == 0;

  static const empty = DeploySummary(
    total: 0,
    ok: 0,
    failed: 0,
    quota: 0,
    scheduled: [],
  );

  DeploySummary merged(DeploySummary other) => DeploySummary(
        total: total + other.total,
        ok: ok + other.ok,
        failed: failed + other.failed,
        quota: quota + other.quota,
        scheduled: [...scheduled, ...other.scheduled],
      );
}

typedef PassProgress = void Function({
  required int done,
  required int total,
  required int ok,
  required int failed,
  required int quota,
});

/// Called after each account finishes, so the dashboard table can update.
typedef PassResult = void Function(Account account, PipelineResult result);

/// Called as soon as an account's codespace has been entered, even if the
/// pipeline is stopped or fails before it returns a result.
typedef PassEntered = void Function(
  Account account,
  DateTime enteredAt,
  String codespace,
);

class DeployRunner {
  DeployRunner({
    required this.api,
    required this.gh,
    required this.probe,
    required this.quota,
    required this.config,
    required this.runtime,
    required this.log,
    this.onProgress,
    this.onResult,
    this.onEntered,
    this.writeQuotaJournal = true,
  });

  final CodespaceApi api;
  final GhRunner gh;
  final WebProbe probe;
  final QuotaStore quota;
  final PipelineConfig config;
  final RunRuntime runtime;
  final LogSink log;
  final PassProgress? onProgress;
  final PassResult? onResult;
  final PassEntered? onEntered;

  /// False for the Turso fleet source: quota lives in github_accounts rows and
  /// must not be written to a local codespaces-quota.json file.
  final bool writeQuotaJournal;

  Future<DeploySummary> runPass(List<Account> accounts) async {
    final total = accounts.length;
    if (total == 0) {
      return DeploySummary.empty;
    }
    final kind = config.parallel > 1 && total > 1
        ? '${config.parallel} at a time, starts '
            '${config.gap.low.toStringAsFixed(0)}-'
            '${config.gap.high.toStringAsFixed(0)}s apart'
        : 'one by one';
    log('[0/$total] deploying $total account(s), $kind.');

    final jobs = [
      for (final account in accounts) () => _deployAccount(account),
    ];

    var done = 0;
    var ok = 0;
    var quotaCount = 0;
    var failures = 0;
    final scheduled = <ScheduledCheck>[];

    await for (final event in runPool(
      jobs,
      workers: config.parallel,
      gap: config.gap,
      runtime: runtime,
    )) {
      done += 1;
      final account = accounts[event.index];
      var result = const PipelineResult(ok: false, error: 'the pass did not run');
      if (event.isError) {
        log('${account.label}: failed: ${event.error}');
        result = PipelineResult(ok: false, error: '${event.error}');
      } else {
        result = event.value!;
      }

      final until = result.ok ? '' : quota.accountBlocked(account);
      onResult?.call(account, result);
      if (result.ok) {
        ok += 1;
        log('[$done/$total] ${account.label}: ok'
            '${result.url.isEmpty ? '' : ' - ${result.url}'}');
      } else if (until.isNotEmpty) {
        quotaCount += 1;
        log('[$done/$total] ${account.label}: no quota left; skipped until '
            '$until.');
      } else {
        failures += 1;
        log('[$done/$total] ${account.label}: FAILED'
            '${result.url.isEmpty ? '' : ' - ${result.url}'}');
      }

      if (result.ok && result.enteredAt != null) {
        final due = result.enteredAt!.add(_stopDelay);
        scheduled.add(ScheduledCheck(
          due: due,
          codespace: result.codespace,
          account: account,
        ));
        final minutes = due.difference(runtime.nowUtc()).inMinutes;
        log('${account.label}: codespace timer: check at '
            '${formatClock(due.toLocal())} '
            '(in ${minutes < 0 ? 0 : minutes} min)');
      }

      onProgress?.call(
        done: done,
        total: total,
        ok: ok,
        failed: failures,
        quota: quotaCount,
      );
    }

    log('[$done/$total] deploy finished: $ok ok, $failures failed'
        '${quotaCount > 0 ? ', $quotaCount out of quota' : ''}.');

    return DeploySummary(
      total: total,
      ok: ok,
      failed: failures,
      quota: quotaCount,
      scheduled: scheduled,
    );
  }

  Duration get _stopDelay =>
      Duration(milliseconds: (config.stopDelayMinutes * 60000).round());

  /// One account for one pass: run the pipeline, retrying a failure.
  Future<PipelineResult> _deployAccount(Account account) async {
    final accountLog = runtime.withLog((message) => log('${account.label}: $message'));
    final pipeline = Pipeline(
      api: api,
      gh: gh,
      probe: probe,
      config: config,
      runtime: accountLog,
      onEntered: onEntered == null
          ? null
          : (enteredAt, codespace) =>
              onEntered!(account, enteredAt, codespace),
    );

    var attempt = 1;
    while (true) {
      accountLog.throwIfCancelled();
      try {
        final result = await pipeline.run(account);
        if (result.ok && writeQuotaJournal) {
          await quota.markOk(account.key, account: account.login);
        }
        return result;
      } on QuotaBlocked catch (error) {
        if (writeQuotaJournal) {
          await quota.markBlocked(
            account.key,
            error.message,
            account: account.login,
          );
        }
        return PipelineResult(ok: false, error: error.message, status: 402);
      } on CancelledException {
        rethrow;
      } on Object catch (error) {
        accountLog.log('failed: $error');
        if (attempt <= config.retries) {
          accountLog.log('retry $attempt/${config.retries} in '
              '${config.retryDelay.inSeconds}s ...');
          attempt += 1;
          await accountLog.sleep(config.retryDelay);
          continue;
        }
        return PipelineResult(
          ok: false,
          error: '$error',
          status: error is ApiError ? error.status : 0,
        );
      }
    }
  }
}
