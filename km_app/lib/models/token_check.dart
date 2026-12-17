/// One verified token: what the app knows after `GET /user` and
/// `GET /user/codespaces`.
library;

class TokenCheck {
  const TokenCheck({
    required this.ok,
    required this.checkedAt,
    this.login = '',
    this.scopes = '',
    this.codespaces = '',
    this.error = '',
    this.network = false,
  });

  final bool ok;
  final DateTime checkedAt;
  final String login;
  final String scopes;
  final String codespaces;
  final String error;

  /// True when GitHub was never reached (network/TLS), so the token itself was
  /// not judged.
  final bool network;

  TokenCheck copyWith({
    bool? ok,
    String? login,
    String? scopes,
    String? codespaces,
    String? error,
    bool? network,
  }) {
    return TokenCheck(
      ok: ok ?? this.ok,
      checkedAt: checkedAt,
      login: login ?? this.login,
      scopes: scopes ?? this.scopes,
      codespaces: codespaces ?? this.codespaces,
      error: error ?? this.error,
      network: network ?? this.network,
    );
  }
}
