/// Composition root and shared state. Everything the views need hangs off this
/// controller; sub-controllers notify independently so a log line does not
/// rebuild the account table.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/clock.dart';
import '../core/format.dart';
import '../core/paths.dart';
import '../models/account.dart';
import '../models/app_settings.dart';
import '../models/appwrite_config.dart';
import '../models/fleet_acquisition.dart';
import '../models/fleet_claim.dart';
import '../models/fleet_event.dart';
import '../models/fleet_outcome.dart';
import '../models/pipeline_config.dart';
import '../models/run_mode.dart';
import '../models/token_check.dart';
import '../models/turso_config.dart';
import '../services/appwrite_session.dart';
import '../services/appwrite_source.dart';
import '../services/fleet_ledger.dart';
import '../services/fleet_realtime.dart';
import '../services/fleet_release_scheduler.dart';
import '../services/gh_locator.dart';
import '../services/github_api.dart';
import '../services/quota_store.dart';
import '../services/settings_store.dart';
import '../services/switching_fleet_source.dart';
import '../services/tls_service.dart';
import '../services/token_store.dart';
import '../services/turso_fleet_source.dart';
import '../services/web_probe.dart';
import 'accounts_controller.dart';
import 'logs_controller.dart';
import 'run_controller.dart';

class AppController extends ChangeNotifier {
  AppController();

  final InternetClock clock = InternetClock();
  late final LogsController logs = LogsController(clock: clock);

  AppSettings settings = const AppSettings();
  late SettingsStore settingsStore;
  late TlsService tls;
  late GitHubApi api;
  late TokenStore tokenStore;
  late QuotaStore quota;
  late AppwriteSource appwrite;
  late TursoFleetSource tursoSource;
  late SwitchingFleetSource fleetSource;
  late FleetReleaseScheduler releaseScheduler;
  late FleetLedger fleet;
  late HttpWebProbe probe;
  late AccountsController accounts;
  late RunController run;

  bool initialized = false;
  String? startupError;
  String resolvedTokenFile = '';
  String resolvedStateDir = '';
  String? resolvedGhPath;

  /// True while the Realtime socket is up, so the accounts page can show it.
  bool liveConnected = false;

  FleetRealtime? _realtime;
  StreamSubscription<FleetEvent>? _liveSubscription;
  Timer? _pollTimer;
  bool _releaseLoginWarned = false;

  /// The name written into `claimedBy`: the host name unless the user typed
  /// one in Settings. Every PC that runs KM needs a different value.
  String get machineName {
    final configured = settings.machineName.trim();
    if (configured.isNotEmpty) {
      return configured;
    }
    final host = Platform.localHostname.trim();
    if (host.isEmpty) {
      return 'km-pc';
    }
    return host.length <= 48 ? host : host.substring(0, 48);
  }

  Future<void> initialize() async {
    try {
      settingsStore = SettingsStore(file: AppPaths.settingsFile);
      settings = await settingsStore.load();
      _resolvePaths();
      _buildServices();
      await quota.load();
      await accounts.loadFile();
      logs.info('settings: ${AppPaths.settingsFile.path}');
      if (resolvedGhPath != null) {
        logs.info('gh: $resolvedGhPath');
      } else {
        logs.warning('gh was not found; deploy and refresh need it.');
      }
      logs.info('state folder: $resolvedStateDir');
      if (quota.loadError != null) {
        logs.warning(quota.loadError!);
      }
      if (settings.usesFleetTable && settings.fleetConfig.isConfigured) {
        logs.info(
          'fleet: reading the ${settings.source.label} table as '
          '$machineName ...',
        );
        await accounts.fetchAppwrite(settings.fleetConfig);
        _startLive();
      }
    } on Object catch (error) {
      startupError = '$error';
    } finally {
      initialized = true;
      notifyListeners();
    }
  }

