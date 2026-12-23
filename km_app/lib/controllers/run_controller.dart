/// Orchestrates a run: quota filter, account count, parallel passes, the
/// per-account codespace timers, the refresh pass, quota scan, list and
/// stop-only.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/clock.dart';
import '../core/constants.dart';
import '../core/cancellation.dart';
import '../core/errors.dart';
import '../core/format.dart';
import '../core/runtime.dart';
import '../core/sleeper.dart';
import '../models/account.dart';
import '../models/codespace.dart';
import '../models/codespace_state.dart';
import '../models/fleet_acquisition.dart';
import '../models/fleet_claim.dart';
import '../models/fleet_outcome.dart';
import '../models/fleet_row.dart';
import '../models/pipeline_config.dart';
import '../models/pipeline_result.dart';
import '../models/round_row.dart';
import '../models/run_mode.dart';
import '../models/run_progress.dart';
import '../models/run_status.dart';
import '../models/scheduled_check.dart';
import '../models/turso_config.dart';
import '../services/codespace_stop_service.dart';
import '../services/codespace_timer_service.dart';
import '../services/codespace_api.dart';
import '../services/deploy_runner.dart';
import '../services/fleet_ledger.dart';
import '../services/gh_runner.dart';
import '../services/quota_store.dart';
import '../services/round_runner.dart';
import '../services/web_probe.dart';
import 'logs_controller.dart';

class RunController extends ChangeNotifier {
  RunController({
    required this.api,
    required this.probe,
    required this.quota,
    required this.logs,
    required this.clock,
  });

  final CodespaceApi api;
  final WebProbe probe;
  final QuotaStore quota;
  final LogsController logs;
  final InternetClock clock;

  /// Set by the composition root when the account source is the Turso table.
  /// Null keeps the plain token-file behaviour (no shared-state writes).
  FleetLedger? fleet;

  /// Read late so a settings change applies to the next run.
  TursoConfig? Function()? fleetConfig;

  /// Called after a loop top-up claimed more rows, so the accounts page can
  /// refresh its snapshot.
  void Function()? onFleetChanged;

  /// Called when one account's codespace has been entered, so the server-side
  /// fallback auto-release can be queued starting from that moment.
  Future<void> Function(FleetClaim claim, DateTime enteredAt)?
  onAccountStarted;

  /// Builds the `gh` runner; tests substitute a fake.
  GhRunner Function(String executable, CancellationToken cancellation)?
  ghRunnerFactory;

  /// Builds one-shot timers for per-account codespace shutdown; tests
  /// substitute a manually-driven factory.
  CodespaceTimerFactory? timerFactory;

  final Map<String, FleetClaim> _claims = <String, FleetClaim>{};
  final Set<String> _released = <String>{};
  final Set<String> _suspended = <String>{};
  final Set<String> _started = <String>{};
  final Set<String> _timerStopped = <String>{};
  Completer<void>? _finished;

  RunStatus _status = RunStatus.idle;
  RunMode _mode = RunMode.deploy;
  RunProgress _progress = const RunProgress();
  final Map<String, AccountRoundRow> _rows = <String, AccountRoundRow>{};
  final Map<String, List<Codespace>> _codespaces = <String, List<Codespace>>{};
  String? _error;
  String? _summary;
  CancellationTokenSource? _cancel;
  bool _active = false;

  RunStatus get status => _status;

  RunMode get mode => _mode;

  RunProgress get progress => _progress;

  List<AccountRoundRow> get rows => List.unmodifiable(_rows.values);

  List<Codespace> codespacesOf(Account account) =>
      _codespaces[account.key] ?? const [];

  String? get error => _error;

  String? get summary => _summary;

  bool get isRunning => _active;

  /// Completes when the background run has finished and the last fleet row was
  /// released.
  Future<void> get finished => _finished?.future ?? Future<void>.value();

  double get elapsedFraction => _progress.fraction;

  /// True when this run works on claimed Turso fleet rows: quota belongs in
  /// github_accounts (quota/resetAt), never in the local quota JSON file.
  bool get _usesFleetQuota {
    final config = fleetConfig?.call();
    return fleet != null && config != null && config.isConfigured;
  }

