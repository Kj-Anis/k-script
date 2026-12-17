/// Layout guards: every page must render without a RenderFlex overflow at the
/// window sizes the desktop runner actually uses.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/controllers/accounts_controller.dart';
import 'package:km_app/controllers/app_controller.dart';
import 'package:km_app/controllers/run_controller.dart';
import 'package:km_app/models/app_settings.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_snapshot.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/models/pipeline_config.dart';
import 'package:km_app/models/run_mode.dart';
import 'package:km_app/services/appwrite_source.dart';
import 'package:km_app/services/fleet_ledger.dart';
import 'package:km_app/services/fleet_source.dart';
import 'package:km_app/services/quota_store.dart';
import 'package:km_app/services/tls_service.dart';
import 'package:km_app/services/token_store.dart';
import 'package:km_app/ui/app_scope.dart';
import 'package:km_app/ui/app_shell.dart';

import 'support/fakes.dart';

/// A read-only fleet table for the layout tests: one row per fleet state, so
/// every status and quota chip is rendered.
class StaticFleetSource implements FleetSource {
  StaticFleetSource(this.rows);

  final List<FleetRow> rows;

  @override
  Future<FleetSnapshot> fetch(AppwriteConfig config, {String? status}) async =>
      FleetSnapshot(rows: rows, total: rows.length);

  @override
  Future<FleetRow?> getRow(AppwriteConfig config, String id) async => null;

  @override
  Future<FleetRow> updateRow(
    AppwriteConfig config,
    String id,
    Map<String, dynamic> data,
  ) async =>
      throw UnimplementedError('the layout test never writes');

  @override
  Future<FleetRow> createRow(
    AppwriteConfig config,
    Map<String, dynamic> data, {
    String? rowId,
  }) async =>
      throw UnimplementedError('the layout test never writes');
}

List<FleetRow> fleetRows() {
  final now = DateTime.utc(2026, 12, 17, 9);
  return [
    FleetRow(
      id: 'mapi300',
      login: 'mapi300',
      token: 'ghp_${'a' * 36}',
      status: FleetStatus.active,
      claimedBy: 'DESKTOP-2',
      claimedAt: now,
      lastRunAt: now,
      lastResult: 'deploying',
    ),
    FleetRow(
      id: 'mapi301',
      login: 'mapi301',
      token: 'ghp_${'b' * 36}',
      lastRunAt: now.subtract(const Duration(days: 2)),
      lastResult: 'done 2026-12-15 09:00:00 UTC',
    ),
    FleetRow(
      id: 'mapi302',
      login: 'mapi302',
      token: 'ghp_${'c' * 36}',
      quotaAvailable: false,
      resetAt: DateTime.utc(2027, 1, 1),
      lastResult: 'no quota until 2027-01-01',
    ),
    FleetRow(
      id: 'mapi303',
      login: 'mapi303',
      token: 'ghp_${'d' * 36}',
      status: FleetStatus.suspended,
      lastResult: 'HTTP 401',
    ),
  ];
}

const fleetConfig = AppwriteConfig(
  endpoint: 'https://sgp.cloud.appwrite.io/v1',
  projectId: 'proj',
  apiKey: 'key',
  databaseId: 'git_token',
  collectionId: 'github_accounts',
);

/// A [FakeApi] whose clock sync never answers, so the run stays in the
/// "preparing" state and the busy chrome (top bar, progress, elapsed timer)
/// is laid out.
class HangingApi extends FakeApi {
  final Completer<DateTime?> gate = Completer<DateTime?>();

  @override
  Future<DateTime?> serverTime() => gate.future;
}

