/// Connection defaults baked into the executable at build time.
///
/// Building with
/// `flutter build windows --release --dart-define-from-file=secrets.json`
/// compiles the Turso database URL and token into the app, so a freshly
/// installed PC reaches the shared table without typing them into Settings.
/// A build made without the defines leaves the fields empty, and a value saved
/// in `settings.json` always wins over the embedded one.
library;

import '../models/app_settings.dart';
import '../models/turso_config.dart';

class FleetDefaults {
  const FleetDefaults({
    this.tursoDatabaseUrl = '',
    this.tursoAuthToken = '',
  });

  /// What this build was compiled with. `secrets.json` is git-ignored, so the
  /// values live in the release binary and nowhere in the repository.
  static const embedded = FleetDefaults(
    tursoDatabaseUrl: String.fromEnvironment('KM_TURSO_URL'),
    tursoAuthToken: String.fromEnvironment('KM_TURSO_TOKEN'),
  );

  final String tursoDatabaseUrl;
  final String tursoAuthToken;

  /// True when the build embeds the direct Turso connection.
  bool get hasTurso =>
      tursoDatabaseUrl.trim().isNotEmpty && tursoAuthToken.trim().isNotEmpty;

  TursoConfig get turso => TursoConfig(
        databaseUrl: tursoDatabaseUrl.trim(),
        authToken: tursoAuthToken.trim(),
      );

  /// What a PC with no `settings.json` starts from: the embedded Turso table
  /// with polling on when the build carries the connection.
  AppSettings fresh() => AppSettings(
        source: hasTurso ? AccountSourceKind.turso : AccountSourceKind.tokenFile,
        liveUpdates: hasTurso,
        turso: hasTurso ? turso : const TursoConfig(),
      );

  /// Fill a missing Turso connection from the embedded defaults without
  /// overwriting a connection saved in `settings.json`.
  AppSettings fill(AppSettings settings) {
    if (hasTurso && !settings.turso.isConfigured) {
      return settings.copyWith(turso: turso);
    }
    return settings;
  }
}
