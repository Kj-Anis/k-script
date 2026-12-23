/// Persisted user preferences (`%APPDATA%\km_app\settings.json`).
library;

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
    this.apiUrl = '',
    this.signalSecret = '',
    this.config = const PipelineConfig(),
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

  /// Poll the Turso table every 15 seconds so changes from other PCs show up
  /// without a manual fetch.
  final bool liveUpdates;

  /// GitToken middleman API base URL used for the codespace-started signal.
  final String apiUrl;

  /// Shared secret for `POST /v1/internal/fleet-release`.
  final String signalSecret;

  final PipelineConfig config;
  final TursoConfig turso;

  /// True for the shared Turso fleet table source.
  bool get usesFleetTable => source == AccountSourceKind.turso;

  /// The connection of the selected fleet table source.
  TursoConfig get fleetConfig => turso;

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
    String? apiUrl,
    String? signalSecret,
    PipelineConfig? config,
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
      apiUrl: apiUrl ?? this.apiUrl,
      signalSecret: signalSecret ?? this.signalSecret,
      config: config ?? this.config,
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
        'apiUrl': apiUrl,
        'signalSecret': signalSecret,
        'config': config.toJson(),
        'turso': turso.toJson(),
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final rawSource = (json['source'] ?? '').toString();
    final source = switch (rawSource) {
      'tokenFile' => AccountSourceKind.tokenFile,
      'turso' => AccountSourceKind.turso,
      // Older builds saved "appwrite"; the fleet now lives in Turso.
      'appwrite' => AccountSourceKind.turso,
      _ => AccountSourceKind.tokenFile,
    };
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
      source: source,
      machineName: (json['machineName'] ?? '').toString(),
      fleetStaleHours: json['fleetStaleHours'] is num
          ? (json['fleetStaleHours'] as num).toInt().clamp(1, 72)
          : 4,
      liveUpdates: json['liveUpdates'] == true,
      apiUrl: (json['apiUrl'] ?? '').toString(),
      signalSecret: (json['signalSecret'] ?? '').toString(),
      config: json['config'] is Map
          ? PipelineConfig.fromJson(
              Map<String, dynamic>.from(json['config'] as Map))
          : const PipelineConfig(),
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