  /// Validate, claim the run and start it in the background.
  ///
  /// Returns an error message for an immediate problem (settings, missing gh),
  /// or null when the run started; later failures land in [error] and the log.
  Future<String?> start({
    required RunMode mode,
    required List<Account> accounts,
    required PipelineConfig config,
    required String? ghPath,
    List<FleetClaim> fleetClaims = const [],
  }) async {
    if (_active) {
      return 'a run is already in progress.';
    }
    final problems = config.validate();
    if (problems.isNotEmpty) {
      return problems.first;
    }
    if (accounts.isEmpty) {
      return 'there are no accounts to run.';
    }
    if (mode.needsGh && (ghPath == null || ghPath.isEmpty)) {
      return ghMissingMessage;
    }

    _active = true;
    _mode = mode;
    _status = RunStatus.preparing;
    _error = null;
    _summary = null;
    _rows.clear();
    _codespaces.clear();
    _claims
      ..clear()
      ..addEntries(fleetClaims.map((claim) => MapEntry(claim.key, claim)));
    _released.clear();
    _suspended.clear();
    _started.clear();
    _timerStopped.clear();
    _finished = Completer<void>();
    _progress = RunProgress(
      total: accounts.length,
      phase: 'starting',
      startedAt: clock.nowUtc(),
    );
    _cancel = CancellationTokenSource();
    notifyListeners();

    final runtime = RunRuntime(
      clock: clock,
      sleeper: const RealSleeper(),
      cancellation: _cancel!.token,
      log: _log,
    );
    unawaited(_execute(
      mode: mode,
      accounts: accounts,
      config: config,
      ghPath: ghPath,
      runtime: runtime,
    ));
    return null;
  }

  void stop() {
    if (!_active) {
      return;
    }
    _status = RunStatus.stopping;
    _cancel?.cancel();
    logs.warning('stop requested; the current step is finished and the run '
        'ends at the next safe point.');
    notifyListeners();
  }

  void _log(String message) => logs.add(message);

  Future<void> _execute({
    required RunMode mode,
    required List<Account> accounts,
    required PipelineConfig config,
    required String? ghPath,
    required RunRuntime runtime,
  }) async {
    try {
      await _syncInternetTime(runtime);

      switch (mode) {
        case RunMode.quotaScan:
          await _quotaScan(accounts, runtime);
        case RunMode.listCodespaces:
          await _listCodespaces(accounts, runtime);
        case RunMode.stopOnly:
          await _stopOnly(accounts, config, runtime);
        case RunMode.deploy:
        case RunMode.refresh:
          await _pipelineRun(
            mode: mode,
            accounts: accounts,
            config: config,
            ghPath: ghPath!,
            runtime: runtime,
          );
      }

      if (_status != RunStatus.failed && _status != RunStatus.stopping) {
        _status = RunStatus.done;
      } else if (_status == RunStatus.stopping) {
        _status = RunStatus.stopped;
      }
    } on CancelledException {
      _status = RunStatus.stopped;
      _summary ??= 'stopped by the user';
      logs.warning('run stopped.');
    } on Object catch (error) {
      _status = RunStatus.failed;
      _error = '$error';
      logs.error('the run failed: $error');
    } finally {
      try {
        await _releaseRemaining();
      } on Object catch (error) {
        logs.error('could not give the shared accounts back: $error');
      }
      _active = false;
      _cancel = null;
      _progress = _progress.copyWith(
        phase: 'finished',
        finishedAt: clock.nowUtc(),
      );
      _finished?.complete();
      _finished = null;
      notifyListeners();
    }
  }

