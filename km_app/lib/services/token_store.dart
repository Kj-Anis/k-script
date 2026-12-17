/// Read and write `codespaces-tokens.json`, the token file both the CLI and the
/// browser GUI share.
library;

import 'dart:convert';
import 'dart:io';

import '../core/clock.dart';
import '../models/account.dart';
import '../models/token_check.dart';
import '../models/token_record.dart';

enum StoreAction {
  added('added'),
  updated('updated'),
  duplicate('duplicate');

  const StoreAction(this.label);

  final String label;
}

class StoreTokenResult {
  const StoreTokenResult(this.action, this.key);

  final StoreAction action;
  final String key;

  String get message => switch (action) {
        StoreAction.added => 'added as $key',
        StoreAction.updated => 'updated $key',
        StoreAction.duplicate => 'already stored as $key',
      };
}

class TokenStore {
  TokenStore({required this.file, Clock? clock})
      : _clock = clock ?? const SystemClock();

  final File file;
  final Clock _clock;

  String? lastError;

  Future<bool> get exists => file.exists();

  Future<Map<String, dynamic>> readRaw() async {
    lastError = null;
    if (!await file.exists()) {
      return {};
    }
    try {
      final text = await file.readAsString();
      final data = jsonDecode(text);
      if (data is Map<String, dynamic>) {
        return data;
      }
      if (data is Map) {
        return Map<String, dynamic>.from(data);
      }
      lastError = '${file.path} does not contain a JSON object';
      return {};
    } on Object catch (error) {
      lastError = 'could not read ${file.path}: $error';
      return {};
    }
  }

  /// Every entry with a token, sorted by key, like `select_accounts()`.
  Future<List<Account>> loadAccounts({String? profile}) async {
    final data = await readRaw();
    final accounts = <Account>[];
    final keys = data.keys.toList()..sort();
    for (final key in keys) {
      final value = data[key];
      if (value is! Map) {
        continue;
      }
      final record = TokenRecord.fromJson(
        key,
        Map<String, dynamic>.from(value),
      );
      if (record == null) {
        continue;
      }
      if (profile != null &&
          profile.isNotEmpty &&
          profile != key &&
          profile != record.profile) {
        continue;
      }
      accounts.add(Account(
        key: key,
        token: record.token,
        login: record.login,
        note: record.note,
      ));
    }
    return accounts;
  }

  /// Insert or update one verified token; returns the action and the key used.
  Future<StoreTokenResult> store(
    String token,
    TokenCheck check, {
    String note = 'manual',
  }) async {
    final data = await readRaw();
    final login = check.login;
    final key = _findLogin(data, login) ?? _uniqueKey(data, login);

    final record = data[key] is Map
        ? Map<String, dynamic>.from(data[key] as Map)
        : <String, dynamic>{};
    final previous = (record['token'] ?? '').toString();
    final action = previous == token
        ? StoreAction.duplicate
        : (previous.isNotEmpty ? StoreAction.updated : StoreAction.added);

    record.putIfAbsent('profile', () => '');
    record.putIfAbsent('note', () => note);
    record.putIfAbsent('created_at', () => formatStamp(_clock.nowUtc()));
    record['token'] = token;
    record['login'] = login;
    if (check.scopes.isNotEmpty) {
      record['scopes'] = check.scopes;
    }
    record.putIfAbsent('scopes', () => '');
    record['codespaces'] = check.codespaces;
    record['checked_at'] = formatStamp(check.checkedAt);
    record['state'] = 'ok';
    record.remove('error');
    if (action != StoreAction.added) {
      record['updated_at'] = formatStamp(_clock.nowUtc());
    }
    data[key] = record;
    await saveRaw(data);
    return StoreTokenResult(action, key);
  }

  Future<bool> remove(String key) async {
    final data = await readRaw();
    if (!data.containsKey(key)) {
      return false;
    }
    data.remove(key);
    await saveRaw(data);
    return true;
  }

  Future<void> saveRaw(Map<String, dynamic> data) async {
    await file.parent.create(recursive: true);
    final text = '${const JsonEncoder.withIndent('  ').convert(data)}\n';
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }

  static String? _findLogin(Map<String, dynamic> data, String login) {
    if (login.isEmpty) {
      return null;
    }
    for (final entry in data.entries) {
      final value = entry.value;
      if (value is Map &&
          (value['login'] ?? '').toString().toLowerCase() == login.toLowerCase()) {
        return entry.key;
      }
    }
    return null;
  }

  static String _uniqueKey(Map<String, dynamic> data, String base) {
    final name = base.isEmpty ? 'default' : base;
    if (!data.containsKey(name)) {
      return name;
    }
    var suffix = 2;
    while (data.containsKey('$name-$suffix')) {
      suffix += 1;
    }
    return '$name-$suffix';
  }
}
