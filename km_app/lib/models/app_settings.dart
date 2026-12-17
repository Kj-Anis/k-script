/// Persisted user preferences (`%APPDATA%\km_app\settings.json`).
library;

import 'appwrite_config.dart';
import 'pipeline_config.dart';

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
  appwrite('Appwrite');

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
    this.config = const PipelineConfig(),
    this.appwrite = const AppwriteConfig(),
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

  final PipelineConfig config;
  final AppwriteConfig appwrite;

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
    PipelineConfig? config,
    AppwriteConfig? appwrite,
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
      config: config ?? this.config,
      appwrite: appwrite ?? this.appwrite,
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
        'config': config.toJson(),
        'appwrite': appwrite.toJson(),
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
      config: json['config'] is Map
          ? PipelineConfig.fromJson(Map<String, dynamic>.from(json['config'] as Map))
          : const PipelineConfig(),
      appwrite: json['appwrite'] is Map
          ? AppwriteConfig.fromJson(
              Map<String, dynamic>.from(json['appwrite'] as Map))
          : const AppwriteConfig(),
    );
  }
}

const Object _unset = Object();

String? _nonEmpty(Object? value) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}