  /// Subscribe to Appwrite Realtime, so a claim or a release made on another PC
  /// appears here without a fetch. Restarted whenever the connection settings,
  /// the fleet login or the toggle change.
  void _startLive() {
    _stopLive();
    if (!settings.liveUpdates) {
      return;
    }
    if (settings.source == AccountSourceKind.turso) {
      if (!settings.turso.isConfigured) {
        return;
      }
      liveConnected = true;
      _pollTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        if (initialized && !accounts.fetching) {
          unawaited(fetchAppwrite());
        }
      });
      logs.info('live: polling the Turso fleet table every 15s');
      notifyListeners();
      return;
    }
    if (settings.source != AccountSourceKind.appwrite) {
      return;
    }
    if (!settings.liveReady) {
      if (settings.appwrite.isConfigured) {
        logs.warning(
          'live: updates are on but the fleet login is empty (Settings, '
          'Fleet identity).',
        );
      }
      return;
    }
    final realtime = FleetRealtime(
      config: settings.appwrite,
      session: AppwriteSession(tls: tls),
      email: settings.fleetEmail.trim(),
      password: settings.fleetPassword,
      log: logs.add,
      onState: (connected) {
        liveConnected = connected;
        notifyListeners();
      },
    );
    _realtime = realtime;
    _liveSubscription = realtime.events.listen(accounts.applyFleetEvent);
    realtime.start();
    logs.info(
      'live: listening to ${settings.appwrite.realtimeChannel} as '
      '${settings.fleetEmail.trim()}',
    );
  }

  void _stopLive() {
    _pollTimer?.cancel();
    _pollTimer = null;
    final subscription = _liveSubscription;
    _liveSubscription = null;
    unawaited(subscription?.cancel());
    final realtime = _realtime;
    _realtime = null;
    liveConnected = false;
    if (realtime != null) {
      unawaited(realtime.stop());
      logs.info('live: stopped');
    }
  }

  @override
  void dispose() {
    _stopLive();
    super.dispose();
  }

  void _resolvePaths() {
    resolvedStateDir = settings.stateDir ?? AppPaths.findStateDir();
    resolvedTokenFile =
        settings.tokenFile ??
        AppPaths.findTokenFile() ??
        joinPath(resolvedStateDir, 'codespaces-tokens.json');
  }

  void _buildServices() {
    tls = TlsService(
      insecure: settings.insecure,
      caBundlePath: settings.caBundle,
    );
    api = GitHubApi(tls: tls, clock: clock);
    probe = HttpWebProbe(tls);
    tokenStore = TokenStore(file: File(resolvedTokenFile), clock: clock);
    quota = QuotaStore.inDirectory(resolvedStateDir, clock);
    appwrite = AppwriteSource(tls: tls);
    tursoSource = TursoFleetSource(
      tls: tls,
      staleAfter: Duration(hours: settings.fleetStaleHours),
    );
    fleetSource = SwitchingFleetSource(
      appwrite: appwrite,
      turso: tursoSource,
    );
    releaseScheduler = FleetReleaseScheduler(tls: tls);
    fleet = FleetLedger(
      source: fleetSource,
      clock: clock,
      log: logs.add,
      machine: machineName,
      staleAfter: Duration(hours: settings.fleetStaleHours),
    );
    accounts = AccountsController(
      api: api,
      tokenStore: tokenStore,
      ledger: fleet,
      quota: quota,
      logs: logs,
    )..setSource(settings.source);
    run =
        RunController(
            api: api,
            probe: probe,
            quota: quota,
            logs: logs,
            clock: clock,
          );
    run.fleet = fleet;
    run.fleetConfig = () => settings.fleetConfig;
    run.onFleetChanged = () {
      unawaited(fetchAppwrite());
    };
    run.onAccountStarted = _scheduleAccountRelease;
    resolvedGhPath = GhLocator.locate(explicit: settings.ghPath);
  }

  Future<void> applySettings(AppSettings next) async {
    final pathsChanged =
        next.tokenFile != settings.tokenFile ||
        next.stateDir != settings.stateDir;
    final tlsChanged =
        next.insecure != settings.insecure ||
        next.caBundle != settings.caBundle;
    final ghChanged = next.ghPath != settings.ghPath;
    final appwriteChanged = !next.appwrite.sameAs(settings.appwrite);
    final tursoChanged = !next.turso.sameAs(settings.turso);
    final sourceChanged = next.source != settings.source;
    final machineChanged = next.machineName != settings.machineName;
    final staleChanged = next.fleetStaleHours != settings.fleetStaleHours;
    final liveChanged =
        next.liveUpdates != settings.liveUpdates ||
        next.fleetEmail != settings.fleetEmail ||
        next.fleetPassword != settings.fleetPassword;
    if (liveChanged) {
      _releaseLoginWarned = false;
    }

    settings = next;
    await settingsStore.save(next);

    if (pathsChanged || tlsChanged) {
      _resolvePaths();
      _buildServices();
      await quota.load();
      await accounts.loadFile();
    } else {
      accounts.setSource(next.source);
      if (ghChanged) {
        resolvedGhPath = GhLocator.locate(explicit: next.ghPath);
      }
    }
    if (machineChanged || staleChanged) {
      // The ledger is shared with the running controller, so the new identity
      // and window apply to the next claim without a restart.
      fleet
        ..machine = machineName
        ..staleAfter = Duration(hours: next.fleetStaleHours);
      tursoSource.staleAfter = Duration(hours: next.fleetStaleHours);
      logs.info(
        'fleet: this PC claims as "$machineName"; a claim older than '
        '${next.fleetStaleHours} h may be taken over.',
      );
    }
    if ((sourceChanged || appwriteChanged || tursoChanged) &&
        next.usesFleetTable &&
        next.fleetConfig.isConfigured) {
      unawaited(accounts.fetchAppwrite(next.fleetConfig));
    }
    if (liveChanged ||
        appwriteChanged ||
        tursoChanged ||
        tlsChanged ||
        sourceChanged) {
      _startLive();
    }
    notifyListeners();
  }

  Future<void> setTheme(AppThemeMode mode) =>
      applySettings(settings.copyWith(theme: mode));

  Future<void> setPipelineConfig(PipelineConfig config) =>
      applySettings(settings.copyWith(config: config));

  Future<void> setAccountLimit(int limit) => applySettings(
    settings.copyWith(
      config: settings.config.copyWith(accountLimit: limit.clamp(0, 9999)),
    ),
  );

  Future<void> setSource(AccountSourceKind source) =>
      applySettings(settings.copyWith(source: source));

  Future<void> setAppwrite(AppwriteConfig config) =>
      applySettings(settings.copyWith(appwrite: config));

  Future<void> setTurso(TursoConfig config) =>
      applySettings(settings.copyWith(turso: config));

  Future<void> setMachineName(String name) =>
      applySettings(settings.copyWith(machineName: name.trim()));

  Future<void> setFleetStaleHours(int hours) =>
      applySettings(settings.copyWith(fleetStaleHours: hours.clamp(1, 72)));

  Future<void> refreshAccounts() async {
    await quota.load();
    await accounts.loadFile();
    accounts.refreshFromStores();
    notifyListeners();
  }

  Future<void> fetchAppwrite() => accounts.fetchAppwrite(settings.fleetConfig);

  /// The Run button. With the Appwrite source this first claims free rows from
  /// the shared table, so two PCs never work on the same account.
  Future<String?> startRun(RunMode mode) async {
    if (run.isRunning) {
      return 'a run is already in progress.';
    }
    var selected = accounts.eligible;
    var claims = <FleetClaim>[];

    if (settings.usesFleetTable) {
      final connection = settings.fleetConfig;
      if (!connection.isConfigured) {
        return 'the ${settings.source.label} connection is not configured yet.';
      }
      // The dashboard's 0 means "all eligible accounts"; the ledger reads 0 as
      // no cap. Out-of-quota rows are skipped without using up the limit, so a
      // run of 200 still gets 200 usable accounts when the table has spares.
      final limit = settings.config.accountLimit;
      FleetAcquisition acquired;
      try {
        acquired = await fleet.acquire(connection, limit: limit);
      } on Object catch (error) {
        return 'could not claim accounts in the ${settings.source.label} table: '
            '$error';
      }
      for (final warning in acquired.warnings) {
        logs.warning('fleet: $warning');
      }
      if (acquired.isEmpty) {
        final snapshot = accounts.fleet;
        return 'no free account with quota is left in the fleet table '
            '(${plural(snapshot.inUse.length, 'account')} in use, '
            '${snapshot.outOfQuota.length} out of quota, '
            '${snapshot.suspended.length} suspended).';
      }
      claims = acquired.claims;
      selected = [for (final claim in claims) claim.account];
      final extras = <String>[
        if (acquired.outOfQuota > 0) '${acquired.outOfQuota} out of quota',
        if (acquired.takenByOthers > 0)
          '${acquired.takenByOthers} in use elsewhere',
      ];
      logs.success(
        'fleet: claimed ${plural(claims.length, 'account')} as '
        '$machineName${extras.isEmpty ? '' : ' (${extras.join(', ')})'}.',
      );
      unawaited(fetchAppwrite());
    }

    if (selected.isEmpty) {
      return 'there are no accounts to run.';
    }
    final error = await run.start(
      mode: mode,
      accounts: selected,
      config: settings.config,
      ghPath: resolvedGhPath,
      fleetClaims: claims,
    );
    if (error != null) {
      // The run never started, so nothing owns the claims: give them back now
      // instead of leaving them active until they go stale.
      if (claims.isNotEmpty) {
        await fleet.releaseAll(
          settings.fleetConfig,
          claims,
          FleetOutcome.stopped,
          detail: error,
        );
        unawaited(fetchAppwrite());
      }
      return error;
    }
    return error;
  }

  /// Queue the server-side 70-minute auto-release for one account whose
  /// codespace has just been entered. The timer starts from [enteredAt] (the
  /// codespace start), not from the earlier batch claim, and the claim stamp
  /// lets the server skip a row that was released and re-claimed meanwhile.
  Future<void> _scheduleAccountRelease(
    FleetClaim claim,
    DateTime enteredAt,
  ) async {
    final target = claim.connection ?? settings.fleetConfig;
    if (target is TursoConfig) {
      if (!target.isConfigured) {
        return;
      }
      try {
        final ok = await tursoSource.scheduleAutoRelease(target, claim);
        if (ok) {
          logs.info(
            'fleet: Turso auto-release timer for ${claim.key} set to '
            'now + 70 min (server clock).',
          );
        } else {
          logs.warning(
            'fleet: could not set the Turso auto-release timer for '
            '${claim.key} (claim changed meanwhile).',
          );
        }
      } on Object catch (error) {
        logs.warning(
          'fleet: could not set the Turso auto-release timer for '
          '${claim.key}: $error',
        );
      }
      return;
    }
    if (settings.source != AccountSourceKind.appwrite ||
        !settings.appwrite.isConfigured) {
      return;
    }
    final email = settings.fleetEmail.trim();
    final password = settings.fleetPassword;
    if (email.isEmpty || password.isEmpty) {
      if (!_releaseLoginWarned) {
        _releaseLoginWarned = true;
        logs.warning(
          'fleet: server auto-release is off (the fleet account login is '
          'empty in Settings; the local cycle still releases rows).',
        );
      }
      return;
    }
    try {
      final response = await releaseScheduler.scheduleRelease(
        target,
        email: email,
        password: password,
        machine: machineName,
        claims: [claim],
        startedAt: {claim.id: enteredAt},
      );
      logs.info(
        'fleet: server auto-release for ${claim.key} scheduled at '
        '${response['scheduledAt']}',
      );
    } on Object catch (error) {
      logs.warning(
        'fleet: could not schedule the server auto-release for ${claim.key}: '
        '$error',
      );
    }
  }

  Future<TokenCheck> addToken(String token, {String note = 'manual'}) async {
    final check = await accounts.addToken(token, note: note);
    if (check.ok &&
        settings.usesFleetTable &&
        settings.fleetConfig.isConfigured) {
      final account = Account(
        key: check.login.isEmpty ? token : check.login,
        token: token,
        login: check.login,
        source: AccountSource.appwrite,
      );
      try {
        await fleet.publish(settings.fleetConfig, account);
        await fetchAppwrite();
      } on Object catch (error) {
        logs.error(
          'could not add ${check.login} to the ${settings.source.label} '
          'table: $error',
        );
      }
    }
    return check;
  }

  Future<bool> removeAccount(Account account) =>
      accounts.removeAccount(account);

  Future<TlsProbeResult> probeTls() => tls.probe();

  void logLine(String message) => logs.info(message);
}