  /// Release every claim this run still holds. Accounts that ran out of quota
  /// or lost their token were already written back when that happened, so they
  /// are skipped through [_released].
  ///
  /// When the run is stopped, a claim whose codespace has already been entered
  /// is deliberately left `active`: the codespace is still running on GitHub,
  /// so another PC must not claim the row. Its server-side 70-minute timer (or
  /// the stale window if that timer could not be queued) returns it to
  /// `inactive` later. Claims that never entered a codespace are released now.
  Future<void> _releaseRemaining() async {
    final ledger = fleet;
    final config = fleetConfig?.call();
    final pending = [
      for (final claim in _claims.values)
        if (!_released.contains(claim.id)) claim,
    ];
    if (ledger == null || config == null) {
      _claims.clear();
      _started.clear();
      return;
    }
    final stopping =
        _status == RunStatus.stopped || _status == RunStatus.stopping;
    final leavingStarted = stopping || _status == RunStatus.failed;
    final outcome = stopping ? FleetOutcome.stopped : FleetOutcome.done;
    for (final claim in pending) {
      if (leavingStarted && _started.contains(claim.id)) {
        logs.info(
          'fleet: ${claim.key} stays active (codespace already started); '
          'the server auto-release will return it to inactive.',
        );
        continue;
      }
      _released.add(claim.id);
      await ledger.release(
        config,
        claim,
        outcome,
        detail: outcome == FleetOutcome.done ? '' : (_summary ?? ''),
      );
    }
    _claims.clear();
    _started.clear();
  }

  /// Write one account's fate back to the shared table straight away, so
  /// another PC can pick it up while this run is still working on the rest.
  void _reportClaim(
    Account account,
    FleetOutcome outcome, {
    String detail = '',
  }) {
    final claim = _claims[account.key];
    final ledger = fleet;
    final config = fleetConfig?.call();
    if (claim == null || ledger == null || config == null) {
      return;
    }
    if (!_released.add(claim.id)) {
      return;
    }
    unawaited(ledger.release(config, claim, outcome, detail: detail));
  }

  /// Called when one account's shutdown timer has finished (or is cancelled):
  /// write the row back as inactive (quota untouched) so the next scan can
  /// claim it again.
  Future<void> _releaseCycleAccount(Account account) async {
    final claim = _claims[account.key];
    final ledger = fleet;
    final config = fleetConfig?.call();
    if (claim == null || ledger == null || config == null) {
      return;
    }
    if (!_released.add(claim.id)) {
      return;
    }
    await ledger.release(
      config,
      claim,
      FleetOutcome.done,
      detail: 'session cycle complete',
    );
    logs.info(
      '${account.label}: session cycle complete; releasing the claim.',
    );
  }

  /// Give back anything still held after the cycle (for example a deploy that
  /// failed before a codespace was entered), so no row stays active while the
  /// next scan looks for eligible accounts. A row whose codespace was entered
  /// but never finished its cycle stays active for the server timer.
  Future<void> _releaseCycleRemainder() async {
    final ledger = fleet;
    final config = fleetConfig?.call();
    if (ledger == null || config == null) {
      _claims.clear();
      return;
    }
    final pending = [
      for (final claim in _claims.values)
        if (!_released.contains(claim.id)) claim,
    ];
    for (final claim in pending) {
      if (_started.contains(claim.id)) {
        logs.info(
          'fleet: ${claim.key} stays active (codespace already started); '
          'the server auto-release will return it to inactive.',
        );
        continue;
      }
      _released.add(claim.id);
      await ledger.release(
        config,
        claim,
        FleetOutcome.done,
        detail: 'session cycle ended',
      );
    }
  }

  Future<void> _syncInternetTime(RunRuntime runtime) async {
    runtime.log('syncing the internet clock ...');
    final server = await api.serverTime();
    if (server != null) {
      clock.anchor(server);
      runtime.log('internet time: ${clock.stamp()}');
    } else {
      runtime.log('internet time unavailable; using the device clock (the '
          'quota reset date may be wrong).');
    }
  }

