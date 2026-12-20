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
    this.fallbackEndpoint = '',
    this.fallbackProjectId = '',
    this.fallbackApiKey = '',
    this.fallbackDatabaseId = '',
    this.fallbackCollectionId = '',
  });

  /// Projects that older builds embedded. Settings that still point at one of
  /// these are migrated to the embedded table connection instead of keeping the
  /// retired project.
  static const retiredProjectIds = <String>['6b2030de001765bca40e'];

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
    fallbackEndpoint: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK_ENDPOINT',
    ),
    fallbackProjectId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK_PROJECT',
    ),
    fallbackApiKey: String.fromEnvironment('KM_APPWRITE_FALLBACK_KEY'),
    fallbackDatabaseId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK_DATABASE',
    ),
    fallbackCollectionId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK_TABLE',
    ),
  );

  final String endpoint;
  final String projectId;
  final String apiKey;
  final String databaseId;
  final String collectionId;
  final String fleetEmail;
  final String fleetPassword;
  final String fallbackEndpoint;
  final String fallbackProjectId;
  final String fallbackApiKey;
  final String fallbackDatabaseId;
  final String fallbackCollectionId;

  /// True when the build carries everything needed to read and write the
  /// table (all five connection fields).
  bool get hasTable =>
      endpoint.trim().isNotEmpty &&
      projectId.trim().isNotEmpty &&
      apiKey.trim().isNotEmpty &&
      databaseId.trim().isNotEmpty &&
      collectionId.trim().isNotEmpty;

  bool get hasFallback =>
      fallbackProjectId.trim().isNotEmpty && fallbackApiKey.trim().isNotEmpty;

  /// True when the build can open the Realtime session.
  bool get hasLogin =>
      fleetEmail.trim().isNotEmpty && fleetPassword.isNotEmpty;

  /// The fallback table connection this build was compiled with, or null when
  /// no fallback project was embedded. Endpoint/database/table default to the
  /// primary connection when only the project id and key were given.
  AppwriteConfig? get fallbackAppwrite {
    if (!hasFallback) {
      return null;
    }
    return AppwriteConfig(
      endpoint: fallbackEndpoint.trim().isEmpty
          ? (endpoint.trim().isEmpty
                ? 'https://cloud.appwrite.io/v1'
                : endpoint.trim())
          : fallbackEndpoint.trim(),
      projectId: fallbackProjectId.trim(),
      apiKey: fallbackApiKey.trim(),
      databaseId: fallbackDatabaseId.trim().isEmpty
          ? databaseId.trim()
          : fallbackDatabaseId.trim(),
      collectionId: fallbackCollectionId.trim().isEmpty
          ? collectionId.trim()
          : fallbackCollectionId.trim(),
    );
  }

  /// The table connection this build was compiled with (primary + fallback).
  AppwriteConfig get appwrite => AppwriteConfig(
    endpoint: endpoint.trim().isEmpty
        ? 'https://cloud.appwrite.io/v1'
        : endpoint.trim(),
    projectId: projectId.trim(),
    apiKey: apiKey.trim(),
    databaseId: databaseId.trim(),
    collectionId: collectionId.trim(),
    fallback: fallbackAppwrite,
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
    final retired =
        hasTable &&
        retiredProjectIds.contains(settings.appwrite.projectId.trim());
    if (hasTable && (!settings.appwrite.isConfigured || retired)) {
      next = next.copyWith(appwrite: appwrite);
      if (retired && !hasLogin) {
        // The old fleet user/functions lived in the retired project; clear the
        // stale login and live-update toggle so the app does not retry it
        // against the new project.
        next = next.copyWith(
          liveUpdates: false,
          fleetEmail: '',
          fleetPassword: '',
        );
      }
    } else if (hasTable && hasFallback) {
      final current = next.appwrite;
      if (current.projectId.trim() == projectId.trim() &&
          !current.hasUsableFallback) {
        next = next.copyWith(
          appwrite: current.copyWith(fallback: fallbackAppwrite),
        );
      }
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
