/// Connection defaults baked into the executable at build time.
///
/// Building with
/// `flutter build windows --release --dart-define-from-file=secrets.json`
/// compiles the fleet project id, API key and Realtime login into the app, so
/// a freshly installed PC reaches the shared table without anyone typing the
/// key into Settings. A build made without the defines leaves every field
/// empty, and the app behaves exactly as a settings-only build always did.
///
/// A value saved in `settings.json` always wins over the embedded one, so a PC
/// can still be pointed at a different project or key from the Settings page.
library;

import '../models/app_settings.dart';
import '../models/appwrite_config.dart';

class FleetDefaults {
  const FleetDefaults({
    this.endpoint = '',
    this.projectId = '',
    this.apiKey = '',
    this.databaseId = '',
    this.collectionId = '',
    this.fleetEmail = '',
    this.fleetPassword = '',
  });

  /// What this build was compiled with. `secrets.json` is git-ignored, so the
  /// values live in the release binary and nowhere in the repository.
  static const embedded = FleetDefaults(
    endpoint: String.fromEnvironment('KM_APPWRITE_ENDPOINT'),
    projectId: String.fromEnvironment('KM_APPWRITE_PROJECT'),
    apiKey: String.fromEnvironment('KM_APPWRITE_KEY'),
    databaseId: String.fromEnvironment('KM_APPWRITE_DATABASE'),
    collectionId: String.fromEnvironment('KM_APPWRITE_TABLE'),
    fleetEmail: String.fromEnvironment('KM_FLEET_EMAIL'),
    fleetPassword: String.fromEnvironment('KM_FLEET_PASSWORD'),
  );

  final String endpoint;
  final String projectId;
  final String apiKey;
  final String databaseId;
  final String collectionId;
  final String fleetEmail;
  final String fleetPassword;

  /// True when the build carries everything needed to read and write the
  /// table (all five connection fields).
  bool get hasTable =>
      endpoint.trim().isNotEmpty &&
      projectId.trim().isNotEmpty &&
      apiKey.trim().isNotEmpty &&
      databaseId.trim().isNotEmpty &&
      collectionId.trim().isNotEmpty;

  /// True when the build can open the Realtime session.
  bool get hasLogin =>
      fleetEmail.trim().isNotEmpty && fleetPassword.isNotEmpty;

  /// The table connection this build was compiled with.
  AppwriteConfig get appwrite => AppwriteConfig(
    endpoint: endpoint.trim().isEmpty
        ? 'https://cloud.appwrite.io/v1'
        : endpoint.trim(),
    projectId: projectId.trim(),
    apiKey: apiKey.trim(),
    databaseId: databaseId.trim(),
    collectionId: collectionId.trim(),
  );

  /// What a PC with no `settings.json` starts from: the embedded table, and
  /// Realtime on when the build also carries the fleet login.
  AppSettings fresh() => AppSettings(
    source: hasTable ? AccountSourceKind.appwrite : AccountSourceKind.tokenFile,
    liveUpdates: hasTable && hasLogin,
    appwrite: hasTable ? appwrite : const AppwriteConfig(),
    fleetEmail: hasLogin ? fleetEmail.trim() : '',
    fleetPassword: hasLogin ? fleetPassword : '',
  );

  /// Fill the gaps in a loaded [settings] from the embedded defaults.
  ///
  /// Only missing pieces are filled: an explicit key, e-mail, project or
  /// toggle in `settings.json` is never overwritten. When the file has no
  /// working connection ([AppwriteConfig.isConfigured] is false), the whole
  /// embedded connection replaces the placeholder default.
  AppSettings fill(AppSettings settings) {
    var next = settings;
    if (hasTable && !settings.appwrite.isConfigured) {
      next = next.copyWith(appwrite: appwrite);
    }
    if (hasLogin) {
      if (next.fleetEmail.trim().isEmpty) {
        next = next.copyWith(fleetEmail: fleetEmail.trim());
      }
      if (next.fleetPassword.isEmpty) {
        next = next.copyWith(fleetPassword: fleetPassword);
      }
    }
    return next;
  }
}