  Future<void> _pipelineRun({
    required RunMode mode,
    required List<Account> accounts,
    required PipelineConfig config,
    required String ghPath,
    required RunRuntime runtime,
  }) async {
    final gh =
        ghRunnerFactory?.call(ghPath, runtime.cancellation) ??
        SystemGhRunner(
          executable: ghPath,
          cancellation: runtime.cancellation,
        );

    if (!_usesFleetQuota) {
      for (final account in accounts) {
        final until = quota.accountBlocked(account);
        if (until.isNotEmpty) {
          logs.warning('${account.label}: no quota left; skipped until $until '
              '(next monthly reset).', account: account.label);
        }
      }
    }

    final eligible = _usesFleetQuota
        ? accounts
        : [
            for (final account in accounts)
              if (quota.accountBlocked(account).isEmpty) account,
          ];
    if (eligible.isEmpty) {
      _summary = 'every account is out of quota; nothing to run before '
          '${accounts.isEmpty ? nextQuotaReset(clock.nowUtc()) : quota.accountBlocked(accounts.first)}.';
      logs.warning(_summary!);
      return;
    }

    final selected = config.accountLimit > 0
        ? eligible.take(config.accountLimit).toList()
        : eligible;
    if (config.accountLimit > 0 && selected.length < eligible.length) {
      logs.info('account count: running ${selected.length} of '
          '${eligible.length} eligible account(s).');
    }
    _progress = _progress.copyWith(total: selected.length, done: 0);
    notifyListeners();

    final endless = config.loops == 0;
    final loopLabel = endless ? 'endless' : '${config.loops}';
    var loopIndex = 0;
    var deployedTotal = 0;
    var failedTotal = 0;
    var quotaTotal = 0;
    var roundFailures = 0;
    var scheduled = <ScheduledCheck>[];

    while (true) {
      loopIndex += 1;
      runtime.throwIfCancelled();
      if (endless || config.loops > 1) {
        logs.info('=== loop $loopIndex/$loopLabel ===');
      }
      if (loopIndex > 1) {
        // After each full pass, look at the table again: a token uploaded
        // while this loop runs is free now and can join the next pass.
        await _topUpSelection(selected, config, runtime);
      }

      final passAccounts = [
        for (final account in selected)
          if ((_usesFleetQuota || quota.accountBlocked(account).isEmpty) &&
              !_suspended.contains(account.key))
            account,
      ];
      if (passAccounts.isEmpty) {
        logs.warning('no eligible account is free to run; the round ends.');
        break;
      }

      final timers = CodespaceTimerService(
        clock: clock,
        log: _log,
        timerFactory: timerFactory,
      );
      final stopService = CodespaceStopService(api: api);
      var loopCompleted = false;

      final deploy = DeployRunner(
        api: api,
        gh: gh,
        probe: probe,
        quota: quota,
        config: config,
        runtime: runtime,
        log: _log,
        writeQuotaJournal: !_usesFleetQuota,
        onProgress: ({
          required int done,
          required int total,
          required int ok,
          required int failed,
          required int quota,
        }) {
          _progress = _progress.copyWith(
            total: total,
            done: done,
            ok: deployedTotal + ok,
            failed: failedTotal + failed,
            quota: quotaTotal + quota,
            phase: 'deploying',
          );
          notifyListeners();
        },
        onResult: (account, result) =>
            _notePassResult(account, result, config),
        onEntered: (account, enteredAt, codespace) =>
            _markAccountEntered(
          account,
          enteredAt,
          codespace,
          config,
          timers,
          stopService,
          runtime,
        ),
      );

      // While the deploy pass is still working through later accounts and
      // while earlier accounts wait out their own timer, touch the codespaces
      // that are already up so GitHub's idle timeout does not close them early.
      Timer? passKeepalive;
      Future<void>? passTouches;
      if (config.keepaliveMinutes > 0) {
        final interval = Duration(
          milliseconds: (config.keepaliveMinutes * 60000).round(),
        );
        final keeper = _roundRunner(gh, config, runtime);
        passKeepalive = Timer.periodic(interval, (_) {
          if (passTouches != null || runtime.isCancelled) {
            return;
          }
          final targets = <(Account, String)>[];
          for (final claim in _claims.values) {
            if (_released.contains(claim.id) ||
                _timerStopped.contains(claim.id)) {
              continue;
            }
            final row = _rows[claim.key];
            if (row != null && row.codespace.isNotEmpty) {
              targets.add((claim.account, row.codespace));
            }
          }
          if (targets.isEmpty) {
            return;
          }
          passTouches = () async {
            try {
              for (final target in targets) {
                if (runtime.isCancelled) {
                  return;
                }
                await keeper.touchOne(target.$1, target.$2);
              }
            } finally {
              passTouches = null;
            }
          }();
        });
      }

      try {
        final DeploySummary pass = await deploy.runPass(passAccounts);
        final pendingTouches = passTouches;
        if (pendingTouches != null) {
          try {
            await pendingTouches;
          } on CancelledException {
            // Stop requested; the outer finally cancels the timers below.
          }
        }
        deployedTotal += pass.ok;
        failedTotal += pass.failed;
        quotaTotal += pass.quota;
        scheduled = pass.scheduled;
        _progress = _progress.copyWith(
          done: _progress.total,
          ok: deployedTotal,
          failed: failedTotal,
          quota: quotaTotal,
          phase: 'deployed',
        );
        notifyListeners();

        final morePasses = endless || loopIndex < config.loops;
        if (config.noStop) {
          logs.info(
              'leave running: the codespace is not stopped for the round.');
        } else if (mode == RunMode.refresh) {
          if (morePasses) {
            logs.info('skipping the round: loop ${loopIndex + 1}/$loopLabel '
                'restarts what GitHub stopped in the meantime.');
          } else {
            final runner = _roundRunner(gh, config, runtime);
            _progress = _progress.copyWith(phase: 'refresh');
            notifyListeners();
            if (!await runner.refresh(scheduled)) {
              roundFailures += 1;
            }
          }
        } else {
          // Per-account timers run independently of the deploy pass: early
          // accounts stop while later accounts are still being started.
          if (timers.pending > 0) {
            _progress = _progress.copyWith(phase: 'codespace timers');
            notifyListeners();
            await Future.any([
              timers.waitForIdle(),
              runtime.cancellation.whenCancelled,
            ]);
            runtime.throwIfCancelled();
          } else if (_started.isEmpty) {
            logs.info('no codespace was entered; nothing to check.');
          }
        }

        if (!config.noStop) {
          await _releaseCycleRemainder();
          onFleetChanged?.call();
          selected.clear();
          _claims.clear();
          _released.clear();
          _suspended.clear();
          _started.clear();
          _timerStopped.clear();
        }
        loopCompleted = true;
      } finally {
        passKeepalive?.cancel();
        if (runtime.isCancelled || !loopCompleted) {
          timers.cancelAll();
        }
      }

      if (!endless && loopIndex >= config.loops) {
        break;
      }
      logs.info('starting loop ${loopIndex + 1}/$loopLabel ...');
    }

    _summary = 'summary: $deployedTotal ok, $failedTotal failed'
        '${quotaTotal > 0 ? ', $quotaTotal out of quota' : ''}'
        '${roundFailures > 0 ? ', $roundFailures round failure(s)' : ''}.';
    logs.info(_summary!);

    if (config.noStop && config.keepaliveMinutes > 0 && scheduled.isNotEmpty) {
      _progress = _progress.copyWith(phase: 'keepalive');
      notifyListeners();
      final runner = _roundRunner(gh, config, runtime);
      await runner.keepalive(scheduled);
    }
  }

