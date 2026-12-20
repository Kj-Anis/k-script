/// Build-time defaults: a PC with no settings.json talks to the embedded
/// project, and a saved settings.json still wins field by field.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/fleet_defaults.dart';
import 'package:km_app/models/app_settings.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/services/settings_store.dart';

const builtIn = FleetDefaults(
  endpoint: 'https://sgp.cloud.appwrite.io/v1',
  projectId: 'proj',
  apiKey: 'embedded-key',
  databaseId: 'git_token',
  collectionId: 'github_accounts',
  fleetEmail: 'km-fleet@example.com',
  fleetPassword: 'embedded-password',
);

const builtInWithChain = FleetDefaults(
  endpoint: 'https://sgp.cloud.appwrite.io/v1',
  projectId: 'proj',
  apiKey: 'embedded-key',
  databaseId: 'git_token',
  collectionId: 'github_accounts',
  fallbackProjectId: 'proj-2',
  fallbackApiKey: 'key-2',
  fallback2ProjectId: 'proj-3',
  fallback2ApiKey: 'key-3',
  fallback3ProjectId: 'proj-4',
  fallback3ApiKey: 'key-4',
  fallback4ProjectId: 'proj-5',
  fallback4ApiKey: 'key-5',
  fallback5ProjectId: 'proj-6',
  fallback5ApiKey: 'key-6',
);

const noDefaults = FleetDefaults();

const builtInWithFallback = FleetDefaults(
  endpoint: 'https://sgp.cloud.appwrite.io/v1',
  projectId: 'proj',
  apiKey: 'embedded-key',
  databaseId: 'git_token',
  collectionId: 'github_accounts',
  fallbackEndpoint: 'https://sgp.cloud.appwrite.io/v1',
  fallbackProjectId: 'proj-backup',
  fallbackApiKey: 'backup-key',
  fallbackDatabaseId: 'git_token',
  fallbackCollectionId: 'github_accounts',
);

