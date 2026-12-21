/// Connection settings for the direct Turso/libSQL fleet table.
///
/// A [TursoConfig] is a drop-in [AppwriteConfig] marker: the fleet ledger and
/// claim objects keep their existing types, while [SwitchingFleetSource] picks
/// the Turso implementation when it sees this subtype.
library;

import 'appwrite_config.dart';

class TursoConfig extends AppwriteConfig {
  const TursoConfig({
    this.databaseUrl = '',
    this.authToken = '',
  }) : super(
          endpoint: 'libsql://km-fleet',
          projectId: 'turso',
          apiKey: authToken,
          databaseId: 'github_accounts',
          collectionId: 'github_accounts',
        );

  /// e.g. `libsql://km-fleet-org.aws-ap-southeast-1.turso.io`
  final String databaseUrl;

  /// Turso database token (read/write).
  final String authToken;

  @override
  bool get isConfigured =>
      databaseUrl.trim().isNotEmpty && authToken.trim().isNotEmpty;

  @override
  bool get isBlank => databaseUrl.trim().isEmpty && authToken.trim().isEmpty;

  @override
  String get normalizedEndpoint => databaseUrl.trim();

  @override
  List<AppwriteConfig> get usableFallbacks => const [];

  @override
  AppwriteConfig detached() => this;

  @override
  bool sameAs(AppwriteConfig other) =>
      other is TursoConfig &&
      other.databaseUrl.trim() == databaseUrl.trim() &&
      other.authToken == authToken;

  @override
  List<String> validate() {
    final errors = <String>[];
    final uri = Uri.tryParse(databaseUrl.trim());
    if (uri == null ||
        !uri.hasAuthority ||
        !(uri.scheme == 'libsql' ||
            uri.scheme == 'https' ||
            uri.scheme == 'http')) {
      errors.add('the Turso database URL must start with libsql:// or https://');
    }
    if (authToken.trim().isEmpty) {
      errors.add('the Turso auth token is missing');
    }
    return errors;
  }

  @override
  Map<String, dynamic> toJson() => {
        'databaseUrl': databaseUrl,
        'authToken': authToken,
      };

  factory TursoConfig.fromJson(Map<String, dynamic> json) => TursoConfig(
        databaseUrl: (json['databaseUrl'] ?? '').toString(),
        authToken: (json['authToken'] ?? '').toString(),
      );
}
