/// Account list state: the token file, the Appwrite collection and the manual
/// paste flow.
library;

import 'package:flutter/foundation.dart';

import '../core/clock.dart';
import '../core/errors.dart';
import '../core/format.dart';
import '../models/account.dart';
import '../models/app_settings.dart';
import '../models/appwrite_config.dart';
import '../models/token_check.dart';
import '../services/appwrite_source.dart';
import '../services/codespace_api.dart';
import '../services/quota_store.dart';
import '../services/token_store.dart';
import 'logs_controller.dart';

class AccountsController extends ChangeNotifier {
  AccountsController({
    required this.api,
    required this.tokenStore,
    required this.appwrite,
    required this.quota,
    required this.logs,
  });

  final CodespaceApi api;
  final TokenStore tokenStore;
  final AppwriteSource appwrite;
  final QuotaStore quota;
  final LogsController logs;

  List<Account> _fileAccounts = const [];
  List<Account> _appwriteAccounts = const [];
  AccountSourceKind _source = AccountSourceKind.tokenFile;
  bool _loading = false;
  bool _fetching = false;
  String? _error;
  String _search = '';

  List<Account> get fileAccounts => List.unmodifiable(_fileAccounts);

  List<Account> get appwriteAccounts => List.unmodifiable(_appwriteAccounts);

  AccountSourceKind get source => _source;

  bool get loading => _loading;

  bool get fetching => _fetching;

  String? get error => _error;

  String get search => _search;

  String get tokenFileLabel => tokenStore.file.path;

  /// The list the run uses.
  List<Account> get active => switch (_source) {
        AccountSourceKind.tokenFile => _fileAccounts,
        AccountSourceKind.appwrite => _appwriteAccounts,
      };

  /// What the accounts table shows (filtered by the search box).
  List<Account> get filtered {
    final needle = _search.trim().toLowerCase();
    if (needle.isEmpty) {
      return active;
    }
    return [
      for (final account in active)
        if (account.key.toLowerCase().contains(needle) ||
            account.login.toLowerCase().contains(needle) ||
            account.note.toLowerCase().contains(needle))
          account,
    ];
  }

  /// Accounts that may run now (not blocked by the monthly quota).
  List<Account> get eligible => [
        for (final account in active)
          if (quota.accountBlocked(account).isEmpty) account,
      ];

  int get blockedCount => active.length - eligible.length;

  List<Account> get blockedAccounts => [
        for (final account in active)
          if (quota.accountBlocked(account).isNotEmpty) account,
      ];

  bool get isConfigured => switch (_source) {
        AccountSourceKind.tokenFile => true,
        AccountSourceKind.appwrite => appwriteAccounts.isNotEmpty || _fetching,
      };

  void setSource(AccountSourceKind value) {
    if (_source == value) {
      return;
    }
    _source = value;
    notifyListeners();
  }

  Future<void> loadFile() async {
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final accounts = await tokenStore.loadAccounts();
      _fileAccounts = accounts;
      final error = tokenStore.lastError;
      if (error != null) {
        _error = error;
        logs.error(error);
      }
      logs.info('loaded ${plural(accounts.length, 'account')} from the token '
          'file (${tokenStore.file.path})');
    } on Object catch (error) {
      _error = '$error';
      logs.error('could not load the token file: $error');
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> fetchAppwrite(AppwriteConfig config) async {
    _fetching = true;
    _error = null;
    notifyListeners();
    try {
      final result = await appwrite.fetch(config);
      _appwriteAccounts = result.accounts;
      for (final warning in result.warnings) {
        logs.warning('appwrite: $warning');
      }
      logs.success('fetched ${plural(result.accounts.length, 'account')} from '
          'Appwrite (${result.total} document(s) in the collection)');
    } on Object catch (error) {
      _error = error is ApiError
          ? '${error.message} (HTTP ${error.status})'
          : '$error';
      logs.error('could not fetch from Appwrite: $_error');
    } finally {
      _fetching = false;
      notifyListeners();
    }
  }

  /// Verify a pasted token and store it in the token file.
  Future<TokenCheck> addToken(String token, {String note = 'manual'}) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      return TokenCheck(
        ok: false,
        checkedAt: DateTime.now().toUtc(),
        error: 'paste a token first',
      );
    }
    logs.info('checking ${maskToken(trimmed)} against GitHub ...');
    final check = await api.verify(trimmed);
    if (!check.ok) {
      logs.error(check.error.isEmpty ? 'the token was rejected' : check.error);
      return check;
    }
    final result = await tokenStore.store(trimmed, check, note: note);
    logs.success('token for ${check.login} ${result.message}');
    await loadFile();
    return check;
  }

  Future<bool> removeAccount(Account account) async {
    final removed = await tokenStore.remove(account.key);
    if (removed) {
      logs.warning('removed ${account.key} from the token file');
      await loadFile();
    }
    return removed;
  }

  /// Merge the fetched Appwrite accounts into the shared token file, so the
  /// CLI and the browser GUI see the same list.
  Future<int> importAppwriteToFile() async {
    if (_appwriteAccounts.isEmpty) {
      return 0;
    }
    final data = await tokenStore.readRaw();
    final stamp = formatStamp(DateTime.now().toUtc());
    var changed = 0;
    for (final account in _appwriteAccounts) {
      final key = account.key.isNotEmpty ? account.key : account.login;
      if (key.isEmpty || account.token.isEmpty) {
        continue;
      }
      final record = data[key] is Map
          ? Map<String, dynamic>.from(data[key] as Map)
          : <String, dynamic>{};
      if ((record['token'] ?? '').toString() != account.token) {
        changed += 1;
      }
      record.putIfAbsent('profile', () => key);
      record.putIfAbsent('created_at', () => stamp);
      record.putIfAbsent(
        'note',
        () => account.note.isEmpty ? 'appwrite' : account.note,
      );
      record['token'] = account.token;
      if (account.login.isNotEmpty) {
        record['login'] = account.login;
      }
      record.putIfAbsent('state', () => 'imported');
      record['source'] = 'appwrite';
      record['updated_at'] = stamp;
      data[key] = record;
    }
    await tokenStore.saveRaw(data);
    logs.success('saved ${plural(_appwriteAccounts.length, 'account')} to the '
        'token file (${tokenStore.file.path}); $changed changed.');
    await loadFile();
    return changed;
  }

  void setSearch(String value) {
    if (_search == value) {
      return;
    }
    _search = value;
    notifyListeners();
  }

  String blockedUntil(Account account) => quota.accountBlocked(account);

  void refreshFromStores() => notifyListeners();
}
