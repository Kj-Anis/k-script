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
import '../models/turso_config.dart';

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
    this.fallback2Endpoint = '',
    this.fallback2ProjectId = '',
    this.fallback2ApiKey = '',
    this.fallback2DatabaseId = '',
    this.fallback2CollectionId = '',
    this.fallback3Endpoint = '',
    this.fallback3ProjectId = '',
    this.fallback3ApiKey = '',
    this.fallback3DatabaseId = '',
    this.fallback3CollectionId = '',
    this.fallback4Endpoint = '',
    this.fallback4ProjectId = '',
    this.fallback4ApiKey = '',
    this.fallback4DatabaseId = '',
    this.fallback4CollectionId = '',
    this.fallback5Endpoint = '',
    this.fallback5ProjectId = '',
    this.fallback5ApiKey = '',
    this.fallback5DatabaseId = '',
    this.fallback5CollectionId = '',
    this.tursoDatabaseUrl = '',
    this.tursoAuthToken = '',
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
    fallback2Endpoint: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK2_ENDPOINT',
    ),
    fallback2ProjectId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK2_PROJECT',
    ),
    fallback2ApiKey: String.fromEnvironment('KM_APPWRITE_FALLBACK2_KEY'),
    fallback2DatabaseId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK2_DATABASE',
    ),
    fallback2CollectionId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK2_TABLE',
    ),
    fallback3Endpoint: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK3_ENDPOINT',
    ),
    fallback3ProjectId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK3_PROJECT',
    ),
    fallback3ApiKey: String.fromEnvironment('KM_APPWRITE_FALLBACK3_KEY'),
    fallback3DatabaseId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK3_DATABASE',
    ),
    fallback3CollectionId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK3_TABLE',
    ),
    fallback4Endpoint: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK4_ENDPOINT',
    ),
    fallback4ProjectId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK4_PROJECT',
    ),
    fallback4ApiKey: String.fromEnvironment('KM_APPWRITE_FALLBACK4_KEY'),
    fallback4DatabaseId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK4_DATABASE',
    ),
    fallback4CollectionId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK4_TABLE',
    ),
    fallback5Endpoint: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK5_ENDPOINT',
    ),
    fallback5ProjectId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK5_PROJECT',
    ),
    fallback5ApiKey: String.fromEnvironment('KM_APPWRITE_FALLBACK5_KEY'),
    fallback5DatabaseId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK5_DATABASE',
    ),
    fallback5CollectionId: String.fromEnvironment(
      'KM_APPWRITE_FALLBACK5_TABLE',
    ),
    tursoDatabaseUrl: String.fromEnvironment('KM_TURSO_URL'),
    tursoAuthToken: String.fromEnvironment('KM_TURSO_TOKEN'),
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
  final String fallback2Endpoint;
  final String fallback2ProjectId;
  final String fallback2ApiKey;
  final String fallback2DatabaseId;
  final String fallback2CollectionId;
  final String fallback3Endpoint;
  final String fallback3ProjectId;
  final String fallback3ApiKey;
  final String fallback3DatabaseId;
  final String fallback3CollectionId;
  final String fallback4Endpoint;
  final String fallback4ProjectId;
  final String fallback4ApiKey;
  final String fallback4DatabaseId;
  final String fallback4CollectionId;
  final String fallback5Endpoint;
  final String fallback5ProjectId;
  final String fallback5ApiKey;
  final String fallback5DatabaseId;
  final String fallback5CollectionId;
  final String tursoDatabaseUrl;
  final String tursoAuthToken;

  /// True when the build carries everything needed to read and write the
  /// table (all five connection fields).
  bool get hasTable =>
      endpoint.trim().isNotEmpty &&
      projectId.trim().isNotEmpty &&
      apiKey.trim().isNotEmpty &&
      databaseId.trim().isNotEmpty &&
      collectionId.trim().isNotEmpty;

  bool _hasProject(String id, String key) =>
      id.trim().isNotEmpty && key.trim().isNotEmpty;

  bool get hasFallback =>
      _hasProject(fallbackProjectId, fallbackApiKey) ||
      _hasProject(fallback2ProjectId, fallback2ApiKey) ||
      _hasProject(fallback3ProjectId, fallback3ApiKey) ||
      _hasProject(fallback4ProjectId, fallback4ApiKey) ||
      _hasProject(fallback5ProjectId, fallback5ApiKey);

  /// True when the build can open the Realtime session.
  bool get hasLogin =>
      fleetEmail.trim().isNotEmpty && fleetPassword.isNotEmpty;

  /// True when the build embeds the direct Turso connection.
  bool get hasTurso =>
      tursoDatabaseUrl.trim().isNotEmpty && tursoAuthToken.trim().isNotEmpty;

  TursoConfig get turso => TursoConfig(
        databaseUrl: tursoDatabaseUrl.trim(),
        authToken: tursoAuthToken.trim(),
      );

  String get _primaryEndpoint => endpoint.trim().isEmpty
      ? 'https://cloud.appwrite.io/v1'
      : endpoint.trim();

  AppwriteConfig? _fallbackConfig({
    required String endpointValue,
    required String projectIdValue,
    required String apiKeyValue,
    required String databaseIdValue,
    required String collectionIdValue,
    required AppwriteConfig? next,
  }) {
    if (!_hasProject(projectIdValue, apiKeyValue)) {
      return null;
    }
    return AppwriteConfig(
      endpoint: endpointValue.trim().isEmpty
          ? _primaryEndpoint
          : endpointValue.trim(),
      projectId: projectIdValue.trim(),
      apiKey: apiKeyValue.trim(),
      databaseId: databaseIdValue.trim().isEmpty
          ? databaseId.trim()
          : databaseIdValue.trim(),
      collectionId: collectionIdValue.trim().isEmpty
          ? collectionId.trim()
          : collectionIdValue.trim(),
      fallback: next,
    );
  }

  /// The fallback chain this build was compiled with, or null when no fallback
  /// project was embedded. Endpoint/database/table default to the primary
  /// connection when only the project id and key were given.
  AppwriteConfig? get fallbackAppwrite {
    if (!hasFallback) {
      return null;
    }
    var next = _fallbackConfig(
      endpointValue: fallback5Endpoint,
      projectIdValue: fallback5ProjectId,
      apiKeyValue: fallback5ApiKey,
      databaseIdValue: fallback5DatabaseId,
      collectionIdValue: fallback5CollectionId,
      next: null,
    );
    next = _fallbackConfig(
      endpointValue: fallback4Endpoint,
      projectIdValue: fallback4ProjectId,
      apiKeyValue: fallback4ApiKey,
      databaseIdValue: fallback4DatabaseId,
      collectionIdValue: fallback4CollectionId,
      next: next,
    );
    next = _fallbackConfig(
      endpointValue: fallback3Endpoint,
      projectIdValue: fallback3ProjectId,
      apiKeyValue: fallback3ApiKey,
      databaseIdValue: fallback3DatabaseId,
      collectionIdValue: fallback3CollectionId,
      next: next,
    );
    next = _fallbackConfig(
      endpointValue: fallback2Endpoint,
      projectIdValue: fallback2ProjectId,
      apiKeyValue: fallback2ApiKey,
      databaseIdValue: fallback2DatabaseId,
      collectionIdValue: fallback2CollectionId,
      next: next,
    );
    return _fallbackConfig(
      endpointValue: fallbackEndpoint,
      projectIdValue: fallbackProjectId,
      apiKeyValue: fallbackApiKey,
      databaseIdValue: fallbackDatabaseId,
      collectionIdValue: fallbackCollectionId,
      next: next,
    );
  }

  /// The table connection this build was compiled with (primary + fallbacks).
  AppwriteConfig get appwrite => AppwriteConfig(
    endpoint: _primaryEndpoint,
    projectId: projectId.trim(),
    apiKey: apiKey.trim(),
    databaseId: databaseId.trim(),
    collectionId: collectionId.trim(),
    fallback: fallbackAppwrite,
  );

  AppwriteConfig? _mergeFallback(
    AppwriteConfig? current,
    AppwriteConfig? embedded,
  ) {
    if (embedded == null) {
      return current;
    }
    if (current == null || current.isBlank) {
      return embedded;
    }
    if (current.projectId.trim() == embedded.projectId.trim()) {
      return current.copyWith(
        fallback: _mergeFallback(current.fallback, embedded.fallback),
      );
    }
    return current;
  }

  /// What a PC with no `settings.json` starts from: the embedded table, and
  /// Realtime on when the build also carries the fleet login.
  AppSettings fresh() => AppSettings(
    source: hasTurso
        ? AccountSourceKind.turso
        : hasTable
            ? AccountSourceKind.appwrite
            : AccountSourceKind.tokenFile,
    liveUpdates: hasTurso || (hasTable && hasLogin),
    appwrite: hasTable ? appwrite : const AppwriteConfig(),
    turso: hasTurso ? turso : const TursoConfig(),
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
    if (hasTurso && !settings.turso.isConfigured) {
      next = next.copyWith(turso: turso);
    }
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
      if (current.projectId.trim() == projectId.trim()) {
        final merged = current.copyWith(
          fallback: _mergeFallback(current.fallback, appwrite.fallback),
        );
        if (!merged.sameAs(current)) {
          next = next.copyWith(appwrite: merged);
        }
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