  /// After a full pass, read the table again and claim rows that became free
  /// since the run started (a token uploaded on another PC, a monthly reset, a
  /// released claim), up to the account limit counted over the claims this run
  /// still holds. New accounts join [selected] for the next pass; when nothing
  /// is free the loop simply keeps running the accounts it already has.
  Future<void> _topUpSelection(
    List<Account> selected,
    PipelineConfig config,
    RunRuntime runtime,
  ) async {
    final ledger = fleet;
    final connection = fleetConfig?.call();
    if (ledger == null || connection == null) {
      return;
    }
    runtime.throwIfCancelled();
    final held = <String>{
      for (final claim in _claims.values)
        if (!_released.contains(claim.id)) claim.id,
    };
    final int limit;
    if (config.accountLimit > 0) {
      final remaining = config.accountLimit - held.length;
      if (remaining <= 0) {
        return;
      }
      limit = remaining;
    } else {
      limit = 0;
    }

    final FleetAcquisition acquired;
    try {
      acquired = await ledger.acquire(
        connection,
        limit: limit,
        heldIds: held,
      );
    } on Object catch (error) {
      logs.warning('fleet: could not check for more accounts: $error');
      return;
    }

    final added = <FleetClaim>[];
    for (final claim in acquired.claims) {
      final existing = _claims[claim.key];
      if (existing != null && !_released.contains(existing.id)) {
        continue;
      }
      _claims[claim.key] = claim;
      _released.remove(claim.id);
      selected.add(claim.account);
      added.add(claim);
    }
    if (added.isEmpty) {
      return;
    }
    final extras = <String>[
      if (acquired.outOfQuota > 0) '${acquired.outOfQuota} out of quota',
      if (acquired.takenByOthers > 0) '${acquired.takenByOthers} in use elsewhere',
    ];
    logs.success(
      'fleet: claimed ${plural(added.length, 'account')} more as '
      '${ledger.machine}${extras.isEmpty ? '' : ' (${extras.join(', ')})'} '
      'for the next cycle (${held.length + added.length} in this run).',
    );
    _progress = _progress.copyWith(total: selected.length);
    onFleetChanged?.call();
    notifyListeners();
  }

