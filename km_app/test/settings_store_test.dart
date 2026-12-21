/// Build-time Turso defaults and settings persistence.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/fleet_defaults.dart';
import 'package:km_app/models/app_settings.dart';
import 'package:km_app/models/turso_config.dart';
import 'package:km_app/services/settings_store.dart';

const url = 'libsql://km-fleet-thegame.aws-ap-southeast-1.turso.io';

const builtIn = FleetDefaults(
  tursoDatabaseUrl: url,
  tursoAuthToken: 'embedded-token',
);

const noDefaults = FleetDefaults();

void main() {
  group('FleetDefaults', () {
    test('a build with Turso is live out of the box', () {
      final settings = builtIn.fresh();

      expect(settings.source, AccountSourceKind.turso);
      expect(settings.liveUpdates, isTrue);
      expect(settings.usesFleetTable, isTrue);
      expect(settings.turso.databaseUrl, url);
      expect(settings.turso.authToken, 'embedded-token');
    });

    test('an empty build stays on the token file and offline', () {
      final settings = noDefaults.fresh();

      expect(settings.source, AccountSourceKind.tokenFile);
      expect(settings.liveUpdates, isFalse);
      expect(settings.turso.isConfigured, isFalse);
    });

    test('fill adds missing Turso but never overwrites saved values', () {
      const saved = AppSettings(
        turso: TursoConfig(databaseUrl: url, authToken: 'mine'),
      );
      final filled = builtIn.fill(saved);
      expect(filled.turso.authToken, 'mine');

      const missing = AppSettings();
      final fromDefaults = builtIn.fill(missing);
      expect(fromDefaults.turso.authToken, 'embedded-token');
      expect(fromDefaults.turso.databaseUrl, url);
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

    test('no file: starts from the embedded Turso defaults', () async {
      final store = SettingsStore(file: file(), defaults: builtIn);
      final settings = await store.load();

      expect(settings.source, AccountSourceKind.turso);
      expect(settings.liveUpdates, isTrue);
      expect(settings.turso.authToken, 'embedded-token');
    });

    test('an old Appwrite settings file migrates to Turso', () async {
      file().writeAsStringSync(jsonEncode({
        'theme': 'light',
        'source': 'appwrite',
        'machineName': 'OFFICE-PC',
        'fleetStaleHours': 6,
        'appwrite': {
          'endpoint': 'https://cloud.appwrite.io/v1',
          'projectId': 'old-project',
          'apiKey': 'old-key',
          'databaseId': 'git_token',
          'collectionId': 'github_accounts',
        },
        'fleetEmail': 'old@example.com',
        'fleetPassword': 'old-password',
      }));

      final store = SettingsStore(file: file(), defaults: builtIn);
      final settings = await store.load();

      expect(settings.source, AccountSourceKind.turso);
      expect(settings.theme, AppThemeMode.light);
      expect(settings.machineName, 'OFFICE-PC');
      expect(settings.fleetStaleHours, 6);
      expect(settings.turso.databaseUrl, url);
      expect(settings.turso.authToken, 'embedded-token');
      expect(settings.toJson().containsKey('appwrite'), isFalse);
    });

    test('a saved Turso connection wins over the embedded one', () async {
      file().writeAsStringSync(jsonEncode({
        'source': 'turso',
        'turso': {
          'databaseUrl': url,
          'authToken': 'saved-token',
        },
        'liveUpdates': false,
      }));

      final store = SettingsStore(file: file(), defaults: builtIn);
      final settings = await store.load();

      expect(settings.source, AccountSourceKind.turso);
      expect(settings.turso.authToken, 'saved-token');
      expect(settings.liveUpdates, isFalse);
    });

    test('save round-trips the Turso connection without an Appwrite block',
        () async {
      final store = SettingsStore(file: file(), defaults: builtIn);
      final settings = AppSettings(
        source: AccountSourceKind.turso,
        turso: const TursoConfig(databaseUrl: url, authToken: 'tok'),
        liveUpdates: true,
      );
      await store.save(settings);

      final raw = jsonDecode(file().readAsStringSync()) as Map;
      expect(raw.containsKey('appwrite'), isFalse);
      expect(raw['turso'], {'databaseUrl': url, 'authToken': 'tok'});

      final loaded = await store.load();
      expect(loaded.source, AccountSourceKind.turso);
      expect(loaded.turso.authToken, 'tok');
      expect(loaded.liveUpdates, isTrue);
    });

    test('a corrupt file falls back to the embedded defaults', () async {
      file().writeAsStringSync('{not json');
      final store = SettingsStore(file: file(), defaults: builtIn);
      final settings = await store.load();

      expect(settings.source, AccountSourceKind.turso);
      expect(settings.turso.authToken, 'embedded-token');
    });
  });
}
