/// One record of `codespaces-tokens.json`.
library;

class TokenRecord {
  const TokenRecord({
    required this.key,
    required this.token,
    this.login = '',
    this.note = '',
    this.profile = '',
    this.scopes = '',
    this.codespaces = '',
    this.checkedAt = '',
  });

  final String key;
  final String token;
  final String login;
  final String note;

  /// The Brave profile directory (`profile` in the file), when present.
  final String profile;
  final String scopes;
  final String codespaces;
  final String checkedAt;

  static TokenRecord? fromJson(String key, Map<String, dynamic> json) {
    final token = (json['token'] ?? '').toString();
    if (token.isEmpty) {
      return null;
    }
    return TokenRecord(
      key: key,
      token: token,
      login: (json['login'] ?? '').toString(),
      note: (json['note'] ?? '').toString(),
      profile: (json['profile'] ?? '').toString(),
      scopes: (json['scopes'] ?? '').toString(),
      codespaces: (json['codespaces'] ?? '').toString(),
      checkedAt: (json['checked_at'] ?? '').toString(),
    );
  }
}
