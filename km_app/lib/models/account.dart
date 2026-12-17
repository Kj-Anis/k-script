/// One GitHub account the pipeline can drive.
library;

import '../core/format.dart';

enum AccountSource {
  file('token file'),
  appwrite('appwrite'),
  manual('manual');

  const AccountSource(this.label);

  final String label;
}

class Account {
  const Account({
    required this.key,
    required this.token,
    this.login = '',
    this.note = '',
    this.source = AccountSource.file,
  });

  /// The token-file key (the Brave profile directory for the GUI's file).
  final String key;
  final String token;
  final String login;
  final String note;
  final AccountSource source;

  /// What the log lines of this account are prefixed with.
  String get label => login.isNotEmpty ? login : key;

  String get maskedToken => maskToken(token);

  bool get hasToken => token.isNotEmpty;

  Account copyWith({
    String? key,
    String? token,
    String? login,
    String? note,
    AccountSource? source,
  }) {
    return Account(
      key: key ?? this.key,
      token: token ?? this.token,
      login: login ?? this.login,
      note: note ?? this.note,
      source: source ?? this.source,
    );
  }

  @override
  String toString() => 'Account($key, $login, ${maskToken(token)})';
}
