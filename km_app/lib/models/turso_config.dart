/// Connection settings for the direct Turso/libSQL fleet table.
library;

class TursoConfig {
  const TursoConfig({
    this.databaseUrl = '',
    this.authToken = '',
  });

  /// e.g. `libsql://km-fleet-org.aws-ap-southeast-1.turso.io`
  final String databaseUrl;

  /// Turso database token (read/write).
  final String authToken;

  bool get isConfigured =>
      databaseUrl.trim().isNotEmpty && authToken.trim().isNotEmpty;

  bool get isBlank => databaseUrl.trim().isEmpty && authToken.trim().isEmpty;

  /// Kept for call sites that ask for a connection without a fallback chain.
  TursoConfig detached() => this;

  bool sameAs(TursoConfig other) =>
      other.databaseUrl.trim() == databaseUrl.trim() &&
      other.authToken == authToken;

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

  TursoConfig copyWith({
    String? databaseUrl,
    String? authToken,
  }) =>
      TursoConfig(
        databaseUrl: databaseUrl ?? this.databaseUrl,
        authToken: authToken ?? this.authToken,
      );

  Map<String, dynamic> toJson() => {
        'databaseUrl': databaseUrl,
        'authToken': authToken,
      };

  factory TursoConfig.fromJson(Map<String, dynamic> json) => TursoConfig(
        databaseUrl: (json['databaseUrl'] ?? '').toString(),
        authToken: (json['authToken'] ?? '').toString(),
      );
}