/// A controller wired to files in [dir] and to the scripted doubles, without
/// touching the network or `%APPDATA%`.
Future<AppController> testController(
  Directory dir, {
  bool busy = false,
  bool fleet = false,
  AppThemeMode theme = AppThemeMode.dark,
}) async {
  final tokens = File('${dir.path}${Platform.pathSeparator}tokens.json');
  final quotaFile = File('${dir.path}${Platform.pathSeparator}quota.json');
  await tokens.writeAsString(
    jsonEncode({
      for (var index = 0; index < 8; index++)
        'mapi${300 + index}': {
          'token': 'ghp_${'a' * 36}',
          'login': 'mapi${300 + index}',
          'note': index.isEven
              ? 'fresh account imported from the Appwrite collection'
              : '',
        },
    }),
  );
  await quotaFile.writeAsString(
    jsonEncode({
      'mapi300': {
        'github_account': 'mapi300',
        'quota': 'blocked',
        'blocked': true,
        'since': '2026-12-17 09:00:00 UTC',
        'until': '2027-01-01',
        'checked_at': '2026-12-17 09:00:00 UTC',
        'note': 'HTTP 402: the monthly Codespaces quota is exhausted',
      },
      'mapi301': {
        'github_account': 'mapi301',
        'quota': 'ok',
        'blocked': false,
        'until': '',
        'checked_at': '2026-12-17 09:00:00 UTC',
        'note': '',
      },
    }),
  );

  final app = AppController();
  app.settings = AppSettings(
    tokenFile: tokens.path,
    stateDir: dir.path,
    ghPath: 'gh',
    theme: theme,
    source: fleet ? AccountSourceKind.appwrite : AccountSourceKind.tokenFile,
    machineName: 'test-pc',
    appwrite: fleetConfig,
    config: const PipelineConfig(accountLimit: 5),
  );
  app.resolvedTokenFile = tokens.path;
  app.resolvedStateDir = dir.path;
  app.resolvedGhPath = 'gh';
  final store = TokenStore(file: tokens, clock: app.clock);
  app.tokenStore = store;
  app.quota = QuotaStore.inDirectory(dir.path, app.clock);
  final source = AppwriteSource(tls: TlsService());
  final ledger = FleetLedger(
    source: fleet ? StaticFleetSource(fleetRows()) : source,
    clock: app.clock,
    log: app.logs.add,
    machine: 'test-pc',
  );
  app.fleet = ledger;
  app.accounts = AccountsController(
    api: FakeApi(),
    tokenStore: store,
    ledger: ledger,
    quota: app.quota,
    logs: app.logs,
  )..setSource(app.settings.source);
  app.run = RunController(
    api: busy ? HangingApi() : FakeApi(),
    probe: FakeProbe(),
    quota: app.quota,
    logs: app.logs,
    clock: app.clock,
  );
  await app.quota.load();
  await app.accounts.loadFile();
  if (fleet) {
    await app.accounts.fetchAppwrite(fleetConfig);
  }
  app.initialized = true;
  if (busy) {
    await app.run.start(
      mode: RunMode.deploy,
      accounts: app.accounts.active,
      config: app.settings.config,
      ghPath: 'gh',
    );
  }
  return app;
}

/// Switches pages through the Ctrl+1..5 shortcuts the shell installs.
Future<void> openPage(WidgetTester tester, int page) async {
  const digits = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
  ];
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(digits[page]);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

/// Pumps the app at [size], visits every page and fails with the offending
/// widget when the framework reports an overflow.
Future<void> checkAllPages(
  WidgetTester tester,
  Size size, {
  bool busy = false,
  bool fleet = false,
  AppThemeMode theme = AppThemeMode.dark,
}) async {
  final errors = <String>[];
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details.toString(minLevel: DiagnosticLevel.info));
    previousOnError?.call(details);
  };

  Directory? dir;
  AppController? app;
  await tester.runAsync(() async {
    dir = await Directory.systemTemp.createTemp('km_layout');
    app = await testController(dir!, busy: busy, fleet: fleet, theme: theme);
  });
  addTearDown(() async {
    final folder = dir;
    if (folder != null) {
      await tester.runAsync(() => folder.delete(recursive: true));
    }
  });

  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(AppScope(controller: app!, child: const KmApp()));
  await tester.pump();
  await tester.pump();

  try {
    for (var page = 0; page < 5; page++) {
      await openPage(tester, page);
      await tester.pump();
      await tester.pump();
      while (tester.takeException() != null) {
        // Clear what the chained hook parked, so the next page starts clean.
      }
    }
  } finally {
    // Hand the hook back before asserting: the binding refuses to report a
    // failure raised while FlutterError.onError is still overridden.
    FlutterError.onError = previousOnError;
  }

  expect(errors, isEmpty, reason: errors.join('\n\n'));
}

const sizes = <String, Size>{
  '1440x900': Size(1440, 900),
  '1280x720 (runner default)': Size(1280, 720),
  '1180x800 (extended rail)': Size(1180, 800),
  '1024x768 (compact rail)': Size(1024, 768),
  '900x700 (small)': Size(900, 700),
  '820x720 (narrow)': Size(820, 720),
};

void main() {
  for (final entry in sizes.entries) {
    testWidgets('idle pages fit at ${entry.key}', (tester) async {
      await checkAllPages(tester, entry.value);
    });
  }

  testWidgets('busy pages fit at 1280x720', (tester) async {
    await checkAllPages(tester, const Size(1280, 720), busy: true);
  });

  testWidgets('busy pages fit at 1024x768', (tester) async {
    await checkAllPages(tester, const Size(1024, 768), busy: true);
  });

  testWidgets('light theme fits at 1280x720', (tester) async {
    await checkAllPages(
      tester,
      const Size(1280, 720),
      theme: AppThemeMode.light,
    );
  });

  for (final size in const [Size(1280, 720), Size(1024, 768), Size(900, 700)]) {
    testWidgets(
        'fleet pages fit at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
      await checkAllPages(tester, size, fleet: true);
    });
  }
}