  RoundRunner _roundRunner(
    GhRunner gh,
    PipelineConfig config,
    RunRuntime runtime,
  ) {
    return RoundRunner(
      api: api,
      gh: gh,
      probe: probe,
      quota: quota,
      config: config,
      runtime: runtime,
      log: _log,
      writeQuotaJournal: !_usesFleetQuota,
      onRow: _mergeRow,
    );
  }

  AccountRoundRow _rowFor(Account account) {
    final key = account.key.isNotEmpty
        ? account.key
        : (account.login.isNotEmpty ? account.login : '?');
    return _rows.putIfAbsent(
      key,
      () => AccountRoundRow(
        key: key,
        login: account.login.isEmpty ? key : account.login,
      ),
    );
  }

  /// Called the moment an account's codespace has been entered.
  ///
  /// Two independent jobs start here: the fleet row's server-side fallback
  /// timer (so another PC can take over if this PC crashes), and this PC's own
  /// per-account shutdown timer. The shutdown timer lives in
  /// [CodespaceTimerService], so starting or stopping one account never blocks
  /// the deploy pass or another account's timer.
  void _markAccountEntered(
    Account account,
    DateTime enteredAt,
    String codespace,
    PipelineConfig config,
    CodespaceTimerService timers,
    CodespaceStopService stopService,
    RunRuntime runtime,
  ) {
    final claim = _claims[account.key];
    if (claim != null && _released.contains(claim.id)) {
      return;
    }
    final timerId = claim?.id ?? account.key;
    if (!_started.add(timerId)) {
      return;
    }
    _rowFor(account)
      ..codespace = codespace
      ..state = CodespaceState.available;

    if (!config.noStop && _mode != RunMode.refresh) {
      final delay = Duration(
        milliseconds: (config.stopDelayMinutes * 60000).round(),
      );
      final due = enteredAt.add(delay);
      timers.schedule(
        id: timerId,
        account: account,
        codespace: codespace,
        due: due,
        onExpired: () => _expireCodespaceTimer(
          account,
          codespace,
          stopService,
          config,
          runtime,
        ),
      );
    }

    if (claim == null) {
      return;
    }
    final started = onAccountStarted;
    if (started == null) {
      return;
    }
    unawaited(
      started(claim, enteredAt).catchError((Object error) {
        logs.warning(
          'fleet: could not schedule the server auto-release for '
          '${account.label}: $error',
        );
      }),
    );
  }

  /// One account's shutdown timer fired: stop only that account's codespace
  /// with its own token, then release its fleet row after the configured rest.
  Future<void> _expireCodespaceTimer(
    Account account,
    String codespace,
    CodespaceStopService stopService,
    PipelineConfig config,
    RunRuntime runtime,
  ) async {
    final claim = _claims[account.key];
    final timerId = claim?.id ?? account.key;
    _timerStopped.add(timerId);
    final result = await stopService.stop(account, codespace, log: _log);
    final row = _rowFor(account);
    if (result.ok) {
      row.stops += 1;
      row.state = CodespaceState.stopped;
      row.next = null;
      logs.success(
        '${account.label}: codespace timer expired after '
        '${number(config.stopDelayMinutes)} min; stopped $codespace with '
        '${account.login.isEmpty ? account.label : account.login}\'s token.',
      );
    } else {
      row.failures += 1;
      row.error = result.error;
      logs.error(
        '${account.label}: codespace timer expired after '
        '${number(config.stopDelayMinutes)} min but could not stop '
        '$codespace: ${result.error}',
      );
    }
    notifyListeners();

    final rest = Duration(
      milliseconds: (config.stopBreakMinutes * 60000).round(),
    );
    if (rest > Duration.zero) {
      runtime.throwIfCancelled();
      logs.info(
        '${account.label}: resting ${number(config.stopBreakMinutes)} min '
        'before releasing its fleet row ...',
      );
      await runtime.sleep(rest);
    }
    await _releaseCycleAccount(account);
  }

