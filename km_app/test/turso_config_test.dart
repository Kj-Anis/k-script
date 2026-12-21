/// Turso connection config, settings persistence and build defaults.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/fleet_defaults.dart';
import 'package:km_app/models/app_settings.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/turso_config.dart';

const url = 'libsql://km-fleet-thegame.aws-ap-southeast-1.turso.io';

void main() {
  test('TursoConfig validates, detaches and compares by its own fields', () {
    const empty = TursoConfig();
    expect(empty.isConfigured, isFalse);
    expect(empty.isBlank, isTrue);
    expect(empty.validate(), hasLength(2));

    const config = TursoConfig(databaseUrl: url, authToken: 'tok');
    expect(config.isConfigured, isTrue);
    expect(config.validate(), isEmpty);
    expect(config.usableFallbacks, isEmpty);
    expect(config.detached().sameAs(config), isTrue);
    expect(
      const TursoConfig(databaseUrl: url, authToken: 'other').sameAs(config),
      isFalse,
    );
    expect(
      const AppwriteConfig().sameAs(config),
      isFalse,
      reason: 'Turso and Appwrite connections are distinct',
    );
    expect(
      const TursoConfig(databaseUrl: 'ftp://x', authToken: 't').validate(),
      isNotEmpty,
    );
  });

  test('AppSettings persists the Turso source and picks its connection', () {
    const settings = AppSettings(
      source: AccountSourceKind.turso,
      turso: TursoConfig(databaseUrl: url, authToken: 'tok'),
      liveUpdates: true,
    );
    expect(settings.usesFleetTable, isTrue);
    expect(settings.fleetConfig, isA<TursoConfig>());

    final restored = AppSettings.fromJson(settings.toJson());
    expect(restored.source, AccountSourceKind.turso);
    expect(restored.liveUpdates, isTrue);
    expect(restored.turso.databaseUrl, url);
    expect(restored.turso.authToken, 'tok');
    expect(restored.fleetConfig, isA<TursoConfig>());
  });

  test('FleetDefaults embeds and fills Turso, keeping saved values', () {
    const defaults = FleetDefaults(
      tursoDatabaseUrl: url,
      tursoAuthToken: 'embedded-token',
    );
    expect(defaults.hasTurso, isTrue);
    final fresh = defaults.fresh();
    expect(fresh.source, AccountSourceKind.turso);
    expect(fresh.turso.databaseUrl, url);
    expect(fresh.turso.authToken, 'embedded-token');

    final filled = defaults.fill(
      const AppSettings(
        turso: TursoConfig(databaseUrl: url, authToken: 'saved-token'),
      ),
    );
    expect(
      filled.turso.authToken,
      'saved-token',
      reason: 'a value in settings.json wins over the embedded default',
    );
  });
}