void main() {
  group('FleetDefaults', () {
    test('a build with the table and login is live out of the box', () {
      final settings = builtIn.fresh();

      expect(settings.source, AccountSourceKind.appwrite);
      expect(settings.liveUpdates, isTrue);
      expect(settings.liveReady, isTrue);
      expect(settings.appwrite.projectId, 'proj');
      expect(settings.appwrite.apiKey, 'embedded-key');
      expect(settings.appwrite.databaseId, 'git_token');
      expect(settings.appwrite.collectionId, 'github_accounts');
      expect(settings.machineName, isEmpty, reason: 'empty means host name');
    });

    test('a build with only the table stays offline until a login is given', () {
      const partial = FleetDefaults(
        endpoint: 'https://sgp.cloud.appwrite.io/v1',
        projectId: 'proj',
        apiKey: 'key',
        databaseId: 'git_token',
        collectionId: 'github_accounts',
      );

      final settings = partial.fresh();

      expect(settings.source, AccountSourceKind.appwrite);
      expect(settings.appwrite.isConfigured, isTrue);
      expect(settings.liveUpdates, isFalse);
      expect(settings.liveReady, isFalse);
    });

    test('an empty build behaves like the old settings-only app', () {
      final settings = noDefaults.fresh();

      expect(settings.source, AccountSourceKind.tokenFile);
      expect(settings.liveUpdates, isFalse);
      expect(settings.appwrite.isConfigured, isFalse);
      expect(settings.fleetEmail, isEmpty);
    });

    test('fill never overwrites an explicit value', () {
      const mine = AppwriteConfig(
        endpoint: 'https://cloud.appwrite.io/v1',
        projectId: 'other',
        apiKey: 'my-key',
        databaseId: 'db',
        collectionId: 'table',
      );
      const settings = AppSettings(
        appwrite: mine,
        fleetEmail: 'me@example.com',
        fleetPassword: 'my-password',
      );

      final filled = builtIn.fill(settings);

      expect(filled.appwrite.apiKey, 'my-key');
      expect(filled.appwrite.projectId, 'other');
      expect(filled.fleetEmail, 'me@example.com');
      expect(filled.fleetPassword, 'my-password');
    });

    test('fill replaces a placeholder connection and empty login', () {
      const settings = AppSettings(
        source: AccountSourceKind.appwrite,
        liveUpdates: true,
        appwrite: AppwriteConfig(endpoint: 'https://sgp.cloud.appwrite.io/v1'),
      );

      final filled = builtIn.fill(settings);

      expect(filled.appwrite.apiKey, 'embedded-key');
      expect(filled.appwrite.isConfigured, isTrue);
      expect(filled.fleetEmail, 'km-fleet@example.com');
      expect(filled.fleetPassword, 'embedded-password');
      expect(filled.liveReady, isTrue);
    });

    test('a build with a fallback project embeds both connections', () {
      final settings = builtInWithFallback.fresh();

      expect(settings.appwrite.projectId, 'proj');
      expect(settings.appwrite.hasUsableFallback, isTrue);
      expect(settings.appwrite.fallback?.projectId, 'proj-backup');
      expect(settings.appwrite.fallback?.apiKey, 'backup-key');
      expect(settings.appwrite.fallback?.databaseId, 'git_token');
    });

    test('fill migrates settings that point at the retired main project', () {
      const oldMain = AppwriteConfig(
        endpoint: 'https://sgp.cloud.appwrite.io/v1',
        projectId: '6b2030de001765bca40e',
        apiKey: 'old-key',
        databaseId: 'git_token',
        collectionId: 'github_accounts',
      );
      const settings = AppSettings(
        source: AccountSourceKind.appwrite,
        liveUpdates: true,
        fleetEmail: 'km-fleet-2@example.com',
        fleetPassword: 'old-password',
        appwrite: oldMain,
      );

      final filled = builtInWithFallback.fill(settings);

      expect(filled.appwrite.projectId, 'proj');
      expect(filled.appwrite.apiKey, 'embedded-key');
      expect(filled.appwrite.fallback?.projectId, 'proj-backup');
      expect(filled.liveUpdates, isFalse);
      expect(filled.fleetEmail, isEmpty);
      expect(filled.fleetPassword, isEmpty);
    });

    test('fill attaches the embedded fallback to the same primary project', () {
      const settings = AppSettings(
        appwrite: AppwriteConfig(
          endpoint: 'https://sgp.cloud.appwrite.io/v1',
          projectId: 'proj',
          apiKey: 'mine',
          databaseId: 'git_token',
          collectionId: 'github_accounts',
        ),
      );

      final filled = builtInWithFallback.fill(settings);

      expect(filled.appwrite.apiKey, 'mine');
      expect(filled.appwrite.fallback?.projectId, 'proj-backup');
    });

    test('a build with five fallback projects embeds the full chain', () {
      final settings = builtInWithChain.fresh();

      expect(
        settings.appwrite.usableFallbacks.map((item) => item.projectId),
        ['proj-2', 'proj-3', 'proj-4', 'proj-5', 'proj-6'],
      );
      expect(
        settings.appwrite.usableFallbacks.map((item) => item.apiKey),
        ['key-2', 'key-3', 'key-4', 'key-5', 'key-6'],
      );
      expect(
        settings.appwrite.usableFallbacks.every(
          (item) =>
              item.endpoint == 'https://sgp.cloud.appwrite.io/v1' &&
              item.databaseId == 'git_token' &&
              item.collectionId == 'github_accounts',
        ),
        isTrue,
      );
    });

    test('fill appends missing deeper fallbacks to an existing chain', () {
      final existing = AppSettings(
        appwrite: AppwriteConfig(
          endpoint: 'https://sgp.cloud.appwrite.io/v1',
          projectId: 'proj',
          apiKey: 'mine',
          databaseId: 'git_token',
          collectionId: 'github_accounts',
          fallback: const AppwriteConfig(
            endpoint: 'https://sgp.cloud.appwrite.io/v1',
            projectId: 'proj-2',
            apiKey: 'custom-2',
            databaseId: 'git_token',
            collectionId: 'github_accounts',
          ),
        ),
      );

      final filled = builtInWithChain.fill(existing);

      expect(
        filled.appwrite.usableFallbacks.map((item) => item.projectId),
        ['proj-2', 'proj-3', 'proj-4', 'proj-5', 'proj-6'],
      );
      expect(filled.appwrite.fallback?.apiKey, 'custom-2');
    });

    test('a missing email or password is filled on its own', () {
      const settings = AppSettings(
        fleetEmail: 'km-fleet@example.com',
      );

      final filled = builtIn.fill(settings);

      expect(filled.fleetEmail, 'km-fleet@example.com');
      expect(filled.fleetPassword, 'embedded-password');
    });
  });

  group('SettingsStore', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('km_settings_'));
    tearDown(() {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    });

    File file() => File('${dir.path}${Platform.pathSeparator}settings.json');

    test('no file: starts from the embedded defaults', () async {
      final store = SettingsStore(file: file(), defaults: builtIn);

      final settings = await store.load();

      expect(settings.source, AccountSourceKind.appwrite);
      expect(settings.liveReady, isTrue);
      expect(settings.appwrite.apiKey, 'embedded-key');
    });

    test('an older file keeps its choices and gains the embedded connection', () async {
      file().writeAsStringSync('''
{
  "theme": "light",
  "source": "appwrite",
  "machineName": "OFFICE-PC",
  "fleetStaleHours": 6,
  "appwrite": {
    "endpoint": "https://cloud.appwrite.io/v1",
    "projectId": "",
    "apiKey": "",
    "databaseId": "",
    "collectionId": ""
  }
}
''');
      final store = SettingsStore(file: file(), defaults: builtIn);

      final settings = await store.load();

      expect(settings.theme, AppThemeMode.light);
      expect(settings.machineName, 'OFFICE-PC');
      expect(settings.fleetStaleHours, 6);
      expect(settings.appwrite.isConfigured, isTrue);
      expect(settings.appwrite.endpoint, 'https://sgp.cloud.appwrite.io/v1');
      expect(settings.fleetEmail, 'km-fleet@example.com');
      expect(settings.fleetPassword, 'embedded-password');
      // The file's explicit toggle is left alone.
      expect(settings.liveUpdates, isFalse);
    });

    test('a full file is used as written', () async {
      file().writeAsStringSync('''
{
  "source": "tokenFile",
  "liveUpdates": false,
  "fleetEmail": "other@example.com",
  "fleetPassword": "other-password",
  "appwrite": {
    "endpoint": "https://cloud.appwrite.io/v1",
    "projectId": "other",
    "apiKey": "other-key",
    "databaseId": "db",
    "collectionId": "table"
  }
}
''');
      final store = SettingsStore(file: file(), defaults: builtIn);

      final settings = await store.load();

      expect(settings.source, AccountSourceKind.tokenFile);
      expect(settings.appwrite.projectId, 'other');
      expect(settings.appwrite.apiKey, 'other-key');
      expect(settings.fleetEmail, 'other@example.com');
      expect(settings.fleetPassword, 'other-password');
    });

    test('a corrupt file falls back to the embedded defaults', () async {
      file().writeAsStringSync('{not json');
      final store = SettingsStore(file: file(), defaults: builtIn);

      final settings = await store.load();

      expect(settings.source, AccountSourceKind.appwrite);
      expect(settings.liveReady, isTrue);
    });

    test('without embedded defaults nothing is invented', () async {
      final store = SettingsStore(file: file(), defaults: noDefaults);

      final settings = await store.load();

      expect(settings.source, AccountSourceKind.tokenFile);
      expect(settings.appwrite.isConfigured, isFalse);
      expect(settings.liveReady, isFalse);
    });

    test('save round-trips the settings', () async {
      final store = SettingsStore(file: file(), defaults: builtIn);

      await store.save(builtIn.fresh().copyWith(machineName: 'PC-2'));
      final settings = await store.load();

      expect(settings.machineName, 'PC-2');
      expect(settings.source, AccountSourceKind.appwrite);
      expect(settings.appwrite.apiKey, 'embedded-key');
    });
  });
}