  void _notePassResult(
    Account account,
    PipelineResult result,
    PipelineConfig config,
  ) {
    final row = _rowFor(account)..checks += 1;
    if (result.codespace.isNotEmpty) {
      row.codespace = result.codespace;
    }
    if (result.url.isNotEmpty) {
      row.url = result.url;
    }
    if (result.ok) {
      row.deploys += 1;
      if (result.enteredAt != null) {
        row.next = result.enteredAt!.add(Duration(
          milliseconds: (config.stopDelayMinutes * 60000).round(),
        ));
      }
    } else if (result.suspended) {
      _suspended.add(account.key);
      row.quota = 'suspended';
      row.failures += 1;
      _reportClaim(account, FleetOutcome.suspended, detail: result.error);
    } else if (_usesFleetQuota && result.status == 402) {
      row.quota = 'used up';
      row.failures += 1;
      _reportClaim(account, FleetOutcome.quota, detail: result.error);
    } else {
      final until = quota.accountBlocked(account);
      if (!_usesFleetQuota && until.isNotEmpty) {
        row.quota = 'used up';
        _reportClaim(account, FleetOutcome.quota, detail: 'until $until');
      } else {
        row.failures += 1;
      }
    }
    notifyListeners();
  }

  void _mergeRow(AccountRoundRow row) {
    _rows[row.key] = row;
    final claim = _claims[row.key];
    if (claim != null) {
      if (row.suspended) {
        _reportClaim(claim.account, FleetOutcome.suspended, detail: row.error);
      } else if (row.quota == 'used up') {
        final until = _usesFleetQuota
            ? ''
            : quota.accountBlocked(claim.account);
        _reportClaim(
          claim.account,
          FleetOutcome.quota,
          detail: row.error.isNotEmpty
              ? row.error
              : (until.isEmpty ? '' : 'until $until'),
        );
      }
    }
    notifyListeners();
  }

  Future<void> _stopOnly(
    List<Account> accounts,
    PipelineConfig config,
    RunRuntime runtime,
  ) async {
    var stopped = 0;
    var failed = 0;
    for (var index = 0; index < accounts.length; index++) {
      runtime.throwIfCancelled();
      final account = accounts[index];
      _progress = _progress.copyWith(done: index, phase: 'stopping');
      notifyListeners();
      try {
        final codespace = await api.findCodespace(
          account.token,
          name: config.codespaceName,
          repo: config.repo,
        );
        if (codespace == null) {
          logs.warning('${account.label}: no codespace for "${config.repo}"',
              account: account.label);
          failed += 1;
        } else {
          await api.stopCodespace(account.token, codespace.name);
          stopped += 1;
          logs.success('${account.label}: stopped ${codespace.name}',
              account: account.label);
        }
      } on Object catch (error) {
        failed += 1;
        logs.error('${account.label}: could not stop the codespace: $error',
            account: account.label);
      }
    }
    _progress = _progress.copyWith(
      done: accounts.length,
      ok: stopped,
      failed: failed,
      phase: 'stopped',
    );
    _summary = 'stopped $stopped of ${accounts.length} codespace(s)'
        '${failed > 0 ? ', $failed failed' : ''}.';
    logs.info(_summary!);
    notifyListeners();
  }

