/// Composition root and shared state. Everything the views need hangs off this
/// controller; sub-controllers notify independently so a log line does not
/// rebuild the account table.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/clock.dart';
import '../core/paths.dart';
import '../models/account.dart';
import '../models/app_settings.dart';
import '../models/appwrite_config.dart';
import '../models/pipeline_config.dart';
import '../models/token_check.dart';
import '../services/appwrite_source.dart';
import '../services/gh_locator.dart';
import '../services/github_api.dart';
import '../services/quota_store.dart';
import '../services/settings_store.dart';
import '../services/tls_service.dart';
import '../services/token_store.dart';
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
  late HttpWebProbe probe;
  late AccountsController accounts;
  late RunController run;

  bool initialized = false;
  String? startupError;
  String resolvedTokenFile = '';
  String resolvedStateDir = '';
  String? resolvedGhPath;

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
    } on Object catch (error) {
      startupError = '$error';
    } finally {
      initialized = true;
      notifyListeners();
    }
  }

  void _resolvePaths() {
    resolvedStateDir = settings.stateDir ?? AppPaths.findStateDir();
    resolvedTokenFile = settings.tokenFile ??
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
    accounts = AccountsController(
      api: api,
      tokenStore: tokenStore,
      appwrite: appwrite,
      quota: quota,
      logs: logs,
    )..setSource(settings.source);
    run = RunController(
      api: api,
      probe: probe,
      quota: quota,
      logs: logs,
      clock: clock,
    );
    resolvedGhPath = GhLocator.locate(explicit: settings.ghPath);
  }

  Future<void> applySettings(AppSettings next) async {
    final pathsChanged = next.tokenFile != settings.tokenFile ||
        next.stateDir != settings.stateDir;
    final tlsChanged = next.insecure != settings.insecure ||
        next.caBundle != settings.caBundle;
    final ghChanged = next.ghPath != settings.ghPath;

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

  Future<void> refreshAccounts() async {
    await quota.load();
    await accounts.loadFile();
    accounts.refreshFromStores();
    notifyListeners();
  }

  Future<void> fetchAppwrite() => accounts.fetchAppwrite(settings.appwrite);

  Future<TokenCheck> addToken(String token, {String note = 'manual'}) =>
      accounts.addToken(token, note: note);

  Future<bool> removeAccount(Account account) => accounts.removeAccount(account);

  Future<TlsProbeResult> probeTls() => tls.probe();

  void logLine(String message) => logs.info(message);
}
