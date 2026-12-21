/// Persisted user preferences (`%APPDATA%\km_app\settings.json`).
library;

import 'appwrite_config.dart';
import 'pipeline_config.dart';
import 'turso_config.dart';

enum AppThemeMode {
  system('System'),
  light('Light'),
  dark('Dark');

  const AppThemeMode(this.label);

  final String label;
}

/// Where the account list comes from.
enum AccountSourceKind {
  tokenFile('Token file'),
  appwrite('Appwrite'),
  turso('Turso');

  const AccountSourceKind(this.label);

  final String label;
}

class AppSettings {
  const AppSettings({
    this.tokenFile,
    this.stateDir,
    this.ghPath,
    this.caBundle,
    this.insecure = false,
    this.theme = AppThemeMode.dark,
    this.source = AccountSourceKind.tokenFile,
    this.machineName = '',
    this.fleetStaleHours = 4,
    this.liveUpdates = false,
    this.fleetEmail = '',
    this.fleetPassword = '',
    this.config = const PipelineConfig(),
    this.appwrite = const AppwriteConfig(),
    this.turso = const TursoConfig(),
  });

  /// Null means "discover it next to the repository".
  final String? tokenFile;
  final String? stateDir;
  final String? ghPath;
  final String? caBundle;

  /// Disables TLS verification. Last resort only.
  final bool insecure;
  final AppThemeMode theme;
  final AccountSourceKind source;

  /// What this PC calls itself in the fleet table's `claimedBy` column. Empty
  /// means "use the host name".
  final String machineName;

  /// A claim older than this many hours is treated as abandoned.
  final int fleetStaleHours;

  /// Subscribe to Appwrite Realtime, so a claim or a release made on another PC
  /// shows up here without pressing Fetch.
  final bool liveUpdates;

  /// The Appwrite user that may read the fleet table. Realtime needs a user
  /// session — the API key cannot subscribe — so KM logs in as this read-only
  /// user and listens with its cookie.
  final String fleetEmail;
  final String fleetPassword;

  /// True when the realtime connection has everything it needs.
  bool get liveReady =>
      liveUpdates &&
      appwrite.isConfigured &&
      fleetEmail.trim().isNotEmpty &&
      fleetPassword.isNotEmpty;

  final PipelineConfig config;
  final AppwriteConfig appwrite;
  final TursoConfig turso;

  /// True for sources backed by a shared fleet table (Appwrite or Turso).
  bool get usesFleetTable =>
      source == AccountSourceKind.appwrite || source == AccountSourceKind.turso;

  /// The connection of the selected fleet table source.
  AppwriteConfig get fleetConfig =>
      source == AccountSourceKind.turso ? turso : appwrite;

  AppSettings copyWith({
    Object? tokenFile = _unset,
    Object? stateDir = _unset,
    Object? ghPath = _unset,
    Object? caBundle = _unset,
    bool? insecure,
    AppThemeMode? theme,
    AccountSourceKind? source,
    String? machineName,
    int? fleetStaleHours,
    bool? liveUpdates,
    String? fleetEmail,
    String? fleetPassword,
    PipelineConfig? config,
    AppwriteConfig? appwrite,
    TursoConfig? turso,
  }) {
    return AppSettings(
      tokenFile: tokenFile == _unset ? this.tokenFile : tokenFile as String?,
      stateDir: stateDir == _unset ? this.stateDir : stateDir as String?,
      ghPath: ghPath == _unset ? this.ghPath : ghPath as String?,
      caBundle: caBundle == _unset ? this.caBundle : caBundle as String?,
      insecure: insecure ?? this.insecure,
      theme: theme ?? this.theme,
      source: source ?? this.source,
      machineName: machineName ?? this.machineName,
      fleetStaleHours: fleetStaleHours ?? this.fleetStaleHours,
      liveUpdates: liveUpdates ?? this.liveUpdates,
      fleetEmail: fleetEmail ?? this.fleetEmail,
      fleetPassword: fleetPassword ?? this.fleetPassword,
      config: config ?? this.config,
      appwrite: appwrite ?? this.appwrite,
      turso: turso ?? this.turso,
    );
  }

  Map<String, dynamic> toJson() => {
        'tokenFile': tokenFile,
        'stateDir': stateDir,
        'ghPath': ghPath,
        'caBundle': caBundle,
        'insecure': insecure,
        'theme': theme.name,
        'source': source.name,
        'machineName': machineName,
        'fleetStaleHours': fleetStaleHours,
        'liveUpdates': liveUpdates,
        'fleetEmail': fleetEmail,
        'fleetPassword': fleetPassword,
        'config': config.toJson(),
        'appwrite': appwrite.toJson(),
        'turso': turso.toJson(),
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    return AppSettings(
      tokenFile: _nonEmpty(json['tokenFile']),
      stateDir: _nonEmpty(json['stateDir']),
      ghPath: _nonEmpty(json['ghPath']),
      caBundle: _nonEmpty(json['caBundle']),
      insecure: json['insecure'] == true,
      theme: AppThemeMode.values.firstWhere(
        (mode) => mode.name == json['theme'],
        orElse: () => AppThemeMode.dark,
      ),
      source: AccountSourceKind.values.firstWhere(
        (kind) => kind.name == json['source'],
        orElse: () => AccountSourceKind.tokenFile,
      ),
      machineName: (json['machineName'] ?? '').toString(),
      fleetStaleHours: json['fleetStaleHours'] is num
          ? (json['fleetStaleHours'] as num).toInt().clamp(1, 72)
          : 4,
      liveUpdates: json['liveUpdates'] == true,
      fleetEmail: (json['fleetEmail'] ?? '').toString(),
      fleetPassword: (json['fleetPassword'] ?? '').toString(),
      config: json['config'] is Map
          ? PipelineConfig.fromJson(Map<String, dynamic>.from(json['config'] as Map))
          : const PipelineConfig(),
      appwrite: json['appwrite'] is Map
          ? AppwriteConfig.fromJson(
              Map<String, dynamic>.from(json['appwrite'] as Map))
          : const AppwriteConfig(),
      turso: json['turso'] is Map
          ? TursoConfig.fromJson(
              Map<String, dynamic>.from(json['turso'] as Map))
          : const TursoConfig(),
    );
  }
}

const Object _unset = Object();

String? _nonEmpty(Object? value) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}