  Future<void> _markFleetQuotaRow(Account account, String reason) async {
    final ledger = fleet;
    final config = fleetConfig?.call();
    if (ledger == null || config == null || !config.isConfigured) return;
    try {
      final page = await ledger.snapshot(config);
      final login = account.login.trim().toLowerCase();
      final key = account.key.trim().toLowerCase();
      FleetRow? row;
      for (final item in page.rows) {
        final itemLogin = item.login.trim().toLowerCase();
        if (item.id == account.key ||
            (login.isNotEmpty && itemLogin == login) ||
            (key.isNotEmpty && itemLogin == key)) {
          row = item;
          break;
        }
      }
      if (row == null) return;
      await ledger.source.updateRow(config, row.id, {
        FleetColumns.quota: 'no',
        FleetColumns.resetAt: nextQuotaResetMoment(clock.nowUtc()),
        FleetColumns.lastResult: 'quota used up: $reason',
      });
      onFleetChanged?.call();
    } on Object catch (error) {
      logs.warning('fleet: could not write quota block for ${account.key}: '
          '$error');
    }
  }

  Future<void> _quotaScan(
    List<Account> accounts,
    RunRuntime runtime,
  ) async {
    final fleetMode = _usesFleetQuota;
    for (var index = 0; index < accounts.length; index++) {
      runtime.throwIfCancelled();
      final account = accounts[index];
      _progress = _progress.copyWith(done: index, phase: 'quota scan');
      notifyListeners();
      try {
        final codespaces = await api.listCodespaces(account.token);
        final running = codespaces
            .where((item) => item.state == CodespaceState.available)
            .length;
        if (!fleetMode) {
          await quota.touch(account.key, account: account.login);
          final entry = quota.entry(account.key);
          final blocked = quota.blockedUntil(account.key);
          if (blocked.isNotEmpty) {
            logs.warning('${account.key} (${account.login}): '
                '${codespaces.length} codespace(s), $running running; blocked '
                'until $blocked.');
          } else {
            final savedUntil = entry?.until ?? '';
            logs.info('${account.key} (${account.login}): '
                '${codespaces.length} codespace(s), $running running; quota '
                '${entry?.quota ?? 'unknown'}'
                '${savedUntil.isEmpty ? '' : ' (saved, until $savedUntil)'}');
          }
        } else {
          logs.info('${account.key} (${account.login}): '
              '${codespaces.length} codespace(s), $running running; quota is '
              'read from the fleet table.');
        }
      } on ApiError catch (error) {
        if (fleetMode && isQuotaError(error)) {
          await _markFleetQuotaRow(account, error.message);
          logs.warning('${account.key} (${account.login}): quota used up; '
              'fleet row marked quota=no.');
        } else {
          logs.error('${account.key}: could not list codespaces: '
              '${error.message}');
        }
      } on Object catch (error) {
        logs.error('${account.key}: quota scan failed: $error');
      }
    }
    _progress = _progress.copyWith(
      done: accounts.length,
      ok: accounts.length,
      phase: 'quota scanned',
    );
    _summary = 'quota scan finished for ${accounts.length} account(s).';
    logs.info(_summary!);
    notifyListeners();
  }

  Future<void> _listCodespaces(
    List<Account> accounts,
    RunRuntime runtime,
  ) async {
    var listed = 0;
    for (var index = 0; index < accounts.length; index++) {
      runtime.throwIfCancelled();
      final account = accounts[index];
      _progress = _progress.copyWith(done: index, phase: 'listing');
      notifyListeners();
      try {
        final codespaces = await api.listCodespaces(account.token);
        _codespaces[account.key] = codespaces;
        listed += codespaces.length;
        logs.info('${account.key}: ${plural(codespaces.length, 'codespace')}');
        for (final item in codespaces) {
          final idle = item.idleTimeoutMinutes;
          logs.info('  ${item.name.padRight(44)} '
              '${item.state.label.padRight(12)} '
              '${(item.repo.isEmpty ? '?' : item.repo).padRight(30)} '
              'idle=$idle used=${item.lastUsedAt ?? '-'}');
        }
      } on Object catch (error) {
        logs.error('${account.key}: could not list codespaces: $error');
      }
    }
    _progress = _progress.copyWith(
      done: accounts.length,
      ok: accounts.length,
      phase: 'listed',
    );
    _summary = 'listed $listed codespace(s) across ${accounts.length} '
        'account(s).';
    logs.info(_summary!);
    notifyListeners();
  }
}
