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
    this.apiUrl = 'https://gittoken-api.wispbyte.app',
    this.signalSecret = '',
  });

  /// What this build was compiled with. `secrets.json` is git-ignored, so the
  /// values live in the release binary and nowhere in the repository.
  static const embedded = FleetDefaults(
    tursoDatabaseUrl: String.fromEnvironment('KM_TURSO_URL'),
    tursoAuthToken: String.fromEnvironment('KM_TURSO_TOKEN'),
    apiUrl: String.fromEnvironment(
      'KM_API_URL',
      defaultValue: 'https://gittoken-api.wispbyte.app',
    ),
    signalSecret: String.fromEnvironment('KM_SIGNAL_SECRET'),
  );

  final String tursoDatabaseUrl;
  final String tursoAuthToken;
  final String apiUrl;
  final String signalSecret;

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
        apiUrl: apiUrl,
        signalSecret: signalSecret,
        turso: hasTurso ? turso : const TursoConfig(),
      );

  /// Fill a missing Turso connection or signal endpoint from the embedded
  /// defaults without overwriting values saved in `settings.json`.
  AppSettings fill(AppSettings settings) {
    var next = settings;
    if (hasTurso && !settings.turso.isConfigured) {
      next = next.copyWith(turso: turso);
    }
    if (next.apiUrl.trim().isEmpty && apiUrl.trim().isNotEmpty) {
      next = next.copyWith(apiUrl: apiUrl);
    }
    if (next.signalSecret.trim().isEmpty && signalSecret.trim().isNotEmpty) {
      next = next.copyWith(signalSecret: signalSecret);
    }
    return next;
  }
}
